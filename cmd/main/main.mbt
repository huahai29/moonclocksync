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
fn run(args : ArrayView[String]) -> Unit raise @clock.ClockError {
  if show_help(args) {
    return
  }
  match args {
    ["--version"] => {
      print_report(@clock.version(), false)
      return
    }
    _ => ()
  }
  let command = args[0]
  if command == "plan" {
    let (plan, output, portable) = parse_plan(args[1:])
    if plan.recommended is None ||
      (
        plan.candidate is Some(grid) &&
        (!grid.within_budget || !grid.enough_markers)
      ) {
      set_exit_code(3)
    }
    deliver_report(output, portable, None, () => {
      (with_generator(Json(plan)).stringify(indent=2), false)
    })
    return
  }
  let options = parse_options(command, args[1:])
  if options.bundle_out is Some(dir) {
    deliver_bundle(dir, command, options)
    return
  }
  let timeline = match (command, options.paths) {
    ("align" | "align-sessions" | "apply", [_, _, output])
    | ("align-edges", [_, _, _, _, output])
    | ("sync", [_, _, _, output]) => Some(output)
    _ => None
  }
  deliver_report(options.report_out, options.portable_output, timeline, () => {
    let text = render_command(command, options)
    (text, options.delivery is FilePublished)
  })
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
