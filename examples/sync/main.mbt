///|
fn example() -> Json raise {
  let marks : Array[@clock.ClockMark] = [
    { clock: "PLC", pulse_id: "p", time_s: 100, },
    { clock: "DAQ", pulse_id: "p", time_s: 0, },
    { clock: "DAQ", pulse_id: "q", time_s: 2, },
    { clock: "Camera", pulse_id: "q", time_s: 50, },
  ]
  let policy = @clock.SyncPolicy::new(
    "PLC",
    max_rate_ppm=50,
    max_error_ms=1,
    anchor_error_ms=0.05,
  )
  let result = policy.align(marks, [
    { id: "frame", clock: "Camera", time_s: 55, },
    { id: "start", clock: "PLC", time_s: 100, },
  ])
  assert_eq(result.status, Passed)
  assert_eq(result.events[1].aligned_time_s, 107)
  assert_eq(result.events[1].worst_error_ms, 0.55)
  { "version": Json(@clock.version()), "sync": Json(result) }
}

///|
fn main {
  println(example().stringify()) catch {
    e => abort("Sync example failed: \{e}")
  }
}
