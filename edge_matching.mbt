///|
#derive(ToJson)
pub struct EdgeMatchCounts {
  pulses : Int32
  outside_anchor_span : Int32
  no_candidate : Int32
  ambiguous : Int32
}

///|
pub extend EdgeMatchCounts with ToJson::{to_json}

///|
#derive(ToJson)
pub struct EdgeMatchReport {
  tolerance_ms : Double
  trusted_pairs : Int32
  inferred_pairs : Int32
  max_inferred_residual_ms : Double?
  extrapolated_pairs : Int32
  intervals : Array[EdgeInterval]
  phase_alternatives : Array[PhaseAlternative]
  reference : EdgeMatchCounts
  device : EdgeMatchCounts
}

///|
pub extend EdgeMatchReport with ToJson::{to_json}

///|
pub struct EdgeMatch {
  reference : Array[Event]
  device : Array[Event]
  report : EdgeMatchReport
}

///|
priv struct MatchSide {
  times : Array[Double]
  ids : Array[String]
  mut no_candidate : Int32
  mut ambiguous : Int32
}

///|
fn MatchSide::new(times : Array[Double]) -> MatchSide {
  {
    times,
    ids: Array::make(times.length(), ""),
    no_candidate: 0,
    ambiguous: 0,
  }
}

///|
fn set_pair(
  reference : MatchSide,
  device : MatchSide,
  r : Int32,
  d : Int32,
) -> Unit {
  let id = "edge-\{r + 1}"
  reference.ids[r] = id
  device.ids[d] = id
}

///|
priv struct CandidateWindow {
  first : Int32
  past : Int32
  residual_s : Double?
}

///|
priv struct InferredPairs {
  mut count : Int32
  mut max_residual_s : Double
  mut promoted_residual_s : Double
}

///|
pub(all) struct EdgeMatchingOptions {
  refine : Bool
  extrapolate_s : Double
  max_rate_ppm : Double?
}

///|
pub fn EdgeMatchingOptions::default() -> EdgeMatchingOptions {
  { refine: false, extrapolate_s: 0.0, max_rate_ppm: None, }
}

///|
#derive(ToJson)
pub struct EdgeInterval {
  first : PulseAnchor
  last : PulseAnchor
  reference_span_s : Double
  device_span_s : Double
  rate_ppm : Double?
}

///|
pub extend EdgeInterval with ToJson::{to_json}

