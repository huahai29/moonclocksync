///|
// Preserve the original CSV coordinates, including quoted fields and blank
// lines. A valid joint fit has a single mark per clock instant.
fn prepare_trace(
  options : CommandOptions,
) -> (() -> String raise @clock.ClockError) raise @clock.ClockError {
  guard options.paths is [reference, file, clock, time] &&
    options.probe is Some(bounds) &&
    bounds.max_rate_ppm is Some(ppm) &&
    options.max_error_ms is Some(limit) else {
    raise @clock.InvalidInput(
      "trace-sync", "Expected REFERENCE MARKS.csv CLOCK TIME_S --max-rate-ppm P --max-error-ms E",
    )
  }
  let policy = @clock.SyncPolicy::new(
    reference,
    max_rate_ppm=ppm,
    max_error_ms=limit,
    anchor_error_ms=bounds.anchor_error_ms,
  )
  let at = parse_number(time, "time_s")
  () => {
    let records = @clock.read_clock_marks_with_lines(read_text(file))
    let snapshot = policy.fit(records.map(pair => pair.0))
    let event : @clock.ClockEvent = { id: "query", clock, time_s: at, }
    let trace = snapshot.explain(event)
    ignore(gate_passed(trace.report.status))
    let lines : Map[(String, UInt64), (Int32, String)] = Map([])
    for (mark, line) in records {
      lines.set(reading_key(mark.clock, mark.time_s), (line, mark.pulse_id))
    }
    fn step(node : @clock.NetworkNode) -> Json {
      if node.pulse_id is Some(id) {
        return { "pulse_id": Json(id) }
      }
      let clock = node.clock.unwrap()
      let t = node.time_s.unwrap()
      match lines.get(reading_key(clock, t)) {
        Some((line, id)) =>
          {
            "clock": Json(clock),
            "time_s": Json(t),
            "mark_line": Json(line),
            "observed_pulse": Json(id),
          }
        None => { "clock": Json(clock), "time_s": Json(t) }
      }
    }
    let output : Json = {
      "query": { "clock": Json(clock), "device_time_s": Json(event.time_s) },
      "report": Json(trace.report),
      "lower_path": Json(trace.lower_path.map(step)),
      "upper_path": Json(trace.upper_path.map(step)),
    }
    with_generator(output).stringify(indent=2)
  }
}
