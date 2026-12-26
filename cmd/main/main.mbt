///|
fn with_generator(report : Json) -> Json {
  match report {
    Object(fields) => {
      let out : Map[String, Json] = Map([])
      out.set("generator", @clock.provenance_json())
      for k, v in fields.iter2() {
        out.set(k, v)
      }
      Json::object(out)
    }
    other => other
  }
}

///|
fn read_json(
  path : String,
  limit_mib~ : Int32 = 8,
) -> Json raise @clock.ClockError {
  let text = read_text(path, limit_mib~)
  @json.parse(text[:], reject_duplicate_keys=true, preserve_number_repr=true) catch {
    error => raise @clock.InvalidInput(path, "Invalid JSON: \{error}")
  }
}

///|
fn load_model(path : String) -> @clock.ClockModel raise @clock.ClockError {
  @clock.read_clock_model(read_json(path, limit_mib=64))
}

///|
fn align(
  reference : Array[@clock.Event],
  device : Array[@clock.Event],
  output : String,
  options : CommandOptions,
  matching? : @clock.EdgeMatchReport,
) -> Json raise @clock.ClockError {
  let fitted = @clock.calibrate_configured(
    reference,
    device,
    options.mode,
    options.calibration,
  )
  let report : Json = match matching {
    Some(info) => { "matching": Json(info), "calibration": Json(fitted) }
    None => Json(fitted)
  }
  if options.strict is Some(policy) {
    let (r, d) = load_evidence(options)
    let audit = fitted.audit(r, d, policy, training=(reference, device))
    if report is Object(fields) {
      fields.set("audit", Json(audit))
    }
    if !gate_passed(audit.status) {
      return report
    }
  }
  write_timeline(reference, device, fitted.model, output, options, report)
}

///|
fn match_edge_files(
  reference : String,
  device : String,
  anchors : String,
  tolerance : String,
  options : CommandOptions,
) -> @clock.EdgeMatch raise @clock.ClockError {
  @clock.match_edges_configured(
    load_edges(reference),
    load_edges(device),
    load_anchors(anchors),
    parse_number(tolerance, "tolerance_ms"),
    options.edge,
  )
}

///|
fn run(args : ArrayView[String]) -> Unit raise @clock.ClockError {
  match args {
    [] | ["-h"] | ["--help"] => {
      print_report(usage, false)
      return
    }
    ["--version"] => {
      print_report(@clock.version(), false)
      return
    }
    _ => ()
  }
  let command = args[0]
  if command == "demo" {
    guard args is (["demo"] | ["demo", "--html"]) else {
      raise @clock.InvalidInput("demo", "Expected demo [--html]")
    }
    let example = demo_result()
    print_report(
      if args.length() == 2 {
        demo_html(example)
      } else {
        with_generator(demo_json(example)).stringify(indent=2)
      },
      false,
    )
    return
  }
  if command == "plan" {
    let plan = parse_plan(args[1:])
    if plan.recommended is None ||
      (
        plan.candidate is Some(grid) &&
        (!grid.within_budget || !grid.enough_markers)
      ) {
      set_exit_code(3)
    }
    print_report(with_generator(Json(plan)).stringify(indent=2), false)
    return
  }
  let options = parse_options(command, args[1:])
  if command == "trace-sync" {
    trace_sync(options)
    return
  }
  if command == "sync" {
    run_sync(options)
    return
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
    print_report(
      if options.html {
        network_html(result)
      } else {
        with_generator(Json(result)).stringify(indent=2)
      },
      false,
    )
    return
  }
  let report : Json = match (command, options.paths) {
    ("verify-receipt", [saved, timeline]) => verify_receipt(saved, timeline)
    ("inspect-staging", [directory]) => inspect_staging(directory)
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
    _ => raise @clock.InvalidInput("arguments", usage)
  }
  print_report(with_generator(report).stringify(indent=2), options.published)
}

///|
fn main {
  run(@env.args()[2:]) catch {
    @clock.InvalidInput(source, message) => {
      print_error("\{source}: \{message}")
      set_exit_code(2)
    }
    @clock.CalibrationError(message) => {
      print_error(message)
      set_exit_code(2)
    }
  }
}
