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
/// Validate all timestamps before returning a single-use CSV iterator.
/// Ordered logs merge lazily, other logs are sorted before the first row.
/// The iterator snapshots its inputs and never splits a quoted record.
pub fn timeline_chunks(
  reference : Array[Event],
  device : Array[Event],
  model : ClockModel,
) -> Iter[String] raise ClockError {
  let (ordered, aligned) = project_timeline(reference, device, model)
  // Events are immutable, but callers may update the arrays (or model
  // knots) before consuming the iterator. Freeze references and times.
  let r = reference.copy()
  let d = device.copy()
  let identity = i => i
  let (ri, di) = if ordered {
    (identity, identity)
  } else {
    let ri = row_order(r.length(), (x, y) => r[x].time_s.compare(r[y].time_s))
    let di = row_order(d.length(), (x, y) => {
      let cmp = aligned[x].compare(aligned[y])
      if cmp == 0 {
        d[x].time_s.compare(d[y].time_s)
      } else {
        cmp
      }
    })
    (ri, di)
  }
  let mut i = 0
  let mut j = 0
  encode_rows(r.length() + d.length(), false, (_, out) => {
    // Reference rows win ties. All other ties already have the correct
    // original time and input order within each side.
    if i < r.length() &&
      (j == d.length() || r[ri(i)].time_s.compare(aligned[di(j)]) <= 0) {
      let row = r[ri(i)]
      i += 1
      write_row(out, row.time_s, "reference", row)
    } else {
      let index = di(j)
      let row = d[index]
      let time = aligned[index]
      j += 1
      write_row(out, time, "device", row)
    }
  })
}

///|
// A monotone run only needs a direction. Reverse traversal is valid only
// for strictly decreasing keys, otherwise equal-time rows would be reversed.
// For mixed logs sort row indices rather than allocating TimedEvent objects.
fn row_order(n : Int32, compare : (Int32, Int32) -> Int32) -> (Int32) -> Int32 {
  let mut asc = true
  let mut desc = true
  for i in 1..<n {
    let cmp = compare(i - 1, i)
    if cmp > 0 {
      asc = false
    } else {
      desc = false
    }
    if !asc && !desc {
      break
    }
  }
  if asc {
    return i => i
  }
  if desc {
    return i => n - 1 - i
  }
  let order = Array::makei(n, i => i)
  order.sort_by((i, j) => {
    let cmp = compare(i, j)
    if cmp == 0 {
      i.compare(j)
    } else {
      cmp
    }
  })
  i => order[i]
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
// Check both clock domains. Rounding can collapse distinct device times
// into one aligned instant, so checking only aligned timestamps would
// incorrectly accept reversed device rows within a tie.
fn project_timeline(
  reference : Array[Event],
  device : Array[Event],
  model : ClockModel,
) -> (Bool, Array[Double]) raise ClockError {
  validate_model(model)
  let mut ordered = true
  for i, event in reference.iter2() {
    guard event.time_s.is_finite() else {
      raise InvalidInput("reference", "device_time_s must be finite")
    }
    if i > 0 && reference[i - 1].time_s.compare(event.time_s) > 0 {
      ordered = false
    }
  }
  let mut previous = 0.0
  let aligned = Array::makei(device.length(), i => {
    let t = device[i].time_s
    guard t.is_finite() else {
      raise InvalidInput("device", "device_time_s must be finite")
    }
    let time = model.apply(t)
    guard time.is_finite() else {
      raise CalibrationError("Aligned time overflowed")
    }
    if i > 0 && (device[i - 1].time_s > t || previous.compare(time) > 0) {
      ordered = false
    }
    previous = time
    time
  })
  (ordered, aligned)
}

///|
fn add_timeline(
  events : Array[TimedEvent],
  reference : Array[Event],
  device : Array[Event],
  model : ClockModel,
  session_id : String,
) -> Unit raise ClockError {
  let (_, aligned) = project_timeline(reference, device, model)
  append_timeline(events, reference, device, aligned, session_id)
}

///|
fn append_timeline(
  events : Array[TimedEvent],
  reference : Array[Event],
  device : Array[Event],
  aligned : Array[Double],
  session_id : String,
) -> Unit {
  for event in reference {
    events.push({
      session_id,
      aligned_s: event.time_s,
      source: "reference",
      event,
      order: events.length(),
    })
  }
  for i, event in device.iter2() {
    events.push({
      session_id,
      aligned_s: aligned[i],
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
  encode_rows(events.length(), sessions, (i, out) => {
    let row = events[i]
    let chars = write_row(out, row.aligned_s, row.source, row.event)
    if sessions {
      out.write_char(',')
      write_csv_text(out, row.session_id)
    }
    chars + row.session_id.length()
  })
}

///|
fn write_row(
  out : StringBuilder,
  aligned_s : Double,
  source : String,
  event : Event,
) -> Int32 {
  out.write_string("\{aligned_s},\{source},\{event.time_s},")
  write_csv_text(out, event.pulse_id)
  out.write_char(',')
  write_csv_text(out, event.label)
  event.pulse_id.length() + event.label.length()
}

///|
fn encode_rows(
  count : Int32,
  sessions : Bool,
  write : (Int32, StringBuilder) -> Int32,
) -> Iter[String] {
  let mut cursor = 0
  let mut header = true
  Iter(() => {
    if !header && cursor == count {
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
    let stop = (cursor + 256).min(count)
    let mut chars = 0
    while cursor < stop && chars < 32768 {
      chars += write(cursor, out)
      cursor += 1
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
  // Only split at ASCII quotes, never between two surrogate code units.
  let escaped = CsvFragments::new()
  let mut start = 0
  for i in 0..<value.length() {
    if value[i] == '"' {
      // Copy the original quote with its prefix and duplicate it.
      escaped.push(value[start:i + 1])
      escaped.push("\"")
      start = i + 1
    }
  }
  escaped.push(value[start:])
  out.write_string(escaped.take())
  out.write_char('"')
}
