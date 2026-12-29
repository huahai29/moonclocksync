///|
test "CLI floating options reject exponent cancellation beyond the numeric limit" {
  for
    token in [
      "0." + String::make(65535, '0') + "1e655360",
      "1" + String::make(65536, '0') + "e-655360",
      "0." + String::make(4095, '0'),
    ] {
    let rejected = try {
      ignore(parse_number(token, "--max-error-ms"))
      false
    } catch {
      @clock.InvalidInput("--max-error-ms", _) => true
      _ => false
    }
    assert_true(rejected)
  }
  assert_eq(
    parse_number("0." + String::make(4088, '0') + "1e4089", "rate"),
    1.0,
  )
  assert_eq(parse_number("1.25e-2", "rate"), 0.0125)
}

///|
test "each command advertises exactly the flags its parser recognizes" {
  let advertised : Map[String, Map[String, Bool]] = Map([])
  let flags : Map[String, Bool] = Map([])
  for item in command_list() {
    if item.name == "help" {
      continue
    }
    let own : Map[String, Bool] = Map([])
    for part in [item.arguments] + item.options {
      for token in part.split(" ") {
        let flag = token.trim(chars="()[]").to_owned()
        if flag.has_prefix("--") {
          own.set(flag, true)
          flags.set(flag, true)
        }
      }
    }
    advertised.set(item.name, own)
  }
  // Missing operands and incompatible combinations still identify known
  // switches. Only the explicit unsupported-option branch denotes absence.
  for name, own in advertised.iter2() {
    for flag in flags.keys() {
      let recognized = try {
        if name == "plan" {
          ignore(parse_plan([flag]))
        } else {
          ignore(parse_options(name, [flag]))
        }
        true
      } catch {
        @clock.InvalidInput(_, why) =>
          !why.has_prefix("Unsupported option for ")
        other => raise other
      }
      if recognized != own.contains(flag) {
        fail("Help mismatch for \{name} \{flag}")
      }
    }
  }
}
