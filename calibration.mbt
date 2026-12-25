///|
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
fn median_in_place(values : Array[Double]) -> Double {
  values.sort()
  let middle = values.length() / 2
  if values.length() % 2 == 0 {
    let a = values[middle - 1]
    let b = values[middle]
    // Halving first would round the smallest subnormal ticks to zero.
    let total = a + b
    if total.is_finite() {
      total * 0.5
    } else {
      a * 0.5 + b * 0.5
    }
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
  // Account for rounding of the device centroid before restoring the
  // reference epoch. Rounding both epoch means first can erase an exact
  // one-tick offset when the two centroids are half-way between ticks.
  let corrected_mean = y_mean +
    (device_origin_s - first.device_s - x_mean) * rate
  let reference_origin_s = first.reference_s + corrected_mean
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
fn residual_estimates(
  pairs : Array[Pair],
  residuals : Array[Double],
  i : Int32,
  radius : Int32,
) -> Array[Double] {
  // Each neighbour influences just one estimate, including at either boundary.
  let first = (i - radius).max(0).min(pairs.length() - 2 * radius - 1)
  let estimates : Array[Double] = []
  for j in 0..<radius {
    let a = first + j
    let b = first + j + radius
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
  estimates
}

///|
fn supported_trend(
  pairs : Array[Pair],
  residuals : Array[Double],
  i : Int32,
  radius : Int32,
  limit : Double,
) -> Double? {
  // A shifted block leaves the short slopes inside it intact. Estimate
  // the local rate first, then give every other pulse one vote for the
  // intercept. Pairing distant neighbours instead can spoil two votes for
  // each bad timestamp, especially when the window is one-sided.
  let mut first = (i - radius).max(0).min(pairs.length() - 2 * radius - 1)
  let mut last = first + 2 * radius
  // A single gap longer than all other intervals combined makes a rate
  // inferred across it unreliable. Only the target's own side may vote.
  let span = pairs[last].reference_s - pairs[first].reference_s
  guard span > 0.0 && span.is_finite() else { return None }
  for j in first..<last {
    if pairs[j + 1].reference_s - pairs[j].reference_s > span * 0.5 {
      if j < i {
        first = j + 1
      } else {
        last = j
      }
      break
    }
  }
  guard last - first > radius else { return None }
  let target = pairs[i].reference_s
  let slopes : Array[Double] = []
  for a in first..<(last - 2) {
    let b = a + 3
    if a == i || b == i {
      continue
    }
    let span = pairs[b].reference_s - pairs[a].reference_s
    let slope = (residuals[b] - residuals[a]) / span
    if span > 0.0 && span.is_finite() && slope.is_finite() {
      slopes.push(slope)
    }
  }
  guard slopes.length() >= radius else { return None }
  let slope = median_in_place(slopes)
  let estimates : Array[Double] = []
  for j in first..<(last + 1) {
    if j != i {
      let dt = target - pairs[j].reference_s
      let projected = residuals[j] + dt * slope
      if projected.is_finite() {
        estimates.push(projected)
      }
    }
  }
  guard estimates.length() > radius else { return None }
  let trend = median_in_place(estimates)
  let mut support = 0
  for estimate in estimates {
    if (estimate - trend).abs() <= limit * 0.5 {
      support += 1
    }
  }
  // Require a majority of all 2*radius neighbours, even on invalid inputs.
  if support > radius {
    Some(trend)
  } else {
    None
  }
}

///|
// A short burst can corrupt two of the three local estimates at a healthy
// neighbour, while its middle looks locally smooth. Recheck only such clusters.
fn rescreen_bursts(
  pairs : Array[Pair],
  residuals : Array[Double],
  deviations : Array[Double],
  center : Double,
  limit : Double,
) -> Unit {
  // At most 126 neighbours per suspect, independent of recording length.
  let max_radius = ((pairs.length() - 1) / 2).min(63)
  if max_radius < 5 {
    return
  }
  // On either side of a jump, the local estimates move towards one another.
  // Their signed deviations can differ by a full cutoff even if neither
  // exceeds it alone. A smooth bend does not produce that reversal.
  let suspects : Array[Int32] = []
  for i, delta in deviations.iter2() {
    let departure = (delta - center).abs()
    if departure <= 0.25 * limit {
      continue
    }
    let jump_left = i > 0 && (delta - deviations[i - 1]).abs() > limit
    let jump_right = i + 1 < deviations.length() &&
      (delta - deviations[i + 1]).abs() > limit
    if departure > limit || jump_left || jump_right {
      suspects.push(i)
    }
  }
  let mut next = 0
  while next < suspects.length() {
    let first = suspects[next]
    let mut last = first
    next += 1
    // Bound rechecking by the longest block the widest majority can resolve.
    let reach = max_radius / 2
    while next < suspects.length() && suspects[next] - last <= reach {
      last = suspects[next]
      next += 1
    }
    if first == last {
      continue
    }
    let begin = if first < reach { 0 } else { first }
    let end = if last + reach >= pairs.length() {
      pairs.length()
    } else {
      last + 1
    }
    let radius = (2 * (end - begin) + 1).max(31).min(max_radius)
    for i in begin..<end {
      // Start far enough away to see both sides of the plateau. A curve or
      // gap can make that vote inconclusive, in which case try a shorter span.
      let mut consensus = supported_trend(pairs, residuals, i, radius, limit)
      if consensus is None && radius > 15 {
        consensus = supported_trend(pairs, residuals, i, 15, limit)
      }
      if consensus is Some(trend) {
        deviations[i] = residuals[i] - trend
      }
    }
  }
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
  guard (deviations[i] - center).abs() > limit &&
    (deviations[i + 1] - center).abs() > limit else {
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
  let weight = (gap + left) / (2.0 * gap + left + right)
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
