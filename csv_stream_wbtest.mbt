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

///|
test "large sync bounds trim only real padding and stop consuming invalid input" {
  let prefix = "clock,ignored,id,device_time_s\nA,99,"
  let padding = " \t".repeat(6000)
  let exact = "🌕".repeat(64)
  let marks = "clock,pulse_id,device_time_s\nA,p1,0\nA,p2,1\n"
  let policy = SyncPolicy::new("A", max_rate_ppm=5, max_error_ms=1)
  let parts = [
    prefix, " ", padding, exact, padding, " \t", ",", padding, "0.5", padding, "\n",
  ]
  let report = policy.align_chunks(marks, chunk_input(parts))
  assert_eq(report.events[0].id, exact)
  assert_eq(report.events[0].aligned_time_s, 0.5)
  for
    partial in [
      prefix + "🌕".repeat(65),
      prefix + "a" + padding + "b",
      prefix + "ok,1" + "0".repeat(4096),
    ] {
    let mut calls = 0
    let failed = try {
      ignore(
        policy.align_chunks(marks, () => {
          calls += 1
          if calls == 1 {
            Some(partial)
          } else {
            raise InvalidInput("unexpected", "late read")
          }
        }),
      )
      false
    } catch {
      InvalidInput("events line 2", _) => true
      _ => false
    }
    assert_true(failed)
    assert_eq(calls, 1)
  }
  // Whitespace can cross a chunk boundary and only later prove internal.
  assert_true(
    fails_clock_error(() => {
      ignore(
        policy.align_chunks(marks, chunk_input([prefix + "a", padding, "b,1"])),
      )
    }),
  )
}

///|
test "dense escaped fields preserve Unicode and embedded BOM across many flushes" {
  let label = "\u{FEFF}b🌕\"".repeat(1800) + "a".repeat(9000) + "尾\r\n\"\""
  let out = StringBuilder()
  write_csv_text(out, label)
  let escaped = out.to_string()
  let source = "device_time_s,event\n1," + escaped
  let expected = label.replace_all(old="\r\n", new="\n")
  let events = read_log_chunks(
    chunk_input(["device_time_s,event\n1,", escaped]),
    require_pulse_id=false,
  )
  assert_eq(events[0].label, expected)
  let pieces = source.iter().map(c => c.to_string())
  let split = read_log_chunks(() => pieces.next(), require_pulse_id=false)
  assert_eq(split[0].label, expected)
  assert_eq(parse_csv(source, "identity")[1].fields[1], label)
}

///|
test "every backend reads its exported binary64 times including subnormal values and signed zero" {
  let values = [
    0UL, 0x8000000000000000UL, 1UL, 0x8000000000000001UL, 0x0010000000000000UL, 0x7fefffffffffffffUL,
    0xffefffffffffffffUL, 0x3fefffffffffffffUL, 0x3ff0000000000001UL,
  ]
  let mut bits = 0x7b398a67615406ecUL
  for _ in 0..<8192 {
    bits = bits ^ (bits << 13)
    bits = bits ^ (bits >> 7)
    bits = bits ^ (bits << 17)
    if bits.reinterpret_as_double().is_finite() {
      values.push(bits)
    }
  }
  let negative = values[1].reinterpret_as_double()
  assert_eq(negative.compare(0.0), 0)
  assert_eq(0.0.compare(negative), 0)
  assert_eq(negative.to_string(), "0")
  let rows = values.map(bits => {
    Event::new(bits.reinterpret_as_double(), label=bits.to_string())
  })
  let csv = timeline_csv(rows, [], audit_identity())
  let returned = read_log(csv)
  assert_eq(returned.length(), rows.length())
  for row in returned {
    // The label carries the original unsigned bit pattern through sorting.
    let expected = @string.parse_uint64(row.label[:], radix=10)
    assert_eq(
      row.time_s.reinterpret_as_uint64(),
      if expected == 0x8000000000000000UL {
        0UL
      } else {
        expected
      },
    )
  }
}

///|
test "duplicate header diagnostics identify the column without copying huge cells" {
  for name in ["abc", "a\nb", "🌕".repeat(65)] {
    let input = "device_time_s,pulse_id,\"\{name}\",\"\{name}\"\n1,a,b,c"
    let issue = try {
      ignore(read_log(input))
      ""
    } catch {
      InvalidInput(_, msg) => msg
      _ => ""
    }
    let prefix = "Empty or duplicate CSV header at column 4"
    assert_eq(
      issue,
      if name.length() <= 128 {
        prefix + " " + Json(name).stringify()
      } else {
        prefix
      },
    )
    assert_false(issue.contains("\n"))
  }
}
