///|
// As in ibl_replay, only opening a local CSV uses the host.
extern "js" fn read_csv(path : String) -> String =
  #| path => process.getBuiltinModule('node:fs').readFileSync(path, 'utf8')

///|
// One 256-pair window. Positions 0,3,...,255 are anchors. Neither the
// legitimate query nor the one-period shift uses an anchor timestamp.
fn window(
  a : Array[@clock.Event],
  b : Array[@clock.Event],
  first : Int32,
  shifted : Bool,
) -> Json raise {
  let marks : Array[@clock.ClockMark] = []
  let queries : Array[@clock.DelayQuery] = []
  for offset in 0..<256 {
    let i = first + offset
    if offset % 3 == 0 {
      marks.push({
        clock: "probe00",
        pulse_id: a[i].pulse_id,
        time_s: a[i].time_s,
      })
      marks.push({
        clock: "probe01",
        pulse_id: b[i].pulse_id,
        time_s: b[i].time_s,
      })
    } else if offset % 3 == 1 {
      let j = if shifted { i + 1 } else { i }
      queries.push({
        id: a[i].pulse_id,
        from_clock: "probe00",
        from_s: a[i].time_s,
        to_clock: "probe01",
        to_s: b[j].time_s,
        min_ms: -1,
        max_ms: 1,
      })
    }
  }
  let result = @clock.bound_delays(
    marks[:],
    queries[:],
    50.0,
    anchor_error_ms=0.05,
  )
  assert_eq(result.clocks, 2)
  assert_eq(result.observations, 172)
  assert_eq(result.delays.length(), 85)
  assert_true(result.conflict_cycle.is_empty())
  let mut passed = 0
  let mut exceeded = 0
  let mut insufficient = 0
  let excludes_zero = []
  let exceptions : Array[Json] = []
  let mut smallest = result.delays[0].lower_ms.unwrap()
  let mut largest = result.delays[0].upper_ms.unwrap()
  for at, d in result.delays.iter2() {
    assert_eq(d.query.id, queries[at].id)
    let lo = d.lower_ms.unwrap()
    let hi = d.upper_ms.unwrap()
    assert_true(lo <= hi)
    smallest = smallest.min(lo)
    largest = largest.max(hi)
    if lo > 0 || hi < 0 {
      excludes_zero.push(d.query.id)
      if !shifted {
        exceptions.push({
          "pulse_id": Json(d.query.id),
          "lower_ms": Json(lo),
          "upper_ms": Json(hi),
        })
      }
    }
    match d.status {
      Passed => passed += 1
      Exceeded => exceeded += 1
      Insufficient => insufficient += 1
    }
  }
  if shifted {
    assert_eq(exceeded, 85)
    assert_true(smallest > 999.71)
  } else {
    // Keep the previously identified late-recording counterexample visible.
    let expected = if a.length() == 4774 && first == 4096 {
      ["4308"]
    } else {
      []
    }
    assert_eq(excludes_zero, expected)
    assert_eq(passed, 85)
    assert_true(smallest >= -1 && largest <= 1)
  }
  {
    "first_id": Json(first + 1),
    "last_id": Json(first + 256),
    "passed": Json(passed),
    "exceeded": Json(exceeded),
    "insufficient": Json(insufficient),
    "min_lower_ms": Json(smallest),
    "max_upper_ms": Json(largest),
    "excludes_zero": Json(excludes_zero.length()),
    "unshifted_exceptions": Json(exceptions),
  }
}

///|
fn replay(folder : String) -> Json raise {
  let a = @clock.read_log(read_csv("\{folder}/probe00.csv"))
  let b = @clock.read_log(read_csv("\{folder}/probe01.csv"))
  let n = a.length()
  assert_true(n == 4774 || n == 4648)
  assert_eq(b.length(), n)
  for i in 0..<n {
    assert_eq(a[i].pulse_id, (i + 1).to_string())
    assert_eq(a[i].pulse_id, b[i].pulse_id)
    if i > 0 {
      assert_true(a[i].time_s > a[i - 1].time_s)
      assert_true(b[i].time_s > b[i - 1].time_s)
    }
  }
  let starts = [0, 2048, 4096]
  {
    "generator": @clock.provenance_json(),
    "pulse_pairs": Json(n),
    "clocks": 2,
    "rate_per_clock_ppm": 50,
    "error_per_mark_ms": 0.05,
    "limits_ms": [-1, 1],
    "matched": Json(starts.map(i => window(a, b, i, false))),
    "shifted_one_period": Json(starts.map(i => window(a, b, i, true))),
  }
}

///|
fn main {
  guard @env.args()[2:] is [folder] else {
    abort("Usage: moon run --target js tests/network_replay -- IBL_FOLDER")
  }
  println(replay(folder).stringify(indent=2)) catch {
    error => abort("Network replay failed: \{error}")
  }
}
