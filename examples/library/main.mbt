///|
fn example() -> Unit raise {
  let reference_csv =
    #|pulse_id,device_time_s,event
    #|p1,12,
    #|p2,22.0005,
    #|p3,32.001,
    #|p4,42.0015,
    #|p5,52.002,
    #|p6,62.0025,
    #|p7,72.003,
    #|p8,82.0035,
    #|p9,92.004,
    #|p10,102.0045,
    #|,43.0,command issued
  let device_csv =
    #|pulse_id,device_time_s,event
    #|p1,0,
    #|p2,10,
    #|p3,20,
    #|p4,30,
    #|p5,40,
    #|p6,50,
    #|p7,60,
    #|p8,70,
    #|p9,80,
    #|p10,90,
    #|,31.07,"current rose, phase A"
  let reference = @clock.read_log(reference_csv, source="reference.csv")
  let device = @clock.read_log(device_csv, source="device.csv")
  let calibration = @clock.calibrate_auto(reference, device)
  let aligned = calibration.model.apply(31.07)
  let round_trip = calibration.model.invert(aligned)
  let check = @clock.check_model(
    calibration.model,
    [@clock.Event::new(47.00475, pulse_id="v4")],
    [@clock.Event::new(35.0, pulse_id="v4")],
    max_error_ms=1.0,
  )
  let timeline = @clock.timeline_csv(reference, device, calibration.model)
  println("MoonClockSync \{@clock.version()}")
  println("drift_ppm=\{calibration.drift_ppm}")
  println("aligned_s=\{aligned}")
  println("round_trip_s=\{round_trip}")
  println(
    "worst_pulse=\{check.worst_pulse.pulse_id} signed_error_ms=\{check.worst_pulse.signed_error_ms}",
  )
  println("timeline_chars=\{timeline.length()}")
  assert_true((calibration.drift_ppm - 50.0).abs() < 1.0e-8)
  assert_true((aligned - 43.0715535).abs() < 1.0e-12)
  assert_true((round_trip - 31.07).abs() < 1.0e-12)
  assert_eq(check.passed, Some(false))
  assert_eq(check.worst_pulse.pulse_id, "v4")
  assert_true(!timeline.is_empty())
}

///|
fn main {
  example() catch {
    e => abort("Library example failed: \{e}")
  }
}
