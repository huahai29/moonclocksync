///|
// File access and fixture identity only. No clock arithmetic on the host.
extern "js" fn snapshot(path : String, digest : String) -> String =
  #| (path,digest) => {
  #|   const bytes = process.getBuiltinModule('node:fs').readFileSync(path)
  #|   if (process.getBuiltinModule('node:crypto').hash("sha256", bytes) !== digest)
  #|     throw new Error("Wrong GNSS log (SHA-256 mismatch)")
  #|   return bytes.toString("utf8")
  #| }

///|
// Keep the original integer precision and reject a recording whose
// elapsed time or bias change exceeds our signed nanosecond range.
fn difference(a : Int64, b : Int64) -> Int64 raise {
  if b > 0L {
    assert_true(a >= @int64.MIN_VALUE + b)
  } else if b < 0L {
    assert_true(a <= @int64.MAX_VALUE + b)
  }
  a - b
}

///|
// Android GnssClock: estimated GPS = TimeNanos - FullBiasNanos - BiasNanos.
// Cancel the GPS epoch in Int64 before applying fractional nanoseconds.
// All satellite rows at a single hardware epoch must agree on the clock.
fn decode(text : String) -> (Array[@clock.Event], Array[@clock.Event]) raise {
  let device : Array[@clock.Event] = []
  let reference : Array[@clock.Event] = []
  let mut origin = 0L
  let mut full0 = 0L
  let mut bias0 = 0.0
  let mut segment = ""
  let mut last = None
  let mut header = false
  for line in text.split("\n") {
    if line.has_prefix("# Raw,") {
      let fields = line.split(",").collect()
      assert_true(fields.length() > 10)
      assert_eq(fields[2], "TimeNanos")
      assert_eq(fields[5], "FullBiasNanos")
      assert_eq(fields[6], "BiasNanos")
      assert_eq(fields[10], "HardwareClockDiscontinuityCount")
      header = true
    }
    if !line.has_prefix("Raw,") {
      continue
    }
    assert_true(header)
    let fields = line.split(",").collect()
    assert_true(fields.length() > 10)
    let d = @string.parse_int64(fields[2])
    let full = @string.parse_int64(fields[5])
    let bias = @string.parse_double(fields[6])
    assert_true(bias.is_finite() && !fields[10].is_empty())
    if last is Some((previous, a, b)) {
      assert_eq(fields[10].to_owned(), segment)
      if d == previous {
        assert_eq(full, a)
        assert_eq(bias, b)
        continue
      }
      assert_true(d > previous)
    } else {
      origin = d
      full0 = full
      bias0 = bias
      segment = fields[10].to_owned()
    }
    let elapsed = difference(d, origin)
    let corrected = difference(elapsed, difference(full, full0))
    let t = elapsed.to_double() / 1.0e9
    let r = (corrected.to_double() - (bias - bias0)) / 1.0e9
    assert_true(t.is_finite() && r.is_finite())
    let pulse_id = (device.length() + 1).to_string()
    if reference.length() > 0 {
      assert_true(
        t > device[device.length() - 1].time_s &&
        r > reference[reference.length() - 1].time_s,
      )
    }
    reference.push(@clock.Event::new(r, pulse_id~))
    device.push(@clock.Event::new(t, pulse_id~))
    last = Some((d, full, bias))
  }
  assert_true(!device.is_empty())
  (reference, device)
}

///|
fn experiment(text : String, count : Int32) -> Json raise {
  let (r, d) = decode(text)
  assert_eq(d.length(), count)
  // Fixed holdout and gates. No refitting on validation timestamps.
  let cut = count * 4 / 5
  let train_r = r[:cut].to_owned()
  let train_d = d[:cut].to_owned()
  let vr = r[cut:].to_owned()
  let vd = d[cut:].to_owned()
  let p = {
    ..@clock.AuditPolicy::new(1.0, independent=true),
    max_rate_ppm: Some(50.0),
    anchor_error_ms: 0.05,
  }
  let fit = @clock.calibrate_auto(train_r, train_d)
  let check = @clock.check_model(fit.model, vr, vd, max_error_ms=p.max_error_ms)
  let bad_r = []
  let bad_d = train_d[:cut - 1].to_owned()
  for i, row in bad_d.iter2() {
    bad_r.push(@clock.Event::new(train_r[i + 1].time_s, pulse_id=row.pulse_id))
  }
  let shifted = @clock.calibrate_auto(bad_r, bad_d)
  let negative = shifted.audit(vr, vd, p, training=(bad_r, bad_d))
  assert_eq(negative.check.unwrap().exceeded_pulses, Some(vd.length()))
  assert_eq(negative.status, Exceeded)
  let evidence_r = []
  let evidence_d = []
  let hidden = []
  let truth = []
  for i, row in vd.iter2() {
    if i % 2 == 0 {
      evidence_r.push(vr[i])
      evidence_d.push(row)
    } else {
      hidden.push(@clock.Event::new(row.time_s, label=row.pulse_id))
      truth.push(vr[i])
    }
  }
  let audited = @clock.audit_events(
    fit.model,
    evidence_r,
    evidence_d,
    hidden,
    p,
    training=(train_r, train_d),
    reported_training_breaks=fit.continuity.breaks,
  )
  let mut false_pass = 0
  let mut false_reject = 0
  let mut missed = 0
  for i, event in audited.events.iter2() {
    assert_eq(event.label, truth[i].pulse_id)
    let observed = (event.aligned_time_s - truth[i].time_s).abs() * 1000
    if observed > p.max_error_ms {
      missed += 1
      if event.status == Passed {
        false_pass += 1
      }
    } else if event.status == Exceeded {
      false_reject += 1
    }
  }
  let report = audited.report
  assert_eq(report.status, Passed)
  assert_eq(report.events.passed, hidden.length())
  assert_eq(check.exceeded_pulses, Some(0))
  assert_eq(false_pass + false_reject, 0)
  {
    "epochs": Json(count),
    "training": Json(cut),
    "holdout": Json(check),
    "shifted_one_row": Json(negative.check.unwrap()),
    "policy": Json(p),
    "independent_markers": Json(evidence_d.length()),
    "hidden": Json(hidden.length()),
    "hidden_over_limit": Json(missed),
    "passed": Json(report.events.passed),
    "exceeded": Json(report.events.exceeded),
    "insufficient": Json(report.events.insufficient),
    "false_pass": Json(false_pass),
    "false_reject": Json(false_reject),
    "audit": Json(report.status),
    "reasons": Json(report.reasons),
  }
}

///|
fn main {
  guard @env.args()[2:] is [google, pixel] else {
    abort("Expected Google August 2016 and Pixel 6 raw log paths")
  }
  let a = snapshot(
    google, "6ea0654a8ce54750ca29fbbe9d6aaf4a15d5c27391c48fb77402e3ec63048f6f",
  )
  let b = snapshot(
    pixel, "d66f948569fc3c857ec88ed6214ac2c0172007587eeff27a232e073982c43858",
  )
  try {
    let result : Json = {
      "generator": @clock.provenance_json(),
      "google": experiment(a, 207),
      "pixel6": experiment(b, 31),
    }
    println(result.stringify(indent=2))
  } catch {
    error => abort("GNSS replay failed: \{error}")
  }
}