///|
priv struct MatchInterval {
  r_begin : Int32
  r_end : Int32
  d_begin : Int32
  d_end : Int32
  r_active_begin : Int32
  r_active_end : Int32
  d_active_begin : Int32
  d_active_end : Int32
  r0 : Double
  d0 : Double
  r1 : Double
  d1 : Double
  r_span : Double
  d_span : Double
  bracketed : Bool
}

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
  let scale = if bound is None {
    area.r_span
  } else {
    area.r_span.max(area.d_span)
  }
  if limit.is_finite() && (elapsed - boundary).abs() <= chord_error(scale) {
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
  if (estimate - limit).abs() > error &&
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

///|
/// Scan ordered candidate windows without building a Cartesian candidate list.
fn match_interval(
  reference : MatchSide,
  device : MatchSide,
  area : MatchInterval,
  tolerance : Double,
  bound : Double?,
  inferred : InferredPairs,
  promote : Array[PulseAnchor],
  promote_refined : Bool,
) -> Unit raise ClockError {
  if area.r_begin == area.r_end || area.d_begin == area.d_end {
    reference.no_candidate += area.r_active_end - area.r_active_begin
    device.no_candidate += area.d_active_end - area.d_active_begin
    return
  }
  let coverage = Array::make(area.r_end - area.r_begin + 1, 0)
  let active_coverage = Array::make(area.r_end - area.r_begin + 1, 0)
  let windows : Array[CandidateWindow] = []
  let (accepted_s, guard_s) = matching_precision(area, tolerance)
  let mut lower = area.r_begin
  let mut upper = area.r_begin
  for d in area.d_begin..<area.d_end {
    let limits = candidate_bounds(device.times[d], area, accepted_s, bound)
    while lower < area.r_end &&
          limits.before_boundary(reference.times[lower], guard_s, upper=false) {
      lower += 1
    }
    upper = upper.max(lower)
    while upper < area.r_end &&
          limits.before_boundary(reference.times[upper], guard_s, upper=true) {
      upper += 1
    }
    let residual_s = if upper == lower + 1 {
      let r = reference.times[lower]
      let residual = (r - area.r0 - limits.expected_s).abs()
      if bound is None ||
        guard_s == 0.0 ||
        (
          !limits.before_boundary(r, 0.0, upper=false) &&
          limits.before_boundary(r, 0.0, upper=true)
        ) {
        chord_residual(
          (area.r0, area.d0),
          (area.r1, area.d1),
          (r, device.times[d]),
          residual,
          accepted_s,
        )
      } else {
        None
      }
    } else {
      None
    }
    windows.push({ first: lower, past: upper, residual_s, })
    coverage[lower - area.r_begin] += 1
    coverage[upper - area.r_begin] -= 1
    if d >= area.d_active_begin && d < area.d_active_end {
      active_coverage[lower - area.r_begin] += 1
      active_coverage[upper - area.r_begin] -= 1
    }
  }
  let mut count = 0
  let mut active_count = 0
  for r in 0..<(area.r_end - area.r_begin) {
    count += coverage[r]
    coverage[r] = count
    active_count += active_coverage[r]
    active_coverage[r] = active_count
  }
  for j, window in windows.iter2() {
    let d = area.d_begin + j
    let d_active = d >= area.d_active_begin && d < area.d_active_end
    let candidates = window.past - window.first
    if candidates == 0 ||
      window.past <= area.r_active_begin ||
      window.first >= area.r_active_end {
      if d_active {
        device.no_candidate += 1
      }
    } else if candidates == 1 && coverage[window.first - area.r_begin] == 1 {
      let r = window.first
      if d_active && window.residual_s is Some(residual) {
        set_pair(reference, device, r, d)
        inferred.count += 1
        inferred.max_residual_s = inferred.max_residual_s.max(residual)
        if promote_refined && residual <= tolerance * 0.25 {
          promote.push({ reference_pulse: r + 1, device_pulse: d + 1, })
          inferred.promoted_residual_s = inferred.promoted_residual_s.max(
            residual,
          )
        }
      } else {
        if d_active {
          device.no_candidate += 1
        }
        active_coverage[r - area.r_begin] = 0
      }
    } else if d_active {
      device.ambiguous += 1
    }
  }
  for r in area.r_active_begin..<area.r_active_end {
    if active_coverage[r - area.r_begin] == 0 {
      reference.no_candidate += 1
    } else if reference.ids[r].is_empty() {
      reference.ambiguous += 1
    }
  }
}

///|
fn bracket(
  reference : MatchSide,
  device : MatchSide,
  first : PulseAnchor,
  last : PulseAnchor,
) -> MatchInterval raise ClockError {
  let r0 = reference.times[first.reference_pulse - 1]
  let d0 = device.times[first.device_pulse - 1]
  let r1 = reference.times[last.reference_pulse - 1]
  let d1 = device.times[last.device_pulse - 1]
  let r_span = r1 - r0
  let d_span = d1 - d0
  guard r_span.is_finite() && d_span.is_finite() else {
    raise CalibrationError("Trusted anchor interval overflowed")
  }
  let r_begin = first.reference_pulse
  let r_end = last.reference_pulse - 1
  let d_begin = first.device_pulse
  let d_end = last.device_pulse - 1
  {
    r_begin,
    r_end,
    d_begin,
    d_end,
    r_active_begin: r_begin,
    r_active_end: r_end,
    d_active_begin: d_begin,
    d_active_end: d_end,
    r0,
    d0,
    r1,
    d1,
    r_span,
    d_span,
    bracketed: true,
  }
}

///|
fn run_intervals(
  reference : MatchSide,
  device : MatchSide,
  anchors : Array[PulseAnchor],
  tolerance : Double,
  bound : Double?,
  promote : Array[PulseAnchor],
  refine : Bool,
) -> InferredPairs raise ClockError {
  let inferred = { count: 0, max_residual_s: 0.0, promoted_residual_s: 0.0, }
  for i, anchor in anchors.iter2() {
    set_pair(
      reference,
      device,
      anchor.reference_pulse - 1,
      anchor.device_pulse - 1,
    )
    if i > 0 {
      let area = bracket(reference, device, anchors[i - 1], anchor)
      match_interval(
        reference, device, area, tolerance, bound, inferred, promote, refine,
      )
    }
  }
  inferred
}

///|
fn extend_matching(
  reference : MatchSide,
  device : MatchSide,
  trusted : Array[PulseAnchor],
  tolerance : Double,
  bound : Double,
  horizon : Double,
  inferred : InferredPairs,
) -> (Int32, Int32) raise ClockError {
  let first = trusted[0]
  let index = trusted.length() - 1
  let last = trusted[index]
  let start = bracket(reference, device, first, trusted[1])
  let ending = bracket(reference, device, trusted[index - 1], last)
  let before_limit = horizon.min(start.r_span).min(start.d_span)
  let after_limit = horizon.min(ending.r_span).min(ending.d_span)
  let mut r_active_begin = first.reference_pulse - 1
  let mut d_active_begin = first.device_pulse - 1
  let mut r_active_end = last.reference_pulse
  let mut d_active_end = last.device_pulse
  let r_last = reference.times[r_active_end - 1]
  let d_last = device.times[d_active_end - 1]
  // A closed 8 ms horizon includes both 0 - (-0.008) and 0.021 - 0.013.
  // Use each clock's own scale so moving one epoch cannot expand the other.
  let r_before = inclusive_limit(before_limit, start.r0.abs().max(before_limit))
  let d_before = inclusive_limit(before_limit, start.d0.abs().max(before_limit))
  let r_after = inclusive_limit(after_limit, r_last.abs().max(after_limit))
  let d_after = inclusive_limit(after_limit, d_last.abs().max(after_limit))
  while r_active_begin > 0 &&
        start.r0 - reference.times[r_active_begin - 1] <= r_before {
    r_active_begin -= 1
  }
  while d_active_begin > 0 &&
        start.d0 - device.times[d_active_begin - 1] <= d_before {
    d_active_begin -= 1
  }
  while r_active_end < reference.times.length() &&
        reference.times[r_active_end] - r_last <= r_after {
    r_active_end += 1
  }
  while d_active_end < device.times.length() &&
        device.times[d_active_end] - d_last <= d_after {
    d_active_end += 1
  }
  // Scan guard bands using the exact candidate_bounds predicate so floating-point
  // rounding never drops a competing pulse near the active horizon.
  let before_area = { ..start, bracketed: false, }
  let after_area = { ..ending, r0: r_last, d0: d_last, bracketed: false, }
  let (before_tol, before_guard) = matching_precision(before_area, tolerance)
  let (after_tol, after_guard) = matching_precision(after_area, tolerance)
  let mut r_scan_begin = r_active_begin
  let mut d_scan_begin = d_active_begin
  let mut r_scan_end = r_active_end
  let mut d_scan_end = d_active_end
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
  let before = {
    ..start,
    r_begin: r_scan_begin,
    d_begin: d_scan_begin,
    r_end: first.reference_pulse - 1,
    d_end: first.device_pulse - 1,
    r_active_begin,
    d_active_begin,
    r_active_end: first.reference_pulse - 1,
    d_active_end: first.device_pulse - 1,
    bracketed: false,
  }
  let after = {
    ..ending,
    r_begin: last.reference_pulse,
    d_begin: last.device_pulse,
    r_end: r_scan_end,
    d_end: d_scan_end,
    r_active_begin: last.reference_pulse,
    d_active_begin: last.device_pulse,
    r_active_end,
    d_active_end,
    r0: r_last,
    d0: d_last,
    r1: ending.r0,
    d1: ending.d0,
    bracketed: false,
  }
  for area in [before, after] {
    match_interval(
      reference,
      device,
      area,
      tolerance,
      Some(bound),
      inferred,
      [],
      false,
    )
  }
  (
    r_active_begin + reference.times.length() - r_active_end,
    d_active_begin + device.times.length() - d_active_end,
  )
}

///|
fn MatchSide::counts(
  self : MatchSide,
  outside_anchor_span : Int32,
) -> EdgeMatchCounts {
  {
    pulses: self.times.length(),
    outside_anchor_span,
    no_candidate: self.no_candidate,
    ambiguous: self.ambiguous,
  }
}

///|
pub fn match_edges(
  reference : EdgeTrace,
  device : EdgeTrace,
  anchors : Array[PulseAnchor],
  tolerance_ms : Double,
) -> EdgeMatch raise ClockError {
  match_edges_configured(
    reference,
    device,
    anchors,
    tolerance_ms,
    EdgeMatchingOptions::default(),
  )
}

///|
pub fn match_edges_configured(
  reference : EdgeTrace,
  device : EdgeTrace,
  anchors : Array[PulseAnchor],
  tolerance_ms : Double,
  options : EdgeMatchingOptions,
) -> EdgeMatch raise ClockError {
  let tolerance_s = tolerance_ms / 1_000.0
  guard tolerance_ms.is_finite() && tolerance_s > 0.0 else {
    raise InvalidInput(
      "tolerance_ms", "Expected a finite positive tolerance in milliseconds",
    )
  }
  guard options.extrapolate_s.is_finite() && options.extrapolate_s >= 0.0 else {
    raise InvalidInput(
      "extrapolate_s", "Expected a finite nonnegative duration",
    )
  }
  let bound = options.max_rate_ppm.map(ppm => ppm / 1_000_000.0)
  if bound is Some(limit) {
    guard limit > 0.0 && limit < 1.0 else {
      raise InvalidInput(
        "max_rate_ppm", "Expected a value between 0 and 1000000",
      )
    }
  } else if options.refine || options.extrapolate_s > 0.0 {
    raise InvalidInput(
      "max_rate_ppm", "Refinement and extrapolation require a known clock rate bound",
    )
  }
  guard anchors.length() >= 2 else {
    raise InvalidInput(
      "anchors", "At least two trusted pulse pairs are required",
    )
  }
  let ref_side = MatchSide::new(reference.pulse_times)
  let dev_side = MatchSide::new(device.pulse_times)
  let mut previous_reference = 0
  let mut previous_device = 0
  let intervals : Array[EdgeInterval] = []
  for i, anchor in anchors.iter2() {
    let r = anchor.reference_pulse
    let d = anchor.device_pulse
    guard r > previous_reference && d > previous_device else {
      raise InvalidInput(
        "anchors",
        "Anchor \{i + 1} must advance on both devices",
      )
    }
    guard r <= reference.pulse_times.length() &&
      d <= device.pulse_times.length() else {
      raise InvalidInput(
        "anchors",
        "Anchor \{i + 1} points beyond the pulse rows",
      )
    }
    previous_reference = r
    previous_device = d
    if i > 0 {
      let area = bracket(ref_side, dev_side, anchors[i - 1], anchor)
      if bound is Some(limit) {
        let max_difference = area.d_span * limit + 2.0 * tolerance_s
        guard (area.r_span - area.d_span).abs() <=
          inclusive_limit(max_difference, area.r_span.max(area.d_span)) else {
          raise InvalidInput(
            "anchors",
            "Trusted interval \{i} exceeds the supplied clock rate bound",
          )
        }
      }
      // Rounding either span or their ratio first can make different
      // intervals appear identical even when the endpoints differ.
      let bits = clock_precision(area.r0)
        .max(clock_precision(area.r1))
        .max(clock_precision(area.d0))
        .max(clock_precision(area.d1))
      let dr = ticks(area.r1, bits) - ticks(area.r0, bits)
      let dd = ticks(area.d1, bits) - ticks(area.d0, bits)
      let ppm = nearest_ratio((dr - dd) * 1000000N, dd)
      intervals.push({
        first: anchors[i - 1],
        last: anchor,
        reference_span_s: area.r_span,
        device_span_s: area.d_span,
        rate_ppm: if ppm.is_finite() {
          Some(ppm)
        } else {
          None
        },
      })
    }
  }
  if options.max_rate_ppm is Some(ppm) {
    // A marker has one offset, shared by both incident intervals. Pairwise
    // checks alone can spend both endpoint error budgets at every step.
    // Retain the same relative rounding cap as the preceding closed tests.
    let points : Array[Pair] = anchors.map(a => {
      id: "",
      reference_s: reference.pulse_times[a.reference_pulse - 1],
      device_s: device.pulse_times[a.device_pulse - 1],
    })
    let noise = (tolerance_ms + tolerance_ms * 1.0e-9).min(
      0x7fefffffffffffffUL.reinterpret_as_double(),
    )
    guard consistent_markers(points, ppm + ppm * 1.0e-9, noise) else {
      raise InvalidInput(
        "anchors", "Trusted anchors are jointly inconsistent with the supplied clock rate bound",
      )
    }
  }
  let mut current_anchors = anchors
  let mut current_ref = ref_side
  let mut current_dev = dev_side
  let mut current_promoted : Array[PulseAnchor] = []
  let mut current_inferred = run_intervals(
    current_ref,
    current_dev,
    current_anchors,
    tolerance_s,
    bound,
    current_promoted,
    options.refine,
  )
  let mut promoted_total = 0
  let mut promoted_max_residual = 0.0
  let first = anchors[0]
  let last = anchors[anchors.length() - 1]
  // Once the shorter side is exhausted, preserving every match rules out
  // further improvement. Avoid rebuilding one empty interval per promoted pair.
  let capacity = (last.reference_pulse - first.reference_pulse).min(
      last.device_pulse - first.device_pulse,
    ) +
    1 -
    anchors.length()
  for _round in 0..<16 {
    if current_promoted.is_empty() || current_inferred.count >= capacity {
      break
    }
    let next_ref = MatchSide::new(reference.pulse_times)
    let next_dev = MatchSide::new(device.pulse_times)
    let next_anchors = current_anchors.copy()
    for anchor in current_promoted {
      next_anchors.push(anchor)
    }
    next_anchors.sort_by_key(anchor => anchor.reference_pulse)
    let next_promoted : Array[PulseAnchor] = []
    let next_inferred = run_intervals(
      next_ref, next_dev, next_anchors, tolerance_s, bound, next_promoted, true,
    )
    let next_promoted_total = promoted_total + current_promoted.length()
    let next_promoted_max_residual = promoted_max_residual.max(
      current_inferred.promoted_residual_s,
    )
    next_inferred.count += next_promoted_total
    next_inferred.max_residual_s = next_inferred.max_residual_s.max(
      next_promoted_max_residual,
    )
    // Spare a well-supported pass from losing pairs in a narrower pass.
    let mut preserved = true
    for i, id in current_dev.ids.iter2() {
      if !id.is_empty() && id != next_dev.ids[i] {
        preserved = false
        break
      }
    }
    if preserved && next_inferred.count >= current_inferred.count {
      current_anchors = next_anchors
      current_ref = next_ref
      current_dev = next_dev
      current_inferred = next_inferred
      current_promoted = next_promoted
      promoted_total = next_promoted_total
      promoted_max_residual = next_promoted_max_residual
    } else {
      break
    }
  }
  let (ref_side, dev_side, inferred) = (
    current_ref, current_dev, current_inferred,
  )
  let interior_count = inferred.count
  let (outside_reference, outside_device) = if bound is Some(limit) &&
    options.extrapolate_s > 0.0 {
    extend_matching(
      ref_side,
      dev_side,
      anchors,
      tolerance_s,
      limit,
      options.extrapolate_s,
      inferred,
    )
  } else {
    (
      first.reference_pulse -
      1 +
      reference.pulse_times.length() -
      last.reference_pulse,
      first.device_pulse - 1 + device.pulse_times.length() - last.device_pulse,
    )
  }
  {
    reference: labeled_events(reference, ref_side.ids, "reference"),
    device: labeled_events(device, dev_side.ids, "device"),
    report: {
      tolerance_ms,
      trusted_pairs: anchors.length(),
      inferred_pairs: inferred.count,
      extrapolated_pairs: inferred.count - interior_count,
      max_inferred_residual_ms: if inferred.count == 0 {
        None
      } else {
        Some((inferred.max_residual_s * 1_000.0).min(tolerance_ms))
      },
      intervals,
      phase_alternatives: adjacent_phases(
        ref_side, dev_side, tolerance_s, bound,
      ),
      reference: ref_side.counts(outside_reference),
      device: dev_side.counts(outside_device),
    },
  }
}
