///|
fn render_command(
  command : String,
  options : CommandOptions,
) -> String raise @clock.ClockError {
  if command == "demo" {
    guard options.paths.is_empty() else {
      raise @clock.InvalidInput("demo", "Expected demo [--html]")
    }
    let example = demo_result()
    return if options.html {
      demo_html(example)
    } else {
      with_generator(demo_json(example)).stringify(indent=2)
    }
  }
  if command == "trace-sync" {
    return trace_sync(options)
  }
  if command == "sync" {
    return run_sync(options)
  }
  if command == "network" {
    guard options.paths is [marks, queries] &&
      options.probe is Some(policy) &&
      policy.max_rate_ppm is Some(ppm) else {
      raise @clock.InvalidInput(
        "network", "Expected MARKS.csv QUERIES.csv --max-rate-ppm P",
      )
    }
    let result = @clock.bound_delays_csv(
      read_text(marks),
      read_text(queries),
      ppm,
      anchor_error_ms=policy.anchor_error_ms,
    )
    ignore(gate_passed(result.status))
    return if options.html {
      network_html(result)
    } else {
      with_generator(Json(result)).stringify(indent=2)
    }
  }
  with_generator(command_json(command, options)).stringify(indent=2)
}

///|
fn command_json(
  command : String,
  options : CommandOptions,
) -> Json raise @clock.ClockError {
  match (command, options.paths) {
    ("verify-receipt", [saved, timeline]) => verify_receipt(saved, timeline)
    ("inspect-staging", [directory]) =>
      inspect_staging(directory, details=options.details)
    ("align", [reference, device, output]) =>
      align(load(reference), load(device), output, options)
    ("align-sessions", [reference, device, output]) =>
      run_sessions(reference, device, output, options)
    ("verify", [reference, device]) =>
      Json(
        @clock.verify_configured(
          load(reference),
          load(device),
          options.calibration,
        ),
      )
    ("probe-edges", [reference, device, .. files]) if files.length() <= 1 => {
      guard options.probe is Some(policy) && policy.max_rate_ppm is Some(ppm) else {
        raise @clock.InvalidInput(command, "Expected --max-rate-ppm")
      }
      let required = if files.length() == 1 {
        @clock.read_pulse_anchors(read_text(files[0]), source=files[0])
      } else {
        []
      }
      Json(
        @clock.probe_edges(
          load_edges(reference),
          load_edges(device),
          ppm,
          min_shared=policy.min_shared,
          anchor_error_ms=policy.anchor_error_ms,
          required~,
        ),
      )
    }
    ("match-edges", [reference, device, anchors, tolerance]) =>
      Json(
        match_edge_files(reference, device, anchors, tolerance, options).report,
      )
    ("verify-edges", [reference, device, anchors, tolerance]) => {
      let result = match_edge_files(
        reference, device, anchors, tolerance, options,
      )
      let verification = @clock.verify_configured(
        result.reference,
        result.device,
        options.calibration,
      )
      { "matching": Json(result.report), "verification": Json(verification) }
    }
    ("align-edges", [reference, device, anchors, tolerance, output]) => {
      let result = match_edge_files(
        reference, device, anchors, tolerance, options,
      )
      let trusted = result.report.trusted_pairs
      let inferred = result.report.inferred_pairs
      guard trusted + inferred >= 3 else {
        raise @clock.CalibrationError(
          "Only \{trusted} trusted and \{inferred} inferred pairs. Alignment needs at least three pairs. Run match-edges for diagnostics.",
        )
      }
      align(
        result.reference,
        result.device,
        output,
        options,
        matching=result.report,
      )
    }
    ("apply", [model_path, device_path, output]) =>
      apply_file(model_path, device_path, output, options)
    ("audit" | "explain" | "check-model", [model_path, reference, device]) if options.strict
      is Some(policy) =>
      inspect_report(command, model_path, reference, device, options, policy)
    ("diff", [previous, current, reference, device]) if options.strict
      is Some(policy) =>
      inspect_report(
        command,
        current,
        reference,
        device,
        options,
        policy,
        previous~,
      )
    ("check-model", [model_path, reference, device]) => {
      let checked = @clock.check_model(
        load_model(model_path),
        load(reference),
        load(device),
        max_error_ms?=options.max_error_ms,
      )
      if checked.passed is Some(false) {
        set_exit_code(3)
      }
      Json(checked)
    }
    _ => raise @clock.InvalidInput("arguments", usage())
  }
}
