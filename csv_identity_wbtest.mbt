///|
test "CR, LF and CRLF in pulse IDs stay distinct across every chunk split" {
  let input = "unused, pulse_id ,device_time_s, event \r\n\"u\r\nv\",\"p\r\nq\",1,\"x\r\ny\"\r\n,\"p\nq\",2,\"x\ry\"\r,\"p\rq\",3,\"x\ny\""
  for n in 0..<(input.length() + 1) {
    let log = read_log_chunks(
      chunk_input([input[:n].to_owned(), "", input[n:].to_owned()]),
    )
    assert_eq(log.map(e => e.pulse_id), ["p\r\nq", "p\nq", "p\rq"])
    assert_eq(log.map(e => e.label), ["x\ny", "x\ny", "x\ny"])
  }
  let sessions = read_session_log_chunks(
    chunk_input([
      "session_id,device_time_s,pulse_id\n\"s\r", "\na\",1,p\n\"s\na\",2,p",
    ]),
  )
  assert_eq(sessions.events("s\r\na")[0].time_s, 1.0)
  assert_eq(sessions.events("s\na")[0].time_s, 2.0)
}

///|
test "CSV clock links require the same pulse ID and retain physical lines" {
  let marks = "clock,pulse_id,device_time_s\r\nA,\"p\nq\",100\r\nB,\"p\r\nq\",0\r\nC,\"p\rq\",0\nD,last,4"
  let events = "id,clock,device_time_s\ne,B,7\n"
  let rows = read_clock_marks_with_lines(marks)
  assert_eq(rows.map(row => row.1), [2, 4, 6, 8])
  assert_eq(rows.map(row => row.0.pulse_id), ["p\nq", "p\r\nq", "p\rq", "last"])
  let pair = "clock,pulse_id,device_time_s\nA,\"p\nq\",100\nB,\"p\r\nq\",0"
  let policy = SyncPolicy::new("A", max_rate_ppm=0, max_error_ms=0)
  let direct = policy.align(
    [
      { clock: "A", pulse_id: "p\nq", time_s: 100, },
      { clock: "B", pulse_id: "p\r\nq", time_s: 0, },
    ],
    [{ id: "e", clock: "B", time_s: 7, }],
  )
  assert_eq(direct.reason, "disconnected")
  assert_eq(sync_clocks_csv(pair, events, "A", 0, 0).reason, direct.reason)
  assert_eq(
    policy.align_chunks(pair, chunk_input([events])).reason,
    direct.reason,
  )
  let queries = "id,from_clock,from_s,to_clock,to_s,min_ms,max_ms\nq,A,107,B,7,-1,1"
  assert_eq(bound_delays_csv(pair, queries, 0).delays[0].reason, "disconnected")
  let clocks = "clock,pulse_id,device_time_s\n\"a\nb\",p,100\n\"a\r\nb\",p,0"
  let ask = "id,from_clock,from_s,to_clock,to_s,min_ms,max_ms\nq,\"a\nb\",107,\"a\r\nb\",7,-1,1"
  assert_eq(bound_delays_csv(clocks, ask, 0).delays[0].status, Passed)
  let matched = "clock,pulse_id,device_time_s\nA,\"p\r\nq\",100\nB,\"p\r\nq\",0"
  let good = policy.align_chunks(
    matched,
    chunk_input(["id,clock,device_time_s\n\"x\r", "\ny\",B,7\n\"x\ny\",B,8"]),
  )
  assert_eq(good.reason, "within_budget")
  assert_eq(good.events.map(e => e.id), ["x\r\ny", "x\ny"])
  assert_eq(good.events.map(e => e.aligned_time_s), [107.0, 108.0])
}

///|
test "overlong numeric tokens cannot cancel a truncated exponent in CSV or JSON" {
  for
    token in [
      "0." + String::make(65535, '0') + "1e655360",
      "1" + String::make(65536, '0') + "e-655360",
      "0." + String::make(4095, '0'),
    ] {
    assert_true(
      fails_clock_error(() => ignore(read_edge_log("device_time_s\n\{token}"))),
    )
    let split = token.length() - 1
    let parts = [
      "pulse_id,device_time_s\np,",
      token[:split].to_owned(),
      "",
      token[split:].to_owned(),
    ]
    assert_true(
      fails_clock_error(() => ignore(read_log_chunks(chunk_input(parts)))),
    )
    let json = @json.parse(token[:], preserve_number_repr=true)
    assert_true(
      fails_clock_error(() => {
        ignore(read_calibration_options({ "auto_min_p95_ms": json }))
      }),
    )
  }
  let valid = "0." + String::make(4088, '0') + "1e4089"
  assert_eq(valid.length(), 4096)
  assert_eq(read_timestamp(" \{valid} ", "time_s"), 1.0)
  assert_eq(
    numeric_json(@json.parse(valid[:], preserve_number_repr=true), "value"),
    1.0,
  )
}
