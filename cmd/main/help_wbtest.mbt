///|
test "the catalogue drives all three command help forms" {
  let commands = command_list()
  let names : Map[String, Bool] = Map([])
  for cmd in commands {
    let name = cmd.name
    assert_false(names.contains(name))
    names.set(name, true)
    let detail = help_request(["help", name]).unwrap()
    assert_eq(help_request([name, "--help"]), Some(detail))
    assert_eq(help_request(["--help", name]), Some(detail))
    assert_true(usage().contains(name))
    assert_true(detail.contains(cmd.summary))
    assert_true(detail.contains(cmd.note))
    assert_true(detail.contains(cmd.arguments))
    for option in cmd.options {
      assert_true(detail.contains(option))
    }
    for code in cmd.exit_codes {
      assert_true(detail.contains(exit_meaning(code)))
    }
    assert_eq(cmd.example[0], name)
  }
  assert_eq(help_request([]), Some(usage()))
  assert_eq(help_request(["-h"]), Some(usage()))
  assert_eq(help_request(["--help"]), Some(usage()))
  assert_eq(help_request(["help"]), Some(usage()))
}

///|
test "help cannot consume a positional argument or an option value" {
  for
    args in [
      ["verify", "--", "--help", "device.csv"],
      ["inspect-staging", "--", "--help"],
      ["audit", "--session", "--help"],
      ["verify", "--config", "--help"],
      ["--version"],
    ] {
    assert_true(help_request(args) is None)
  }
  for
    args in [
      ["help", "unknown"],
      ["--help", "unknown"],
      ["unknown", "--help"],
      ["help", "sync", "--html"],
    ] {
    let rejected = try {
      ignore(help_request(args))
      false
    } catch {
      @clock.InvalidInput("help", _) => true
      _ => false
    }
    assert_true(rejected)
  }
}
