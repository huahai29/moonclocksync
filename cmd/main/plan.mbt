///|
fn parse_plan(
  args : ArrayView[String],
) -> (() -> @clock.SyncPlan raise @clock.ClockError, String?, Bool) raise @clock.ClockError {
  let seen : Map[String, Bool] = Map([])
  let mut duration = None
  let mut rate = None
  let mut limit = None
  let mut jitter = 0.0
  let mut margin = 0.0
  let mut losses = 0
  let mut shared = 3
  let mut markers = None
  let mut output = None
  let mut portable = false
  let mut i = 0
  fn take(flag : String) -> String raise @clock.ClockError {
    guard i < args.length() else {
      raise @clock.InvalidInput(flag, "Missing option value")
    }
    let value = args[i]
    i += 1
    value
  }
  while i < args.length() {
    let key = args[i]
    i += 1
    if !key.has_prefix("--") && duration is None {
      duration = Some(parse_number(key, "duration_s"))
      continue
    }
    guard !seen.contains(key) else {
      raise @clock.InvalidInput(key, "Duplicate or conflicting option")
    }
    seen.set(key, true)
    match key {
      "--portable-output" => portable = true
      "--report-out" => output = Some(report_file(take(key)))
      "--max-rate-ppm" => rate = Some(parse_number(take(key), key))
      "--max-error-ms" => limit = Some(parse_number(take(key), key))
      "--anchor-error-ms" => jitter = parse_number(take(key), key)
      "--model-margin-ms" => margin = parse_number(take(key), key)
      "--max-consecutive-losses" | "--min-shared" | "--markers" => {
        let raw = take(key)
        guard !raw.is_empty() && raw.iter().all(c => c >= '0' && c <= '9') else {
          raise @clock.InvalidInput(key, "Expected decimal digits")
        }
        let value = @string.parse_int(raw[:], radix=10) catch {
          _ => raise @clock.InvalidInput(key, "Integer outside accepted range")
        }
        guard value >= 0 && value <= 100000 else {
          raise @clock.InvalidInput(
            key, "Expected a nonnegative integer up to 100000",
          )
        }
        if key == "--min-shared" {
          shared = value
        } else if key == "--markers" {
          markers = Some(value)
        } else {
          losses = value
        }
      }
      _ => raise @clock.InvalidInput(key, "Unsupported option for plan")
    }
  }
  guard duration is Some(t) && rate is Some(p) && limit is Some(e) else {
    raise @clock.InvalidInput(
      "plan", "Expected duration, --max-rate-ppm and --max-error-ms",
    )
  }
  guard !portable || output is Some(_) else {
    raise @clock.InvalidInput("--portable-output", "Expected an output file")
  }
  let result = () => {
    @clock.plan_sync(
      t,
      p,
      e,
      anchor_error_ms=jitter,
      model_margin_ms=margin,
      max_consecutive_losses=losses,
      min_shared=shared,
      markers?,
    )
  }
  (result, output, portable)
}
