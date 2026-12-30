///|
/// InvalidInput identifies the input field and why it was rejected.
/// CalibrationError indicates that a fit, prediction, or bound failed.
#derive(Eq, Debug)
pub(all) suberror ClockError {
  InvalidInput(String, String)
  CalibrationError(String)
}

///|
const DOUBLE_EPSILON : Double = 2.220446049250313e-16

///|
// Compare closed limits after subtracting timestamps. Allow a few rounding
// operations, capped at one billionth of the limit. A zero limit stays exact.
fn inclusive_limit(limit : Double, scale : Double) -> Double {
  limit + (scale * (4.0 * DOUBLE_EPSILON)).min(limit * 1.0e-9)
}

///|
/// A centered affine transform with an optional piecewise residual correction.
#derive(ToJson)
pub struct ClockModel {
  device_origin_s : Double
  reference_origin_s : Double
  rate : Double
  correction_knots : ReadOnlyArray[CorrectionKnot]
  start_rate : Double?
  end_rate : Double?
}

///|
/// Calibration result with the fitted clock and diagnostics. Times are in
/// seconds, residual thresholds in milliseconds, and drift in parts per million.
/// The coverage uses retained anchors. Continuity also checks rejected pulses.
#derive(ToJson)
pub struct Calibration {
  model : ClockModel
  drift_ppm : Double
  matched_pulses : Int32
  reference_only_pulses : Int32
  device_only_pulses : Int32
  rejected_ids : Array[String]
  outlier_cutoff_ms : Double?
  inlier_min_device_time_s : Double
  inlier_max_device_time_s : Double
  coverage : CalibrationCoverage
  continuity : ClockContinuity
  auto_selection : ModelSelection?
}

///|
priv struct Pair {
  id : String
  device_s : Double
  reference_s : Double
}

///|
priv struct MatchedPulses {
  pairs : Array[Pair]
  reference_only : Int32
  device_only : Int32
}

///|
// Equal reference times can occur before anomaly screening. Keep fold membership
// independent of the order in which the two CSV files were read.
fn compare_pairs(a : Pair, b : Pair) -> Int32 {
  let by_reference = a.reference_s.compare(b.reference_s)
  if by_reference != 0 {
    by_reference
  } else {
    a.id.compare(b.id)
  }
}

///|
fn pair_logs(
  reference : Array[Event],
  device : Array[Event],
) -> MatchedPulses raise ClockError {
  let by_id : Map[String, Double] = Map([])
  for event in reference {
    guard event.time_s.is_finite() else {
      raise InvalidInput("reference", "device_time_s must be finite")
    }
    if !event.pulse_id.is_empty() {
      guard !by_id.contains(event.pulse_id) else {
        raise InvalidInput("reference", "Duplicate pulse_id: \{event.pulse_id}")
      }
      by_id.set(event.pulse_id, event.time_s)
    }
  }
  let pairs : Array[Pair] = []
  let mut device_only = 0
  let device_ids : Map[String, Bool] = Map([])
  for event in device {
    guard event.time_s.is_finite() else {
      raise InvalidInput("device", "device_time_s must be finite")
    }
    if event.pulse_id.is_empty() {
      continue
    }
    guard !device_ids.contains(event.pulse_id) else {
      raise InvalidInput("device", "Duplicate pulse_id: \{event.pulse_id}")
    }
    device_ids.set(event.pulse_id, true)
    match by_id.get(event.pulse_id) {
      Some(reference_s) =>
        pairs.push({ id: event.pulse_id, device_s: event.time_s, reference_s, })
      None => device_only += 1
    }
  }
  pairs.sort_by(compare_pairs)
  { pairs, reference_only: by_id.length() - pairs.length(), device_only, }
}

///|
fn median_pair(a : Double, b : Double) -> Double {
  // Halving first can lose subnormal ticks. If the sum overflows, both
  // inputs are large enough to halve exactly.
  let total = a + b
  if total.is_finite() {
    total * 0.5
  } else {
    a * 0.5 + b * 0.5
  }
}

///|
fn median_in_place(values : Array[Double]) -> Double {
  values.sort()
  let middle = values.length() / 2
  if values.length() % 2 == 0 {
    median_pair(values[middle - 1], values[middle])
  } else {
    values[middle]
  }
}

