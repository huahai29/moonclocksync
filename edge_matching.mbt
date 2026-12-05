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
  expected_s : Double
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
  r0 : Double
  d0 : Double
  r_span : Double
  d_span : Double
  bracketed : Bool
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
) -> Unit {
  let coverage = Array::make(area.r_end - area.r_begin + 1, 0)
  let windows : Array[CandidateWindow] = []
  let mut lower = area.r_begin
  let mut upper = area.r_begin
  for d in area.d_begin..<area.d_end {
    let delta = device.times[d] - area.d0
    let expected_s = delta / area.d_span * area.r_span
    let (min_s, max_s) = match bound {
      None => (-tolerance, tolerance)
      Some(limit) => {
        let spread = delta.abs() * limit
        let earliest = delta - spread
        let latest = delta + spread
        if area.bracketed {
          let remaining = area.d_span - delta
          let from_end = area.r_span - remaining
          let width = remaining * limit
          (
            earliest.max(from_end - width) - expected_s - tolerance,
            latest.min(from_end + width) - expected_s + tolerance,
          )
        } else {
          (earliest - expected_s - tolerance, latest - expected_s + tolerance)
        }
      }
    }
    while lower < area.r_end &&
          reference.times[lower] - area.r0 - expected_s < min_s {
      lower += 1
    }
    upper = upper.max(lower)
    while upper < area.r_end &&
          reference.times[upper] - area.r0 - expected_s <= max_s {
      upper += 1
    }
    windows.push({ first: lower, past: upper, expected_s, })
    coverage[lower - area.r_begin] += 1
    coverage[upper - area.r_begin] -= 1
  }
  let mut count = 0
  for r in 0..<(area.r_end - area.r_begin) {
    count += coverage[r]
    coverage[r] = count
  }
  for j, window in windows.iter2() {
    let candidates = window.past - window.first
    if candidates == 0 {
      device.no_candidate += 1
    } else if candidates == 1 && coverage[window.first - area.r_begin] == 1 {
      let r = window.first
      let d = area.d_begin + j
      let residual = (reference.times[r] - area.r0 - window.expected_s).abs()
      if residual <= tolerance {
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
        device.ambiguous += 1
      }
    } else {
      device.ambiguous += 1
    }
  }
  for r in area.r_begin..<area.r_end {
    if coverage[r - area.r_begin] == 0 {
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
  let r_span = reference.times[last.reference_pulse - 1] - r0
  let d_span = device.times[last.device_pulse - 1] - d0
  guard r_span.is_finite() && d_span.is_finite() else {
    raise CalibrationError("Trusted anchor interval overflowed")
  }
  {
    r_begin: first.reference_pulse,
    r_end: last.reference_pulse - 1,
    d_begin: first.device_pulse,
    d_end: last.device_pulse - 1,
    r0,
    d0,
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
  let mut r_begin = first.reference_pulse - 1
  let mut d_begin = first.device_pulse - 1
  let mut r_end = last.reference_pulse
  let mut d_end = last.device_pulse
  let r_last = reference.times[r_end - 1]
  let d_last = device.times[d_end - 1]
  while r_begin > 0 && start.r0 - reference.times[r_begin - 1] <= before_limit {
    r_begin -= 1
  }
  while d_begin > 0 && start.d0 - device.times[d_begin - 1] <= before_limit {
    d_begin -= 1
  }
  while r_end < reference.times.length() &&
        reference.times[r_end] - r_last <= after_limit {
    r_end += 1
  }
  while d_end < device.times.length() &&
        device.times[d_end] - d_last <= after_limit {
    d_end += 1
  }
  let before = {
    ..start,
    r_begin,
    d_begin,
    r_end: first.reference_pulse - 1,
    d_end: first.device_pulse - 1,
    bracketed: false,
  }
  let after = {
    ..ending,
    r_begin: last.reference_pulse,
    d_begin: last.device_pulse,
    r_end,
    d_end,
    r0: r_last,
    d0: d_last,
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
    r_begin + reference.times.length() - r_end,
    d_begin + device.times.length() - d_end,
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
        guard (area.r_span - area.d_span).abs() <=
          area.d_span * limit + 2.0 * tolerance_s else {
          raise InvalidInput(
            "anchors",
            "Trusted interval \{i} exceeds the supplied clock rate bound",
          )
        }
      }
      let ppm = (area.r_span / area.d_span - 1.0) * 1_000_000.0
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
  let promoted : Array[PulseAnchor] = []
  let original = run_intervals(
    ref_side,
    dev_side,
    anchors,
    tolerance_s,
    bound,
    promoted,
    options.refine,
  )
  let (ref_side, dev_side, inferred) = if promoted.is_empty() {
    (ref_side, dev_side, original)
  } else {
    let refined_ref = MatchSide::new(reference.pulse_times)
    let refined_dev = MatchSide::new(device.pulse_times)
    let combined = anchors.copy()
    for anchor in promoted {
      combined.push(anchor)
    }
    combined.sort_by_key(anchor => anchor.reference_pulse)
    let second = run_intervals(
      refined_ref,
      refined_dev,
      combined,
      tolerance_s,
      bound,
      [],
      false,
    )
    second.count += promoted.length()
    second.max_residual_s = second.max_residual_s.max(
      original.promoted_residual_s,
    )
    // Spare a well-supported first pass from losing pairs in a narrower pass.
    let mut preserved = true
    for i, id in dev_side.ids.iter2() {
      if !id.is_empty() && id != refined_dev.ids[i] {
        preserved = false
        break
      }
    }
    if preserved && second.count >= original.count {
      (refined_ref, refined_dev, second)
    } else {
      (ref_side, dev_side, original)
    }
  }
  let first = anchors[0]
  let last = anchors[anchors.length() - 1]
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
      reference: ref_side.counts(outside_reference),
      device: dev_side.counts(outside_device),
    },
  }
}
