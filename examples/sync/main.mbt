///|
fn example() -> Json raise {
  let marks : Array[@clock.ClockMark] = [
    { clock: "PLC", pulse_id: "p", time_s: 100, },
    { clock: "DAQ", pulse_id: "p", time_s: 0, },
    { clock: "DAQ", pulse_id: "q", time_s: 2, },
    { clock: "Camera", pulse_id: "q", time_s: 50, },
  ]
  let result = @clock.sync_clocks(
    marks,
    [
      { id: "frame", clock: "Camera", time_s: 55, },
      { id: "start", clock: "PLC", time_s: 100, },
    ],
    "PLC",
    50,
    1,
    anchor_error_ms=0.05,
  )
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