///|
// Used only for ordered clocks whose floating-point moments underflow,
// overflow, or erase their centroids across zero. Integer moments have
// a common 2^bits tick scale. Strict ordering implies positive variance
// and covariance, even when the squared span is not a finite Double.
fn exact_linear_fit(
  pairs : Array[Pair],
) -> (Double, Double, Double) raise ClockError {
  let mut bits = 0
  for p in pairs {
    bits = bits.max(pair_precision(p))
  }
  let mut sx = 0N
  let mut sy = 0N
  let mut xx = 0N
  let mut xy = 0N
  for p in pairs {
    let x = ticks(p.device_s, bits)
    let y = ticks(p.reference_s, bits)
    sx += x
    sy += y
    xx += x * x
    xy += x * y
  }
  let n = @bigint.BigInt::from_int(pairs.length())
  let rate = nearest_ratio(n * xy - sx * sy, n * xx - sx * sx)
  guard rate > 0.0 && rate.is_finite() else {
    raise CalibrationError(
      "Shared pulses cannot determine a finite, positive clock rate",
    )
  }
  // A rounded mean can have more fractional bits than any sample.
  // Incorporate its exact displacement at the stored rate before rounding y.
  let device = nearest_ratio(sx, n << bits)
  let extra = (clock_precision(device) - bits).max(0)
  let k = clock_precision(rate)
  let delta = n * ticks(device, bits + extra) - (sx << extra)
  let reference = nearest_ratio(
    (sy << (extra + k)) + delta * ticks(rate, k),
    n << (bits + extra + k),
  )
  (device, reference, rate)
}

///|
fn clocks_in_order(pairs : Array[Pair]) -> Bool {
  for i in 1..<pairs.length() {
    if pairs[i - 1].device_s >= pairs[i].device_s ||
      pairs[i - 1].reference_s >= pairs[i].reference_s {
      return false
    }
  }
  true
}

///|
fn linear_fit(pairs : Array[Pair]) -> ClockModel raise ClockError {
  guard pairs.length() >= 3 else {
    raise CalibrationError("At least 3 usable shared pulses are required")
  }
  let first = pairs[0]
  let n = pairs.length().to_double()
  // Centred differences improve conditioning, but a long recording can
  // still lose the same low bits on every addition. Accumulate the tail
  // of each sum, including both second moments, before computing the fit.
  let mut sum_x = 0.0
  let mut sum_y = 0.0
  let mut tail_x = 0.0
  let mut tail_y = 0.0
  for pair in pairs {
    let x = pair.device_s - first.device_s
    let y = pair.reference_s - first.reference_s
    let next_x = sum_x + x
    let next_y = sum_y + y
    tail_x += sum_tail(sum_x, x, next_x)
    tail_y += sum_tail(sum_y, y, next_y)
    sum_x = next_x
    sum_y = next_y
  }
  let x_mean = (sum_x + tail_x) / n
  let y_mean = (sum_y + tail_y) / n
  let mut sum_xx = 0.0
  let mut sum_xy = 0.0
  let mut tail_xx = 0.0
  let mut tail_xy = 0.0
  for pair in pairs {
    let x = pair.device_s - first.device_s - x_mean
    let xx = x * x
    let xy = x * (pair.reference_s - first.reference_s - y_mean)
    let next_xx = sum_xx + xx
    let next_xy = sum_xy + xy
    tail_xx += sum_tail(sum_xx, xx, next_xx)
    tail_xy += sum_tail(sum_xy, xy, next_xy)
    sum_xx = next_xx
    sum_xy = next_xy
  }
  let xx = sum_xx + tail_xx
  let xy = sum_xy + tail_xy
  let rate = xy / xx
  let device_origin_s = first.device_s + x_mean
  // Account for rounding of the device centroid before restoring the
  // reference epoch. Rounding both epoch means first can erase an exact
  // one-tick offset when the two centroids are half-way between ticks.
  let corrected_mean = y_mean +
    (device_origin_s - first.device_s - x_mean) * rate
  let reference_origin_s = first.reference_s + corrected_mean
  let unstable = !xx.is_finite() ||
    !xy.is_finite() ||
    xx < 2.2250738585072014e-308 ||
    xy.abs() < 2.2250738585072014e-308 ||
    device_origin_s.abs() < first.device_s.abs() / 64.0 ||
    reference_origin_s.abs() < first.reference_s.abs() / 64.0
  let (device_origin_s, reference_origin_s, rate) = if unstable &&
    clocks_in_order(pairs) {
    exact_linear_fit(pairs)
  } else {
    (device_origin_s, reference_origin_s, rate)
  }
  guard rate > 0.0 &&
    rate.is_finite() &&
    device_origin_s.is_finite() &&
    reference_origin_s.is_finite() else {
    raise CalibrationError(
      "Shared pulses cannot determine a finite, positive clock rate",
    )
  }
  let (device_origin_s, reference_origin_s, rate) = preserve_exact_line(
    pairs,
    { ..first, device_s: device_origin_s, reference_s: reference_origin_s, },
    rate,
  )
  {
    device_origin_s,
    reference_origin_s,
    rate,
    correction_knots: [],
    start_rate: None,
    end_rate: None,
  }
}

