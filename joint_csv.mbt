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
  let policy = SyncPolicy::new(
    reference,
    max_rate_ppm~,
    max_error_ms~,
    anchor_error_ms~,
  )
  policy.read_events(marks_csv, single_chunk(events_csv), large=false)
}

///|
/// Read the event stream once. The returned sorted timeline and the
/// uniqueness index use O(events) space. None denotes end of input.
pub fn SyncPolicy::align_chunks(
  self : SyncPolicy,
  marks_csv : String,
  next : () -> String? raise ClockError,
) -> JointReport raise ClockError {
  self.read_events(marks_csv, next, large=true)
}

///|
fn SyncPolicy::read_events(
  self : SyncPolicy,
  marks_csv : String,
  next : () -> String? raise ClockError,
  large~ : Bool,
) -> JointReport raise ClockError {
  self.prepare_csv(marks_csv, large~).collect_csv(next, large~)
}

///|
fn SyncPolicy::prepare_csv(
  self : SyncPolicy,
  marks_csv : String,
  large~ : Bool,
) -> SyncSnapshot raise ClockError {
  let marks = read_clock_marks(marks_csv, limit=if large { 2048 } else { 512 })
  self.prepare(marks, large~)
}

///|
fn SyncSnapshot::collect_csv(
  self : SyncSnapshot,
  next : () -> String? raise ClockError,
  large~ : Bool,
) -> JointReport raise ClockError {
  let keys = ["id", "clock", "device_time_s"]
  self.collect(
    emit => {
      read_csv_rows(
        next,
        "events",
        keys + ["session_id"],
        cols => network_columns(cols, keys, "events"),
        (idx, cells, here) => {
          let clock = cells[idx[1]].trim().to_owned()
          emit({
            id: cells[idx[0]].trim().to_owned(),
            clock: self.clocks.get(clock).unwrap_or(clock),
            time_s: read_timestamp(cells[idx[2]], here),
          })
        },
        large~,
      )
    },
    large~,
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
