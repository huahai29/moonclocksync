// All datasets and semantic checks live in MoonBit. Each invocation runs one
// fresh workload via public APIs only, including data creation and validation.

///|
fn calibration(n : Int32) -> Int32 raise {
  let r = []
  let d = []
  let bad = n / 2
  for i in 0..<n {
    let t = (i * (16_000 / n)).to_double()
    let id = "p\{i}"
    r.push(
      @clock.Event::new(100.0 + t * 1.00003 + t * t * 1.0e-10, pulse_id=id),
    )
    d.push(
      @clock.Event::new(t + (if i == bad { 0.05 } else { 0.0 }), pulse_id=id),
    )
  }
  let fit = @clock.calibrate_auto(r, d)
  assert_eq(fit.matched_pulses, n)
  assert_eq(fit.rejected_ids, ["p\{bad}"])
  assert_eq(fit.auto_selection.unwrap().selected_model, "piecewise")
  // A withheld instant inside the faulty pulse's neighbourhood.
  assert_true((fit.model.apply(8000.0) - 8100.2464).abs() < 0.0005)
  fit.matched_pulses - fit.rejected_ids.length()
}

///|
fn clock_model() -> @clock.ClockModel raise {
  @clock.read_clock_model({
    "device_origin_s": 0,
    "reference_origin_s": 12,
    "rate": 1,
  })
}

///|
fn audit(n : Int32) -> Int32 raise {
  let r = []
  let d = []
  let rows = []
  for i in 0..<(n + 1) {
    let t = 1_700_000_000.0 + i.to_double()
    r.push(@clock.Event::new(t + 12, pulse_id="p\{i}"))
    d.push(@clock.Event::new(t, pulse_id="p\{i}"))
    if i < n {
      rows.push(@clock.Event::new(t + 0.5, label="sample"))
    }
  }
  let policy = {
    ..@clock.AuditPolicy::new(0.025, independent=true),
    max_rate_ppm: Some(50.0),
  }
  let result = @clock.audit_events(clock_model(), r, d, rows, policy)
  assert_eq(result.report.status, Passed)
  assert_eq(result.report.events.passed, n)
  for event in result.events {
    assert_eq(event.aligned_time_s, event.device_time_s + 12)
    assert_eq(event.bounds.unwrap().worst_error_ms, 0.025)
  }
  result.events.length()
}

///|
fn edges(n : Int32) -> Int32 raise {
  let r = Array::makei(n, i => i.to_double() + 50.0)
  let d = Array::makei(n - 1, i => {
    (if i < n / 2 { i } else { i + 1 }).to_double()
  })
  let result = @clock.match_edges_configured(
    @clock.EdgeTrace::from_pulse_times(r),
    @clock.EdgeTrace::from_pulse_times(d),
    [
      { reference_pulse: 1, device_pulse: 1, },
      { reference_pulse: n, device_pulse: n - 1, },
    ],
    1.0,
    {
      ..@clock.EdgeMatchingOptions::default(),
      refine: true,
      max_rate_ppm: Some(10),
    },
  )
  assert_eq(result.report.reference.no_candidate, 1)
  assert_eq(result.report.inferred_pairs, n - 3)
  for i, pulse in result.device.iter2() {
    let j = if i < n / 2 { i } else { i + 1 }
    assert_eq(result.reference[j].pulse_id, pulse.pulse_id)
  }
  result.report.inferred_pairs + result.report.trusted_pairs
}

///|
fn csv(n : Int32) -> Int32 raise {
  let input = StringBuilder()
  input.write_string("pulse_id,device_time_s,event,ignored\r\n")
  for i in 0..<n {
    input.write_string(",\{n - i},\"a,\"\"b\"\"\",\"1,2,3\"\r\n")
  }
  let events = @clock.read_log(input.to_string())
  assert_eq(events.length(), n)
  for i, e in events.iter2() {
    assert_eq(e.time_s, (n - i).to_double())
    assert_eq(e.label, "a,\"b\"")
  }
  let output = @clock.timeline_csv([], events, clock_model())
  assert_true(
    output.has_prefix("aligned_time_s,source,device_time_s,pulse_id,event\n"),
  )
  assert_true(output.has_suffix("\n"))
  assert_false(output.contains("\n\n"))
  let mut lines = 0
  for line in output.split("\n") {
    if lines > 0 && !line.is_empty() {
      assert_eq(
        line.to_owned(),
        "\{lines + 12},device,\{lines},,\"a,\"\"b\"\"\"",
      )
    }
    if !line.is_empty() {
      lines += 1
    }
  }
  lines - 1
}

///|
// Merge two ordered sources, with one equal timestamp every other pair.
// Check all records in place without reassembling a second timeline.
fn timeline(n : Int32) -> Int32 raise {
  let reference = Array::makei(n / 2, i => {
    @clock.Event::new((2 * i + 12).to_double(), label="r")
  })
  let device = Array::makei(n / 2, i => {
    @clock.Event::new((2 * i + i % 2).to_double(), label="d")
  })
  let mut count = -1
  for chunk in @clock.timeline_chunks(reference, device, clock_model()) {
    assert_true(chunk.has_suffix("\n"))
    for line in chunk.split("\n") {
      if line.is_empty() {
        continue
      }
      let i = count / 2
      let expected = if count < 0 {
        "aligned_time_s,source,device_time_s,pulse_id,event"
      } else if count % 2 == 0 {
        let t = 2 * i + 12
        "\{t},reference,\{t},,r"
      } else {
        let t = 2 * i + i % 2
        "\{t + 12},device,\{t},,d"
      }
      assert_eq(line.to_owned(), expected)
      count += 1
    }
  }
  count
}

///|
fn workload(task : String, quick : Bool) -> Json raise {
  let (n, checked) = match task {
    "calibrate" => {
      let n = if quick { 1000 } else { 16000 }
      (n, calibration(n))
    }
    "audit" => {
      let n = if quick { 512 } else { 16000 }
      (n, audit(n))
    }
    "edges" => {
      let n = if quick { 2048 } else { 100000 }
      (n, edges(n))
    }
    "csv" => {
      let n = if quick { 2048 } else { 100000 }
      (n, csv(n))
    }
    "timeline" => {
      let n = if quick { 4096 } else { 200000 }
      (n, timeline(n))
    }
    "network" => {
      let n = if quick { 16 } else { 128 }
      (n, network_bench(n))
    }
    "joint" => {
      let n = if quick { 2048 } else { 100000 }
      (n, joint_bench(n))
    }
    "conflict" => {
      let n = if quick { 64 } else { 512 }
      (n, conflict_bench(n))
    }
    _ => fail("Unknown benchmark")
  }
  assert_eq(
    checked,
    if task == "calibrate" || task == "edges" {
      n - 1
    } else {
      n
    },
  )
  {
    "generator": @clock.provenance_json(),
    "task": Json(task),
    "size": Json(n),
    "checked": Json(checked),
  }
}

///|
fn main {
  guard @env.args()[:] is [.., task, mode] &&
    (mode == "quick" || mode == "full") else {
    abort(
      "Expected {calibrate,audit,edges,csv,timeline,network,joint,conflict} {quick,full}",
    )
  }
  println(workload(task, mode == "quick").stringify()) catch {
    e => abort("Benchmark error: \{e}")
  }
}
