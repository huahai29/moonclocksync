///|
// Deterministic, disjoint normal controls, injected faults and insufficient
// evidence. These are test-matrix rates, not population estimates.
fn markers(
  origin : Double,
  prefix : String,
  n : Int32,
) -> Array[@clock.Event] raise {
  let rows = []
  for i in 0..<n {
    rows.push(
      @clock.Event::new(origin + i.to_double(), pulse_id="\{prefix}\{i}"),
    )
  }
  rows
}

///|
fn sample(t : Double) -> @clock.Event raise {
  @clock.Event::new(t, label="reading")
}

///|
fn evaluate(
  model : @clock.ClockModel,
  r : Array[@clock.Event],
  d : Array[@clock.Event],
  t : Double,
  policy : @clock.AuditPolicy,
  training? : (Array[@clock.Event], Array[@clock.Event]),
) -> @clock.AuditStatus raise {
  let report = @clock.audit_events(model, r, d, [sample(t)], policy, training?).report
  if report.status == Insufficient {
    let expected = if policy.max_rate_ppm is None {
      "rate_bound_missing"
    } else if training is Some((a, _)) {
      if a.length() == 8 {
        "evidence_reused"
      } else {
        "training_discontinuity"
      }
    } else if r[1].pulse_id != d[1].pulse_id {
      "too_few_shared"
    } else {
      "unverified_events"
    }
    assert_true(report.reasons.contains(expected))
  }
  report.status
}

///|
fn matrix(
  origin : Double,
) -> Array[(String, @clock.AuditStatus, @clock.AuditStatus)] raise {
  let train = markers(origin, "T", 120)
  let r = markers(origin + 0.25, "C", 8)
  let p = {
    ..@clock.AuditPolicy::new(1, independent=true),
    max_rate_ppm: Some(50),
  }
  let model = @clock.calibrate(train, train).model
  let x = origin + 1.125
  let positive = markers(origin + 1.0, "T", 120)
  let offset = @clock.calibrate(positive, train).model
  let reversed = train.copy()
  reversed.rev_in_place()
  let check = r.copy()
  check[4] = @clock.Event::new(origin + 4.28125, pulse_id="C4")
  let reboot = train.copy()
  reboot[118] = @clock.Event::new(origin, pulse_id="T118")
  reboot[119] = @clock.Event::new(origin + 1.0, pulse_id="T119")
  let jump = train.copy()
  for i in 60..<120 {
    jump[i] = @clock.Event::new(origin + i.to_double() + 0.25, pulse_id="T\{i}")
  }
  let sparse = markers(origin + 0.25, "U", 8)
  sparse[0] = r[0]
  [
    ("ordinary", Passed, evaluate(model, r, r, x, p, training=(train, train))),
    (
      "real_second_offset",
      Passed,
      evaluate(offset, markers(origin + 1.25, "C", 8), r, x, p),
    ),
    (
      "reversed_rows",
      Passed,
      evaluate(model, r, r, x, p, training=(train, reversed)),
    ),
    ("closed_limit", Passed, evaluate(model, r, r, origin + 27.25, p)),
    ("wrong_period", Exceeded, evaluate(offset, r, r, x, p)),
    ("corrupt_marker", Exceeded, evaluate(model, r, check, x, p)),
    (
      "reset",
      Insufficient,
      evaluate(
        @clock.calibrate(train, reboot).model,
        r,
        r,
        x,
        p,
        training=(train, reboot),
      ),
    ),
    (
      "positive_step",
      Insufficient,
      evaluate(model, r, r, x, p, training=(train, jump)),
    ),
    ("one_shared", Insufficient, evaluate(model, r, sparse, x, p)),
    ("reused", Insufficient, evaluate(model, r, r, x, p, training=(r, r))),
    ("outside_bound", Insufficient, evaluate(model, r, r, origin + 28.25, p)),
    (
      "no_rate",
      Insufficient,
      evaluate(model, r, r, x, { ..p, max_rate_ppm: None, }),
    ),
  ]
}

///|
fn benchmark() -> Json raise {
  let mut controls = 0
  let mut accepted = 0
  let mut blocked_cases = 0
  let mut false_pass = 0
  let mut insufficient = 0
  let mut exceeded = 0
  let rows : Array[Json] = []
  for k in 0..<16 {
    let epoch = if k % 2 == 0 { -1700000000.0 } else { 1700000000.0 }
    let origin = if k < 8 {
      (k - 4).to_double() * 123.125
    } else {
      epoch + k.to_double() * 375.25
    }
    for (name, expected, actual) in matrix(origin) {
      if expected == Passed {
        controls += 1
        if actual == Passed {
          accepted += 1
        }
      } else {
        blocked_cases += 1
        if actual == Passed {
          false_pass += 1
        }
      }
      if actual == Insufficient {
        insufficient += 1
      }
      if actual == Exceeded {
        exceeded += 1
      }
      if k == 0 {
        rows.push({
          "case": Json(name),
          "expected": Json(expected),
          "actual": Json(actual),
        })
      }
      if expected != actual {
        fail("case \{name} at \{origin} failed")
      }
    }
  }
  {
    "epochs": 16,
    "scenarios": Json(rows),
    "total": Json(controls + blocked_cases),
    "controls": Json(controls),
    "normal_passed": Json(accepted),
    "normal_pass_rate": Json(accepted.to_double() / controls.to_double()),
    "must_not_pass": Json(blocked_cases),
    "false_passes": Json(false_pass),
    "false_pass_rate": Json(false_pass.to_double() / blocked_cases.to_double()),
    "insufficient": Json(insufficient),
    "exceeded": Json(exceeded),
    "insufficient_rate": Json(
      insufficient.to_double() / (controls + blocked_cases).to_double(),
    ),
  }
}

///|
fn main {
  println(benchmark().stringify(indent=2)) catch {
    error => abort("Acceptance matrix failed: \{error}")
  }
}
