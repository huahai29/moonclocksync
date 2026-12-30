///|
// Half-record differences give a rate estimate that is independent of
// the reference and device epochs. This stage requires at least six pairs.
fn screening_rate(pairs : Array[Pair]) -> Double raise ClockError {
  let half = pairs.length() / 2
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
  median_in_place(slopes)
}

///|
fn screening_cutoff(
  deviations : Array[Double],
  options : CalibrationOptions,
) -> (Double, Double) raise ClockError {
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
  // Apply the normal-consistency factor last. Multiplying the user
  // multiplier by it first can overflow even for zero or tiny MAD.
  let limit = (options.mad_multiplier * mad * 1.4826).max(
    options.outlier_floor_ms / 1_000.0,
  )
  guard (limit * 1_000.0).is_finite() else {
    raise CalibrationError("Pulse screening cutoff overflowed")
  }
  (center, limit)
}

///|
// Two adjacent faults can dominate the MAD of the six-neighbour estimates
// in very short logs. Try a Theil-Sen line (at most 276 slopes), only when
// 3/4 of the pulses closely agree and the rest form one distinct plateau.
fn short_plateau(
  pairs : Array[Pair],
  ref_origin : Double,
  dev_origin : Double,
  options : CalibrationOptions,
) -> Array[Double]? {
  let n = pairs.length()
  guard n >= 8 && n <= 24 else { return None }
  let slopes : Array[Double] = []
  let spacings : Array[Double] = []
  for i in 1..<n {
    spacings.push(pairs[i].device_s - pairs[i - 1].device_s)
    for j in 0..<i {
      let slope = (pairs[i].reference_s - pairs[j].reference_s) /
        (pairs[i].device_s - pairs[j].device_s)
      guard slope > 0.0 && slope.is_finite() else { return None }
      slopes.push(slope)
    }
  }
  // A smooth rate change across a long silence can look like a jump.
  let spacing = median_in_place(spacings)
  guard spacings[n - 2] <= spacing * options.long_gap_multiplier else {
    return None
  }
  let rate = median_in_place(slopes)
  let values = pairs.map(pair => {
    pair.reference_s - ref_origin - rate * (pair.device_s - dev_origin)
  })
  let center = median_in_place(values.copy())
  let floor_s = options.outlier_floor_ms / 1_000.0
  let mut first = -1
  let mut width = 0
  for i, value in values.iter2() {
    let delta = (value - center).abs()
    if delta <= floor_s * 0.5 {
      continue
    }
    if first < 0 {
      first = i
    }
    guard i == first + width &&
      delta > 2.0 * floor_s &&
      (value - values[first]).abs() <= floor_s * 0.5 else {
      return None
    }
    width += 1
  }
  if width >= 2 && width <= n / 4 {
    Some(values)
  } else {
    None
  }
}

///|
// Two pulses isolated by a long silence still measure a local rate. Distant
// neighbours can outvote both. Check the bridge against linear rate drift
// using secant rates measured at the midpoints of the flanking intervals.
fn restore_gap_pair(
  pairs : Array[Pair],
  deviations : Array[Double],
  center : Double,
  limit : Double,
  gap_multiplier : Double,
  leading : Bool,
) -> Unit {
  guard pairs.length() >= 7 else { return }
  let i = if leading { 0 } else { pairs.length() - 2 }
  // A smooth rate change can push just one endpoint over the cutoff.
  // Never use this fallback to rehabilitate non-finite local residuals.
  let first = (deviations[i] - center).abs()
  let second = (deviations[i + 1] - center).abs()
  guard first.is_finite() &&
    second.is_finite() &&
    (first > limit || second > limit) else {
    return
  }
  let j = if leading { 0 } else { i - 2 }
  let accepted = if leading { 2 } else { j }
  guard (deviations[accepted] - center).abs() <= limit &&
    (deviations[accepted + 1] - center).abs() <= limit else {
    return
  }
  let a = pairs[j]
  let b = pairs[j + 1]
  let c = pairs[j + 2]
  let d = pairs[j + 3]
  let left = b.device_s - a.device_s
  let gap = c.device_s - b.device_s
  let right = d.device_s - c.device_s
  guard left > 0.0 && right > 0.0 && gap > gap_multiplier * left.max(right) else {
    return
  }
  let before = (b.reference_s - a.reference_s) / left
  let after = (d.reference_s - c.reference_s) / right
  // Scale by the largest interval before adding the three durations.
  let weight = (1.0 + left / gap) / (2.0 + left / gap + right / gap)
  let rate = before + weight * (after - before)
  let error = (c.reference_s - b.reference_s - rate * gap).abs()
  if before > 0.0 &&
    after > 0.0 &&
    (before - after).abs() <= 0.001 * before.min(after) &&
    error <= limit {
    deviations[i] = center
    deviations[i + 1] = center
  }
}

