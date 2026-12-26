///|
test "reuse exact bands for 100 independent batches across a closed budget" {
  let policy = SyncPolicy::new(
    "R",
    max_rate_ppm=125,
    anchor_error_ms=0.125,
    max_error_ms=0.375,
  )
  let marks = [clock_mark("R", "p", 0), clock_mark("D", "p", 0)]
  let input = marks.copy()
  let snapshot = policy.fit(input)
  input[1] = clock_mark("other", "p", 123)
  input.clear()
  // With a single common pulse at zero the exact half width in ms is
  // twice the marker error plus 0.125 times the distance from the pulse.
  for i in 0..<100 {
    let t = (i % 17 - 8).to_double() / 4
    let events : Array[ClockEvent] = [
      { id: "z", clock: "D", time_s: t, },
      { id: "a", clock: "R", time_s: t, },
    ]
    let result = snapshot.align(events)
    assert_eq(Json(result), Json(policy.align(marks, events)))
    assert_eq(result.events[0].id, "a")
    let row = result.events[1]
    assert_eq(row.aligned_time_s, t)
    assert_eq(row.worst_error_ms, 0.25 + 0.125 * t.abs())
    if t.abs() <= 1 {
      assert_eq(result.status, Passed)
    } else {
      assert_eq(result.status, Insufficient)
      assert_true(fails_clock_error(() => ignore(result.timeline_chunks())))
    }
    result.devices.clear()
    result.repair_candidates.push("changed")
  }
  let outside = snapshot.align([ce("D", adjacent_float(1, true))])
  assert_eq(outside.status, Insufficient)
  for t in [5.0e-324, 1.0, -5.0e-324, -1.0] {
    let result = snapshot.align([ce("D", t)])
    assert_eq(result.status, Passed)
    assert_eq(result.events[0].aligned_time_s, t)
  }
}

///|
test "both snapshot inputs share chunk parsing, relay math and independent timelines" {
  let policy = SyncPolicy::new(
    "R",
    max_error_ms=1.125,
    max_rate_ppm=125,
    anchor_error_ms=0.125,
  )
  let marks = "clock,pulse_id,device_time_s\nR,x,100\nD,x,0\nD,y,4\nB,y,10\n"
  let csv = "id,clock,device_time_s,extra\r\n\"z,1\",B,11,\"a\r\nb\"\r\na,R,105,x"
  let events : Array[ClockEvent] = [
    { id: "z,1", clock: "B", time_s: 11, },
    { id: "a", clock: "R", time_s: 105, },
  ]
  let once = policy.align_chunks(marks, single_chunk(csv))
  let text = collect_csv(once.timeline_chunks())
  for snapshot in [policy.fit(read_clock_marks(marks)), policy.fit_csv(marks)] {
    let original = snapshot.align(events)
    assert_eq(original.events[1].aligned_time_s, 105)
    assert_eq(original.events[1].worst_error_ms, 1.125)
    assert_eq(Json(original), Json(once))
    let saved = original.timeline_chunks()
    for at in 0..<(csv.length() + 1) {
      let batch = snapshot.align_chunks(
        chunk_input([csv[:at].to_owned(), "", csv[at:].to_owned()]),
      )
      assert_eq(Json(batch), Json(once))
      assert_eq(collect_csv(batch.timeline_chunks()), text)
    }
    // Re-enter the same snapshot while the outer batch still owns its IDs.
    let mut step = 0
    let mut nested = None
    let outer = snapshot.align_chunks(() => {
      step += 1
      if step == 1 {
        Some("id,clock,device_time_s\na,R,105\n")
      } else {
        nested = Some(snapshot.align(events))
        None
      }
    })
    assert_eq(outer.events.length(), 1)
    assert_eq(Json(nested.unwrap()), Json(once))
    assert_eq(collect_csv(saved), text)
  }
}

///|
test "snapshot diagnostics stay intact after callers mutate arrays on rejected reports" {
  let policy = SyncPolicy::new("R", max_error_ms=0, max_rate_ppm=0)
  let prefix = "clock,pulse_id,device_time_s\nR,x,0\nR,y,1\nD,x,0\n"
  let csv = "id,clock,device_time_s\na,R,0"
  for
    (extra, reason) in [
      ("D,y,2", "inconsistent_clocks"),
      ("D,y,-1", "clock_discontinuity"),
      ("X,z,1", "disconnected"),
    ] {
    let marks = prefix + extra
    let snapshot = policy.fit_csv(marks)
    let expected = policy.align_chunks(marks, single_chunk(csv))
    assert_eq(expected.reason, reason)
    let events : Array[ClockEvent] = [{ id: "a", clock: "R", time_s: 0, }]
    let first = snapshot.align(events)
    assert_eq(first.status, Insufficient)
    assert_eq(first.events.length(), 0)
    assert_true(fails_clock_error(() => ignore(first.timeline_chunks())))
    if reason == "inconsistent_clocks" {
      assert_true(!first.faults.is_empty() && !first.conflict.is_empty())
      assert_eq(first.repair_candidates, ["D"])
    }
    first.devices.clear()
    first.faults.clear()
    first.conflict.clear()
    first.repair_candidates.push("changed")
    let second = snapshot.align_chunks(single_chunk(csv))
    assert_eq(Json(second), Json(expected))
    second.devices.clear()
    second.faults.clear()
    second.conflict.clear()
    second.repair_candidates.clear()
    // A failed graph still validates every event and the final CSV row.
    assert_true(fails_clock_error(() => ignore(snapshot.align([]))))
    assert_true(
      fails_clock_error(() => ignore(snapshot.align([ce("unknown", 0)]))),
    )
    assert_true(
      fails_clock_error(() => ignore(snapshot.align([ce("R", 0), ce("R", 1)]))),
    )
    assert_true(
      fails_clock_error(() => {
        ignore(snapshot.align_chunks(single_chunk(csv + "\nb,D,")))
      }),
    )
    assert_eq(Json(snapshot.align(events)), Json(expected))
  }
}

///|
test "invalid input fails at fit time and later producer failures do not poison the snapshot" {
  let policy = SyncPolicy::new("R", max_error_ms=0, max_rate_ppm=0)
  let m = clock_mark("R", "x", 0)
  assert_true(fails_clock_error(() => ignore(policy.fit([]))))
  assert_true(fails_clock_error(() => ignore(policy.fit([m, m]))))
  assert_true(
    fails_clock_error(() => ignore(policy.fit_csv("clock,pulse_id\nR,x"))),
  )
  let snapshot = policy.fit([m])
  let part = "id,clock,device_time_s\na,R,0\n"
  let mut started = false
  let propagated = try {
    ignore(
      snapshot.align_chunks(() => {
        if started {
          raise InvalidInput("producer", "interrupted")
        }
        started = true
        Some(part)
      }),
    )
    false
  } catch {
    InvalidInput("producer", "interrupted") => true
    _ => false
  }
  assert_true(propagated)
  assert_true(
    fails_clock_error(() => {
      ignore(snapshot.align_chunks(single_chunk(part + "a,R,1")))
    }),
  )
  let result = snapshot.align_chunks(single_chunk(part))
  assert_eq(result.status, Passed)
  assert_eq(result.events.length(), 1)
}
