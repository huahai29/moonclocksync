///|
#derive(ToJson)
pub struct CorrectionKnot {
  device_time_s : Double
  correction_s : Double
}

///|
pub extend CorrectionKnot with ToJson::{to_json}

///|
// The inliers are already strictly ordered on both clocks. Search boundaries
// instead of materializing every bin again when a sparse grid needs coarsening.
fn supported_windows(
  inliers : Array[Pair],
  span : Double,
  max_windows : Int32,
  min_pulses : Int32,
) -> Array[(Int32, Int32)] raise ClockError {
  let first = inliers[0].device_s
  for count = max_windows; count >= 3; count = count - 1 {
    let windows : Array[(Int32, Int32)] = []
    let mut start = 0
    for slot in 1..<(count + 1) {
      let mut low = start
      let mut high = inliers.length()
      if slot < count {
        // Multiply before division. For example, 15 / 22 * 22 rounds
        // below 15 and would move an exact boundary into the previous bin.
        let scaled = span * slot.to_double()
        let boundary = if scaled.is_finite() {
          scaled / count.to_double()
        } else {
          span / count.to_double() * slot.to_double()
        }
        while low < high {
          let mid = low + (high - low) / 2
          if inliers[mid].device_s - first < boundary {
            low = mid + 1
          } else {
            high = mid
          }
        }
      }
      // The last bin includes the right endpoint.
      if high - start >= min_pulses {
        windows.push((start, high))
      }
      start = high
    }
    if windows.length() >= 3 {
      return windows
    }
  }
  raise CalibrationError(
    "Piecewise calibration needs at least three windows with the configured number of usable pulses",
  )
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
  let base = fit_grid(inliers, baseline, window_count, options)
  if options.window_count is Some(_) ||
    window_count * 2 > count / min_window_pulses ||
    !drift_underfit(inliers, base, options.outlier_floor_ms / 1000.0) {
    return base
  }
  // Refinement is optional. Numeric or monotonicity failures in a trial
  // must not invalidate the already checked coarse model.
  refine_drift(inliers, baseline, base, window_count, options) catch {
    CalibrationError(_) | InvalidInput(_, _) => base
  }
}

///|
fn fit_grid(
  inliers : Array[Pair],
  baseline : ClockModel,
  window_count : Int32,
  options : CalibrationOptions,
) -> ClockModel raise ClockError {
  let span = inliers[inliers.length() - 1].device_s - inliers[0].device_s
  let min_window_pulses = options.min_window_pulses
  let windows = supported_windows(
    inliers, span, window_count, min_window_pulses,
  )
  let knots : Array[CorrectionKnot] = []
  let corrections : Array[Double] = []
  for window in windows {
    let (start, end) = window
    let middle = start + (end - start) / 2
    let device_time_s = if (end - start) % 2 == 0 {
      inliers[middle - 1].device_s * 0.5 + inliers[middle].device_s * 0.5
    } else {
      inliers[middle].device_s
    }
    corrections.clear()
    for j in start..<end {
      let pair = inliers[j]
      let residual = pair.reference_s - baseline.apply(pair.device_s)
      guard residual.is_finite() else {
        raise CalibrationError("Piecewise residual overflowed")
      }
      corrections.push(residual)
    }
    knots.push({ device_time_s, correction_s: median_in_place(corrections), })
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
// Evaluate one monotone segment in the same coordinates as invert(). Adding a
// decreasing correction to an already rounded epoch time can reverse events.
fn interpolate_time(model : ClockModel, time_s : Double) -> Double {
  let knots = model.correction_knots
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
  interpolate_segment(
    time_s,
    left.device_time_s,
    right.device_time_s,
    knot_image(model, left),
    knot_image(model, right),
  )
}

///|
fn interpolate_segment(
  x : Double,
  start_x : Double,
  end_x : Double,
  start_y : Double,
  end_y : Double,
) -> Double {
  if x == end_x {
    return end_y
  }
  let fraction = (x - start_x) / (end_x - start_x)
  (start_y + fraction * (end_y - start_y)).min(end_y)
}
