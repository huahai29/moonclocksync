///|
#derive(ToJson)
pub struct EventChange {
  number : Int32
  label : String
  device_time_s : Double
  previous_s : Double
  current_s : Double
  shift_ms : Double
  previous_status : AuditStatus
  current_status : AuditStatus
  previous_worst_ms : Double?
  current_worst_ms : Double?
}

///|
pub extend EventChange with ToJson::{to_json}

///|
#derive(ToJson)
pub struct ModelDiff {
  previous : AuditReport
  current : AuditReport
  events_compared : Int32
  moved : Int32
  decisions_changed : Int32
  newly_passed : Int32
  newly_exceeded : Int32
  newly_insufficient : Int32
  max_abs_shift_ms : Double
  largest_shift : EventChange?
  changes : Array[EventChange]
  truncated : Bool
}

///|
pub extend ModelDiff with ToJson::{to_json}

///|
/// Compare the same events and evidence, without re-identifying rows by
/// non-unique labels. Counts always cover all rows, even if detail is capped.
pub fn diff_models(
  previous : AuditSource,
  current : AuditSource,
  reference : Array[Event],
  device : Array[Event],
  events : Array[Event],
  policy : AuditPolicy,
  session_id? : String,
  max_changes~ : Int32 = 100,
  training? : (Array[Event], Array[Event]),
) -> ModelDiff raise ClockError {
  guard max_changes >= 0 && max_changes <= 100000 else {
    raise InvalidInput("max_changes", "Expected an integer from 0 to 100000")
  }
  fn evaluate(source : AuditSource) -> AuditedEvents raise ClockError {
    source.audit(reference, device, events, policy, session_id?, training?)
  }
  let left = evaluate(previous)
  let right = evaluate(current)
  guard !left.events.is_empty() else {
    raise InvalidInput(
      "events", "A model comparison requires at least one ordinary event",
    )
  }
  let mut newly_passed = 0
  let mut newly_exceeded = 0
  let mut newly_insufficient = 0
  let mut moved = 0
  let mut largest_shift : EventChange? = None
  let mut max_abs_shift_ms = 0.0
  let changes = []
  for i, before in left.events.iter2() {
    let after = right.events[i]
    let shift_ms = (after.aligned_time_s - before.aligned_time_s) * 1000.0
    guard shift_ms.is_finite() else {
      raise CalibrationError("Model difference overflowed")
    }
    let changed = before.status != after.status
    if shift_ms != 0.0 {
      moved += 1
    }
    if changed {
      match after.status {
        Passed => newly_passed += 1
        Exceeded => newly_exceeded += 1
        Insufficient => newly_insufficient += 1
      }
    }
    let larger = shift_ms.abs() > max_abs_shift_ms ||
      (
        shift_ms.abs() == max_abs_shift_ms &&
        largest_shift is Some(prior) &&
        farther(
          after.aligned_time_s,
          before.aligned_time_s,
          prior.current_s,
          prior.previous_s,
        )
      )
    if (changed && changes.length() < max_changes) || larger {
      let change : EventChange = {
        number: before.number,
        label: before.label,
        device_time_s: before.device_time_s,
        previous_s: before.aligned_time_s,
        current_s: after.aligned_time_s,
        shift_ms,
        previous_status: before.status,
        current_status: after.status,
        previous_worst_ms: before.bounds.map(b => b.worst_error_ms),
        current_worst_ms: after.bounds.map(b => b.worst_error_ms),
      }
      if larger {
        max_abs_shift_ms = shift_ms.abs()
        largest_shift = Some(change)
      }
      if changed && changes.length() < max_changes {
        changes.push(change)
      }
    }
  }
  let decisions_changed = newly_passed + newly_exceeded + newly_insufficient
  {
    previous: left.report,
    current: right.report,
    events_compared: left.events.length(),
    moved,
    decisions_changed,
    newly_passed,
    newly_exceeded,
    newly_insufficient,
    max_abs_shift_ms,
    largest_shift,
    changes,
    truncated: changes.length() < decisions_changed,
  }
}
