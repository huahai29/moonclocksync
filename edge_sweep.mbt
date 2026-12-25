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
// Each device pulse owns one half-open window. Difference arrays count
// reference competitors in linear time. Guard-band pulses can invalidate
// uniqueness without contributing to active diagnostics.
fn candidate_windows(
  reference : MatchSide,
  device : MatchSide,
  area : MatchInterval,
  tolerance : Double,
  bound : Double?,
) -> (Array[CandidateWindow], Array[Int32], Array[Int32]) raise ClockError {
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
  (windows, coverage, active_coverage)
}

///|
// Commit a pair only after checking the entire sweep for competing pulses.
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
  let (windows, coverage, active_coverage) = candidate_windows(
    reference, device, area, tolerance, bound,
  )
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
