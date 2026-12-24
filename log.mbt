///|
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
  input : String,
  source : String,
  require_pulse_id : Bool,
  sessions : Bool,
) -> Map[String, Array[Event]] raise ClockError {
  let table = read_csv_table(input, source, [
    "pulse_id", "device_time_s", "event", "session_id",
  ])
  let session_col = table.columns.get("session_id")
  if sessions && session_col is None {
    raise InvalidInput(source, "Session CSV requires session_id")
  }
  if !sessions && session_col is Some(_) {
    raise InvalidInput(
      source, "Use read_session_log or align-sessions for a session_id column",
    )
  }
  guard table.columns.get("device_time_s") is Some(time_col) else {
    raise InvalidInput(
      source,
      if require_pulse_id {
        "CSV requires pulse_id and device_time_s columns"
      } else {
        "CSV requires device_time_s and pulse_id or event columns"
      },
    )
  }
  let id_col = table.columns.get("pulse_id")
  let label_col = table.columns.get("event")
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
  let known : Map[(String, String), Bool] = Map([])
  let groups : Map[String, Array[Event]] = Map([])
  for row in table.rows {
    let here = check_csv_row(row, table.width, source)
    let pulse_id = match id_col {
      Some(i) => row.fields[i].trim().to_owned()
      None => ""
    }
    let time_s = read_timestamp(row.fields[time_col], here)
    let label = match label_col {
      Some(i) => row.fields[i]
      None => ""
    }
    let key = match session_col {
      None => ""
      Some(i) => session_key(row.fields[i], here)
    }
    add_group_row(groups, known, key, { pulse_id, time_s, label, }, here)
  }
  groups
}

///|
/// Parse a UTF-8 device log with required pulse_id and device_time_s columns.
pub fn read_log(
  input : String,
  source~ : String = "input",
) -> Array[Event] raise ClockError {
  read_groups(input, source, true, false).get("").unwrap_or([])
}

///|
/// Parse a UTF-8 device log where pulse_id is optional if an event column is present.
pub fn read_device_log(
  input : String,
  source~ : String = "input",
) -> Array[Event] raise ClockError {
  read_groups(input, source, false, false).get("").unwrap_or([])
}

///|
priv struct TimedEvent {
  aligned_s : Double
  source : String
  event : Event
  order : Int32
  session_id : String
}

///|
/// Export both input logs on the reference clock, sorted by aligned time.
pub fn timeline_csv(
  reference : Array[Event],
  device : Array[Event],
  model : ClockModel,
) -> String raise ClockError {
  let events : Array[TimedEvent] = []
  add_timeline(events, reference, device, model, "")
  encode_timeline(events, false)
}

///|
fn add_timeline(
  events : Array[TimedEvent],
  reference : Array[Event],
  device : Array[Event],
  model : ClockModel,
  session_id : String,
) -> Unit raise ClockError {
  validate_model(model)
  for event in reference {
    guard event.time_s.is_finite() else {
      raise InvalidInput("reference", "device_time_s must be finite")
    }
    events.push({
      session_id,
      aligned_s: event.time_s,
      source: "reference",
      event,
      order: events.length(),
    })
  }
  for event in device {
    guard event.time_s.is_finite() else {
      raise InvalidInput("device", "device_time_s must be finite")
    }
    let aligned_s = model.apply(event.time_s)
    guard aligned_s.is_finite() else {
      raise CalibrationError("Aligned time overflowed")
    }
    events.push({
      session_id,
      aligned_s,
      source: "device",
      event,
      order: events.length(),
    })
  }
}

///|
fn encode_timeline(events : Array[TimedEvent], sessions : Bool) -> String {
  events.sort_by((a, b) => {
    let by_time = a.aligned_s.compare(b.aligned_s)
    if by_time != 0 {
      by_time
    } else if a.source != b.source {
      if a.source == "reference" {
        -1
      } else {
        1
      }
    } else if a.session_id != b.session_id {
      a.session_id.compare(b.session_id)
    } else if a.event.time_s != b.event.time_s {
      // Distinct device times can round to the same reference timestamp.
      a.event.time_s.compare(b.event.time_s)
    } else {
      a.order.compare(b.order)
    }
  })
  let out = StringBuilder()
  out.write_string("aligned_time_s,source,device_time_s,pulse_id,event")
  if sessions {
    out.write_string(",session_id")
  }
  out.write_char('\n')
  for row in events {
    out.write_string("\{row.aligned_s},\{row.source},\{row.event.time_s},")
    write_csv_text(out, row.event.pulse_id)
    out.write_char(',')
    write_csv_text(out, row.event.label)
    if sessions {
      out.write_char(',')
      write_csv_text(out, row.session_id)
    }
    out.write_char('\n')
  }
  out.to_string()
}

///|
fn write_csv_text(out : StringBuilder, value : String) -> Unit {
  if !(value.contains(",") ||
    value.contains("\"") ||
    value.contains("\r") ||
    value.contains("\n")) {
    out.write_string(value)
    return
  }
  out.write_char('"')
  for ch in value {
    if ch == '"' {
      out.write_char('"')
    }
    out.write_char(ch)
  }
  out.write_char('"')
}
