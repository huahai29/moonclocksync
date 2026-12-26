///|
test "a bundle replaces the positional timeline and always records the receipt" {
  for
    (command, inputs) in [
      ("align", ["r", "d"]),
      ("apply", ["model", "device"]),
      ("align-edges", ["r", "d", "anchors", "2"]),
      ("align-sessions", ["r", "d"]),
      ("sync", ["PLC", "marks", "events"]),
    ] {
    for
      args in [
        ["--bundle-out", "批次 1"] + inputs,
        inputs + ["--receipt", "--bundle-out", "批次 1"],
      ] {
      let parsed = parse_options(command, args[:])
      assert_eq(parsed.paths, inputs + ["批次 1"])
      assert_eq(parsed.bundle_out, Some("批次 1"))
      assert_true(parsed.delivery is NoTimeline)
      assert_true(parsed.receipt)
      assert_false(parsed.portable_output)
    }
  }
  let regular = parse_options("align", ["--", "ref", "dev", "--bundle-out"])
  assert_eq(regular.paths, ["ref", "dev", "--bundle-out"])
  assert_true(regular.bundle_out is None)
  assert_false(regular.receipt)
}

///|
test "incompatible bundle flags and missing or duplicate destinations fail before output" {
  for
    (cmd, args) in [
      ("align", ["ref", "dev", "--bundle-out"]),
      ("align", ["ref", "dev", "--bundle-out", "--strict"]),
      ("align", ["ref", "dev", "--bundle-out", " "]),
      ("align", ["ref", "dev", "out", "--bundle-out", "dir"]),
      ("align", ["ref", "dev", "--report-out", "x", "--bundle-out", "dir"]),
      ("apply", ["m", "d", "--bundle-out", "dir", "--portable-output"]),
      ("sync", ["R", "s", "e", "--bundle-out", "dir", "--html"]),
      ("sync", ["R", "s", "e", "--bundle-out", "a", "--bundle-out", "b"]),
      ("verify", ["ref", "dev", "--bundle-out", "dir"]),
    ] {
    let rejected = try {
      ignore(parse_options(cmd, args[:]))
      false
    } catch {
      @clock.InvalidInput(_, _) => true
      _ => false
    }
    assert_true(rejected)
  }
}
