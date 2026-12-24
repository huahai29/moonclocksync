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
let usage : String =
  #|MoonClockSync
  #|  align REFERENCE.csv DEVICE.csv NEW_TIMELINE.csv [--piecewise|--auto]
  #|  align-sessions REFERENCE.csv DEVICE.csv NEW_TIMELINE.csv [--piecewise|--auto]
  #|  verify REFERENCE.csv DEVICE.csv
  #|  match-edges REFERENCE.csv DEVICE.csv ANCHORS.csv TOLERANCE_MS
  #|  probe-edges REFERENCE.csv DEVICE.csv [ANCHORS.csv] --max-rate-ppm NUMBER [--min-shared N] [--anchor-error-ms NUMBER]
  #|  verify-edges REFERENCE.csv DEVICE.csv ANCHORS.csv TOLERANCE_MS
  #|  align-edges REFERENCE.csv DEVICE.csv ANCHORS.csv TOLERANCE_MS NEW_TIMELINE.csv [--piecewise|--auto]
  #|  apply MODEL.json DEVICE.csv NEW_TIMELINE.csv
  #|  check-model MODEL.json REFERENCE.csv DEVICE.csv [--max-error-ms NUMBER]
  #|  --version
  #|Strict: --strict --max-error-ms NUMBER [--evidence REFERENCE.csv DEVICE.csv | --independent]
  #|  --min-shared N, --min-coverage FRACTION, --min-span-s SECONDS, --max-gap-s SECONDS, --anchor-error-ms NUMBER
  #|Options: --config FILE, --max-rate-ppm NUMBER, --refine, --extrapolate-s NUMBER, --portable-output

///|
priv struct CommandOptions {
  paths : Array[String]
  calibration : @clock.CalibrationOptions
  mode : @clock.CalibrationMode
  edge : @clock.EdgeMatchingOptions
  max_error_ms : Double?
  portable_output : Bool
  strict : @clock.AuditPolicy?
  probe : @clock.AuditPolicy?
  evidence : (String, String)?
}

///|
fn parse_number(
  value : String,
  field : String,
) -> Double raise @clock.ClockError {
  let number = @string.parse_double(value[:]) catch {
    _ => raise @clock.InvalidInput(field, "Expected a finite number")
  }
  guard number.is_finite() else {
    raise @clock.InvalidInput(field, "Expected a finite number")
  }
  number
}

///|
fn read_json(
  path : String,
  limit_mib~ : Int32 = 8,
) -> Json raise @clock.ClockError {
  let text = read_text(path, limit_mib~)
  @json.parse(text[:], reject_duplicate_keys=true) catch {
    error => raise @clock.InvalidInput(path, "Invalid JSON: \{error}")
  }
}

///|
fn load_model(path : String) -> @clock.ClockModel raise @clock.ClockError {
  @clock.read_clock_model(read_json(path, limit_mib=64))
}

