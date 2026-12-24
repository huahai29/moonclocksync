///|
// Optional local replay of the CSVs produced by scripts/fetch_ibl_pulses.py.
// Only the file read crosses the host boundary. The original IDs stay outside
// the matcher so they can independently identify every false pairing.
extern "js" fn read_csv(path : String) -> String =
  #| path => process.getBuiltinModule('node:fs').readFileSync(path, 'utf8')

///|
fn inject(
  input : Array[@clock.Event],
  reference : Bool,
) -> (@clock.EdgeTrace, Array[String]) raise {
  let times : Array[Double] = []
  let truth : Array[String] = []
  for i, event in input.iter2() {
    assert_eq(event.pulse_id, (i + 1).to_string())
    // A permutation of the interior rows, leaving both anchors untouched.
    let slot = if i == 0 || i == input.length() - 1 {
      -1
    } else {
      ((i - 1) * 997 + 47) % (input.length() - 2)
    }
    if (reference && slot >= 0 && slot < 44) ||
      (!reference && slot >= 44 && slot < 104) {
      continue
    }
    times.push(event.time_s)
    truth.push(event.pulse_id)
    if (reference && slot >= 104 && slot < 126) ||
      (!reference && slot >= 126 && slot < 142) {
      times.push(event.time_s + (if reference { 0.2 } else { 0.001 }))
      truth.push("")
    }
  }
  (@clock.EdgeTrace::from_pulse_times(times), truth)
}

///|
fn replay(folder : String) -> Json raise {
  let reference = @clock.read_log(read_csv("\{folder}/probe01.csv"))
  let device = @clock.read_log(read_csv("\{folder}/probe00.csv"))
  let n = reference.length()
  assert_true(n == 4774 || n == 4648)
  assert_eq(device.length(), n)
  let cut = n * 4 / 5
  let calibration = @clock.calibrate_piecewise(
    reference[:cut].to_owned(),
    device[:cut].to_owned(),
  )
  let model = @clock.read_clock_model(
    @json.parse(Json(calibration).stringify()),
  )
  let checked = @clock.check_model(
    model,
    reference[cut:].to_owned(),
    device[cut:].to_owned(),
    max_error_ms=if n == 4774 { 0.3 } else { 1.0 },
  )
  let summary = @clock.verify(reference, device).final_fifth.piecewise.unwrap()
  assert_eq(checked.matched_pulses, n - cut)
  assert_eq(checked.passed, Some(true))
  assert_eq(Json(checked.errors), Json(summary))
  let injections : Array[Json] = []
  let (rs, ref_ids) = inject(reference, true)
  let (ds, dev_ids) = inject(device, false)
  assert_eq(ref_ids.length(), n - 22)
  assert_eq(dev_ids.length(), n - 44)
  let anchors : Array[@clock.PulseAnchor] = [
    { reference_pulse: 1, device_pulse: 1, },
    { reference_pulse: ref_ids.length(), device_pulse: dev_ids.length(), },
  ]
  for bound in [None, Some(50.0)] {
    let matched = @clock.match_edges_configured(rs, ds, anchors, 5.0, {
      ..@clock.EdgeMatchingOptions::default(),
      refine: bound is Some(_),
      max_rate_ppm: bound,
    })
    let by_id : Map[String, String] = Map([])
    for i, event in matched.reference.iter2() {
      by_id.set(event.pulse_id, ref_ids[i])
    }
    let mut correct = 0
    for i, event in matched.device.iter2() {
      if by_id.get(event.pulse_id) is Some(original) {
        assert_false(original.is_empty())
        assert_eq(dev_ids[i], original)
        correct += 1
      }
    }
    assert_eq(correct, n - 120)
    assert_eq(matched.report.trusted_pairs, 2)
    assert_eq(matched.report.inferred_pairs, correct - 2)
    let mode = if bound is Some(_) { "refined (50 ppm)" } else { "default" }
    injections.push({ "mode": Json(mode), "correct": Json(correct), "wrong": 0 })
  }
  {
    "generator": @clock.provenance_json(),
    "pulse_pairs": Json(n),
    "piecewise_check": Json(checked),
    "injections": Json(injections),
    "phases": Json([
      phase_run(reference, device, cut, false),
      phase_run(reference, device, cut, true),
    ]),
    "events": event_run(reference, device),
  }
}

///|
fn main {
  guard @env.args()[2:] is [folder] else {
    abort("Usage: moon run --target js tests/ibl_replay -- IBL_FOLDER")
  }
  println(replay(folder).stringify(indent=2)) catch {
    error => abort("IBL replay failed: \{error}")
  }
}
