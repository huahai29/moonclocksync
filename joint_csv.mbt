///|
/// Read one stream of marks and one stream of events, both in seconds.
pub fn sync_clocks_csv(
  marks_csv : String,
  events_csv : String,
  reference : String,
  max_rate_ppm : Double,
  max_error_ms : Double,
  anchor_error_ms~ : Double = 0.0,
) -> JointReport raise ClockError {
  let marks = read_clock_marks(marks_csv)
  let events : Array[ClockEvent] = []
  let keys = ["id", "clock", "device_time_s"]
  read_csv_rows(
    single_chunk(events_csv),
    "events",
    keys + ["session_id"],
    cols => network_columns(cols, keys, "events"),
    (idx, cells, here) => {
      events.push({
        id: cells[idx[0]].trim().to_owned(),
        clock: cells[idx[1]].trim().to_owned(),
        time_s: read_timestamp(cells[idx[2]], here),
      })
    },
  )
  sync_clocks(
    marks,
    events,
    reference,
    max_rate_ppm,
    max_error_ms,
    anchor_error_ms~,
  )
}

///|
/// Produce CSV only when all devices and all events passed together.
pub fn JointReport::timeline_chunks(
  self : JointReport,
) -> Iter[String] raise ClockError {
  guard self.status == Passed else {
    raise InvalidInput("sync", "No certified timeline: \{self.reason}")
  }
  let mut cursor = 0
  Iter(() => {
    if cursor == self.events.length() {
      return None
    }
    let out = StringBuilder()
    if cursor == 0 {
      out.write_string(
        "id,clock,device_time_s,aligned_time_s,earliest_s,latest_s,worst_error_ms\n",
      )
    }
    let end = (cursor + 256).min(self.events.length())
    while cursor < end {
      let e = self.events[cursor]
      write_csv_text(out, e.id)
      out.write_char(',')
      write_csv_text(out, e.clock)
      out.write_string(
        ",\{e.device_time_s},\{e.aligned_time_s},\{e.earliest_s},\{e.latest_s},\{e.worst_error_ms}\n",
      )
      cursor += 1
    }
    Some(out.to_string())
  })
}
