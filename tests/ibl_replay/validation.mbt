///|
// Original IDs stay outside the matcher. Hold out the last fifth BEFORE
// pairing, fitting or choosing a model, then omit opposite boundary edges.
fn phase_run(
  reference : Array[@clock.Event],
  device : Array[@clock.Event],
  cut : Int32,
  shifted : Bool,
) -> Json raise {
  let rs = reference[:cut - 1].to_owned()
  let ds = device[1:cut].to_owned()
  let n = cut - 1
  let anchors : Array[@clock.PulseAnchor] = if shifted {
    [
      { reference_pulse: 1, device_pulse: 1, },
      { reference_pulse: n, device_pulse: n, },
    ]
  } else {
    [
      { reference_pulse: 2, device_pulse: 1, },
      { reference_pulse: n, device_pulse: n - 1, },
    ]
  }
  let edges = @clock.match_edges_configured(
    @clock.EdgeTrace::from_pulse_times(rs.map(row => row.time_s)),
    @clock.EdgeTrace::from_pulse_times(ds.map(row => row.time_s)),
    anchors,
    1.0,
    {
      ..@clock.EdgeMatchingOptions::default(),
      refine: true,
      max_rate_ppm: Some(50.0),
    },
  )
  let fit = @clock.calibrate_auto(edges.reference, edges.device)
  let v = @clock.verify(edges.reference, edges.device)
  let source = @clock.read_audit_source(@json.parse(Json(fit).stringify()))
  let policy = @clock.AuditPolicy::new(1.0, independent=true)
  let gates = source.audit(
      reference[cut:].to_owned(),
      device[cut:].to_owned(),
      edges.device,
      policy,
      training=(edges.reference, edges.device),
    ).report
  let check = gates.check.unwrap()
  let ids : Map[String, String] = Map([])
  for i, row in edges.reference.iter2() {
    ids.set(row.pulse_id, rs[i].pulse_id)
  }
  let mut wrong = 0
  let mut right = 0
  for i, row in edges.device.iter2() {
    if ids.get(row.pulse_id) is Some(original) {
      if original == ds[i].pulse_id {
        right += 1
      } else {
        wrong += 1
      }
    }
  }
  assert_eq(right + wrong, fit.matched_pulses)
  assert_eq(check.matched_pulses, reference.length() - cut)
  if shifted {
    assert_eq(wrong, n)
    assert_eq(check.exceeded_pulses, Some(check.matched_pulses))
    assert_eq(gates.status, Exceeded)
    assert_true(!edges.report.phase_alternatives.is_empty())
  } else {
    assert_eq(right, n - 1)
    assert_eq(wrong, 0)
    assert_eq(gates.status, Passed)
  }
  let folds = [v.interleaved, v.first_fifth, v.middle_fifth, v.final_fifth]
  {
    "shifted_one_period": Json(shifted),
    "correct": Json(right),
    "wrong": Json(wrong),
    "phase_alternatives": Json(edges.report.phase_alternatives.length()),
    "selected_model": Json(fit.auto_selection.unwrap().selected_model),
    "piecewise_p95_ms": Json(folds.map(f => f.piecewise.unwrap().p95_ms)),
    "held_out": Json(check.matched_pulses),
    "held_out_errors": Json(check.errors),
    "exceeded_1ms": Json(check.exceeded_pulses.unwrap()),
    "status": Json(gates.status),
  }
}

///|
// Disjoint roles: 3/5 training, 1/5 independent markers, every fifth pulse
// presented as a plain event with its reference timestamp hidden.
fn event_run(
  reference : Array[@clock.Event],
  device : Array[@clock.Event],
) -> Json raise {
  let fit_r = []
  let fit_d = []
  let marks_r = []
  let marks_d = []
  let events = []
  let truth = []
  for i, d in device.iter2() {
    let r = reference[i]
    assert_eq(d.pulse_id, r.pulse_id)
    match i % 5 {
      3 => {
        marks_r.push(r)
        marks_d.push(d)
      }
      4 => {
        events.push(@clock.Event::new(d.time_s, label=d.pulse_id))
        truth.push(r)
      }
      _ => {
        fit_r.push(r)
        fit_d.push(d)
      }
    }
  }
  let fitted = @clock.calibrate_auto(fit_r, fit_d)
  let policy = {
    ..@clock.AuditPolicy::new(1.0, independent=true),
    max_rate_ppm: Some(50.0),
    anchor_error_ms: 0.05,
  }
  // Keep the original narrow assumption even if a recording falsifies it.
  // Compare it to a separate sensitivity run, never pick a bound to pass.
  let runs : Array[Json] = []
  for ppm in [50.0, 300.0] {
    let gate = { ..policy, max_rate_ppm: Some(ppm), }
    let conditional = @clock.audit_events(
      fitted.model,
      marks_r,
      marks_d,
      events,
      gate,
    )
    let checked = @clock.audit_events(
      fitted.model,
      marks_r,
      marks_d,
      events,
      gate,
      training=(fit_r, fit_d),
      reported_training_breaks=fitted.continuity.breaks,
    )
    let mut max_error_ms = 0.0
    let outside = []
    for i, e in conditional.events.iter2() {
      let t = truth[i]
      assert_eq(e.label, t.pulse_id)
      max_error_ms = max_error_ms.max(
        (e.aligned_time_s - t.time_s).abs() * 1000.0,
      )
      let b = e.bounds.unwrap()
      if t.time_s < b.earliest_s || t.time_s > b.latest_s {
        outside.push(t.pulse_id)
      }
    }
    assert_true(max_error_ms <= 1.0)
    if reference.length() == 4774 && ppm == 50.0 {
      assert_eq(outside, ["4305"])
      assert_eq(checked.report.status, Insufficient)
      let conflict = checked.report.training_continuity.unwrap().first_break.unwrap()
      assert_eq(conflict.before_id, "4307")
      assert_eq(conflict.after_id, "4308")
      assert_eq(checked.report.events.passed, 0)
    } else {
      assert_true(outside.is_empty())
      assert_eq(checked.report.status, Passed)
      assert_eq(checked.report.events.passed, truth.length())
    }
    runs.push({
      "max_rate_ppm": Json(ppm),
      "anchor_error_ms": Json(gate.anchor_error_ms),
      "marker_only_inside": Json(truth.length() - outside.length()),
      "marker_only_outside_ids": Json(outside),
      "max_observed_ms": Json(max_error_ms),
      "marker_only_max_bound_ms": Json(
        conditional.report.events.worst.unwrap().bounds.unwrap().worst_error_ms,
      ),
      "training_continuity": Json(checked.report.training_continuity.unwrap()),
      "strict_status": Json(checked.report.status),
      "strict_reasons": Json(checked.report.reasons),
    })
  }
  {
    "training": Json(fit_r.length()),
    "independent_markers": Json(marks_r.length()),
    "hidden_events": Json(truth.length()),
    "runs": Json(runs),
  }
}
