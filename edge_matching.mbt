///|
/// Unmatched pulses by reason on one clock. Each pulse is counted once
/// as trusted, inferred, outside the horizon, absent, or ambiguous.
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
/// Matching diagnostics for one recording. Extrapolated pairs are included
/// in inferred_pairs. Residuals are relative to the local trusted chord,
/// not an independent accuracy guarantee.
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
/// Input logs labelled for calibration. Matched pulses have a common ID.
/// Unmatched pulses remain in their own log with a side-specific ID.
pub struct EdgeMatch {
  reference : Array[Event]
  device : Array[Event]
  report : EdgeMatchReport
}

///|
/// A positive physical rate bound in ppm is required for refinement and
/// extrapolation. The horizon is in seconds and cannot extend beyond one
/// adjacent trusted interval on either clock.
#derive(Eq, Debug)
pub(all) struct EdgeMatchingOptions {
  refine : Bool
  extrapolate_s : Double
  max_rate_ppm : Double?
}

///|
/// Only match between trusted anchors, without iterative refinement.
pub fn EdgeMatchingOptions::default() -> EdgeMatchingOptions {
  { refine: false, extrapolate_s: 0.0, max_rate_ppm: None, }
}

///|
/// Clock spans in seconds between consecutive trusted pairs. The rate is
/// one million times (reference span / device span - 1), when representable.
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
// Keep the raw units for diagnostics and exact physical checks. The
// sweep operates in seconds and fractional deviation from nominal rate.
priv struct EdgePolicy {
  options : EdgeMatchingOptions
  tolerance_ms : Double
  tolerance_s : Double
  bound : Double?
}

///|
fn EdgePolicy::new(
  tolerance_ms : Double,
  options : EdgeMatchingOptions,
) -> EdgePolicy raise ClockError {
  let tolerance_s = tolerance_ms / 1_000.0
  // A subnormal conversion can round a fraction of a tick up to a full tick.
  guard tolerance_ms.is_finite() && tolerance_s >= 2.2250738585072014e-308 else {
    raise InvalidInput(
      "tolerance_ms", "Expected a finite positive tolerance in milliseconds that converts to normal seconds",
    )
  }
  guard options.extrapolate_s.is_finite() && options.extrapolate_s >= 0.0 else {
    raise InvalidInput(
      "extrapolate_s", "Expected a finite nonnegative duration",
    )
  }
  let bound = options.max_rate_ppm.map(ppm => ppm / 1_000_000.0)
  if bound is Some(limit) {
    guard limit >= 2.2250738585072014e-308 && limit < 1.0 else {
      raise InvalidInput(
        "max_rate_ppm", "Expected a value between 0 and 1000000 with a normal fractional rate",
      )
    }
  } else if options.refine || options.extrapolate_s > 0.0 {
    raise InvalidInput(
      "max_rate_ppm", "Refinement and extrapolation require a known clock rate bound",
    )
  }
  { options, tolerance_ms, tolerance_s, bound, }
}

///|
fn MatchInterval::rate_ppm(self : MatchInterval) -> Double? {
  // Rounding either span or their ratio first can make different
  // intervals appear identical even when the endpoints differ.
  let bits = clock_precision(self.r0)
    .max(clock_precision(self.r1))
    .max(clock_precision(self.d0))
    .max(clock_precision(self.d1))
  let dr = ticks(self.r1, bits) - ticks(self.r0, bits)
  let dd = ticks(self.d1, bits) - ticks(self.d0, bits)
  let ppm = nearest_ratio((dr - dd) * 1000000N, dd)
  if ppm.is_finite() {
    Some(ppm)
  } else {
    None
  }
}

///|
// Trusted anchors and inferred pairs use the same closed numerical margin.
fn EdgePolicy::joint_limits(
  self : EdgePolicy,
  ppm : Double,
) -> (Double, Double) {
  let noise = (self.tolerance_ms + self.tolerance_ms * 1.0e-9).min(
    0x7fefffffffffffffUL.reinterpret_as_double(),
  )
  // Keep the expanded rate strictly below unity as well.
  let ceiling = (1_000_000.0.reinterpret_as_uint64() - 1UL).reinterpret_as_double()
  ((ppm + ppm * 1.0e-9).min(ceiling), noise)
}

///|
fn trusted_intervals(
  reference : MatchSide,
  device : MatchSide,
  anchors : Array[PulseAnchor],
  policy : EdgePolicy,
) -> Array[EdgeInterval] raise ClockError {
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
    guard r <= reference.times.length() && d <= device.times.length() else {
      raise InvalidInput(
        "anchors",
        "Anchor \{i + 1} points beyond the pulse rows",
      )
    }
    previous_reference = r
    previous_device = d
    if i > 0 {
      let area = bracket(reference, device, anchors[i - 1], anchor)
      if policy.bound is Some(limit) {
        let max_difference = area.d_span * limit + 2.0 * policy.tolerance_s
        // Spans can round to opposite sides of the same midpoint. Reject
        // only clear failures here. The exact joint check decides the rest.
        let rounding = chord_error(area.r_span.max(area.d_span))
        guard (area.r_span - area.d_span).abs() <=
          max_difference + max_difference * 1.0e-9 + rounding else {
          raise InvalidInput(
            "anchors",
            "Trusted interval \{i} exceeds the supplied clock rate bound",
          )
        }
      }
      intervals.push({
        first: anchors[i - 1],
        last: anchor,
        reference_span_s: area.r_span,
        device_span_s: area.d_span,
        rate_ppm: area.rate_ppm(),
      })
    }
  }
  if policy.options.max_rate_ppm is Some(ppm) {
    // A marker has one offset, shared by both incident intervals. Pairwise
    // checks alone can spend both endpoint error budgets at every step.
    // Retain the same relative rounding cap as the preceding closed tests.
    let points : Array[Pair] = anchors.map(a => {
      id: "",
      reference_s: reference.times[a.reference_pulse - 1],
      device_s: device.times[a.device_pulse - 1],
    })
    let (rate, noise) = policy.joint_limits(ppm)
    guard consistent_markers(points, rate, noise) else {
      raise InvalidInput(
        "anchors", "Trusted anchors are jointly inconsistent with the supplied clock rate bound",
      )
    }
  }
  intervals
}

