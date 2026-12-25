///|
extern "js" fn read_utf8(path : String, limit_mib : Int32) -> String =
  #| (path, limitMib) => {
  #|   try {
  #|     const fs = process.getBuiltinModule('node:fs');
  #|     const fd = fs.openSync(path, fs.constants.O_RDONLY | (fs.constants.O_NONBLOCK ?? 0));
  #|     try {
  #|       const stat = fs.fstatSync(fd);
  #|       const limit = limitMib * 1024 * 1024;
  #|       if (!stat.isFile()) throw new Error('expected a regular file');
  #|       if (stat.size > limit) throw new Error('input exceeds ' + limitMib + ' MiB');
  #|       let bytes = Buffer.allocUnsafe(stat.size + 1);
  #|       let size = 0;
  #|       for (;;) {
  #|         const count = fs.readSync(fd, bytes, size, bytes.length - size, null);
  #|         if (!count) break;
  #|         size += count;
  #|         if (size > limit) throw new Error('input exceeds ' + limitMib + ' MiB');
  #|         if (size === bytes.length) {
  #|           const grown = Buffer.allocUnsafe(Math.min(limit + 1, Math.max(size * 2, 4096)));
  #|           bytes.copy(grown, 0, 0, size);
  #|           bytes = grown;
  #|         }
  #|       }
  #|       return 'T' + new TextDecoder('utf-8', {fatal:true}).decode(bytes.subarray(0, size));
  #|     } finally { fs.closeSync(fd); }
  #|   } catch (error) { return 'E' + error.message; }
  #| }

///|
extern "js" fn write_new(
  path : String,
  contents : String,
  portable : Bool,
) -> String =
  #| (path, contents, portable) => {
  #|   try {
  #|     if (!path) throw new Error('output path must not be empty');
  #|     const fs = process.getBuiltinModule('node:fs');
  #|     const paths = process.getBuiltinModule('node:path');
  #|     const folder = fs.mkdtempSync(paths.join(paths.dirname(path), '.moonclocksync-'));
  #|     const staging = paths.join(folder, 'timeline.csv');
  #|     try {
  #|       fs.writeFileSync(staging, contents, {encoding:'utf8', flag:'wx'});
  #|       try { fs.linkSync(staging, path); }
  #|       catch (error) {
  #|         if (!['EPERM','ENOSYS','ENOTSUP','EOPNOTSUPP','EXDEV','EINVAL'].includes(error.code)) throw error;
  #|         if (!portable) throw new Error('hard-link publication failed (' + error.code + '); choose a different output location or use --portable-output');
  #|         fs.copyFileSync(staging, path, fs.constants.COPYFILE_EXCL);
  #|       }
  #|     } finally {
  #|       try { if (fs.existsSync(staging)) fs.unlinkSync(staging); } finally { fs.rmdirSync(folder); }
  #|     }
  #|     return '';
  #|   } catch (error) { return error.message; }
  #| }

///|
extern "js" fn print_error(message : String) -> Unit = "(message) => console.error(message)"

///|
// Let Node finish flushing the report, including long pulse IDs, before exit.
extern "js" fn set_exit_code(code : Int32) -> Unit = "(code) => { process.exitCode = code; }"

///|
fn read_text(
  path : String,
  limit_mib~ : Int32 = 8,
) -> String raise @clock.ClockError {
  let result = read_utf8(path, limit_mib)
  guard result.strip_prefix("T") is Some(csv) else {
    raise @clock.InvalidInput(
      path,
      result.strip_prefix("E").unwrap_or(result[:]).to_owned(),
    )
  }
  csv.to_owned()
}

///|
fn load(path : String) -> Array[@clock.Event] raise @clock.ClockError {
  @clock.read_log(read_text(path), source=path)
}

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
fn write_timeline(
  reference : Array[@clock.Event],
  device : Array[@clock.Event],
  model : @clock.ClockModel,
  output : String,
  portable : Bool,
) -> Unit raise @clock.ClockError {
  let csv = @clock.timeline_csv(reference, device, model)
  publish_csv(output, csv, portable)
}

///|
fn publish_csv(
  output : String,
  csv : String,
  portable : Bool,
) -> Unit raise @clock.ClockError {
  let error = write_new(output, csv, portable)
  guard error.is_empty() else { raise @clock.InvalidInput(output, error) }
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
  write_timeline(
    reference,
    device,
    fitted.model,
    output,
    options.portable_output,
  )
  report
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
    @clock.read_edge_log(read_text(reference), source=reference),
    @clock.read_edge_log(read_text(device), source=device),
    @clock.read_pulse_anchors(read_text(anchors), source=anchors),
    parse_number(tolerance, "tolerance_ms"),
    options.edge,
  )
}

///|
fn run(args : ArrayView[String]) -> Unit raise @clock.ClockError {
  match args {
    [] | ["-h"] | ["--help"] => {
      println(usage)
      return
    }
    ["--version"] => {
      println(@clock.version())
      return
    }
    _ => ()
  }
  let command = args[0]
  if command == "plan" {
    let plan = parse_plan(args[1:])
    if plan.recommended is None ||
      (
        plan.candidate is Some(grid) &&
        (!grid.within_budget || !grid.enough_markers)
      ) {
      set_exit_code(3)
    }
    println(with_generator(Json(plan)).stringify(indent=2))
    return
  }
  let options = parse_options(command, args[1:])
  let report : Json = match (command, options.paths) {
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
          @clock.read_edge_log(read_text(reference), source=reference),
          @clock.read_edge_log(read_text(device), source=device),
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
  println(with_generator(report).stringify(indent=2))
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
