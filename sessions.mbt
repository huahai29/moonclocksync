///|
/// Pulse IDs are unique within a named session. Shared reference timestamps
/// must be expressed on the same clock across all sessions.
/// Kept as a public struct with private fields for source compatibility.
#warnings("-pub_struct_all_private")
pub struct SessionLog {
  priv groups : Map[String, Array[Event]]
}

///|
fn session_key(raw : String, source : String) -> String raise ClockError {
  let key = raw.trim().to_owned()
  guard !key.is_empty() else { raise InvalidInput(source, "Empty session_id") }
  key
}

///|
fn add_group_row(
  groups : Map[String, Array[Event]],
  known : Map[(String, String), Bool],
  key : String,
  row : Event,
  source : String,
) -> Unit raise ClockError {
  if row.pulse_id.is_empty() {
    guard !row.label.trim().is_empty() else {
      raise InvalidInput(
        source, "An event with no pulse ID needs an event label",
      )
    }
  } else {
    let id = (key, row.pulse_id)
    guard !known.contains(id) else {
      raise InvalidInput(source, "Duplicate pulse_id: \{row.pulse_id}")
    }
    known.set(id, true)
  }
  match groups.get(key) {
    Some(rows) => rows.push(row)
    None => groups.set(key, [row])
  }
}

///|
pub fn SessionLog::new(
  rows : Array[(String, Event)],
) -> SessionLog raise ClockError {
  let groups = Map([])
  let known = Map([])
  for (id, row) in rows {
    let key = session_key(id, "session_id")
    let checked = Event::new(row.time_s, pulse_id=row.pulse_id, label=row.label)
    add_group_row(groups, known, key, checked, "session \{key}")
  }
  { groups, }
}

///|
pub fn read_session_log(
  input : String,
  source~ : String = "sessions",
) -> SessionLog raise ClockError {
  read_session_log_chunks(single_chunk(input), source~)
}

///|
/// Parse one chunked log. Pulse IDs remain unique across chunks in each session.
pub fn read_session_log_chunks(
  next : () -> String? raise ClockError,
  source~ : String = "sessions",
) -> SessionLog raise ClockError {
  { groups: read_groups(next, source, false, true), }
}

///|
pub fn SessionLog::ids(self : SessionLog) -> Array[String] {
  let ids = self.groups.keys().collect()
  ids.sort()
  ids
}

///|
pub fn SessionLog::events(
  self : SessionLog,
  id : String,
) -> Array[Event] raise ClockError {
  guard self.groups.get(id) is Some(rows) else {
    raise InvalidInput("session_id", "Unknown session: \{id}")
  }
  rows.copy()
}

///|
#derive(ToJson)
pub struct SessionCalibration {
  session_id : String
  calibration : Calibration
  audit : AuditReport?
}

///|
pub extend SessionCalibration with ToJson::{to_json}

///|
#derive(ToJson)
pub struct SessionReport {
  sessions : Array[SessionCalibration]
  status : AuditStatus?
}

///|
pub extend SessionReport with ToJson::{to_json}

///|
pub struct SessionAlignment {
  report : SessionReport
  timeline_csv : String?
}

///|
/// The caller supplies session membership. Never guess from row order or
/// choose a model using an ambiguous local timestamp. A strict export is
/// all-or-nothing, including when evidence for one of the sessions is absent.
pub fn align_sessions(
  reference : SessionLog,
  device : SessionLog,
  mode~ : CalibrationMode = Linear,
  options~ : CalibrationOptions = CalibrationOptions::default(),
  policy? : AuditPolicy,
  evidence? : (SessionLog, SessionLog),
) -> SessionAlignment raise ClockError {
  let (report, chunks) = align_session_chunks(
    reference,
    device,
    mode~,
    options~,
    policy?,
    evidence?,
  )
  { report, timeline_csv: chunks.map(collect_csv), }
}

///|
/// Return the session report and a single sorted CSV stream. When any
/// strict check fails, no stream is available, even for successful sessions.
pub fn align_session_chunks(
  reference : SessionLog,
  device : SessionLog,
  mode~ : CalibrationMode = Linear,
  options~ : CalibrationOptions = CalibrationOptions::default(),
  policy? : AuditPolicy,
  evidence? : (SessionLog, SessionLog),
) -> (SessionReport, Iter[String]?) raise ClockError {
  let ids = reference.ids()
  guard !ids.is_empty() && ids == device.ids() else {
    raise InvalidInput(
      "session_id", "Expected the same nonempty set of sessions on both sides",
    )
  }
  if evidence is Some((r, d)) {
    guard policy is Some(_) else {
      raise InvalidInput(
        "evidence", "Session evidence requires an audit policy",
      )
    }
    for id in r.ids() + d.ids() {
      guard reference.groups.contains(id) else {
        raise InvalidInput("evidence", "Unknown session: \{id}")
      }
    }
  }
  let sessions : Array[SessionCalibration] = []
  let mut status : AuditStatus? = policy.map(_ => Passed)
  for id in ids {
    let r = reference.groups[id]
    let d = device.groups[id]
    let fit = calibrate_configured(r, d, mode, options) catch {
      CalibrationError(message) =>
        raise CalibrationError("Session \{id}: \{message}")
      other => raise other
    }
    let audit = if policy is Some(gate) {
      let (checks_r, checks_d) = match evidence {
        Some((ref_checks, dev_checks)) =>
          (
            ref_checks.groups.get(id).unwrap_or([]),
            dev_checks.groups.get(id).unwrap_or([]),
          )
        None => ([], [])
      }
      let outcome = fit.audit(
        checks_r,
        checks_d,
        gate,
        training=(r, d),
        session_id=id,
      )
      status = Some(combine_status(status.unwrap_or(Passed), outcome.status))
      Some(outcome)
    } else {
      None
    }
    sessions.push({ session_id: id, calibration: fit, audit, })
  }
  let chunks = if status is None || status == Some(Passed) {
    let events = []
    for result in sessions {
      let id = result.session_id
      add_timeline(
        events,
        reference.groups[id],
        device.groups[id],
        result.calibration.model,
        id,
      )
    }
    Some(encode_timeline(events, true))
  } else {
    None
  }
  ({ sessions, status, }, chunks)
}
