///|
#derive(ToJson)
pub struct EvidenceAnchor {
  pulse_id : String
  device_time_s : Double
  reference_time_s : Double
}

///|
pub extend EvidenceAnchor with ToJson::{to_json}

///|
#derive(ToJson)
pub struct ErrorBounds {
  earliest_s : Double
  latest_s : Double
  minimax_error_ms : Double
  best_error_ms : Double
  worst_error_ms : Double
}

///|
pub extend ErrorBounds with ToJson::{to_json}

///|
#derive(ToJson)
pub struct EventAssessment {
  number : Int32
  session_id : String?
  label : String
  device_time_s : Double
  aligned_time_s : Double
  left : EvidenceAnchor?
  right : EvidenceAnchor?
  position : String
  gap_s : Double?
  extrapolation_s : Double?
  bounds : ErrorBounds?
  status : AuditStatus
  reason : String
}

///|
pub extend EventAssessment with ToJson::{to_json}

///|
#derive(ToJson)
pub struct EventSummary {
  total : Int32
  passed : Int32
  exceeded : Int32
  insufficient : Int32
  worst : EventAssessment?
  first_issue : EventAssessment?
}

///|
pub extend EventSummary with ToJson::{to_json}

///|
pub struct AuditedEvents {
  report : AuditReport
  events : Array[EventAssessment]
}

///|
priv struct EvidenceEnvelope {
  units : ClockUnits
  bands : Array[OffsetBand]
}

///|
fn pair_precision(p : Pair) -> Int32 {
  clock_precision(p.device_s).max(clock_precision(p.reference_s))
}

///|
fn consistent_markers(
  pairs : Array[Pair],
  ppm : Double,
  noise : Double,
) -> Bool {
  let mut precision = 0
  for i, p in pairs.iter2() {
    if i > 0 &&
      (
        p.device_s <= pairs[i - 1].device_s ||
        p.reference_s <= pairs[i - 1].reference_s
      ) {
      return false
    }
    precision = precision.max(pair_precision(p))
  }
  build_envelope(pairs, ClockUnits::new(precision, ppm, noise, 0.0)) is Some(_)
}

///|
// At each marker the offset f(t)-t lies in the observation band. Propagate
// at most ppm * dt microseconds of variation. The forward sweep accounts for
// every earlier observation. The backward sweep enforces all later ones.
fn build_envelope(pairs : Array[Pair], units : ClockUnits) -> EvidenceEnvelope? {
  let bands : Array[OffsetBand] = []
  for i, p in pairs.iter2() {
    let observed = units.observed(p.device_s, p.reference_s)
    let band = if i == 0 {
      observed
    } else {
      let spread = units.spread(pairs[i - 1].device_s, p.device_s)
      observed.intersect(bands[i - 1].expand(spread))
    }
    if band.lower > band.upper {
      return None
    }
    bands.push(band)
  }
  for i = pairs.length() - 1; i > 0; i = i - 1 {
    let spread = units.spread(pairs[i - 1].device_s, pairs[i].device_s)
    bands[i - 1] = bands[i - 1].intersect(bands[i].expand(spread))
  }
  Some({ units, bands, })
}

///|
// Queries need only the two adjacent propagated bands. At an exterior
// point the boundary band on the available side carries all constraints.
fn EvidenceEnvelope::bound(
  self : EvidenceEnvelope,
  pairs : Array[Pair],
  left : Int32,
  right : Int32,
  t : Double,
  aligned : Double,
) -> (ErrorBounds, AuditStatus, @bigint.BigInt) raise ClockError {
  let u = self.units
  let near = if left >= 0 { left } else { right }
  let a = self.bands[near].expand(u.spread(t, pairs[near].device_s))
  let feasible = if right != near && right < pairs.length() {
    a.intersect(self.bands[right].expand(u.spread(t, pairs[right].device_s)))
  } else {
    a
  }
  let base = u.micros(t)
  let predicted = u.micros(aligned) - base
  let lo = feasible.lower - predicted
  let hi = feasible.upper - predicted
  let best = if lo > 0N { lo } else if hi < 0N { -hi } else { 0N }
  let worst = if -lo > hi { -lo } else { hi }
  let status : AuditStatus = if worst <= u.limit {
    Passed
  } else if best > u.limit {
    Exceeded
  } else {
    Insufficient
  }
  let bounds : ErrorBounds = {
    earliest_s: u.display(base + feasible.lower, 1000000, upper=false),
    latest_s: u.display(base + feasible.upper, 1000000, upper=true),
    minimax_error_ms: u.display(hi - lo, 2000, upper=true),
    best_error_ms: u.display(best, 1000, upper=false),
    worst_error_ms: u.display(worst, 1000, upper=true),
  }
  (bounds, status, worst)
}

///|
fn evidence_anchor(p : Pair) -> EvidenceAnchor {
  {
    pulse_id: p.id,
    device_time_s: p.device_s,
    reference_time_s: p.reference_s,
  }
}

///|
fn surrounding(pairs : Array[Pair], t : Double) -> (Int32, Int32) {
  let mut low = 0
  let mut high = pairs.length()
  while low < high {
    let mid = low + (high - low) / 2
    if pairs[mid].device_s < t {
      low = mid + 1
    } else {
      high = mid
    }
  }
  let exact = low < pairs.length() && pairs[low].device_s == t
  (if exact { low } else { low - 1 }, low)
}

