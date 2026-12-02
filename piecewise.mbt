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
) -> ClockModel raise ClockError {
  let first = inliers[0].device_s
  let span = inliers[inliers.length() - 1].device_s - first
  let window_count = 12
  let min_window_pulses = 8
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
        device_time_s: median(window.device_times),
        correction_s: median(window.corrections),
      })
    }
  }
  guard knots.length() >= 3 else {
    raise CalibrationError(
      "Piecewise calibration needs at least three windows with eight usable pulses each",
    )
  }
  let mut previous_time : Double? = None
  for knot in knots {
    let corrected = baseline.apply(knot.device_time_s) + knot.correction_s
    guard corrected.is_finite() &&
      !(previous_time is Some(previous) && corrected <= previous) else {
      raise CalibrationError("Piecewise correction would reverse event order")
    }
    previous_time = Some(corrected)
  }
  { ..baseline, correction_knots: ReadOnlyArray::from_array(knots[:]), }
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
  for i in 1..<knots.length() {
    let right = knots[i]
    if time_s <= right.device_time_s {
      let left = knots[i - 1]
      let fraction = (time_s - left.device_time_s) /
        (right.device_time_s - left.device_time_s)
      return (1.0 - fraction) * left.correction_s +
        fraction * right.correction_s
    }
  }
  // Keep the global clock rate when extending past either end of the knot grid.
  knots[knots.length() - 1].correction_s
}
