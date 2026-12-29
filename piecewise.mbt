///|
#derive(ToJson)
pub struct CorrectionKnot {
  device_time_s : Double
  correction_s : Double
}

///|
pub extend CorrectionKnot with ToJson::{to_json}

///|
// Compare against the mathematical grid defined by the stored endpoints.
// The rounded offset and grid boundary each involve at most three operations.
// Only near a boundary do we need the exact cross product in integer ticks.
fn before_boundary(
  first : Double,
  last : Double,
  x : Double,
  slot : Int32,
  count : Int32,
  boundary : Double,
  slack : Double,
) -> Bool {
  let distance = x - first
  if (distance - boundary).abs() > slack {
    return distance < boundary
  }
  let bits = clock_precision(first)
    .max(clock_precision(last))
    .max(clock_precision(x))
  let origin = ticks(first, bits)
  (ticks(x, bits) - origin) * @bigint.BigInt::from_int(count) <
  (ticks(last, bits) - origin) * @bigint.BigInt::from_int(slot)
}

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
  let last = inliers[inliers.length() - 1].device_s
  let slack = span * (8.0 * DOUBLE_EPSILON) + 2.0e-323
  for count = max_windows; count >= 3; count = count - 1 {
    let windows : Array[(Int32, Int32)] = []
    let mut start = 0
    for slot in 1..<(count + 1) {
      let mut low = start
      let mut high = inliers.length()
      if slot < count {
        // An approximate boundary is sufficient for well-separated samples.
        let scaled = span * slot.to_double()
        let boundary = if scaled.is_finite() {
          scaled / count.to_double()
        } else {
          span / count.to_double() * slot.to_double()
        }
        while low < high {
          let mid = low + (high - low) / 2
          if before_boundary(
              first,
              last,
              inliers[mid].device_s,
              slot,
              count,
              boundary,
              slack,
            ) {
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
  let origin : Pair = {
    id: "",
    device_s: baseline.device_origin_s,
    reference_s: baseline.reference_origin_s,
  }
  let corrections : Array[Double] = []
  for window in windows {
    let (start, end) = window
    let middle = start + (end - start) / 2
    let device_time_s = if (end - start) % 2 == 0 {
      median_pair(inliers[middle - 1].device_s, inliers[middle].device_s)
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
    let correction_s = median_in_place(corrections)
    // An even window can have an exact device midpoint but a half-tick
    // reference image. Rounding that image bends an otherwise exact line.
    // Only move such a knot when every observation in this window lies
    // exactly on the baseline. Keep ordinary noisy medians unchanged.
    let device_time_s = if correction_s == 0.0 &&
      (end - start) % 2 == 0 &&
      !exact_affine_point(
        origin,
        {
          ..origin,
          device_s: device_time_s,
          reference_s: baseline.apply(device_time_s),
        },
        baseline.rate,
      ) &&
      inliers[start:end]
      .iter()
      .all(p => exact_affine_point(origin, p, baseline.rate)) {
      inliers[middle].device_s
    } else {
      device_time_s
    }
    knots.push({ device_time_s, correction_s, })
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
