///|
let usage : String =
  #|MoonClockSync
  #|  demo [--html]
  #|  plan DURATION_S --max-error-ms E --max-rate-ppm P [--anchor-error-ms J] [--model-margin-ms M]
  #|    [--max-consecutive-losses K] [--min-shared N] [--markers N]
  #|  align REFERENCE.csv DEVICE.csv NEW_TIMELINE.csv [--piecewise|--auto]
  #|  align-sessions REFERENCE.csv DEVICE.csv NEW_TIMELINE.csv [--piecewise|--auto]
  #|  verify REFERENCE.csv DEVICE.csv
  #|  match-edges REFERENCE.csv DEVICE.csv ANCHORS.csv TOLERANCE_MS
  #|  probe-edges REFERENCE.csv DEVICE.csv [ANCHORS.csv] --max-rate-ppm NUMBER [--min-shared N] [--anchor-error-ms NUMBER]
  #|  verify-edges REFERENCE.csv DEVICE.csv ANCHORS.csv TOLERANCE_MS
  #|  align-edges REFERENCE.csv DEVICE.csv ANCHORS.csv TOLERANCE_MS NEW_TIMELINE.csv [--piecewise|--auto]
  #|  apply MODEL.json DEVICE.csv NEW_TIMELINE.csv
  #|  check-model MODEL.json REFERENCE.csv DEVICE.csv [--max-error-ms NUMBER]
  #|  audit MODEL.json CHECK_REF.csv CHECK_DEV.csv --max-error-ms NUMBER [--independent]
  #|  explain MODEL.json CHECK_REF.csv CHECK_DEV.csv --event N --max-error-ms NUMBER [--independent]
  #|  diff OLD.json NEW.json CHECK_REF.csv CHECK_DEV.csv --max-error-ms NUMBER [--independent]
  #|  audit, explain and diff accept --training REF.csv DEV.csv, --events DEVICE.csv and --session ID.
  #|  trace-sync REFERENCE MARKS.csv CLOCK TIME_S --max-rate-ppm P --max-error-ms E [--anchor-error-ms J]
  #|  sync REFERENCE MARKS.csv EVENTS.csv [NEW_TIMELINE.csv] --max-rate-ppm P --max-error-ms E [--anchor-error-ms J] [--html|--summary]
  #|  network MARKS.csv QUERIES.csv --max-rate-ppm P [--anchor-error-ms J] [--html]
  #|  inspect-staging DIRECTORY
  #|  verify-receipt REPORT.json TIMELINE.csv
  #|  --version
  #|Strict: --strict --max-error-ms NUMBER [--evidence REFERENCE.csv DEVICE.csv | --independent]
  #|  --min-shared N, --min-coverage FRACTION, --min-span-s SECONDS, --max-gap-s SECONDS, --anchor-error-ms NUMBER
  #|Options: --config FILE, --max-rate-ppm NUMBER, --refine, --extrapolate-s NUMBER, --portable-output, --receipt

///|
priv struct CommandOptions {
  paths : Array[String]
  calibration : @clock.CalibrationOptions
  mode : @clock.CalibrationMode
  edge : @clock.EdgeMatchingOptions
  max_error_ms : Double?
  portable_output : Bool
  summary : Bool
  html : Bool
  receipt : Bool
  mut published : Bool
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
  let mut config = @clock.CalibrationOptions::default()
  let mut edge = @clock.EdgeMatchingOptions::default()
  let mut max_error_ms = None
  let mut portable_output = false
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
      "--summary" if joint => summary = true
      "--html" if network && !trace => html = true
      "--receipt" if accepts_output || joint => receipt = true
      "--portable-output" if accepts_output || joint => portable_output = true
      "--refine" if accepts_edge => edge = { ..edge, refine: true, }
      "--max-error-ms" if accepts_audit || joint || trace => {
        guard i < args.length() else {
          raise @clock.InvalidInput(arg, "Missing option value")
        }
        max_error_ms = Some(parse_number(args[i], arg))
        i += 1
      }
      "--strict" if accepts_audit => strict = true
      "--events" | "--session" if inspect_saved => {
        guard i < args.length() && !args[i].trim().is_empty() else {
          raise @clock.InvalidInput(arg, "Missing option value")
        }
        if arg == "--events" {
          event_path = Some(args[i])
        } else {
          session_id = Some(args[i].trim().to_owned())
        }
        i += 1
      }
      "--event" if command == "explain" => {
        guard i < args.length() else {
          raise @clock.InvalidInput(arg, "Missing event number")
        }
        let n = @string.parse_int(args[i][:], radix=10) catch {
          _ => raise @clock.InvalidInput(arg, "Expected a positive integer")
        }
        event_number = Some(n)
        i += 1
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
        guard i + 1 < args.length() else {
          raise @clock.InvalidInput(arg, "Expected reference and device files")
        }
        if arg == "--training" {
          training = Some((args[i], args[i + 1]))
        } else {
          evidence = Some((args[i], args[i + 1]))
          gates = { ..gates, independent: true, }
        }
        i += 2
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
  if (needs_strict || (accepts_output && max_error_ms is Some(_))) &&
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
    receipt,
    summary,
    html,
    published: false,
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
