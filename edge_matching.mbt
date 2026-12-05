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
}

///|
/// Scan ordered windows in O(reference pulses + device pulses). A difference
/// array counts how many device windows cover each reference pulse.
fn match_interval(
  reference : MatchSide,
  device : MatchSide,
  first : PulseAnchor,
  last : PulseAnchor,
  tolerance_s : Double,
  inferred : InferredPairs,
) -> Unit raise ClockError {
  // Trusted anchors are one-based. Interior ranges use zero-based indexes.
  let r_begin = first.reference_pulse
  let r_end = last.reference_pulse - 1
  let d_begin = first.device_pulse
  let d_end = last.device_pulse - 1
  let r0 = reference.times[r_begin - 1]
  let d0 = device.times[d_begin - 1]
  let r_span = reference.times[r_end] - r0
  let d_span = device.times[d_end] - d0
  guard r_span.is_finite() && d_span.is_finite() else {
    raise CalibrationError("Trusted anchor interval overflowed")
  }
  let coverage = Array::make(r_end - r_begin + 1, 0)
  let windows : Array[CandidateWindow] = []
  let mut lower = r_begin
  let mut upper = r_begin
  for d in d_begin..<d_end {
    let expected_s = (device.times[d] - d0) / d_span * r_span
    while lower < r_end &&
          reference.times[lower] - r0 - expected_s < -tolerance_s {
      lower += 1
    }
    upper = upper.max(lower)
    while upper < r_end &&
          reference.times[upper] - r0 - expected_s <= tolerance_s {
      upper += 1
    }
    windows.push({ first: lower, past: upper, expected_s, })
    coverage[lower - r_begin] += 1
    coverage[upper - r_begin] -= 1
  }
  let mut previous = 0
  for r in 0..<(r_end - r_begin) {
    previous += coverage[r]
    coverage[r] = previous
  }
  for index, window in windows.iter2() {
    let candidates = window.past - window.first
    if candidates == 0 {
      device.no_candidate += 1
    } else if candidates == 1 && coverage[window.first - r_begin] == 1 {
      let r = window.first
      set_pair(reference, device, r, index + d_begin)
      inferred.count += 1
      let residual_s = (reference.times[r] - r0 - window.expected_s).abs()
      inferred.max_residual_s = inferred.max_residual_s.max(residual_s)
    } else {
      device.ambiguous += 1
    }
  }
  for r in r_begin..<r_end {
    if coverage[r - r_begin] == 0 {
      reference.no_candidate += 1
    } else if reference.ids[r].is_empty() {
      reference.ambiguous += 1
    }
  }
}

///|
fn MatchSide::counts(
  self : MatchSide,
  first : Int32,
  last : Int32,
) -> EdgeMatchCounts {
  {
    pulses: self.times.length(),
    outside_anchor_span: first - 1 + self.times.length() - last,
    no_candidate: self.no_candidate,
    ambiguous: self.ambiguous,
  }
}

///|
/// Match only mutually unique candidates between trusted anchor pairs.
pub fn match_edges(
  reference : EdgeTrace,
  device : EdgeTrace,
  anchors : Array[PulseAnchor],
  tolerance_ms : Double,
) -> EdgeMatch raise ClockError {
  let tolerance_s = tolerance_ms / 1_000.0
  guard tolerance_ms.is_finite() && tolerance_s > 0.0 else {
    raise InvalidInput(
      "tolerance_ms", "Expected a finite positive tolerance in milliseconds",
    )
  }
  guard anchors.length() >= 2 else {
    raise InvalidInput(
      "anchors", "At least two trusted pulse pairs are required",
    )
  }
  let mut previous_reference = 0
  let mut previous_device = 0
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
  }
  let ref_side = MatchSide::new(reference.pulse_times)
  let dev_side = MatchSide::new(device.pulse_times)
  let inferred = { count: 0, max_residual_s: 0.0, }
  for i, anchor in anchors.iter2() {
    set_pair(
      ref_side,
      dev_side,
      anchor.reference_pulse - 1,
      anchor.device_pulse - 1,
    )
    if i > 0 {
      match_interval(
        ref_side,
        dev_side,
        anchors[i - 1],
        anchor,
        tolerance_s,
        inferred,
      )
    }
  }
  let first = anchors[0]
  let last = anchors[anchors.length() - 1]
  {
    reference: labeled_events(reference, ref_side.ids, "reference"),
    device: labeled_events(device, dev_side.ids, "device"),
    report: {
      tolerance_ms,
      trusted_pairs: anchors.length(),
      inferred_pairs: inferred.count,
      max_inferred_residual_ms: if inferred.count == 0 {
        None
      } else {
        Some(inferred.max_residual_s * 1_000.0)
      },
      reference: ref_side.counts(first.reference_pulse, last.reference_pulse),
      device: dev_side.counts(first.device_pulse, last.device_pulse),
    },
  }
}
