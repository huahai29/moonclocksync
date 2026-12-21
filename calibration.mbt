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
  start_rate : Double?
  end_rate : Double?
}

///|
pub fn ClockModel::apply(self : ClockModel, time_s : Double) -> Double {
  let knots = self.correction_knots
  if !knots.is_empty() {
    let first = knots[0]
    let last = knots[knots.length() - 1]
    if time_s < first.device_time_s && self.start_rate is Some(rate) {
      return knot_image(self, first) + (time_s - first.device_time_s) * rate
    }
    if time_s > last.device_time_s && self.end_rate is Some(rate) {
      return knot_image(self, last) + (time_s - last.device_time_s) * rate
    }
  }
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
  pairs.sort_by((a, b) => a.reference_s.compare(b.reference_s))
  { pairs, reference_only: by_id.length() - pairs.length(), device_only, }
}

///|
fn median_in_place(values : Array[Double]) -> Double {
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
fn local_residual(
  pairs : Array[Pair],
  residuals : Array[Double],
  i : Int32,
  center : Double,
) -> Double {
  if pairs.length() < 7 {
    return center
  }
  // Pair six adjacent neighbours into three independent estimates. Each
  // neighbour influences just one estimate, including at either boundary.
  let first = (i - 3).max(0).min(pairs.length() - 7)
  let estimates : Array[Double] = []
  for j in 0..<3 {
    let a = first + j
    let b = first + j + 3
    let a = if a >= i { a + 1 } else { a }
    let b = if b >= i { b + 1 } else { b }
    let span = pairs[b].reference_s - pairs[a].reference_s
    if span > 0.0 && span.is_finite() {
      let fraction = (pairs[i].reference_s - pairs[a].reference_s) / span
      let estimate = if fraction < -2.0 {
        residuals[a]
      } else if fraction > 3.0 {
        residuals[b]
      } else {
        residuals[a] + fraction * (residuals[b] - residuals[a])
      }
      if estimate.is_finite() {
        estimates.push(estimate)
      }
    }
  }
  if estimates.length() >= 2 {
    median_in_place(estimates)
  } else {
    center
  }
}

///|
/// Screen departures from the local drift curve, using a robust common rate
/// and two independent time origins to keep the residuals well-scaled.
fn screen_pairs(
  pairs : Array[Pair],
  options : CalibrationOptions,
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
    if slope.is_finite() && slope > 0.0 {
      slopes.push(slope)
    }
  }
  guard slopes.length() > half / 2 else {
    raise CalibrationError(
      "Shared pulses cannot establish a reliable positive clock rate",
    )
  }
  let rate = median_in_place(slopes)
  let ref_origin = median_in_place(pairs.map(pair => pair.reference_s))
  let dev_origin = median_in_place(pairs.map(pair => pair.device_s))
  let candidates : Array[Pair] = []
  let residuals : Array[Double] = []
  let candidate_indices : Array[Int32] = []
  for i, pair in pairs.iter2() {
    let residual = pair.reference_s -
      ref_origin -
      rate * (pair.device_s - dev_origin)
    if residual.is_finite() {
      candidates.push(pair)
      residuals.push(residual)
      candidate_indices.push(i)
    }
  }
  guard candidates.length() >= 3 else {
    raise CalibrationError(
      "At least 3 shared pulses with finite residuals are required",
    )
  }
  let residual_center = median_in_place(residuals.copy())
  let deviations = Array::makei(candidates.length(), i => {
    residuals[i] - local_residual(candidates, residuals, i, residual_center)
  })
  let finite_deviations = deviations.filter(value => value.is_finite())
  guard finite_deviations.length() >= 3 else {
    raise CalibrationError(
      "At least 3 shared pulses with finite local deviations are required",
    )
  }
  let center = median_in_place(finite_deviations)
  let mad = median_in_place(
    finite_deviations.map(value => (value - center).abs()),
  )
  let limit = (options.mad_multiplier * 1.4826 * mad).max(
    options.outlier_floor_ms / 1_000.0,
  )
  let cutoff_ms = limit * 1_000.0
  guard cutoff_ms.is_finite() else {
    raise CalibrationError("Pulse screening cutoff overflowed")
  }
  let inliers : Array[Pair] = []
  let rejected : Array[String] = []
  let mut candidate = 0
  for i, pair in pairs.iter2() {
    if candidate < candidate_indices.length() &&
      candidate_indices[candidate] == i {
      if (deviations[candidate] - center).abs() <= limit {
        inliers.push(pair)
      } else {
        rejected.push(pair.id)
      }
      candidate += 1
    } else {
      rejected.push(pair.id)
    }
  }
  (inliers, rejected, Some(cutoff_ms))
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
/// Fit a single clock rate after screening implausible pulses.
pub fn calibrate(
  reference : Array[Event],
  device : Array[Event],
) -> Calibration raise ClockError {
  calibrate_with(reference, device, false, CalibrationOptions::default())
}

///|
/// Fit a screened clock rate and piecewise residual corrections.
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
