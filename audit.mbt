///|
/// Strict decisions have three outcomes. Missing proof is never a pass.
#derive(Eq, Debug)
pub(all) enum AuditStatus {
  Passed
  Exceeded
  Insufficient
}

///|
pub impl ToJson for AuditStatus with fn to_json(self) {
  match self {
    Passed => "passed"
    Exceeded => "exceeded"
    Insufficient => "insufficient"
  }
}

///|
/// Independence must be explicitly asserted by the caller. It cannot be
/// inferred from a model, filename, low residuals or a high match count.
#derive(ToJson)
pub(all) struct AuditPolicy {
  max_error_ms : Double
  independent : Bool
  min_shared : Int32
  min_coverage : Double
  min_span_s : Double
  max_gap_s : Double?
  max_rate_ppm : Double?
  anchor_error_ms : Double
}

///|
pub extend AuditPolicy with ToJson::{to_json}

///|
pub fn AuditPolicy::new(
  max_error_ms : Double,
  independent~ : Bool = false,
) -> AuditPolicy {
  {
    max_error_ms,
    independent,
    min_shared: 3,
    min_coverage: 0.8,
    min_span_s: 0.0,
    max_gap_s: None,
    max_rate_ppm: None,
    anchor_error_ms: 0.0,
  }
}

///|
fn require_nonnegative(x : Double, field : String) -> Unit raise ClockError {
  guard x.is_finite() && x >= 0.0 else {
    raise InvalidInput(field, "Expected a finite nonnegative number")
  }
}

///|
fn AuditPolicy::validate(self : AuditPolicy) -> Unit raise ClockError {
  require_nonnegative(self.max_error_ms, "max_error_ms")
  require_nonnegative(self.min_span_s, "min_span_s")
  require_nonnegative(self.anchor_error_ms, "anchor_error_ms")
  guard self.min_shared >= 2 && self.min_shared <= 100_000 else {
    raise InvalidInput("min_shared", "Expected an integer from 2 to 100000")
  }
  guard self.min_coverage >= 0.0 && self.min_coverage <= 1.0 else {
    raise InvalidInput("min_coverage", "Expected a fraction from 0 to 1")
  }
  if self.max_gap_s is Some(gap) {
    guard gap > 0.0 && gap.is_finite() else {
      raise InvalidInput("max_gap_s", "Expected a finite positive gap")
    }
  }
  if self.anchor_error_ms > 0.0 && self.max_rate_ppm is None {
    raise InvalidInput(
      "anchor_error_ms", "Anchor uncertainty requires max_rate_ppm",
    )
  }
  if self.max_rate_ppm is Some(ppm) {
    guard ppm >= 0.0 && ppm < 1_000_000.0 else {
      raise InvalidInput("max_rate_ppm", "Expected a rate in [0, 1000000)")
    }
  }
}

///|
#derive(ToJson)
pub struct AuditSupport {
  shared : Int32
  reference_fraction : Double
  device_fraction : Double
  reference_span_s : Double
  device_span_s : Double
  largest_gap_s : Double
}

///|
pub extend AuditSupport with ToJson::{to_json}

///|
#derive(ToJson)
pub struct AuditReport {
  status : AuditStatus
  reasons : Array[String]
  policy : AuditPolicy
  support : AuditSupport
  check : ModelCheck?
  continuity : ClockContinuity
  training_continuity : ClockContinuity?
  training_checked : Bool
  reported_training_breaks : Int32?
  session_id : String?
  events : EventSummary
}

///|
pub extend AuditReport with ToJson::{to_json}

///|
fn evidence_support(matched : MatchedPulses) -> AuditSupport raise ClockError {
  let pairs = matched.pairs
  let shared = pairs.length()
  let mut largest = 0.0
  for i in 1..<shared {
    let a = pairs[i - 1]
    let b = pairs[i]
    largest = largest
      .max(b.reference_s - a.reference_s)
      .max((b.device_s - a.device_s).abs())
  }
  let (reference_span_s, device_span_s) = if shared > 0 {
    let a = pairs[0]
    let b = pairs[shared - 1]
    (b.reference_s - a.reference_s, (b.device_s - a.device_s).abs())
  } else {
    (0.0, 0.0)
  }
  guard largest.is_finite() &&
    reference_span_s.is_finite() &&
    device_span_s.is_finite() else {
    raise CalibrationError("Evidence coverage overflowed")
  }
  let fraction = (missing : Int32) => {
    shared.to_double() / (shared + missing).max(1).to_double()
  }
  {
    shared,
    reference_fraction: fraction(matched.reference_only),
    device_fraction: fraction(matched.device_only),
    reference_span_s,
    device_span_s,
    largest_gap_s: largest,
  }
}