///|
fn parse_options(
  command : String,
  args : ArrayView[String],
) -> CommandOptions raise @clock.ClockError {
  let accepts_edge = command == "match-edges" ||
    command == "align-edges" ||
    command == "verify-edges"
  let accepts_mode = command == "align" ||
    command == "align-edges" ||
    command == "align-sessions"
  let accepts_config = accepts_mode ||
    command == "verify" ||
    command == "verify-edges"
  let accepts_output = accepts_mode || command == "apply"
  let paths : Array[String] = []
  let seen : Map[String, Bool] = Map([])
  let mut mode : @clock.CalibrationMode = Linear
  let mut config = @clock.CalibrationOptions::default()
  let mut edge = @clock.EdgeMatchingOptions::default()
  let mut max_error_ms = None
  let mut portable_output = false
  let mut strict = false
  let mut gates = @clock.AuditPolicy::new(0.0)
  let mut evidence = None
  let mut needs_strict = false
  let accepts_audit = accepts_mode || command == "check-model"
  let probe = command == "probe-edges"
  let mut options = true
  let mut i = 0
  while i < args.length() {
    let arg = args[i]
    i += 1
    if !options || !arg.has_prefix("--") {
      paths.push(arg)
      continue
    }
    if arg == "--" {
      options = false
      continue
    }
    let group = if arg == "--auto" || arg == "--piecewise" {
      "mode"
    } else {
      arg
    }
    guard !seen.contains(group) else {
      raise @clock.InvalidInput(arg, "Duplicate or conflicting option")
    }
    seen.set(group, true)
    match arg {
      "--auto" if accepts_mode => mode = Auto
      "--piecewise" if accepts_mode => mode = Piecewise
      "--portable-output" if accepts_output => portable_output = true
      "--refine" if accepts_edge => edge = { ..edge, refine: true, }
      "--max-error-ms" if accepts_audit => {
        guard i < args.length() else {
          raise @clock.InvalidInput(arg, "Missing option value")
        }
        max_error_ms = Some(parse_number(args[i], arg))
        i += 1
      }
      "--strict" if accepts_audit => strict = true
      "--independent" if command == "check-model" => {
        needs_strict = true
        gates = { ..gates, independent: true, }
      }
      "--evidence" if accepts_mode => {
        guard i + 1 < args.length() else {
          raise @clock.InvalidInput(
            arg, "Expected reference and device evidence files",
          )
        }
        evidence = Some((args[i], args[i + 1]))
        i += 2
        needs_strict = true
        gates = { ..gates, independent: true, }
      }
      "--min-shared"
      | "--min-coverage"
      | "--min-span-s"
      | "--max-gap-s"
      | "--anchor-error-ms" if accepts_audit ||
        (probe && (arg == "--min-shared" || arg == "--anchor-error-ms")) => {
        guard i < args.length() else {
          raise @clock.InvalidInput(arg, "Missing option value")
        }
        needs_strict = true
        gates = update_gate(gates, arg, args[i])
        i += 1
      }
      "--config" if accepts_config => {
        guard i < args.length() else {
          raise @clock.InvalidInput(arg, "Missing option value")
        }
        config = @clock.read_calibration_options(read_json(args[i]))
        i += 1
      }
      "--max-rate-ppm" | "--extrapolate-s" if accepts_edge ||
        ((accepts_audit || probe) && arg == "--max-rate-ppm") => {
        guard i < args.length() else {
          raise @clock.InvalidInput(arg, "Missing option value")
        }
        let number = parse_number(args[i], arg)
        if arg == "--max-rate-ppm" {
          if !accepts_edge {
            needs_strict = true
          }
          gates = { ..gates, max_rate_ppm: Some(number), }
          edge = { ..edge, max_rate_ppm: Some(number), }
        } else {
          edge = { ..edge, extrapolate_s: number, }
        }
        i += 1
      }
      _ => raise @clock.InvalidInput(arg, "Unsupported option for \{command}")
    }
  }
  if (needs_strict || (accepts_mode && max_error_ms is Some(_))) &&
    !strict &&
    !probe {
    raise @clock.InvalidInput(command, "Audit options require --strict")
  }
  let strict = if strict {
    guard max_error_ms is Some(limit) else {
      raise @clock.InvalidInput(command, "Strict checks require --max-error-ms")
    }
    Some({ ..gates, max_error_ms: limit, })
  } else {
    None
  }
  {
    paths,
    calibration: config,
    mode,
    edge,
    max_error_ms,
    portable_output,
    strict,
    probe: if probe {
      Some(gates)
    } else {
      None
    },
    evidence,
  }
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
    let (r, d) = match options.evidence {
      Some((r, d)) => (load(r), load(d))
      None => ([], [])
    }
    let audit = @clock.audit_model(
      fitted.model,
      r,
      d,
      policy,
      training=(reference, device),
    )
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
    ("apply", [model_path, device_path, output]) => {
      let model = load_model(model_path)
      let device = @clock.read_device_log(
        read_text(device_path),
        source=device_path,
      )
      write_timeline([], device, model, output, options.portable_output)
      { "applied_rows": Json(device.length()) }
    }
    ("check-model", [model_path, reference, device]) if options.strict
      is Some(policy) => {
      let audit = @clock.audit_model(
        load_model(model_path),
        load(reference),
        load(device),
        policy,
      )
      ignore(gate_passed(audit.status))
      Json(audit)
    }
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
