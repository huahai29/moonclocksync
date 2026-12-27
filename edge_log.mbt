///|
priv struct EdgeRecord {
  pulse_number : Int32
  time_s : Double
  label : String
}

///|
/// A log whose pulse numbers are implicit in the pulse rows.
/// Kept as a public struct with private fields for source compatibility.
#warnings("-pub_struct_all_private")
pub struct EdgeTrace {
  priv records : Array[EdgeRecord]
  priv pulse_times : Array[Double]
}

///|
/// A trusted pair of one-based pulse numbers in the original edge logs.
#derive(ToJson)
pub(all) struct PulseAnchor {
  reference_pulse : Int32
  device_pulse : Int32
}

///|
pub extend PulseAnchor with ToJson::{to_json}

///|
/// Parse unnumbered pulse timestamps and optional ordinary event rows.
pub fn read_edge_log(
  input : String,
  source~ : String = "edge log",
) -> EdgeTrace raise ClockError {
  read_edge_log_chunks(single_chunk(input), source~)
}

///|
/// Read edge traces incrementally. Pulse ordering is checked across chunks.
pub fn read_edge_log_chunks(
  next : () -> String? raise ClockError,
  source~ : String = "edge log",
) -> EdgeTrace raise ClockError {
  let records : Array[EdgeRecord] = []
  let pulse_times : Array[Double] = []
  read_csv_rows(
    next,
    source,
    ["device_time_s", "kind", "event", "session_id"],
    cols => {
      if cols.contains("session_id") {
        raise InvalidInput(
          source, "Process unnumbered pulse sessions separately",
        )
      }
      guard cols.get("device_time_s") is Some(time_col) else {
        raise InvalidInput(source, "Edge CSV requires device_time_s")
      }
      let kind_col = cols.get("kind")
      let label_col = cols.get("event")
      (time_col, kind_col, label_col)
    },
    (schema, fields, here) => {
      let (time_col, kind_col, label_col) = schema
      let time_s = read_timestamp(fields[time_col], here)
      let label = match label_col {
        Some(i) => fields[i]
        None => ""
      }
      let kind = match kind_col {
        Some(i) => fields[i].trim().to_owned()
        None => "pulse"
      }
      let pulse_number = match kind {
        "pulse" => {
          let length = pulse_times.length()
          guard length == 0 || time_s > pulse_times[length - 1] else {
            raise InvalidInput(
              here, "Pulse timestamps must be strictly increasing in file order",
            )
          }
          pulse_times.push(time_s)
          length + 1
        }
        "event" => {
          guard !label.trim().is_empty() else {
            raise InvalidInput(here, "An ordinary event needs a label")
          }
          0
        }
        _ => raise InvalidInput(here, "kind must be pulse or event")
      }
      records.push({ pulse_number, time_s, label, })
    },
  )
  { records, pulse_times, }
}

///|
fn read_pulse_number(
  value : String,
  field : String,
  source : String,
) -> Int32 raise ClockError {
  let number = @string.parse_int(value.trim(), radix=10) catch {
    _ => raise InvalidInput(source, "\{field} must be a positive integer")
  }
  guard number > 0 else {
    raise InvalidInput(source, "\{field} must be a positive integer")
  }
  number
}

///|
pub fn read_pulse_anchors(
  input : String,
  source~ : String = "anchors",
) -> Array[PulseAnchor] raise ClockError {
  read_pulse_anchors_chunks(single_chunk(input), source~)
}

///|
/// Read one-based pulse anchor numbers from a decoded text source.
pub fn read_pulse_anchors_chunks(
  next : () -> String? raise ClockError,
  source~ : String = "anchors",
) -> Array[PulseAnchor] raise ClockError {
  let anchors : Array[PulseAnchor] = []
  read_csv_rows(
    next,
    source,
    ["reference_pulse", "device_pulse", "session_id"],
    cols => {
      if cols.contains("session_id") {
        raise InvalidInput(source, "Process anchor sessions separately")
      }
      guard (cols.get("reference_pulse"), cols.get("device_pulse"))
        is (Some(reference_col), Some(device_col)) else {
        raise InvalidInput(
          source, "Anchor CSV requires reference_pulse and device_pulse",
        )
      }
      (reference_col, device_col)
    },
    (schema, fields, here) => {
      let (reference_col, device_col) = schema
      anchors.push({
        reference_pulse: read_pulse_number(
          fields[reference_col],
          "reference_pulse",
          here,
        ),
        device_pulse: read_pulse_number(
          fields[device_col],
          "device_pulse",
          here,
        ),
      })
    },
  )
  anchors
}

///|
fn labeled_events(
  trace : EdgeTrace,
  matched_ids : Array[String],
  side : String,
) -> Array[Event] {
  trace.records.map(row => {
    let pulse_id = if row.pulse_number == 0 {
      ""
    } else {
      let found = matched_ids[row.pulse_number - 1]
      if found.is_empty() {
        "\{side}-edge-\{row.pulse_number}"
      } else {
        found
      }
    }
    { pulse_id, time_s: row.time_s, label: row.label, }
  })
}

///|
pub fn EdgeTrace::from_pulse_times(
  times : Array[Double],
) -> EdgeTrace raise ClockError {
  let records : Array[EdgeRecord] = []
  for i, time_s in times.iter2() {
    guard time_s.is_finite() && (i == 0 || time_s > times[i - 1]) else {
      raise InvalidInput(
        "pulse_times", "Expected finite, strictly increasing pulse times",
      )
    }
    records.push({ pulse_number: i + 1, time_s, label: "", })
  }
  { records, pulse_times: times.copy(), }
}