///|
fn check_support(
  support : AuditSupport,
  pairs : Array[Pair],
  policy : AuditPolicy,
  reasons : Array[String],
) -> Unit {
  if support.shared < policy.min_shared {
    reasons.push("too_few_shared")
  }
  if support.reference_fraction < policy.min_coverage {
    reasons.push("low_reference_coverage")
  }
  if support.device_fraction < policy.min_coverage {
    reasons.push("low_device_coverage")
  }
  let minimum = policy.min_span_s
  if minimum > 0.0 {
    let short = if pairs.length() < 2 {
      true
    } else {
      let a = pairs[0]
      let b = pairs[pairs.length() - 1]
      compare_duration(a.reference_s, b.reference_s, minimum) < 0 ||
      compare_duration(a.device_s, b.device_s, minimum) < 0
    }
    if short {
      reasons.push("short_span")
    }
  }
  if policy.max_gap_s is Some(limit) && support.largest_gap_s >= limit {
    for i in 1..<pairs.length() {
      let a = pairs[i - 1]
      let b = pairs[i]
      if compare_duration(a.reference_s, b.reference_s, limit) > 0 ||
        compare_duration(a.device_s, b.device_s, limit) > 0 {
        reasons.push("long_gap")
        break
      }
    }
  }
}

///|
// Re-labelling the same sample must not make it independent. Incomplete
// matches are checked too: a one-sided input may have affected matching.
fn reused_pulse(
  fit : Array[Event],
  evidence : Array[Event],
  generated : Bool,
) -> Bool {
  let times : Map[Double, Bool] = Map([])
  let ids : Map[String, Bool] = Map([])
  for row in fit {
    if !row.pulse_id.is_empty() {
      times.set(if row.time_s == 0.0 { 0.0 } else { row.time_s }, true)
      ids.set(row.pulse_id, true)
    }
  }
  evidence.any(row => {
    !row.pulse_id.is_empty() &&
    (
      times.contains(if row.time_s == 0.0 { 0.0 } else { row.time_s }) ||
      (!generated && ids.contains(row.pulse_id))
    )
  })
}

///|
/// Audit all shared validation markers without refitting or screening them.
/// Always check the device's ordinary events. Optional training rows provide
/// additional leakage and continuity checks without changing the event set.
pub fn audit_model(
  model : ClockModel,
  reference : Array[Event],
  device : Array[Event],
  policy : AuditPolicy,
  training? : (Array[Event], Array[Event]),
) -> AuditReport raise ClockError {
  audit_events(model, reference, device, device, policy, training?).report
}

///|
/// Apply the same warnings on first export and on reload of the fitted report.
pub fn Calibration::audit(
  self : Calibration,
  reference : Array[Event],
  device : Array[Event],
  policy : AuditPolicy,
  training~ : (Array[Event], Array[Event]),
  session_id? : String,
) -> AuditReport raise ClockError {
  audit_events(
    self.model,
    reference,
    device,
    training.1,
    policy,
    training~,
    session_id?,
    reported_training_breaks=self.continuity.breaks,
  ).report
}

///|
/// Assess each ordinary event in input order against all independent markers.
/// Marker rows in the event stream are ignored, never reused as evidence.
pub fn audit_events(
  model : ClockModel,
  reference : Array[Event],
  device : Array[Event],
  events : Array[Event],
  policy : AuditPolicy,
  training? : (Array[Event], Array[Event]),
  session_id? : String,
  reported_training_breaks? : Int32,
  require_training~ : Bool = false,
) -> AuditedEvents raise ClockError {
  assess_recording(
    model,
    reference,
    device,
    events,
    policy,
    training?,
    session_id?,
    reported_training_breaks?,
    require_training~,
    generated=false,
  )
}

