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
// A persistent rate change can make just the two observations on the
// connecting interval look bad. A one-sided majority would then reject
// an entire healthy tail. Require two independent, well-supported slopes
// and a bridge consistent with their average before keeping that join.
fn supported_rate_join(
  pairs : Array[Pair],
  left : Int32,
  right : Int32,
  limit : Double,
) -> Bool {
  let width = 6
  guard right == left + 1 && left >= width && right + width < pairs.length() else {
    return false
  }
  let start = pairs[left - width]
  let a = pairs[left]
  let b = pairs[right]
  let end = pairs[right + width]
  let before = a.device_s - start.device_s
  let after = end.device_s - b.device_s
  let gap = b.device_s - a.device_s
  guard before > 0.0 && after > 0.0 && gap > 0.0 else { return false }
  let first = (a.reference_s - start.reference_s) / before
  let last = (end.reference_s - b.reference_s) / after
  let change = (last - first).abs()
  let threshold = limit * 0.25
  guard first.is_finite() &&
    last.is_finite() &&
    change <= first.min(last) * 0.001 &&
    change * before.min(after) > 2.0 * limit &&
    (b.reference_s - a.reference_s - median_pair(first, last) * gap).abs() <=
    threshold else {
    return false
  }
  for j in 1..<width {
    let p = pairs[left - j]
    let q = pairs[right + j]
    guard (a.reference_s - p.reference_s - first * (a.device_s - p.device_s)).abs() <=
      threshold &&
      (q.reference_s - b.reference_s - last * (q.device_s - b.device_s)).abs() <=
      threshold else {
      return false
    }
  }
  true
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
    if supported_rate_join(pairs, first, last, limit) {
      deviations[first] = center
      deviations[last] = center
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
