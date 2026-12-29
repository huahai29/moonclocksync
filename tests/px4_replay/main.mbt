///|
// Host access is limited to reading and checking the pinned fixture.
extern "js" fn read_snapshot(path : String) -> String =
  #| path => {
  #|   const data = process.getBuiltinModule("node:fs").readFileSync(path)
  #|   const hash = process.getBuiltinModule("node:crypto").hash("sha256", data)
  #|   if (hash !== "92dcfa3af2b786ae3eb9cd5c657dbe96f8431fc4dc49aefd1f6aea888eea0458") {
  #|     throw new Error("Expected Nominal PX4 GPS fixture (SHA-256 mismatch)")
  #|   }
  #|   return data.toString("utf8")
  #| }

///|
// This fixture contains only unquoted numeric fields. Preserve original
// acquisition order and subtract the first epoch in integer microseconds.
fn decode(text : String) -> (Array[@clock.Event], Array[@clock.Event]) raise {
  let lines = text.trim_end().split("\n").collect()
  assert_true(lines.length() >= 2)
  let header = lines[0].split(",").collect()
  assert_true(header.length() >= 20)
  assert_eq(header[0], "timestamp")
  assert_eq(header[1], "time_utc_usec")
  assert_eq(header[19], "timestamp_time_relative")
  let reference : Array[@clock.Event] = []
  let device : Array[@clock.Event] = []
  let mut first_boot = 0L
  let mut first_utc = 0L
  for i in 1..<lines.length() {
    let fields = lines[i].split(",").collect()
    assert_eq(fields.length(), header.length())
    let stamp = @string.parse_int64(fields[0])
    let relative = @string.parse_int64(fields[19])
    // Reject invalid raw boot times before adding the signed correction.
    assert_true(
      stamp >= 0L && relative >= -stamp && relative <= @int64.MAX_VALUE - stamp,
    )
    let boot = stamp + relative
    let utc = @string.parse_int64(fields[1])
    assert_true(utc > 0L)
    if i == 1 {
      first_boot = boot
      first_utc = utc
    }
    let d = (boot - first_boot).to_double() / 1.0e6
    let r = (utc - first_utc).to_double() / 1.0e6
    if i > 1 {
      assert_true(d > device[i - 2].time_s && r > reference[i - 2].time_s)
    }
    let id = i.to_string()
    device.push(@clock.Event::new(d, pulse_id=id))
    reference.push(@clock.Event::new(r, pulse_id=id))
  }
  (reference, device)
}

///|
fn replay(text : String) -> Json raise {
  let (reference, device) = decode(text)
  let n = device.length()
  assert_eq(n, 592)
  let cut = n * 4 / 5
  let tr = reference[:cut].to_owned()
  let td = device[:cut].to_owned()
  let vr = reference[cut:].to_owned()
  let vd = device[cut:].to_owned()
  let policy = @clock.AuditPolicy::new(10.0, independent=true)
  let fit = @clock.calibrate_auto(tr, td)
  let normal = fit.audit(vr, vd, policy, training=(tr, td))
  let shifted_r = []
  let shifted_d = td[:cut - 1].to_owned()
  for i, d in shifted_d.iter2() {
    shifted_r.push(@clock.Event::new(tr[i + 1].time_s, pulse_id=d.pulse_id))
  }
  let wrong = @clock.calibrate_auto(shifted_r, shifted_d)
  let negative = wrong.audit(vr, vd, policy, training=(shifted_r, shifted_d))
  let check = normal.check.unwrap()
  let control = negative.check.unwrap()
  let failed = []
  for i, row in vd.iter2() {
    assert_eq(row.pulse_id, vr[i].pulse_id)
    if (fit.model.apply(row.time_s) - vr[i].time_s).abs() * 1000.0 >
      policy.max_error_ms {
      failed.push(row.pulse_id)
    }
  }
  assert_eq(check.exceeded_pulses, Some(failed.length()))
  assert_eq(failed, ["554", "557"])
  assert_eq(normal.status, Exceeded)
  assert_eq(check.matched_pulses, n - cut)
  assert_eq(control.matched_pulses, n - cut)
  assert_eq(control.exceeded_pulses, Some(n - cut))
  assert_eq(negative.status, Exceeded)
  // Reuse the same fixed training prefix. Only the markers are visible to
  // audit_events. Compare the other rows to their recorded UTC afterwards.
  let markers_r = []
  let markers_d = []
  let hidden = []
  let truth = []
  for i, row in vd.iter2() {
    if i % 2 == 0 {
      markers_d.push(row)
      markers_r.push(vr[i])
    } else {
      hidden.push(@clock.Event::new(row.time_s, label=row.pulse_id))
      truth.push(vr[i])
    }
  }
  let audited = @clock.audit_events(
    fit.model,
    markers_r,
    markers_d,
    hidden,
    { ..policy, max_rate_ppm: Some(100.0), anchor_error_ms: 5.0, },
    training=(tr, td),
    reported_training_breaks=fit.continuity.breaks,
  )
  let mut max_ms = 0.0
  let over = []
  assert_eq(audited.events.length(), truth.length())
  for i, event in audited.events.iter2() {
    let t = truth[i]
    assert_eq(event.label, t.pulse_id)
    let error_ms = (event.aligned_time_s - t.time_s).abs() * 1000.0
    max_ms = max_ms.max(error_ms)
    if error_ms > policy.max_error_ms {
      over.push(t.pulse_id)
    }
    // The physical assumptions fail for this fixture, so no event may
    // receive a purported clock bound, even if the observed error is small.
    assert_true(event.bounds is None)
  }
  let report = audited.report
  assert_eq(report.events.insufficient, truth.length())
  assert_eq(over, ["557"])
  assert_eq(report.status, Exceeded)
  assert_true(report.reasons.contains("training_discontinuity"))
  assert_true(report.reasons.contains("evidence_discontinuity"))
  {
    "generator": @clock.provenance_json(),
    "gps_rows": Json(n),
    "training": Json(cut),
    "training_shifted": Json(cut - 1),
    "holdout": Json(n - cut),
    "selected": Json(fit.auto_selection.unwrap().selected_model),
    "status": Json(normal.status),
    "reasons": Json(normal.reasons),
    "check": Json(check),
    "over_limit_ids": Json(failed),
    "shifted_status": Json(negative.status),
    "shifted_check": Json(control),
    "events": {
      "markers": Json(markers_d.length()),
      "hidden": Json(hidden.length()),
      "policy": Json(report.policy),
      "status": Json(report.status),
      "reasons": Json(report.reasons),
      "training": Json(report.training_continuity),
      "evidence": Json(report.continuity),
      "passed": Json(report.events.passed),
      "exceeded": Json(report.events.exceeded),
      "insufficient": Json(report.events.insufficient),
      "max_observed_ms": Json(max_ms),
      "observed_over_limit_ids": Json(over),
    },
  }
}

///|
fn main {
  guard @env.args()[2:] is [path] else {
    abort("Usage: moon run --target js tests/px4_replay -- GPS.csv")
  }
  println(replay(read_snapshot(path)).stringify(indent=2)) catch {
    error => abort("PX4 replay failed: \{error}")
  }
}