///|
// Only EdgeMatch labels are positional. Exact times are always checked.
fn assess_recording(
  model : ClockModel,
  reference : Array[Event],
  device : Array[Event],
  events : Array[Event],
  policy : AuditPolicy,
  training? : (Array[Event], Array[Event]),
  session_id? : String,
  reported_training_breaks? : Int32,
  require_training~ : Bool,
  generated~ : Bool,
) -> AuditedEvents raise ClockError {
  validate_model(model)
  policy.validate()
  let matched = pair_logs(reference, device)
  let support = evidence_support(matched)
  let check = if matched.pairs.is_empty() {
    None
  } else {
    Some(score_model(model, matched, Some(policy.max_error_ms), strict=true))
  }
  let reasons = []
  let exceeded = check is Some({ passed: Some(false), .. })
  if !policy.independent {
    reasons.push("independence_unconfirmed")
  }
  if require_training && training is None {
    reasons.push("training_recheck_required")
  }
  if reported_training_breaks is Some(count) && count != 0 {
    reasons.push("reported_training_discontinuity")
  }
  let noise = if policy.max_rate_ppm is Some(_) {
    policy.anchor_error_ms
  } else {
    policy.max_error_ms
  }
  let continuity = inspect_continuity(
    matched.pairs,
    model,
    Some(noise),
    policy.max_rate_ppm,
  )
  if continuity.breaks > 0 {
    reasons.push("evidence_discontinuity")
  }
  let training_continuity = if training is Some((r, d)) {
    let original = pair_logs(r, d)
    if original.pairs.length() < 3 {
      reasons.push("training_incomplete")
    }
    let reused = reused_pulse(r, reference, generated) ||
      reused_pulse(d, device, generated)
    if reused {
      reasons.push("evidence_reused")
    }
    let raw = inspect_continuity(
      original.pairs,
      model,
      Some(noise),
      policy.max_rate_ppm,
    )
    if raw.breaks > 0 {
      reasons.push("training_discontinuity")
    } else if !reused && continuity.breaks == 0 {
      // Training may veto an assumption, never shrink an independent bound.
      let combined = original.pairs + matched.pairs
      combined.sort_by(compare_pairs)
      let compatible = match policy.max_rate_ppm {
        Some(ppm) => consistent_markers(combined, ppm, noise)
        None =>
          inspect_continuity(combined, model, Some(noise), None).breaks == 0
      }
      if !compatible {
        reasons.push("inconsistent_training_and_evidence")
      }
    }
    Some(raw)
  } else {
    None
  }
  // Invalid independence or clock assumptions preclude a bound. Sparse
  // but sound evidence can still prove a violation, never a success.
  let valid = reasons.is_empty()
  check_support(support, matched.pairs, policy, reasons)
  let quality : EvidenceUse = if !valid {
    Unavailable
  } else if reasons.is_empty() {
    Full
  } else {
    RejectOnly
  }
  if exceeded {
    reasons.push("pulse_limit_exceeded")
  }
  let (assessments, worst) = assess_events(
    model,
    if continuity.breaks == 0 {
      matched.pairs
    } else {
      []
    },
    events,
    policy,
    quality,
    reasons,
    session_id,
  )
  let summary = summarize_events(assessments, worst)
  if summary.exceeded > 0 {
    reasons.push("event_limit_exceeded")
  }
  if summary.insufficient > 0 {
    reasons.push("unverified_events")
  }
  let status : AuditStatus = if exceeded || summary.exceeded > 0 {
    Exceeded
  } else if !reasons.is_empty() {
    Insufficient
  } else {
    Passed
  }
  {
    report: {
      status,
      reasons,
      policy,
      support,
      check,
      continuity,
      training_continuity,
      training_checked: training is Some(_),
      reported_training_breaks,
      session_id,
      events: summary,
    },
    events: assessments,
  }
}

///|
/// Optional same-session proximity warning. A close pair alone is not evidence
/// of reuse. Compare readings on one clock and one continuous segment only.
pub fn near_training_pulse(
  training : ArrayView[Event],
  evidence : ArrayView[Event],
  resolution_s~ : Double,
) -> Bool raise ClockError {
  guard resolution_s.is_finite() && resolution_s >= 0 else {
    raise InvalidInput(
      "resolution_s", "Expected a nonnegative finite resolution",
    )
  }
  let stamps = []
  for row in training {
    if !row.pulse_id.is_empty() {
      stamps.push(row.time_s)
    }
  }
  stamps.sort()
  for e in evidence {
    if e.pulse_id.is_empty() {
      continue
    }
    let mut left = 0
    let mut right = stamps.length()
    while left < right {
      let mid = left + (right - left) / 2
      if stamps[mid] < e.time_s {
        left = mid + 1
      } else {
        right = mid
      }
    }
    if (left > 0 && e.time_s - stamps[left - 1] <= resolution_s) ||
      (left < stamps.length() && stamps[left] - e.time_s <= resolution_s) {
      return true
    }
  }
  false
}
