///|
test "named policy handles all CSV chunk splits and keeps the original tie order by ID" {
  let policy = SyncPolicy::new(
    "A",
    max_error_ms=1,
    max_rate_ppm=125,
    anchor_error_ms=0.125,
  )
  let m = "clock,pulse_id,device_time_s\nA,x,8\nB,x,8\nB,y,10\nA,y,10\n"
  let csv = "id,clock,device_time_s,ignored\r\n\"b,1\",B,9,\"a\r\nb\"\r\na,A,9,x\r\nz,B,8.5,y"
  let expected = sync_clocks_csv(m, csv, "A", 125, 1, anchor_error_ms=0.125)
  assert_eq(expected.events[1].id, "a")
  let text = collect_csv(expected.timeline_chunks())
  for at in 0..<(csv.length() + 1) {
    let result = policy.align_chunks(
      m,
      chunk_input([csv[:at].to_owned(), "", csv[at:].to_owned()]),
    )
    assert_eq(collect_csv(result.timeline_chunks()), text)
  }
}

///|
test "promote bounds for fine event ticks without changing a coarse event" {
  let policy = SyncPolicy::new("A", max_rate_ppm=0, max_error_ms=0)
  let marks = [
    clock_mark("A", "x", 0),
    clock_mark("B", "x", 0),
    clock_mark("A", "y", 1),
    clock_mark("B", "y", 1),
  ]
  let events : Array[ClockEvent] = [
    { id: "a", clock: "B", time_s: 5.0e-324, },
    { id: "b", clock: "B", time_s: 0.125, },
    { id: "c", clock: "B", time_s: 1, },
  ]
  let report = policy.align(marks, events)
  for i, e in report.events.iter2() {
    assert_eq(e.earliest_s, events[i].time_s)
    assert_eq(e.latest_s, e.earliest_s)
    assert_eq(e.worst_error_ms, 0)
  }
  let more = SyncPolicy::new(
    "A",
    max_rate_ppm=125,
    max_error_ms=0.265625,
    anchor_error_ms=0.125,
  )
  let fine = more.align(marks, [ce("B", 0.125)])
  assert_eq(fine.status, Passed)
  assert_eq(fine.events[0].worst_error_ms, 0.265625)
  assert_eq(
    more.align(marks, [ce("B", adjacent_float(0.125, true))]).status,
    Insufficient,
  )
}

///|
test "legacy and larger policy have independent limits, no partial export" {
  let policy = SyncPolicy::new("0", max_rate_ppm=0, max_error_ms=0)
  let marks = Array::makei(33, i => {
    clock_mark(i.to_string(), "x", i.to_double())
  })
  let e = ce("31", 31)
  assert_eq(policy.align(marks[:32], [e]).events[0].aligned_time_s, 0)
  assert_true(fails_clock_error(() => ignore(policy.align(marks, [e]))))
  assert_true(
    fails_clock_error(() => ignore(sync_clocks(marks[:17], [e], "0", 0, 0))),
  )
  assert_true(fails_clock_error(() => ignore(policy.align(marks[:1], []))))
  assert_true(
    fails_clock_error(() => {
      ignore(SyncPolicy::new(" ", max_rate_ppm=0, max_error_ms=1))
    }),
  )
  let many = Array::makei(2049, i => {
    clock_mark("0", i.to_string(), i.to_double())
  })
  assert_true(fails_clock_error(() => ignore(policy.align(many, [ce("0", 0)]))))
  assert_true(
    fails_clock_error(() => {
      ignore(sync_clocks(many[:513], [ce("0", 0)], "0", 0, 0))
    }),
  )
  let rows = Array::makei(100001, i => {
    ({ id: i.to_string(), clock: "0", time_s: i.to_double(), } : ClockEvent)
  })
  assert_true(
    fails_clock_error(() => ignore(sync_clocks(marks[:1], rows, "0", 0, 0))),
  )
  assert_eq(policy.align(marks[:1], rows).events.length(), 100001)
}

///|
test "chunked batch fails closed on duplicate, broken producer or final record" {
  let policy = SyncPolicy::new("R", max_rate_ppm=50, max_error_ms=0)
  let marks = "clock,pulse_id,device_time_s\nR,p,0\nD,p,0"
  let part = "id,clock,device_time_s\na,D,0\n"
  for rest in ["a,D,1", "b,D,1e-999", "b,D,", "b,X,2", "\""] {
    assert_true(
      fails_clock_error(() => {
        ignore(policy.align_chunks(marks, chunk_input([part, rest])))
      }),
    )
  }
  let failed = policy.align_chunks(marks, chunk_input([part, "b,D,1"]))
  assert_eq(failed.status, Insufficient)
  assert_true(fails_clock_error(() => ignore(failed.timeline_chunks())))
  let mut first = true
  assert_true(
    fails_clock_error(() => {
      ignore(
        policy.align_chunks(marks, () => {
          if first {
            first = false
            Some(part)
          } else {
            raise InvalidInput("producer", "failed")
          }
        }),
      )
    }),
  )
}
