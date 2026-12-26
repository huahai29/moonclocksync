///|
// A reproducible one-reading fault. Keep the executable independent from
// the caller's files; tests/demo-check.mjs checks all three CSV fixtures.
let demo_marks : String =
  #|clock,pulse_id,device_time_s
  #|PLC,p1,100
  #|PLC,p2,110
  #|PLC,p3,120
  #|DAQ,p1,0
  #|DAQ,q1,2
  #|DAQ,p2,10
  #|DAQ,q2,12
  #|DAQ,p3,20
  #|DAQ,q3,22
  #|Camera,q1,50
  #|Camera,q2,60
  #|Camera,q3,70

///|
let demo_events : String =
  #|id,clock,device_time_s
  #|frame,Camera,55
  #|sample,DAQ,6.5
  #|start,PLC,100
  #|stop,PLC,120

///|
priv struct DemoResult {
  before : @clock.JointReport
  after : @clock.JointReport
  marked : Array[(@clock.ClockMark, Int32)]
  original : @clock.ClockMark
  verified : @clock.ClockMark
  line : Int32
  frame : @clock.JointEvent
}

///|
fn demo_result() -> DemoResult raise @clock.ClockError {
  fn compute(marks : String) -> @clock.JointReport raise @clock.ClockError {
    @clock.sync_clocks_csv(
      marks,
      demo_events,
      "PLC",
      50,
      1,
      anchor_error_ms=0.05,
    )
  }
  let fault = demo_marks.replace_all(old="DAQ,p3,20", new="DAQ,p3,20.02")
  let marked = @clock.read_clock_marks_with_lines(fault)
  let control = @clock.read_clock_marks_with_lines(demo_marks)
  let before = compute(fault)
  let after = compute(demo_marks)
  let changes = []
  for i, (original, line) in marked.iter2() {
    let (verified, _) = control[i]
    if original.time_s != verified.time_s {
      changes.push((original, verified, line))
    }
  }
  guard changes is [(original, verified, line)] &&
    original.clock == verified.clock &&
    original.pulse_id == verified.pulse_id &&
    before.reason == "inconsistent_clocks" &&
    before.status == Insufficient &&
    before.events.is_empty() &&
    !before.conflict.is_empty() &&
    before.repair_candidates.contains(original.clock) &&
    after.status == Passed &&
    after.events.length() == 4 &&
    after.events.iter().filter(e => e.id == "frame").next() is Some(frame) else {
    raise @clock.CalibrationError(
      "Unexpected demo result; check the built-in fixture and engine",
    )
  }
  { before, after, marked, original, verified, line, frame, }
}

///|
let demo_flags : String = " --max-rate-ppm 50 --anchor-error-ms 0.05 --max-error-ms 1"

///|
let demo_before_command : String = "moon run --target js cmd/main -- sync PLC examples/sync-demo-fault.csv examples/sync-events.csv" +
  demo_flags

///|
let demo_export_command : String = "moon run --target js cmd/main -- sync PLC examples/sync-marks.csv examples/sync-events.csv demo-timeline.csv" +
  demo_flags +
  " --receipt --report-out demo-receipt.json"

///|
let demo_verify_command : String = "moon run --target js cmd/main -- verify-receipt demo-receipt.json demo-timeline.csv"

///|
fn demo_json(d : DemoResult) -> Json {
  {
    "fixture": "synthetic_relay",
    "change": {
      "line": Json(d.line),
      "clock": Json(d.original.clock),
      "pulse_id": Json(d.original.pulse_id),
      "original_s": Json(d.original.time_s),
      "control_s": Json(d.verified.time_s),
    },
    "before": Json(d.before),
    "after": Json(d.after),
    "commands": {
      "reproduce": Json(demo_before_command),
      "export": Json(demo_export_command),
      "verify": Json(demo_verify_command),
    },
  }
}