///|
// Each pass uses a fresh pair of ID arrays. Discard the entire proposal
// if it would lose or reassign any match from an earlier pass.
fn refine_matches(
  reference : MatchSide,
  device : MatchSide,
  anchors : Array[PulseAnchor],
  policy : EdgePolicy,
) -> (MatchSide, MatchSide, InferredPairs) raise ClockError {
  let mut current_anchors = anchors
  let mut current_ref = reference
  let mut current_dev = device
  let mut current_promoted : Array[PulseAnchor] = []
  let mut current_inferred = run_intervals(
    current_ref, current_dev, current_anchors, policy, current_promoted,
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
    let next_ref = MatchSide::new(reference.times)
    let next_dev = MatchSide::new(device.times)
    let next_anchors = current_anchors.copy()
    for anchor in current_promoted {
      next_anchors.push(anchor)
    }
    next_anchors.sort_by_key(anchor => anchor.reference_pulse)
    let next_promoted : Array[PulseAnchor] = []
    let next_inferred = run_intervals(
      next_ref, next_dev, next_anchors, policy, next_promoted,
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
  (current_ref, current_dev, current_inferred)
}

///|
/// Infer pulse IDs between at least two trusted, increasing anchor pairs.
/// Anchor numbers start at one and count pulse rows only. A pair must be
/// unique on both clocks and within the tolerance in reference milliseconds.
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
/// Match with optional physical constraints, refinement and extrapolation.
/// Each refinement must preserve all accepted pairs. The original trusted
/// anchors constrain the extension range even after refinement.
pub fn match_edges_configured(
  reference : EdgeTrace,
  device : EdgeTrace,
  anchors : Array[PulseAnchor],
  tolerance_ms : Double,
  options : EdgeMatchingOptions,
) -> EdgeMatch raise ClockError {
  match_edge_data(reference, device, anchors, tolerance_ms, options)
}

///|
/// Return the usual match and additional adjacent shifts possible only
/// with noisy marker times. These satisfy the same chord residual test and
/// a joint rate envelope, but their observed endpoint slope exceeds the bound.
/// The extra array is empty without a rate bound. Neither diagnostic changes IDs.
pub fn match_edges_with_phase_checks(
  reference : EdgeTrace,
  device : EdgeTrace,
  anchors : Array[PulseAnchor],
  tolerance_ms : Double,
  options : EdgeMatchingOptions,
) -> (EdgeMatch, Array[PhaseAlternative]) raise ClockError {
  let extra = []
  let matched = match_edge_data(
    reference,
    device,
    anchors,
    tolerance_ms,
    options,
    extra~,
  )
  (matched, extra)
}

///|
fn match_edge_data(
  reference : EdgeTrace,
  device : EdgeTrace,
  anchors : Array[PulseAnchor],
  tolerance_ms : Double,
  options : EdgeMatchingOptions,
  extra? : Array[PhaseAlternative],
) -> EdgeMatch raise ClockError {
  let policy = EdgePolicy::new(tolerance_ms, options)
  guard anchors.length() >= 2 else {
    raise InvalidInput(
      "anchors", "At least two trusted pulse pairs are required",
    )
  }
  let ref_side = MatchSide::new(reference.pulse_times)
  let dev_side = MatchSide::new(device.pulse_times)
  let intervals = trusted_intervals(ref_side, dev_side, anchors, policy)
  let (ref_side, dev_side, inferred) = refine_matches(
    ref_side, dev_side, anchors, policy,
  )
  let first = anchors[0]
  let last = anchors[anchors.length() - 1]
  let interior_count = inferred.count
  let (outside_reference, outside_device) = if policy.bound is Some(limit) &&
    options.extrapolate_s > 0.0 {
    extend_matching(ref_side, dev_side, anchors, policy, limit, inferred)
  } else {
    (
      first.reference_pulse -
      1 +
      reference.pulse_times.length() -
      last.reference_pulse,
      first.device_pulse - 1 + device.pulse_times.length() - last.device_pulse,
    )
  }
  // The rounding allowance is for matching only. Report the measured error.
  let max_residual_ms = inferred.max_residual_s * 1_000.0
  guard max_residual_ms.is_finite() else {
    raise CalibrationError("Inferred edge residual overflowed")
  }
  let noisy = if options.max_rate_ppm is Some(ppm) && extra is Some(dest) {
    let (rate, noise) = policy.joint_limits(ppm)
    Some((rate, noise, dest))
  } else {
    None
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
        Some(max_residual_ms)
      },
      intervals,
      phase_alternatives: adjacent_phases(
        ref_side,
        dev_side,
        policy.tolerance_s,
        policy.bound,
        noisy?,
      ),
      reference: ref_side.counts(outside_reference),
      device: dev_side.counts(outside_device),
    },
  }
}
