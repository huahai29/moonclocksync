///|
priv enum DeliveryState {
  NoTimeline
  FilePublished(String?)
  CheckedBundle(CheckedDirectory)
  StagedBundle(Stage)
}

///|
priv struct CommandOptions {
  paths : Array[String]
  config_path : String?
  mode : @clock.CalibrationMode
  edge : @clock.EdgeMatchingOptions
  max_error_ms : Double?
  portable_output : Bool
  report_out : String?
  details : Bool
  summary : Bool
  html : Bool
  receipt : Bool
  reusable_report : Bool
  bundle_out : String?
  mut delivery : DeliveryState
  strict : @clock.AuditPolicy?
  probe : @clock.AuditPolicy?
  evidence : (String, String)?
  training : (String, String)?
  event_path : String?
  event_number : Int32?
  session_id : String?
}

///|
fn parse_number(
  value : String,
  field : String,
) -> Double raise @clock.ClockError {
  // Match the library's MAX_NUMBER_UNITS limit before exponent parsing.
  guard value.length() <= 4096 else {
    raise @clock.InvalidInput(field, "Number exceeds 4096 characters")
  }
  let number = @string.parse_double(value[:]) catch {
    _ => raise @clock.InvalidInput(field, "Expected a finite number")
  }
  guard number.is_finite() else {
    raise @clock.InvalidInput(field, "Expected a finite number")
  }
  // Underflow of a positive rate or measurement error would weaken a gate.
  if number == 0.0 {
    for c in value {
      if c == 'e' || c == 'E' {
        break
      }
      if c >= '1' && c <= '9' {
        raise @clock.InvalidInput(field, "Nonzero number underflowed to zero")
      }
    }
  }
  number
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
  let mut config_path = None
  let mut edge = @clock.EdgeMatchingOptions::default()
  let mut max_error_ms = None
  let mut portable_output = false
  let mut report_out = None
  let mut bundle_out = None
  let mut details = false
  let mut receipt = false
  let inspect_saved = command == "audit" ||
    command == "explain" ||
    command == "diff"
  let mut strict = inspect_saved
  let mut event_path = None
  let mut event_number = None
  let mut session_id = None
  let mut gates = @clock.AuditPolicy::new(0.0)
  let mut evidence = None
  let mut training = None
  let mut needs_strict = false
  let accepts_audit = accepts_output ||
    command == "check-model" ||
    inspect_saved
  let joint = command == "sync"
  let trace = command == "trace-sync"
  let network = command == "network" || joint || trace
  let mut summary = false
  let mut html = false
  let probe = command == "probe-edges" || network
  let mut options = true
  let mut i = 0
  // Consume option operands here, before considering option-like names
  // or a literal -- as new tokens. A missing value always identifies its flag.
  fn take(flag : String) -> String raise @clock.ClockError {
    guard i < args.length() else {
      raise @clock.InvalidInput(flag, "Missing option value")
    }
    let value = args[i]
    i += 1
    value
  }
  while i < args.length() {
    let arg = args[i]
    i += 1
    if !options || !arg.has_prefix("--") {
      paths.push(arg)
      continue
    }
    if arg == "--" && command != "demo" {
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
      "--summary" if joint => summary = true
      "--html" if (network && !trace) || command == "demo" => html = true
      "--details" if command == "inspect-staging" => details = true
      "--report-out" => report_out = Some(report_file(take(arg)))
      "--bundle-out" if accepts_output || joint => {
        let dir = take(arg)
        guard !dir.trim().is_empty() && !dir.has_prefix("--") else {
          raise @clock.InvalidInput(
            arg, "Expected a new directory, use ./ for a name beginning with --",
          )
        }
        bundle_out = Some(dir)
      }
      "--receipt" if accepts_output || joint => receipt = true
      "--portable-output" => portable_output = true
      "--refine" if accepts_edge => edge = { ..edge, refine: true, }
      "--max-error-ms" if accepts_audit || joint || trace =>
        max_error_ms = Some(parse_number(take(arg), arg))
      "--strict" if accepts_audit => strict = true
      "--events" | "--session" if inspect_saved ||
        (command == "check-model" && arg == "--session") => {
        let value = take(arg)
        guard !value.trim().is_empty() else {
          raise @clock.InvalidInput(arg, "Missing option value")
        }
        if arg == "--events" {
          event_path = Some(value)
        } else {
          needs_strict = true
          session_id = Some(value.trim().to_owned())
        }
      }
      "--event" if command == "explain" => {
        let raw = take(arg)
        guard !raw.is_empty() && raw.iter().all(c => c >= '0' && c <= '9') else {
          raise @clock.InvalidInput(arg, "Expected a positive integer")
        }
        let n = @string.parse_int(raw[:], radix=10) catch {
          _ => raise @clock.InvalidInput(arg, "Expected a positive integer")
        }
        guard n > 0 else {
          raise @clock.InvalidInput(arg, "Expected a positive integer")
        }
        event_number = Some(n)
      }
      "--independent" if command == "check-model" || inspect_saved => {
        needs_strict = true
        gates = { ..gates, independent: true, }
      }
      "--evidence" | "--training" if (arg == "--evidence" && accepts_output) ||
        (
          arg == "--training" &&
          (inspect_saved || command == "check-model" || command == "apply")
        ) => {
        let reference = take(arg)
        let device = take(arg)
        if arg == "--training" {
          training = Some((reference, device))
        } else {
          evidence = Some((reference, device))
          gates = { ..gates, independent: true, }
        }
        needs_strict = true
      }
      "--min-shared"
      | "--min-coverage"
      | "--min-span-s"
      | "--max-gap-s"
      | "--anchor-error-ms" if accepts_audit ||
        (
          probe &&
          ((!network && arg == "--min-shared") || arg == "--anchor-error-ms")
        ) => {
        needs_strict = true
        gates = update_gate(gates, arg, take(arg))
      }
      "--config" if accepts_config => config_path = Some(take(arg))
      "--max-rate-ppm" | "--extrapolate-s" if accepts_edge ||
        ((accepts_audit || probe) && arg == "--max-rate-ppm") => {
        let number = parse_number(take(arg), arg)
        if arg == "--max-rate-ppm" {
          if !accepts_edge {
            needs_strict = true
          }
          gates = { ..gates, max_rate_ppm: Some(number), }
          edge = { ..edge, max_rate_ppm: Some(number), }
        } else {
          edge = { ..edge, extrapolate_s: number, }
        }
      }
      _ => raise @clock.InvalidInput(arg, "Unsupported option for \{command}")
    }
  }
  if (needs_strict || (accepts_output && max_error_ms is Some(_))) &&
    !strict &&
    !probe {
    raise @clock.InvalidInput(command, "Audit options require --strict")
  }
  guard !portable_output || accepts_output || joint || report_out is Some(_) else {
    raise @clock.InvalidInput("--portable-output", "Expected an output file")
  }
  if bundle_out is Some(dir) {
    guard !portable_output && report_out is None && !html else {
      raise @clock.InvalidInput(
        "--bundle-out", "Cannot combine with --report-out, --portable-output or --html",
      )
    }
    let inputs = match command {
      "align-edges" => 4
      "sync" => 3
      _ => 2
    }
    guard paths.length() == inputs else {
      raise @clock.InvalidInput(
        "--bundle-out",
        "Expected \{inputs} inputs and no separate CSV output",
      )
    }
    // The regular command handlers consume the selected destination in
    // the same position. Only publish_csv may route it to the filesystem.
    paths.push(dir)
    receipt = true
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
    config_path,
    mode,
    edge,
    max_error_ms,
    portable_output,
    report_out,
    details,
    receipt,
    reusable_report: accepts_mode && bundle_out is None,
    summary,
    html,
    bundle_out,
    delivery: NoTimeline,
    strict,
    probe: if probe {
      Some(gates)
    } else {
      None
    },
    evidence,
    training,
    event_path,
    event_number,
    session_id,
  }
}

///|
// Opening a user-supplied configuration is part of executing the command.
// The output preflight must have succeeded before any input file is read.
fn CommandOptions::calibration(
  self : CommandOptions,
) -> @clock.CalibrationOptions raise @clock.ClockError {
  match self.config_path {
    None => @clock.CalibrationOptions::default()
    Some(path) => @clock.read_calibration_options(read_json(path))
  }
}
