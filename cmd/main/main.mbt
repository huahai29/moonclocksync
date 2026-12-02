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
fn load(path : String) -> Array[@clock.Event] raise @clock.ClockError {
  let result = read_utf8(path)
  guard result.strip_prefix("T") is Some(csv) else {
    raise @clock.InvalidInput(
      path,
      result.strip_prefix("E").unwrap_or(result[:]).to_owned(),
    )
  }
  @clock.read_log(csv.to_owned(), source=path)
}

///|
let usage : String =
  #|MoonClockSync
  #|  align REFERENCE.csv DEVICE.csv NEW_TIMELINE.csv [--piecewise|--auto]
  #|  verify REFERENCE.csv DEVICE.csv

///|
priv enum CalibrationMode {
  Linear
  Piecewise
  Auto
}

///|
fn align(
  reference_path : String,
  device_path : String,
  output : String,
  mode : CalibrationMode,
) -> Unit raise @clock.ClockError {
  let reference = load(reference_path)
  let device = load(device_path)
  let calibration = match mode {
    Linear => @clock.calibrate(reference, device)
    Piecewise => @clock.calibrate_piecewise(reference, device)
    Auto => @clock.calibrate_auto(reference, device)
  }
  let timeline = @clock.timeline_csv(reference, device, calibration.model)
  let error = write_new(output, timeline)
  guard error.is_empty() else { raise @clock.InvalidInput(output, error) }
  println(Json(calibration).stringify(indent=2))
}

///|
fn run(args : ArrayView[String]) -> Unit raise @clock.ClockError {
  match args {
    [] | ["-h"] | ["--help"] => println(usage)
    ["align", reference_path, device_path, output] =>
      align(reference_path, device_path, output, Linear)
    ["align", reference_path, device_path, output, "--piecewise"] =>
      align(reference_path, device_path, output, Piecewise)
    ["align", reference_path, device_path, output, "--auto"] =>
      align(reference_path, device_path, output, Auto)
    ["verify", reference_path, device_path] =>
      println(
        Json(@clock.verify(load(reference_path), load(device_path))).stringify(
          indent=2,
        ),
      )
    _ => raise @clock.InvalidInput("arguments", usage)
  }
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
