///|
// Test-only capture for inspecting exported timelines.
fn parse_csv(input : String, source : String) -> Array[CsvRow] raise ClockError {
  let rows = []
  scan_csv(single_chunk(input), source, [], row => rows.push(row))
  rows
}

///|
fn chunk_input(parts : Array[String]) -> () -> String? raise ClockError {
  let it = parts.iter()
  () => it.next()
}

///|
test "every CSV split including empty chunks, BOM, CRLF, escaped quotes and multiline text" {
  let csv = "\u{FEFF}\r\nunused,event,device_time_s,pulse_id\r\n\"bad,\"\"data\"\"\",\"A,\"\"采集\"\"\r\nB\",1e-2,\r\nx,,2,p"
  let check = (events : Array[Event]) => {
    assert_eq(events.length(), 2)
    assert_eq(events[0].label, "A,\"采集\"\nB")
    assert_eq(events[0].time_s, 0.01)
    assert_eq(events[1].pulse_id, "p")
  }
  for n in 0..<(csv.length() + 1) {
    check(
      read_log_chunks(
        chunk_input(["", csv[:n].to_owned(), "", csv[n:].to_owned(), ""]),
      ),
    )
  }
  check(
    read_log_chunks(chunk_input(csv.iter().map(c => c.to_string()).collect())),
  )
  let simple = read_log_chunks(
    chunk_input(["event,device_time_s\r", "\n🌕,", "123.25"]),
    require_pulse_id=false,
  )
  assert_eq(simple[0].label, "🌕")
  assert_eq(simple[0].time_s, 123.25)
}

///|
test "CSV errors retain source lines across chunks and never consume later records" {
  let mut calls = 0
  let message = try {
    ignore(
      read_log_chunks(
        () => {
          calls += 1
          match calls {
            1 => Some("pulse_id,event,device_time_s\r")
            2 => Some("\np,\"line one\r")
            3 => Some("\nline two\",1\r\np,,2\n")
            _ => raise InvalidInput("unexpected", "read past the duplicate")
          }
        },
        source="clock",
      ),
    )
    ""
  } catch {
    InvalidInput(here, _) => here
    other => raise other
  }
  assert_eq(message, "clock line 4")
  assert_eq(calls, 3)
  for
    parts in [
      ["pulse_id,device_time_s\n", "\"x", "\"!\",1"],
      ["pulse_id,device_time_s\n", "\"bad", ""],
      ["pulse_id,device_time_s", "", ",ignored\nx,1,\"z", "\"tail"],
      ["pulse_id,device_time_s,ignored,", "ignored\nx,1,,2"],
      ["pulse_id,device_time_s", "", ",a\nx,1"],
      ["pulse_id,device_time_s\n", "x,1e", "-900"],
      ["device_time_s,", "pulse_id\n", "x,2"],
      ["", "", ""],
    ] {
    assert_true(
      fails_clock_error(() => ignore(read_log_chunks(chunk_input(parts)))),
    )
  }
  let empty = read_log_chunks(chunk_input(["pulse_id,device_time_s"]))
  assert_true(empty.is_empty())
  let stopped = try {
    let mut start = true
    ignore(
      read_log_chunks(() => {
        if start {
          start = false
          Some("pulse_id,device_time_s\na,1\n")
        } else {
          raise InvalidInput("reader", "truncated")
        }
      }),
    )
    false
  } catch {
    InvalidInput("reader", "truncated") => true
    _ => false
  }
  assert_true(stopped)
}

///|
test "CSV hard limits apply to the sum of chunks, including ignored text" {
  let prefix = "ignored,pulse_id,device_time_s\n"
  let tail = ",id,1"
  let padding = String::make(8388608 - prefix.length() - tail.length(), 'x')
  assert_eq(read_log_chunks(chunk_input([prefix, padding, tail])).length(), 1)
  assert_true(
    fails_clock_error(() => {
      ignore(read_log_chunks(chunk_input([prefix, padding, tail, "\n"])))
    }),
  )
  let rows = "1\n".repeat(50000)
  assert_true(
    fails_clock_error(() => {
      ignore(
        scan_csv(chunk_input(["header\n", rows, rows, "2"]), "limit", [], _ => {
          ()
        }),
      )
    }),
  )
}

///|
test "edge and session invariants span all chunks" {
  let edge = read_edge_log_chunks(
    chunk_input([
      "kind,device_time_s,event\npu", "lse,0,\nevent,0.5,\"s", "ample\"\npulse,1,",
    ]),
  )
  assert_eq(edge.pulse_times, [0.0, 1.0])
  assert_eq(edge.records[1].label, "sample")
  assert_true(
    fails_clock_error(() => {
      ignore(read_edge_log_chunks(chunk_input(["device_time_s\n1\n", "1"])))
    }),
  )
  let anchors = read_pulse_anchors_chunks(
    chunk_input(["reference_pulse,devi", "ce_pulse\r\n1,", "2\n3,4"]),
  )
  assert_eq(anchors[0].device_pulse, 2)
  assert_eq(anchors[1].reference_pulse, 3)
  let head = "session_id,pulse_id,device_time_s\n"
  let entries = ["a,p0,0\nb,p0,0\n", "a,p1,1\nb,p1,1\na,p2,2\n", "b,p2,2"]
  let rows = read_session_log_chunks(chunk_input([head] + entries))
  let (report, chunks) = align_session_chunks(rows, rows)
  assert_eq(report.sessions.length(), 2)
  assert_eq(
    collect_csv(chunks.unwrap()),
    align_sessions(rows, rows).timeline_csv.unwrap(),
  )
  let (invalid, blocked) = align_session_chunks(rows, rows, policy=gap_policy())
  assert_eq(invalid.status, Some(Insufficient))
  assert_true(blocked is None)
  assert_true(
    fails_clock_error(() => {
      ignore(
        read_session_log_chunks(chunk_input([head] + entries + ["\na,p0,4"])),
      )
    }),
  )
}

///|
test "timeline streams are sorted snapshots with complete CSV records and one header" {
  let rows = Array::makei(801, i => {
    let name = if i == 400 { "a\"b,\n🌕".repeat(8000) } else { "event \{i}" }
    Event::new((800 - i).to_double(), label=name)
  })
  let it = timeline_chunks([], rows, audit_identity())
  rows.clear()
  let chunks = it.collect()
  assert_true(chunks.length() >= 4)
  assert_true(it.next() is None)
  let parsed = []
  for part in chunks {
    let records = parse_csv(part, "output")
    for row in records {
      parsed.push(row)
    }
  }
  assert_eq(parsed.length(), 802)
  assert_eq(parsed[0].fields[0], "aligned_time_s")
  assert_eq(parsed[1].fields[4], "event 800")
  assert_eq(parsed[401].fields[4], "a\"b,\n🌕".repeat(8000))
  assert_eq(parsed[801].fields[4], "event 0")
  let empty = timeline_chunks([], [], audit_identity())
  assert_eq(
    empty.next(),
    Some("aligned_time_s,source,device_time_s,pulse_id,event\n"),
  )
  assert_true(empty.next() is None)
  let model = { ..audit_identity(), rate: 2.0, }
  let invalid = Array::makei(300, i => measure(i.to_double()))
  invalid.push(measure(1.0e308))
  assert_true(
    fails_clock_error(() => ignore(timeline_chunks([], invalid, model))),
  )
}
