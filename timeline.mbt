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
  collect_csv(timeline_chunks(reference, device, model))
}

///|
/// Validate every timestamp and sort before returning the first complete
/// CSV row. The iterator is single-use and never splits a quoted record.
pub fn timeline_chunks(
  reference : Array[Event],
  device : Array[Event],
  model : ClockModel,
) -> Iter[String] raise ClockError {
  let events : Array[TimedEvent] = []
  add_timeline(events, reference, device, model, "")
  encode_timeline(events, false)
}

///|
fn collect_csv(chunks : Iter[String]) -> String {
  let text = StringBuilder()
  for chunk in chunks {
    text.write_string(chunk)
  }
  text.to_string()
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
fn encode_timeline(events : Array[TimedEvent], sessions : Bool) -> Iter[String] {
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
  let mut cursor = 0
  let mut header = true
  Iter(() => {
    if !header && cursor == events.length() {
      return None
    }
    let out = StringBuilder()
    if header {
      header = false
      out.write_string("aligned_time_s,source,device_time_s,pulse_id,event")
      if sessions {
        out.write_string(",session_id")
      }
      out.write_char('\n')
    }
    // Bound both rows per batch and accumulated variable-size text.
    // An exceptionally long record is emitted whole, on its own if needed.
    let stop = (cursor + 256).min(events.length())
    let mut chars = 0
    while cursor < stop && chars < 32768 {
      let row = events[cursor]
      cursor += 1
      chars += row.event.pulse_id.length() +
        row.event.label.length() +
        row.session_id.length()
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
    Some(out.to_string())
  })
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
