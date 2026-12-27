///|
test "plan identifies duplicate, unsupported and missing options before consuming operands" {
  let base = ["7200", "--max-rate-ppm", "50", "--max-error-ms", "1"]
  for
    (flags, expected) in [
      (
        ["--portable-output", "--portable-output", "--report-out", "a.json"],
        "--portable-output: Duplicate or conflicting option",
      ),
      (
        ["--portable-output", "--portable-output"],
        "--portable-output: Duplicate or conflicting option",
      ),
      (["--max-rate-ppm"], "--max-rate-ppm: Duplicate or conflicting option"),
      (["--unknown"], "--unknown: Unsupported option for plan"),
      (["--markers"], "--markers: Missing option value"),
    ] {
    let args = base + flags
    let message = try {
      ignore(parse_plan(args[:]))
      "accepted"
    } catch {
      @clock.InvalidInput(field, reason) => "\{field}: \{reason}"
      _ => "unexpected error"
    }
    assert_eq(message, expected)
  }
  let valid = ["--portable-output", "--report-out", "a.json"] + base
  let (_, output, portable) = parse_plan(valid[:])
  assert_eq(output, Some("a.json"))
  assert_true(portable)
}
