///|
// Inputs are raw local rising edges. The middle device observes both
// training phases. No event from the other two phases enters the graph.
extern "js" fn read_csv(path : String) -> String =
  #| path => process.getBuiltinModule('node:fs').readFileSync(path, 'utf8')

///|
fn replay(folder : String) -> Json raise {
  let ni = @clock.read_log(read_csv("\{folder}/nidq.csv"))
  let a = @clock.read_log(read_csv("\{folder}/probe00.csv"))
  let b = @clock.read_log(read_csv("\{folder}/probe01.csv"))
  let n = ni.length()
  assert_true(n == 4774 || n == 4648)
  assert_eq(a.length(), n)
  assert_eq(b.length(), n)
  // Check the pairing assumption before considering any algorithm output.
  for i in 0..<n {
    for series in [ni, a, b] {
      assert_eq(series[i].pulse_id, (i + 1).to_string())
      assert_true((series[i].time_s - ni[i].time_s).abs() < 0.1)
      if i > 0 {
        let gap = series[i].time_s - series[i - 1].time_s
        assert_true(gap > 0.98 && gap < 1.02)
      }
    }
  }
  let policy = @clock.SyncPolicy::new(
    "NI",
    max_rate_ppm=100,
    max_error_ms=1,
    anchor_error_ms=0.05,
  )
  let mut tested = 0
  let mut shifted = 0
  let mut windows = 0
  let mut peak = 0.0
  let mut largest = 0.0
  let mut peak_id = ""
  let outside = []
  for first = 0; first < n; first = first + 256 {
    let marks : Array[@clock.ClockMark] = []
    let events : Array[@clock.ClockEvent] = []
    let indices = []
    for i in first..<(first + 256).min(n) {
      let id = ni[i].pulse_id
      if i % 4 < 2 {
        marks.push({ clock: "A", pulse_id: id, time_s: a[i].time_s, })
        if i % 4 == 0 {
          marks.push({ clock: "NI", pulse_id: id, time_s: ni[i].time_s, })
        } else {
          marks.push({ clock: "B", pulse_id: id, time_s: b[i].time_s, })
        }
      } else {
        events.push({ clock: "B", id, time_s: b[i].time_s, })
        indices.push(i)
      }
    }
    let report = policy.align(marks, events)
    assert_eq(report.status, Passed)
    assert_eq(report.devices[2].diagnosis, "relay")
    assert_eq(report.devices[2].shared_with_reference, 0)
    assert_eq(report.events.length(), indices.length())
    for j, e in report.events.iter2() {
      let i = indices[j]
      let t = ni[i].time_s
      assert_eq(e.id, ni[i].pulse_id)
      let err = (e.aligned_time_s - t).abs() * 1000
      if err > peak {
        peak = err
        peak_id = e.id
      }
      largest = largest.max(e.worst_error_ms)
      if t < e.earliest_s || t > e.latest_s {
        outside.push(e.id)
      }
      assert_true(err <= e.worst_error_ms + 0.1 && err <= 1)
      tested += 1
      // Shift only within the withheld pair. Both endpoints stay unseen.
      let other = if i % 4 == 2 { i + 1 } else { i - 1 }
      assert_true((e.aligned_time_s - ni[other].time_s).abs() * 1000 > 1)
      shifted += 1
    }
    // A full second error on the bridge must prevent any export.
    let bad = marks.copy()
    bad[4] = { ..bad[4], time_s: bad[4].time_s + 1, }
    let first_failure = policy.align(bad, events)
    assert_eq(
      first_failure.reason,
      if bad[4].time_s >= bad[6].time_s {
        "clock_discontinuity"
      } else {
        "inconsistent_clocks"
      },
    )
    assert_eq(first_failure.events.length(), 0)
    // Also corrupt a bridge-only mark followed by a three-second gap.
    bad[4] = marks[4]
    bad[6] = { ..bad[6], time_s: bad[6].time_s + 1, }
    let denied = policy.align(bad, events)
    assert_eq(denied.reason, "inconsistent_clocks")
    assert_eq(denied.events.length(), 0)
    windows += 1
  }
  assert_eq(tested, n / 4 * 2)
  assert_true(outside.is_empty())
  {
    "generator": @clock.provenance_json(),
    "pulses_per_clock": Json(n),
    "clocks": 3,
    "reference": "nidq",
    "relay": "probe00",
    "event_clock": "probe01",
    "rate_ppm": 100,
    "jitter_ms": 0.05,
    "budget_ms": 1,
    "withheld": Json(tested),
    "outside_before_readout_noise": Json(outside),
    "max_observed_ms": Json(peak),
    "peak_id": Json(peak_id),
    "max_bound_ms": Json(largest),
    "shifted_outside_budget": Json(shifted),
    "windows": Json(windows),
    "bridge_faults_blocked": Json(2 * windows),
  }
}

///|
fn main {
  guard @env.args()[2:] is [folder] else {
    abort("Expected an IBL fixture directory")
  }
  println(replay(folder).stringify(indent=2)) catch {
    e => abort("Relay replay failed: \{e}")
  }
}
