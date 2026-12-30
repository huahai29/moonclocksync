///|
// All columns are resolved by name once. Other sensor columns are skipped.
fn network_columns(
  cols : Map[String, Int32],
  names : Array[String],
  source : String,
) -> Array[Int32] raise ClockError {
  guard !cols.contains("session_id") else {
    raise InvalidInput(source, "Use one continuous clock ID per session")
  }
  names.map(name => {
    guard cols.get(name) is Some(index) else {
      raise InvalidInput(source, "Missing column \{name}")
    }
    index
  })
}

///|
fn read_clock_marks(
  marks_csv : String,
  source~ : String = "marks",
  limit~ : Int32 = 512,
  record_lines? : Array[Int32],
) -> Array[ClockMark] raise ClockError {
  let marks : Array[ClockMark] = []
  let keys = ["clock", "pulse_id", "device_time_s"]
  read_csv_rows(
    single_chunk(marks_csv),
    source,
    keys + ["session_id"],
    cols => network_columns(cols, keys, source),
    (idx, cells, here) => {
      guard marks.length() < limit else {
        raise InvalidInput(here, "Too many marks")
      }
      marks.push({
        clock: cells[idx[0]].trim().to_owned(),
        pulse_id: cells[idx[1]].trim().to_owned(),
        time_s: read_timestamp(cells[idx[2]], here),
      })
    },
    record_lines?,
  )
  marks
}

///|
/// Parse a mark table and its one-based physical start lines. Blank rows and
/// newlines inside quoted fields count, CRLF counts once. At most 2,048
/// observations. Pair uniqueness and clock constraints are checked by sync.
pub fn read_clock_marks_with_lines(
  marks_csv : String,
) -> Array[(ClockMark, Int32)] raise ClockError {
  read_clock_marks_at(marks_csv, source="marks")
}

///|
/// Like read_clock_marks_with_lines, retaining the caller's input name in errors.
pub fn read_clock_marks_at(
  marks_csv : String,
  source~ : String,
) -> Array[(ClockMark, Int32)] raise ClockError {
  let lines : Array[Int32] = []
  let marks = read_clock_marks(
    marks_csv,
    source~,
    limit=2048,
    record_lines=lines,
  )
  Array::makei(marks.length(), i => (marks[i], lines[i]))
}

///|
/// Parse marks and signed delay requests. A session_id column is rejected
/// to prevent accidentally joining a device timeline across a clock reset.
pub fn bound_delays_csv(
  marks_csv : String,
  queries_csv : String,
  max_rate_ppm : Double,
  anchor_error_ms~ : Double = 0.0,
) -> NetworkReport raise ClockError {
  let marks = read_clock_marks(marks_csv)
  let queries : Array[DelayQuery] = []
  let fields = [
    "id", "from_clock", "from_s", "to_clock", "to_s", "min_ms", "max_ms",
  ]
  read_csv_rows(
    single_chunk(queries_csv),
    "queries",
    fields + ["session_id"],
    cols => network_columns(cols, fields, "queries"),
    (idx, cells, here) => {
      guard queries.length() < 128 else {
        raise InvalidInput(here, "Too many queries")
      }
      queries.push({
        id: cells[idx[0]].trim().to_owned(),
        from_clock: cells[idx[1]].trim().to_owned(),
        from_s: read_timestamp(cells[idx[2]], here, field="from_s"),
        to_clock: cells[idx[3]].trim().to_owned(),
        to_s: read_timestamp(cells[idx[4]], here, field="to_s"),
        min_ms: read_timestamp(cells[idx[5]], here, field="min_ms"),
        max_ms: read_timestamp(cells[idx[6]], here, field="max_ms"),
      })
    },
  )
  bound_delays(marks, queries, max_rate_ppm, anchor_error_ms~)
}
