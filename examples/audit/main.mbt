///|
// A minimal consumer of the published public API. No filesystem or Node.js.
fn example() -> Json raise {
  let train = @clock.read_log("pulse_id,device_time_s\nT1,0\nT2,50\nT3,100\n")
  let markers = @clock.read_log("pulse_id,device_time_s\nA,1\nB,2\nC,100.5\n")
  let events = [
    @clock.Event::new(3.0, label="near"),
    @clock.Event::new(51.0, label="gap"),
  ]
  let fit = @clock.calibrate(train, train)
  let policy = {
    ..@clock.AuditPolicy::new(1, independent=true),
    max_rate_ppm: Some(50.0),
  }
  let audited = @clock.audit_events(
    fit.model,
    markers,
    markers,
    events,
    policy,
    training=(train, train),
  )
  let first = audited.explain(1)
  let middle = audited.explain(2)
  assert_eq(first.status, Passed)
  assert_eq(middle.status, Insufficient)
  {
    "version": Json(@clock.version()),
    "near": Json(first.status),
    "gap": Json(middle.status),
    "worst_ms": Json(middle.bounds.unwrap().worst_error_ms),
    "overall": Json(audited.report.status),
  }
}

///|
fn main {
  println(example().stringify()) catch {
    error => abort("Audit example failed: \{error}")
  }
}
