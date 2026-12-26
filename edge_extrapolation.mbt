///|
// Anchors are one-based. Returned boundaries are zero-based, with a
// half-open active range. A separate scan range includes competitors.
fn active_horizon(
  times : Array[Double],
  anchor : Int32,
  horizon : Double,
  before~ : Bool,
) -> Int32 {
  let origin = times[anchor - 1]
  // Keep an overflowing duration outside even the largest finite horizon.
  let limit = inclusive_limit(horizon, origin.abs().max(horizon)).min(
    0x7fefffffffffffffUL.reinterpret_as_double(),
  )
  if before {
    let mut begin = anchor - 1
    while begin > 0 && origin - times[begin - 1] <= limit {
      begin -= 1
    }
    begin
  } else {
    let mut end = anchor
    while end < times.length() && times[end] - origin <= limit {
      end += 1
    }
    end
  }
}

///|
// Use the same cone boundary predicates here and in the sweep. Otherwise
// a competitor just beyond the nominal horizon could look absent.
fn before_interval(
  reference : MatchSide,
  device : MatchSide,
  first : PulseAnchor,
  start : MatchInterval,
  tolerance : Double,
  bound : Double,
  horizon : Double,
) -> MatchInterval {
  let limit = horizon.min(start.r_span).min(start.d_span)
  let r_active_begin = active_horizon(
    reference.times,
    first.reference_pulse,
    limit,
    before=true,
  )
  let d_active_begin = active_horizon(
    device.times,
    first.device_pulse,
    limit,
    before=true,
  )
  let before_area = { ..start, bracketed: false, }
  let (before_tol, before_guard) = matching_precision(before_area, tolerance)
  let mut r_scan_begin = r_active_begin
  let mut d_scan_begin = d_active_begin
  if d_active_begin < first.device_pulse - 1 {
    let limits = candidate_bounds(
      device.times[d_active_begin],
      before_area,
      before_tol,
      Some(bound),
    )
    while r_scan_begin > 0 &&
          !limits.before_boundary(
            reference.times[r_scan_begin - 1],
            before_guard,
            upper=false,
          ) {
      r_scan_begin -= 1
    }
  }
  if r_active_begin < first.reference_pulse - 1 {
    let r_far = reference.times[r_active_begin]
    while d_scan_begin > 0 {
      let limits = candidate_bounds(
        device.times[d_scan_begin - 1],
        before_area,
        before_tol,
        Some(bound),
      )
      if limits.before_boundary(r_far, before_guard, upper=true) {
        d_scan_begin -= 1
      } else {
        break
      }
    }
  }
  {
    ..before_area,
    r_begin: r_scan_begin,
    d_begin: d_scan_begin,
    r_end: first.reference_pulse - 1,
    d_end: first.device_pulse - 1,
    r_active_begin,
    d_active_begin,
    r_active_end: first.reference_pulse - 1,
    d_active_end: first.device_pulse - 1,
  }
}

///|
fn after_interval(
  reference : MatchSide,
  device : MatchSide,
  last : PulseAnchor,
  ending : MatchInterval,
  tolerance : Double,
  bound : Double,
  horizon : Double,
) -> MatchInterval {
  let limit = horizon.min(ending.r_span).min(ending.d_span)
  let r_active_end = active_horizon(
    reference.times,
    last.reference_pulse,
    limit,
    before=false,
  )
  let d_active_end = active_horizon(
    device.times,
    last.device_pulse,
    limit,
    before=false,
  )
  // Reverse only the endpoint coordinates. The stored spans stay positive.
  let after_area = {
    ..ending,
    r0: ending.r1,
    d0: ending.d1,
    r1: ending.r0,
    d1: ending.d0,
    bracketed: false,
  }
  let (after_tol, after_guard) = matching_precision(after_area, tolerance)
  let mut r_scan_end = r_active_end
  let mut d_scan_end = d_active_end
  if d_active_end > last.device_pulse {
    let limits = candidate_bounds(
      device.times[d_active_end - 1],
      after_area,
      after_tol,
      Some(bound),
    )
    while r_scan_end < reference.times.length() &&
          limits.before_boundary(
            reference.times[r_scan_end],
            after_guard,
            upper=true,
          ) {
      r_scan_end += 1
    }
  }
  if r_active_end > last.reference_pulse {
    let r_far = reference.times[r_active_end - 1]
    while d_scan_end < device.times.length() {
      let limits = candidate_bounds(
        device.times[d_scan_end],
        after_area,
        after_tol,
        Some(bound),
      )
      if !limits.before_boundary(r_far, after_guard, upper=false) {
        d_scan_end += 1
      } else {
        break
      }
    }
  }
  {
    ..after_area,
    r_begin: last.reference_pulse,
    d_begin: last.device_pulse,
    r_end: r_scan_end,
    d_end: d_scan_end,
    r_active_begin: last.reference_pulse,
    d_active_begin: last.device_pulse,
    r_active_end,
    d_active_end,
  }
}

///|
fn extend_matching(
  reference : MatchSide,
  device : MatchSide,
  trusted : Array[PulseAnchor],
  policy : EdgePolicy,
  bound : Double,
  inferred : InferredPairs,
) -> (Int32, Int32) raise ClockError {
  let tolerance = policy.tolerance_s
  let horizon = policy.options.extrapolate_s
  let first = trusted[0]
  let index = trusted.length() - 1
  let last = trusted[index]
  let start = bracket(reference, device, first, trusted[1])
  let ending = bracket(reference, device, trusted[index - 1], last)
  let before = before_interval(
    reference, device, first, start, tolerance, bound, horizon,
  )
  let after = after_interval(
    reference, device, last, ending, tolerance, bound, horizon,
  )
  for area in [before, after] {
    match_interval(reference, device, area, tolerance, Some(bound), inferred)
  }
  inferred.finish(reference, device, policy, None)
  (
    before.r_active_begin + reference.times.length() - after.r_active_end,
    before.d_active_begin + device.times.length() - after.d_active_end,
  )
}
