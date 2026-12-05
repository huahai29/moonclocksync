///|
#derive(ToJson)
pub struct CorrectionKnot {
  device_time_s : Double
  correction_s : Double
}

///|
pub extend CorrectionKnot with ToJson::{to_json}

///|
priv struct ResidualWindow {
  device_times : Array[Double]
  corrections : Array[Double]
}

///|
fn fit_piecewise(
  inliers : Array[Pair],
  baseline : ClockModel,
  options : CalibrationOptions,
) -> ClockModel raise ClockError {
  let first = inliers[0].device_s
  let span = inliers[inliers.length() - 1].device_s - first
  guard span > 0.0 && span.is_finite() else {
    raise CalibrationError("Piecewise clock span must be finite and positive")
  }
  let min_window_pulses = options.min_window_pulses
  let count = inliers.length()
  let window_count = (count / min_window_pulses).min(
    options.window_count.unwrap_or((count / 512).max(12).min(24)),
  )
  guard window_count >= 3 else {
    raise CalibrationError(
      "Piecewise calibration needs at least three windows with the configured number of usable pulses",
    )
  }
  let windows : Array[ResidualWindow] = Array::makei(window_count, _ => {
    device_times: [],
    corrections: [],
  })
  for pair in inliers {
    let fraction = (pair.device_s - first) / span
    let index = (fraction * window_count.to_double())
      .to_int()
      .min(window_count - 1)
    let window = windows[index]
    window.device_times.push(pair.device_s)
    let residual = pair.reference_s - baseline.apply(pair.device_s)
    guard residual.is_finite() else {
      raise CalibrationError("Piecewise residual overflowed")
    }
    window.corrections.push(residual)
  }
  let knots : Array[CorrectionKnot] = []
  for window in windows {
    if window.device_times.length() >= min_window_pulses {
      knots.push({
        device_time_s: median_in_place(window.device_times),
        correction_s: median_in_place(window.corrections),
      })
    }
  }
  guard knots.length() >= 3 else {
    raise CalibrationError(
      "Piecewise calibration needs at least three windows with the configured number of usable pulses",
    )
  }
  let model = {
    ..baseline,
    correction_knots: ReadOnlyArray::from_array(knots[:]),
  }
  validate_knots(model)
  if options.local_end_rates {
    let last = knots.length() - 1
    {
      ..model,
      start_rate: Some(knot_rate(model, knots[0], knots[1])),
      end_rate: Some(knot_rate(model, knots[last - 1], knots[last])),
    }
  } else {
    model
  }
}

///|
fn interpolate_correction(
  knots : ReadOnlyArray[CorrectionKnot],
  time_s : Double,
) -> Double {
  if knots.is_empty() {
    return 0.0
  }
  let first = knots[0]
  if time_s <= first.device_time_s {
    return first.correction_s
  }
  let last = knots[knots.length() - 1]
  // Keep the global clock rate beyond either end of the knot grid.
  if time_s >= last.device_time_s {
    return last.correction_s
  }
  let mut low = 0
  let mut high = knots.length() - 1
  while high - low > 1 {
    let middle = low + (high - low) / 2
    if time_s <= knots[middle].device_time_s {
      high = middle
    } else {
      low = middle
    }
  }
  let left = knots[low]
  let right = knots[high]
  let fraction = (time_s - left.device_time_s) /
    (right.device_time_s - left.device_time_s)
  (1.0 - fraction) * left.correction_s + fraction * right.correction_s
}