///|
fn explain_time(
  number : Int32,
  session_id : String?,
  row : Event,
  aligned : Double,
  pairs : Array[Pair],
  envelope : EvidenceEnvelope?,
  unavailable : String,
) -> (EventAssessment, @bigint.BigInt) raise ClockError {
  let t = row.time_s
  let (i, j) = surrounding(pairs, t)
  let left = if i >= 0 { Some(evidence_anchor(pairs[i])) } else { None }
  let right = if j < pairs.length() {
    Some(evidence_anchor(pairs[j]))
  } else {
    None
  }
  let (position, gap_s, extrapolation_s) = match (left, right) {
    (None, None) => ("unsupported", None, None)
    (Some(a), None) => ("after", None, Some(t - a.device_time_s))
    (None, Some(b)) => ("before", None, Some(b.device_time_s - t))
    (Some(a), Some(b)) =>
      (
        if i == j {
          "marker"
        } else {
          "between"
        },
        Some(b.device_time_s - a.device_time_s),
        Some(0.0),
      )
  }
  if extrapolation_s is Some(duration) && !duration.is_finite() {
    raise CalibrationError("Event extrapolation distance overflowed")
  }
  let (bounds, status, reason, magnitude) = if envelope is Some(env) {
    let (bounds, decision, magnitude) = env.bound(pairs, i, j, t, aligned)
    let reason = match decision {
      Passed => "within_bound"
      Insufficient => "bound_crosses_limit"
      Exceeded => "outside_bound"
    }
    (Some(bounds), decision, reason, magnitude)
  } else {
    (None, AuditStatus::Insufficient, unavailable, 0N)
  }
  (
    {
      number,
      session_id,
      label: row.label,
      device_time_s: t,
      aligned_time_s: aligned,
      left,
      right,
      position,
      gap_s,
      extrapolation_s,
      bounds,
      status,
      reason,
    },
    magnitude,
  )
}

///|
priv enum EvidenceUse {
  Full
  RejectOnly
  Unavailable
}

///|
fn assess_events(
  model : ClockModel,
  pairs : Array[Pair],
  rows : Array[Event],
  policy : AuditPolicy,
  quality : EvidenceUse,
  reasons : Array[String],
  session_id : String?,
) -> (Array[EventAssessment], EventAssessment?) raise ClockError {
  let events = rows.filter(row => row.pulse_id.is_empty())
  let mut precision = 0
  let mapped = []
  for e in events {
    guard e.time_s.is_finite() else {
      raise InvalidInput("event", "Expected a finite event timestamp")
    }
    let aligned = model.apply(e.time_s)
    guard aligned.is_finite() else {
      raise CalibrationError("Event time overflowed")
    }
    mapped.push(aligned)
    precision = precision
      .max(clock_precision(e.time_s))
      .max(clock_precision(aligned))
  }
  let mut unavailable = "unqualified_evidence"
  let envelope = if policy.max_rate_ppm is Some(ppm) {
    if !pairs.is_empty() {
      for p in pairs {
        precision = precision
          .max(clock_precision(p.device_s))
          .max(clock_precision(p.reference_s))
      }
      let units = ClockUnits::new(
        precision,
        ppm,
        policy.anchor_error_ms,
        policy.max_error_ms,
      )
      let candidate = build_envelope(pairs, units)
      if candidate is None {
        unavailable = "inconsistent_markers"
        reasons.push(unavailable)
      }
      match quality {
        Unavailable => None
        Full | RejectOnly => candidate
      }
    } else {
      None
    }
  } else {
    if !events.is_empty() {
      unavailable = "rate_bound_missing"
      reasons.push(unavailable)
    }
    None
  }
  let assessments = []
  let mut worst = None
  let mut peak = -1N
  for i, row in events.iter2() {
    let (assessment, magnitude) = explain_time(
      i + 1,
      session_id,
      row,
      mapped[i],
      pairs,
      envelope,
      unavailable,
    )
    if quality is RejectOnly &&
      assessment.status != Exceeded &&
      assessment.bounds is Some(_) {
      assessments.push({
        ..assessment,
        bounds: None,
        status: Insufficient,
        reason: "insufficient_coverage",
      })
    } else {
      // A shared exact unit lets us rank equally rounded millisecond displays.
      if assessment.bounds is Some(_) && magnitude > peak {
        peak = magnitude
        worst = Some(assessment)
      }
      assessments.push(assessment)
    }
  }
  (assessments, worst)
}

///|
fn summarize_events(
  events : Array[EventAssessment],
  worst : EventAssessment?,
) -> EventSummary {
  let mut passed = 0
  let mut exceeded = 0
  let mut first_issue = None
  for event in events {
    if event.status != Passed && first_issue is None {
      first_issue = Some(event)
    }
    match event.status {
      Passed => passed += 1
      Exceeded => exceeded += 1
      Insufficient => ()
    }
  }
  let total = events.length()
  {
    total,
    passed,
    exceeded,
    insufficient: total - passed - exceeded,
    worst,
    first_issue,
  }
}
