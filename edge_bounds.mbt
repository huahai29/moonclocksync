///|
fn matching_precision(
  area : MatchInterval,
  tolerance : Double,
) -> (Double, Double) {
  // The input epochs can be much coarser than the elapsed times. This extra
  // margin can veto uniqueness, but never qualifies a pair for acceptance.
  let guard_s = area.r0.abs() * DOUBLE_EPSILON +
    area.d0.abs() * DOUBLE_EPSILON / area.d_span * area.r_span
  (inclusive_limit(tolerance, area.r_span), guard_s)
}

///|
priv struct CandidateBounds {
  area : MatchInterval
  d : Double
  bound : Double?
  tolerance : Double
  expected_s : Double
  min_s : Double
  max_s : Double
}

///|
fn candidate_bounds(
  d : Double,
  area : MatchInterval,
  tolerance : Double,
  bound : Double?,
) -> CandidateBounds {
  let delta = d - area.d0
  let expected_s = if area.d_span == area.r_span {
    delta
  } else {
    delta / area.d_span * area.r_span
  }
  // Compare elapsed times against closed endpoints. Subtracting the expected
  // time again can lose a candidate exactly one tolerance away (e.g. 0.999 s).
  let (min_s, max_s) = match bound {
    None => (expected_s - tolerance, expected_s + tolerance)
    Some(limit) => {
      let spread = delta.abs() * limit
      let earliest = delta - spread
      let latest = delta + spread
      if area.bracketed {
        let remaining = area.d_span - delta
        let from_end = area.r_span - remaining
        let width = remaining * limit
        (
          earliest.max(from_end - width) - tolerance,
          latest.min(from_end + width) + tolerance,
        )
      } else {
        (earliest - tolerance, latest + tolerance)
      }
    }
  }
  { area, d, bound, tolerance, expected_s, min_s, max_s, }
}

///|
fn chord_error(span : Double) -> Double {
  span * (16.0 * DOUBLE_EPSILON) + 16.0 * 1UL.reinterpret_as_double()
}

///|
// Exact signed deviation multiplied by the device span in common ticks.
// Use the original endpoints, since even the spans may already be rounded.
fn scaled_chord_error(
  first : (Double, Double),
  last : (Double, Double),
  point : (Double, Double),
  limit : Double,
) -> (@bigint.BigInt, @bigint.BigInt, Int32) {
  let (r0, d0) = first
  let (r1, d1) = last
  let (r, d) = point
  let bits = clock_precision(r0)
    .max(clock_precision(d0))
    .max(clock_precision(r1))
    .max(clock_precision(d1))
    .max(clock_precision(r))
    .max(clock_precision(d))
    .max(clock_precision(limit))
  let x = ticks(d0, bits)
  let y = ticks(r0, bits)
  let dr = ticks(r1, bits) - y
  let dd = ticks(d1, bits) - x
  ((ticks(r, bits) - y) * dd - (ticks(d, bits) - x) * dr, dd, bits)
}

///|
fn before_cone_boundary(
  origin : (Double, Double),
  point : (Double, Double),
  limit : Double,
  rate : Double,
  upper : Bool,
) -> Bool {
  let (r0, d0) = origin
  let (r, d) = point
  let bits = clock_precision(r0)
    .max(clock_precision(d0))
    .max(clock_precision(r))
    .max(clock_precision(d))
    .max(clock_precision(limit))
  let rate_bits = clock_precision(rate)
  let delta = ticks(d, bits) - ticks(d0, bits)
  let offset = (ticks(r, bits) - ticks(r0, bits) - delta) << rate_bits
  let width = (ticks(limit, bits) << rate_bits) +
    delta.abs() * ticks(rate, rate_bits)
  if upper {
    offset <= width
  } else {
    offset < -width
  }
}

///|
// Endpoint subtraction and projection may round in either direction. Only
// resolve uncertain boundaries exactly. Both cursors remain monotone.
fn CandidateBounds::before_boundary(
  self : CandidateBounds,
  r : Double,
  margin : Double,
  upper~ : Bool,
) -> Bool {
  let area = self.area
  let d = self.d
  let limit = self.tolerance + margin
  let boundary = if upper { self.max_s + margin } else { self.min_s - margin }
  let bound = self.bound
  let elapsed = r - area.r0
  // A non-finite guard may veto uniqueness, never remove a competitor.
  if !limit.is_finite() {
    return upper
  }
  let gap = elapsed - boundary
  let scale = if bound is None {
    area.r_span
  } else {
    // Guard pulses can lie many spans from the endpoint. At rates close
    // to one, cancellation in delta +/- spread hides most of that scale.
    area.r_span.max(area.d_span).max((d - area.d0).abs())
  }
  // Finite timestamps can have an infinite difference. Compare the original
  // endpoints in ticks before NaN can move either cursor past a competitor.
  if !gap.is_finite() || gap.abs() <= chord_error(scale) {
    if bound is Some(rate) {
      let first = before_cone_boundary(
        (area.r0, area.d0),
        (r, d),
        limit,
        rate,
        upper,
      )
      // Upper bounds are intersected with min, lower bounds with max.
      if !area.bracketed || first != upper {
        return first
      }
      return before_cone_boundary(
        (area.r1, area.d1),
        (r, d),
        limit,
        rate,
        upper,
      )
    }
    let (num, dd, bits) = scaled_chord_error(
      (area.r0, area.d0),
      (area.r1, area.d1),
      (r, d),
      limit,
    )
    let width = ticks(limit, bits) * dd
    return if upper { num <= width } else { num < -width }
  }
  if upper {
    elapsed <= boundary
  } else {
    elapsed < boundary
  }
}

///|
// The sweep is conservative about competitors. A sole candidate must also
// pass the actual chord test. Subtracting a remote origin can hide a miss
// even when the two pulse times themselves retain all their precision.
fn chord_residual(
  first : (Double, Double),
  last : (Double, Double),
  point : (Double, Double),
  estimate : Double,
  limit : Double,
) -> Double? raise ClockError {
  let (r0, _) = first
  let (r1, _) = last
  // For interpolation and extrapolation by at most one anchor span, the
  // elapsed comparisons have error O(epsilon * reference span). Stay on
  // the float path away from both acceptance and refinement thresholds.
  let error = chord_error((r1 - r0).abs())
  // An apparently zero residual can also hide cancellation well inside
  // the acceptance band. Handle exact translations cheaply with FastTwoSum.
  if estimate == 0.0 {
    let offset = first.0 - first.1
    fn translated(p : (Double, Double)) -> Bool {
      let (r, d) = p
      r == d + offset &&
      (if d.abs() >= offset.abs() { r - d == offset } else { r - offset == d })
    }
    if translated(first) && translated(last) && translated(point) {
      return Some(0.0)
    }
  }
  if estimate > error * 16.0 &&
    (estimate - limit).abs() > error &&
    (estimate - limit * 0.25).abs() > error + limit * 1.0e-9 {
    return if estimate <= limit { Some(estimate) } else { None }
  }
  let (signed, dd, bits) = scaled_chord_error(first, last, point, limit)
  let num = signed.abs()
  if num > ticks(limit, bits) * dd.abs() {
    None
  } else {
    Some(clock_ratio(num, dd.abs() << bits, upper=true))
  }
}
