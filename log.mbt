///|
#derive(Eq, Debug)
pub struct Event {
  pulse_id : String
  time_s : Double
  label : String
}

///|
pub fn Event::new(
  time_s : Double,
  pulse_id~ : String = "",
  label~ : String = "",
) -> Event raise ClockError {
  let pulse_id = pulse_id.trim().to_owned()
  guard time_s.is_finite() else {
    raise InvalidInput("device_time_s", "Expected a finite number")
  }
  guard !pulse_id.is_empty() || !label.trim().is_empty() else {
    raise InvalidInput(
      "event", "An event with no pulse ID needs an event label",
    )
  }
  { time_s, pulse_id, label, }
}

///|
fn read_groups(
  next : () -> String? raise ClockError,
  source : String,
  require_pulse_id : Bool,
  sessions : Bool,
) -> Map[String, Array[Event]] raise ClockError {
  let known : Map[(String, String), Bool] = Map([])
  let groups : Map[String, Array[Event]] = Map([])
  read_csv_rows(
    next,
    source,
    ["pulse_id", "device_time_s", "event", "session_id"],
    cols => {
      let session_col = cols.get("session_id")
      if sessions && session_col is None {
        raise InvalidInput(source, "Session CSV requires session_id")
      }
      if !sessions && session_col is Some(_) {
        raise InvalidInput(
          source, "Use read_session_log or align-sessions for a session_id column",
        )
      }
      guard cols.get("device_time_s") is Some(time_col) else {
        raise InvalidInput(
          source,
          if require_pulse_id {
            "CSV requires pulse_id and device_time_s columns"
          } else {
            "CSV requires device_time_s and pulse_id or event columns"
          },
        )
      }
      let id_col = cols.get("pulse_id")
      let label_col = cols.get("event")
      if require_pulse_id {
        guard id_col is Some(_) else {
          raise InvalidInput(
            source, "CSV requires pulse_id and device_time_s columns",
          )
        }
      } else {
        guard id_col is Some(_) || label_col is Some(_) else {
          raise InvalidInput(
            source, "CSV requires device_time_s and pulse_id or event columns",
          )
        }
      }
      (time_col, id_col, label_col, session_col)
    },
    (schema, fields, here) => {
      let (time_col, id_col, label_col, session_col) = schema
      let pulse_id = match id_col {
        Some(i) => fields[i].trim().to_owned()
        None => ""
      }
      let time_s = read_timestamp(fields[time_col], here)
      let label = match label_col {
        Some(i) => fields[i]
        None => ""
      }
      let key = match session_col {
        None => ""
        Some(i) => session_key(fields[i], here)
      }
      add_group_row(groups, known, key, { pulse_id, time_s, label, }, here)
    },
  )
  groups
}

///|
/// Pull decoded text until None. Set require_pulse_id=false for sensor rows
/// with only device_time_s and event. No partial log escapes a parser error.
pub fn read_log_chunks(
  next : () -> String? raise ClockError,
  source~ : String = "input",
  require_pulse_id~ : Bool = true,
) -> Array[Event] raise ClockError {
  read_groups(next, source, require_pulse_id, false).get("").unwrap_or([])
}

///|
/// Parse a UTF-8 device log with required pulse_id and device_time_s columns.
pub fn read_log(
  input : String,
  source~ : String = "input",
) -> Array[Event] raise ClockError {
  read_log_chunks(single_chunk(input), source~)
}

///|
/// Parse a UTF-8 device log where pulse_id is optional if an event column is present.
pub fn read_device_log(
  input : String,
  source~ : String = "input",
) -> Array[Event] raise ClockError {
  read_log_chunks(single_chunk(input), source~, require_pulse_id=false)
}

///|
/// Make an export-only copy for spreadsheet import. Do not use the escaped
/// IDs for fitting or for byte-for-byte receipt checks.
pub fn Event::for_spreadsheet(self : Event) -> Event {
  fn protect(text : String) -> String {
    let field = text.trim_start()
    if !field.is_empty() &&
      (field[0] == '=' || field[0] == '+' || field[0] == '-' || field[0] == '@') {
      "'" + text
    } else {
      text
    }
  }
  { ..self, pulse_id: protect(self.pulse_id), label: protect(self.label), }
}