///|
/// Screen departures from the local drift curve, using a robust common rate
/// and two independent time origins to keep the residuals well-scaled.
fn screen_pairs(
  pairs : Array[Pair],
  options : CalibrationOptions,
) -> (Array[Pair], Array[String], Double?) raise ClockError {
  if pairs.length() < 6 {
    return (pairs, [], None)
  }
  let rate = screening_rate(pairs)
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
  let plateau = short_plateau(candidates, ref_origin, dev_origin, options)
  let deviations = if plateau is Some(values) {
    values
  } else {
    let residual_center = median_in_place(residuals.copy())
    Array::makei(candidates.length(), i => {
      let estimates = if candidates.length() >= 7 {
        residual_estimates(candidates, residuals, i, 3)
      } else {
        []
      }
      let trend = if estimates.length() >= 2 {
        median_in_place(estimates)
      } else {
        residual_center
      }
      residuals[i] - trend
    })
  }
  let (center, limit) = screening_cutoff(deviations, options)
  let cutoff_ms = limit * 1_000.0
  let span = candidates[candidates.length() - 1].reference_s -
    candidates[0].reference_s
  let accepted = inclusive_limit(limit, span)
  if plateau is None {
    rescreen_bursts(candidates, residuals, deviations, center, accepted)
    for leading in [true, false] {
      restore_gap_pair(
        candidates,
        deviations,
        center,
        accepted,
        options.long_gap_multiplier,
        leading,
      )
    }
  }
  let inliers : Array[Pair] = []
  let rejected : Array[String] = []
  let mut candidate = 0
  for i, pair in pairs.iter2() {
    if candidate < candidate_indices.length() &&
      candidate_indices[candidate] == i {
      if (deviations[candidate] - center).abs() <= accepted {
        inliers.push(pair)
      } else {
        rejected.push(pair.id)
      }
      candidate += 1
    } else {
      rejected.push(pair.id)
    }
  }
  // Independent rounding of the two median origins can create false
  // deviations. Only override screening with a proof for the entire line.
  if !rejected.is_empty() && exact_positive_line(pairs) {
    return (pairs, [], Some(options.outlier_floor_ms))
  }
  (inliers, rejected, Some(cutoff_ms))
}

///|
fn exact_positive_line(pairs : Array[Pair]) -> Bool {
  let a = pairs[0]
  let b = pairs[pairs.length() - 1]
  guard b.device_s > a.device_s && b.reference_s > a.reference_s else {
    return false
  }
  let mut bits = 0
  for p in pairs {
    bits = bits
      .max(clock_precision(p.reference_s))
      .max(clock_precision(p.device_s))
  }
  let x = ticks(a.device_s, bits)
  let y = ticks(a.reference_s, bits)
  let dx = ticks(b.device_s, bits) - x
  let dy = ticks(b.reference_s, bits) - y
  for i in 1..<(pairs.length() - 1) {
    let p = pairs[i]
    if (ticks(p.device_s, bits) - x) * dy !=
      (ticks(p.reference_s, bits) - y) * dx {
      return false
    }
  }
  true
}
