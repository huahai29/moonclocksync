///|
extern "js" fn read_utf8(path : String) -> String =
  #| (path) => {
  #|   try {
  #|     const fs = process.getBuiltinModule('node:fs');
  #|     const fd = fs.openSync(path, fs.constants.O_RDONLY | fs.constants.O_NONBLOCK);
  #|     try {
  #|       if (!fs.fstatSync(fd).isFile()) throw new Error('expected a regular file');
  #|       const limit = 8 * 1024 * 1024;
  #|       const bytes = Buffer.alloc(limit + 1);
  #|       let size = 0;
  #|       while (size < bytes.length) {
  #|         const count = fs.readSync(fd, bytes, size, bytes.length - size, null);
  #|         if (!count) break;
  #|         size += count;
  #|       }
  #|       if (size > limit) throw new Error('input exceeds 8 MiB');
  #|       return 'T' + new TextDecoder('utf-8', {fatal:true}).decode(bytes.subarray(0, size));
  #|     } finally {
  #|       fs.closeSync(fd);
  #|     }
  #|   } catch (error) { return 'E' + error.message; }
  #| }

///|
extern "js" fn write_new(path : String, contents : String) -> String =
  #| (path, contents) => {
  #|   try {
  #|     const fs = process.getBuiltinModule('node:fs');
  #|     const paths = process.getBuiltinModule('node:path');
  #|     const folder = fs.mkdtempSync(paths.join(paths.dirname(path), '.moonclocksync-'));
  #|     const staging = paths.join(folder, 'timeline.csv');
  #|     try {
  #|       fs.writeFileSync(staging, contents, {encoding:'utf8', flag:'wx'});
  #|       fs.linkSync(staging, path);
  #|     } finally {
  #|       try { if (fs.existsSync(staging)) fs.unlinkSync(staging); } finally { fs.rmdirSync(folder); }
  #|     }
  #|     return '';
  #|   } catch (error) { return error.message; }
  #| }

///|
extern "js" fn print_error(message : String) -> Unit = "(message) => console.error(message)"

///|
fn read_text(path : String) -> String raise @clock.ClockError {
  let result = read_utf8(path)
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
let usage : String =
  #|MoonClockSync
  #|  align REFERENCE.csv DEVICE.csv NEW_TIMELINE.csv [--piecewise|--auto]
  #|  verify REFERENCE.csv DEVICE.csv
  #|  match-edges REFERENCE.csv DEVICE.csv ANCHORS.csv TOLERANCE_MS
  #|  align-edges REFERENCE.csv DEVICE.csv ANCHORS.csv TOLERANCE_MS NEW_TIMELINE.csv [--piecewise|--auto]

///|
priv enum CalibrationMode {
  Linear
  Piecewise
  Auto
}

///|
fn mode_from_args(
  args : ArrayView[String],
) -> CalibrationMode raise @clock.ClockError {
  match args {
    [] => Linear
    ["--piecewise"] => Piecewise
    ["--auto"] => Auto
    _ => raise @clock.InvalidInput("arguments", usage)
  }
}

///|
fn align(
  reference : Array[@clock.Event],
  device : Array[@clock.Event],
  output : String,
  mode : CalibrationMode,
) -> @clock.Calibration raise @clock.ClockError {
  let calibration = match mode {
    Linear => @clock.calibrate(reference, device)
    Piecewise => @clock.calibrate_piecewise(reference, device)
    Auto => @clock.calibrate_auto(reference, device)
  }
  let timeline = @clock.timeline_csv(reference, device, calibration.model)
  let error = write_new(output, timeline)
  guard error.is_empty() else { raise @clock.InvalidInput(output, error) }
  calibration
}

///|
fn match_edge_files(
  reference : String,
  device : String,
  anchors : String,
  tolerance : String,
) -> @clock.EdgeMatch raise @clock.ClockError {
  let tolerance_ms = @string.parse_double(tolerance[:]) catch {
    _ =>
      raise @clock.InvalidInput(
        "tolerance_ms", "Expected a number in milliseconds",
      )
  }
  @clock.match_edges(
    @clock.read_edge_log(read_text(reference), source=reference),
    @clock.read_edge_log(read_text(device), source=device),
    @clock.read_pulse_anchors(read_text(anchors), source=anchors),
    tolerance_ms,
  )
}

///|
fn run(args : ArrayView[String]) -> Unit raise @clock.ClockError {
  let report : Json = match args {
    [] | ["-h"] | ["--help"] => {
      println(usage)
      return
    }
    ["align", reference, device, output, .. options] => {
      let mode = mode_from_args(options)
      Json(align(load(reference), load(device), output, mode))
    }
    ["verify", reference, device] =>
      Json(@clock.verify(load(reference), load(device)))
    ["match-edges", reference, device, anchors, tolerance] =>
      Json(match_edge_files(reference, device, anchors, tolerance).report)
    ["align-edges", reference, device, anchors, tolerance, output, .. options] => {
      let mode = mode_from_args(options)
      let result = match_edge_files(reference, device, anchors, tolerance)
      let trusted = result.report.trusted_pairs
      let inferred = result.report.inferred_pairs
      guard trusted + inferred >= 3 else {
        raise @clock.CalibrationError(
          "Only \{trusted} trusted and \{inferred} inferred pairs. Alignment needs at least three pairs. Run match-edges for diagnostics.",
        )
      }
      let calibration = align(result.reference, result.device, output, mode)
      { "matching": Json(result.report), "calibration": Json(calibration) }
    }
    _ => raise @clock.InvalidInput("arguments", usage)
  }
  println(report.stringify(indent=2))
}

///|
fn main {
  run(@env.args()[2:]) catch {
    @clock.InvalidInput(source, message) => {
      print_error("\{source}: \{message}")
      @env.exit(2)
    }
    @clock.CalibrationError(message) => {
      print_error(message)
      @env.exit(2)
    }
  }
}
