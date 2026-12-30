///|
// A controller and a camera see different pulses. The acquisition unit
// observes both and supplies the missing link between their local clocks.
fn example() -> Json raise {
  let marks : Array[@clock.ClockMark] = [
    { clock: "PLC", pulse_id: "start", time_s: 100, },
    { clock: "DAQ", pulse_id: "start", time_s: 10, },
    { clock: "DAQ", pulse_id: "end", time_s: 11, },
    { clock: "Camera", pulse_id: "end", time_s: 0, },
  ]
  let request : @clock.DelayQuery = {
    id: "trigger",
    from_clock: "PLC",
    from_s: 101,
    to_clock: "Camera",
    to_s: 0.005,
    min_ms: 0,
    max_ms: 10,
  }
  let report = @clock.bound_delays(
    marks[:],
    [request],
    50,
    anchor_error_ms=0.05,
  )
  assert_eq(report.status, Passed)
  assert_eq(report.nodes[0].to_json(), Json(report.nodes[0]))
  let result = report.delays[0]
  let low = result.lower_ms.unwrap()
  let high = result.upper_ms.unwrap()
  assert_true((low - 4.69975).abs() < 1.0e-12)
  assert_true((high - 5.30025).abs() < 1.0e-12)
  { "version": Json(@clock.version()), "delay": Json(result) }
}

///|
fn main {
  println(example().stringify()) catch {
    e => abort("Network example failed: \{e}")
  }
}