///|
priv struct ScreenedFit {
  inliers : Array[Pair]
  linear : ClockModel
  rejected_ids : Array[String]
  cutoff_ms : Double?
}

///|
fn fit_screened(
  pairs : Array[Pair],
  options : CalibrationOptions,
) -> ScreenedFit raise ClockError {
  let (inliers, rejected_ids, cutoff_ms) = screen_pairs(pairs, options)
  let linear = linear_fit(inliers)
  guard clocks_in_order(inliers) else {
    raise CalibrationError("Pulse order differs between device clocks")
  }
  { inliers, linear, rejected_ids, cutoff_ms, }
}

///|
fn build_calibration(
  matched : MatchedPulses,
  fitted : ScreenedFit,
  model : ClockModel,
  coverage : CalibrationCoverage,
  device : Array[Event],
  auto_selection : ModelSelection?,
) -> Calibration raise ClockError {
  let drift_ppm = (model.rate - 1.0) * 1_000_000.0
  guard drift_ppm.is_finite() else {
    raise CalibrationError("Clock drift overflowed")
  }
  {
    model,
    drift_ppm,
    matched_pulses: matched.pairs.length(),
    reference_only_pulses: matched.reference_only,
    device_only_pulses: matched.device_only,
    rejected_ids: fitted.rejected_ids,
    outlier_cutoff_ms: fitted.cutoff_ms,
    inlier_min_device_time_s: fitted.inliers[0].device_s,
    inlier_max_device_time_s: fitted.inliers[fitted.inliers.length() - 1].device_s,
    coverage: with_knot_coverage(coverage, model, device),
    continuity: inspect_continuity(matched.pairs, model, fitted.cutoff_ms, None),
    auto_selection,
  }
}

///|
fn calibrate_with(
  reference : Array[Event],
  device : Array[Event],
  piecewise : Bool,
  options : CalibrationOptions,
) -> Calibration raise ClockError {
  let matched = pair_logs(reference, device)
  let fitted = fit_screened(matched.pairs, options)
  let model = if piecewise {
    fit_piecewise(fitted.inliers, fitted.linear, options)
  } else {
    fitted.linear
  }
  build_calibration(
    matched,
    fitted,
    model,
    coverage(fitted.inliers, device, options),
    device,
    None,
  )
}

///|
/// Pair logs by nonempty pulse ID and map device time to reference time.
/// Requires three ordered, usable pairs. At six or more pairs, screening
/// precedes the least-squares fit. The result includes all rejected IDs.
pub fn calibrate(
  reference : Array[Event],
  device : Array[Event],
) -> Calibration raise ClockError {
  calibrate_with(reference, device, false, CalibrationOptions::default())
}

///|
/// Fit a clock with local corrections on top of the screened linear fit.
/// At least three populated windows must survive. If local corrections are
/// unsupported or would reverse time, this function raises ClockError.
pub fn calibrate_piecewise(
  reference : Array[Event],
  device : Array[Event],
) -> Calibration raise ClockError {
  calibrate_with(reference, device, true, CalibrationOptions::default())
}

///|
pub extend ClockModel with ToJson::{to_json}

///|
pub extend Calibration with ToJson::{to_json}
