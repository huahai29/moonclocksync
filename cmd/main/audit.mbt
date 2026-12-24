///|
fn update_gate(
  policy : @clock.AuditPolicy,
  key : String,
  value : String,
) -> @clock.AuditPolicy raise @clock.ClockError {
  let n = parse_number(value, key)
  match key {
    "--min-shared" => {
      guard n >= 2.0 && n <= 100000.0 && n.floor() == n else {
        raise @clock.InvalidInput(
          key, "Expected an integer between 2 and 100000",
        )
      }
      { ..policy, min_shared: n.to_int(), }
    }
    "--min-coverage" => { ..policy, min_coverage: n, }
    "--min-span-s" => { ..policy, min_span_s: n, }
    "--max-gap-s" => { ..policy, max_gap_s: Some(n), }
    _ => { ..policy, anchor_error_ms: n, }
  }
}

///|
fn gate_passed(status : @clock.AuditStatus) -> Bool {
  match status {
    Passed => return true
    Exceeded => set_exit_code(3)
    Insufficient => set_exit_code(4)
  }
  false
}
