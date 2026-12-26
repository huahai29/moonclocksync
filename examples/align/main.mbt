///|
// Synthetic training and independent check pulses share a 12 s offset.
fn example() -> Json raise {
  let reference = @clock.read_log("pulse_id,device_time_s\na,12\nb,22\nc,32")
  let device = @clock.read_log(
    "pulse_id,device_time_s,event\na,0,\n,5,frame\nb,10,\nc,20,",
  )
  let checks = (
    @clock.read_log("pulse_id,device_time_s\nu,13\nv,21\nw,31"),
    @clock.read_log("pulse_id,device_time_s\nu,1\nv,9\nw,19"),
  )
  let policy = {
    ..@clock.AuditPolicy::new(0.25, independent=true),
    max_rate_ppm: Some(50.0),
  }
  let result = @clock.align_logs(reference, device, policy~, evidence=checks)
  let audit = result.audit.unwrap()
  assert_eq(audit.status, Passed)
  let csv = StringBuilder()
  for chunk in result.timeline.unwrap() {
    csv.write_string(chunk)
  }
  assert_true(csv.to_string().contains("17,device,5,,frame\n"))
  let tighter = @clock.align_logs(
    reference,
    device,
    policy={ ..policy, max_error_ms: 0.125, },
    evidence=checks,
  )
  assert_eq(tighter.audit.unwrap().status, Insufficient)
  assert_true(tighter.timeline is None)
  {
    "version": Json(@clock.version()),
    "aligned_s": Json(result.calibration.model.apply(5)),
    "worst_error_ms": Json(
      audit.events.worst.unwrap().bounds.unwrap().worst_error_ms,
    ),
    "status": Json(audit.status),
    "tighter_status": Json(tighter.audit.unwrap().status),
    "tighter_blocked": Json(tighter.timeline is None),
  }
}

///|
fn main {
  println(example().stringify()) catch {
    e => abort("Single-device alignment failed: \{e}")
  }
}
