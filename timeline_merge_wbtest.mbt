///|
// The multi-session code path uses the original full sort. Compare the
// complete output and the chunk boundaries on both ordered and shuffled data.
test "ordered timeline merge agrees byte-for-byte with the full sort" {
  let rng = property_rng(0x87654321U)
  for n in [0, 1, 127, 128, 129, 259, 1000] {
    let r = Array::makei(n, i => {
      let label = if i == 225 { "🌕\n\"".repeat(9000) } else { "r,\{i}" }
      Event::new((i / 3).to_double(), label~)
    })
    let d = Array::makei(n + 1, i => {
      Event::new((i / 2 - 1).to_double(), label="d\{i}")
    })
    let model = audit_identity()
    assert_true(project_timeline(r, d, model).0)
    for
      (a, b) in [
        (r, d),
        (d, r),
        (r, []),
        ([], d),
        (rng.shuffle_events(r), d),
        (r, rng.shuffle_events(d)),
      ] {
      let rows = []
      add_timeline(rows, a, b, model, "")
      let expected = encode_timeline(rows, false).collect()
      assert_eq(timeline_chunks(a, b, model).collect(), expected)
    }
  }
}

///|
test "merge freezes the source arrays and orders ties by source then device time" {
  let model = read_clock_model({
    "device_origin_s": 0,
    "reference_origin_s": 1700000000,
    "rate": 1,
    "correction_knots": [
      { "device_time_s": 0, "correction_s": 0 },
      { "device_time_s": 10, "correction_s": -0.001 },
    ],
  })
  let a = Event::new(1.0e-8, label="D1")
  let b = Event::new(2.0e-8, label="D2")
  let c = Event::new(2.0e-8, label="D3")
  let r = audit_points([1.7e9, 1.7e9], prefix="R")
  let d = [a, b, c]
  assert_eq(model.apply(a.time_s), model.apply(b.time_s))
  assert_true(project_timeline(r, d, model).0)
  assert_false(project_timeline(r, [b, a, c], model).0)
  let it = timeline_chunks(r, d, model)
  let sorted = timeline_csv(r, [b, a, c], model)
  // Session export still sorts complete records. An aligned-time tie must
  // preserve local order there as well as in the new index-based merge.
  let full = []
  add_timeline(full, r, [b, a, c], model, "trial")
  let session = parse_csv(collect_csv(encode_timeline(full, true)), "sessions")
  assert_eq(session[3].fields[4], "D1")
  assert_eq(session[4].fields[4], "D2")
  assert_eq(session[5].fields[4], "D3")
  assert_eq(session[3].fields[5], "trial")
  r[0] = measure(-100.0)
  d.clear()
  assert_eq(collect_csv(it), sorted)
  let rows = parse_csv(sorted, "snapshot")
  assert_eq(rows[1].fields[3], "R0")
  assert_eq(rows[2].fields[3], "R1")
  assert_eq(rows[3].fields[4], "D1")
  assert_eq(rows[4].fields[4], "D2")
  assert_eq(rows[5].fields[4], "D3")
}

///|
test "late disorder invalidates the merge before any row can escape" {
  let model = audit_identity()
  let r = Array::makei(400, i => measure(i.to_double()))
  let d = [measure(0.5), measure(1.5)]
  r.push(measure(-1))
  assert_false(project_timeline(r, d, model).0)
  let first = timeline_chunks(r, d, model).next().unwrap()
  assert_true(
    first.contains("\n-1,reference,-1,,sample\n0,reference,0,,sample\n"),
  )
  d.push(measure(0.0 / 0.0))
  assert_true(fails_clock_error(() => ignore(timeline_chunks(r, d, model))))
}

///|
test "descending and shuffled sides preserve record ties and freeze inputs" {
  let model = audit_identity()
  let rng = property_rng(0x2f8b8209U)
  let reverse = Array::makei(515, i => {
    Event::new((515 - i).to_double(), label="t\{i}")
  })
  let ties = Array::makei(515, i => {
    Event::new((257 - i / 2).to_double(), label="t\{i}")
  })
  for a in [reverse, ties, rng.shuffle_events(ties)] {
    for b in [reverse, ties, rng.shuffle_events(ties)] {
      let rows = []
      add_timeline(rows, a, b, model, "")
      let r = a.copy()
      let d = b.copy()
      let iter = timeline_chunks(r, d, model)
      r.clear()
      d.clear()
      assert_eq(iter.collect(), encode_timeline(rows, false).collect())
    }
  }
}
