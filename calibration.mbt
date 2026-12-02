///|
pub(all) suberror ClockError {
  InvalidInput(String, String)
  CalibrationError(String)
}

///|
/// A centered affine transform with an optional piecewise residual correction.
#derive(ToJson)
pub struct ClockModel {
  device_origin_s : Double
  reference_origin_s : Double
  rate : Double
  correction_knots : ReadOnlyArray[CorrectionKnot]
}

///|
pub fn ClockModel::apply(self : ClockModel, time_s : Double) -> Double {
  self.reference_origin_s +
  (time_s - self.device_origin_s) * self.rate +
  interpolate_correction(self.correction_knots, time_s)
}

///|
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
fn pair_logs(reference : Array[Event], device : Array[Event]) -> MatchedPulses {
  let by_id : Map[String, Double] = Map([])
  for event in reference {
    if !event.pulse_id.is_empty() {
      by_id.set(event.pulse_id, event.time_s)
    }
  }
  let pairs : Array[Pair] = []
  let mut device_only = 0
  for event in device {
    if event.pulse_id.is_empty() {
      continue
    }
    match by_id.get(event.pulse_id) {
      Some(reference_s) =>
        pairs.push({ id: event.pulse_id, device_s: event.time_s, reference_s, })
      None => device_only += 1
    }
  }
  pairs.sort_by((a, b) => a.reference_s.compare(b.reference_s))
  { pairs, reference_only: by_id.length() - pairs.length(), device_only, }
}

///|
fn median(values : Array[Double]) -> Double {
  values.sort()
  let middle = values.length() / 2
  if values.length() % 2 == 0 {
    values[middle - 1] * 0.5 + values[middle] * 0.5
  } else {
    values[middle]
  }
}

///|
fn linear_fit(pairs : Array[Pair]) -> ClockModel raise ClockError {
  guard pairs.length() >= 3 else {
    raise CalibrationError("At least 3 usable shared pulses are required")
  }
  let first = pairs[0]
  let n = pairs.length().to_double()
  let mut sum_x = 0.0
  let mut sum_y = 0.0
  for pair in pairs {
    sum_x += pair.device_s - first.device_s
    sum_y += pair.reference_s - first.reference_s
  }
  let x_mean = sum_x / n
  let y_mean = sum_y / n
  let mut xx = 0.0
  let mut xy = 0.0
  for pair in pairs {
    let x = pair.device_s - first.device_s - x_mean
    xx += x * x
    xy += x * (pair.reference_s - first.reference_s - y_mean)
  }
  let rate = xy / xx
  let device_origin_s = first.device_s + x_mean
  let reference_origin_s = first.reference_s +
    y_mean +
    (device_origin_s - first.device_s - x_mean) * rate
  guard xx > 0.0 &&
    xx.is_finite() &&
    rate > 0.0 &&
    rate.is_finite() &&
    device_origin_s.is_finite() &&
    reference_origin_s.is_finite() else {
    raise CalibrationError(
      "Shared pulses cannot determine a finite, positive clock rate",
    )
  }
  { device_origin_s, reference_origin_s, rate, correction_knots: [], }
}

///|
/// For sufficiently many pulses, estimate an initial clock rate using the
/// median slope of disjoint early/late pairs. Screen residuals with MAD.
fn screen_pairs(
  pairs : Array[Pair],
) -> (Array[Pair], Array[String], Double?) raise ClockError {
  let half = pairs.length() / 2
  if half < 3 {
    return (pairs, [], None)
  }
  let slopes : Array[Double] = []
  for i in 0..<half {
    let early = pairs[i]
    let late = pairs[i + pairs.length() - half]
    let slope = (late.reference_s - early.reference_s) /
      (late.device_s - early.device_s)
    if slope.is_finite() {
      slopes.push(slope)
    }
  }
  guard slopes.length() >= 3 else {
    raise CalibrationError(
      "Shared pulses have insufficient distinct timestamps",
    )
  }
  let rate = median(slopes)
  let anchor = pairs[half]
  let residuals = pairs.map(pair => {
    pair.reference_s -
    anchor.reference_s -
    rate * (pair.device_s - anchor.device_s)
  })
  guard residuals.iter().all(value => value.is_finite()) else {
    raise CalibrationError("Clock residual overflowed")
  }
  let center = median(residuals.copy())
  let mad = median(residuals.map(value => (value - center).abs()))
  let limit = (6.0 * 1.4826 * mad).max(0.001)
  let inliers : Array[Pair] = []
  let rejected : Array[String] = []
  for i, pair in pairs.iter2() {
    if (residuals[i] - center).abs() > limit {
      rejected.push(pair.id)
    } else {
      inliers.push(pair)
    }
  }
  (inliers, rejected, Some(limit * 1_000.0))
}

///|
priv struct ScreenedFit {
  inliers : Array[Pair]
  linear : ClockModel
  rejected_ids : Array[String]
  cutoff_ms : Double?
}

///|
fn fit_screened(pairs : Array[Pair]) -> ScreenedFit raise ClockError {
  let (inliers, rejected_ids, cutoff_ms) = screen_pairs(pairs)
  let linear = linear_fit(inliers)
  for i in 1..<inliers.length() {
    guard inliers[i - 1].device_s < inliers[i].device_s &&
      inliers[i - 1].reference_s < inliers[i].reference_s else {
      raise CalibrationError("Pulse order differs between device clocks")
    }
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
    auto_selection,
  }
}

///|
fn calibrate_with(
  reference : Array[Event],
  device : Array[Event],
  piecewise : Bool,
) -> Calibration raise ClockError {
  let matched = pair_logs(reference, device)
  let fitted = fit_screened(matched.pairs)
  let model = if piecewise {
    fit_piecewise(fitted.inliers, fitted.linear)
  } else {
    fitted.linear
  }
  build_calibration(
    matched,
    fitted,
    model,
    coverage(fitted.inliers, device),
    device,
    None,
  )
}

///|
/// Fit a single clock rate after screening implausible pulses.
pub fn calibrate(
  reference : Array[Event],
  device : Array[Event],
) -> Calibration raise ClockError {
  calibrate_with(reference, device, false)
}

///|
/// Fit a screened clock rate and piecewise residual corrections.
pub fn calibrate_piecewise(
  reference : Array[Event],
  device : Array[Event],
) -> Calibration raise ClockError {
  calibrate_with(reference, device, true)
}

///|
pub extend ClockModel with ToJson::{to_json}

///|
pub extend Calibration with ToJson::{to_json}
