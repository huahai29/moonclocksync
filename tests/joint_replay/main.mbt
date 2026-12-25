///|
// Only file access is delegated to the host.
extern "js" fn read_csv(path : String) -> String =
  #| path => process.getBuiltinModule('node:fs').readFileSync(path, 'utf8')

///|
fn check_window(
  a : Array[@clock.Event],
  b : Array[@clock.Event],
  first : Int32,
) -> Json raise {
  let marks : Array[@clock.ClockMark] = []
  let events : Array[@clock.ClockEvent] = []
  let check : Map[String, Double] = Map([])
  for offset in 0..<256 {
    let i = first + offset
    let id = a[i].pulse_id
    if offset % 3 == 0 {
      marks.push({ clock: "probe00", pulse_id: id, time_s: a[i].time_s, })
      marks.push({ clock: "probe01", pulse_id: id, time_s: b[i].time_s, })
    } else if offset % 3 == 1 {
      events.push({ clock: "probe00", id, time_s: a[i].time_s, })
      check.set(id, b[i].time_s)
    }
  }
  let result = @clock.sync_clocks(
    marks,
    events,
    "probe01",
    100,
    1,
    anchor_error_ms=0.05,
  )
  assert_eq(result.status, Passed)
  assert_eq(result.events.length(), 85)
  let mut largest = 0.0
  let mut bound = 0.0
  let outside = []
  for e in result.events {
    let observed = check[e.id]
    let error_ms = (observed - e.aligned_time_s).abs() * 1000
    largest = largest.max(error_ms)
    bound = bound.max(e.worst_error_ms)
    if observed < e.earliest_s || observed > e.latest_s {
      outside.push(e.id)
    }
    // A held-out reading pair has its own two independent pulse errors.
    assert_true(error_ms <= e.worst_error_ms + 0.1)
    assert_true(error_ms <= 1)
  }
  let expected = if a.length() == 4774 && first == 4096 { ["4308"] } else { [] }
  assert_eq(outside, expected)
  let altered = marks.copy()
  altered[80] = { ..altered[80], time_s: altered[80].time_s + 1, }
  let failed = @clock.sync_clocks(
    altered,
    events,
    "probe01",
    100,
    1,
    anchor_error_ms=0.05,
  )
  assert_eq(failed.reason, "inconsistent_clocks")
  assert_true(failed.events.is_empty())
  assert_true(failed.faults.iter().any(f => f.to_pulse == altered[80].pulse_id))
  {
    "first_id": Json(first + 1),
    "tested": 85,
    "max_observed_ms": Json(largest),
    "max_bound_ms": Json(bound),
    "outside_before_readout_noise": Json(outside),
    "injected_pulse": Json(altered[80].pulse_id),
    "blocked": true,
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
    "reference": "probe01",
    "max_rate_ppm": 100,
    "error_per_mark_ms": 0.05,
    "windows": Json(starts.map(i => check_window(a, b, i))),
  }
}

///|
fn main {
  guard @env.args()[2:] is [folder] else {
    abort("Usage: moon run --target js tests/joint_replay -- IBL_FOLDER")
  }
  println(replay(folder).stringify(indent=2)) catch {
    error => abort("Joint replay failed: \{error}")
  }
}
