///|
fn seconds(ticks : Int32) -> Double {
  ticks.to_double() / 4194304.0
}

///|
fn millis(ticks : Int32) -> Double {
  seconds(ticks) * 1000
}

///|
fn Sample::time(self : Sample, step : Int32, delta : Int32) -> Double {
  self.epoch.to_double() + seconds(step * 1000000 + delta)
}

///|
// The production API is invoked only here, with no access to private helpers.
fn run_audit(s : Sample) -> @clock.AuditedEvents raise {
  let model = @clock.read_clock_model({
    "device_origin_s": Json(s.epoch),
    "reference_origin_s": Json(s.time(0, s.intercept)),
    "rate": Json(1.0 + s.slope_ppm.to_double() / 1000000.0),
  })
  let policy = {
    ..@clock.AuditPolicy::new(millis(s.limit), independent=s.independent),
    max_rate_ppm: Some(s.ppm.to_double()),
    anchor_error_ms: millis(s.jitter),
    min_shared: if s.sparse {
      s.anchors.length() + 1
    } else {
      2
    },
  }
  let r = []
  let d = []
  for i, (step, delta) in s.anchors.iter2() {
    r.push(@clock.Event::new(s.time(step, delta), pulse_id="p\{i}"))
    d.push(@clock.Event::new(s.time(step, 0), pulse_id="p\{i}"))
  }
  let events = s.queries.map(step => {
    @clock.Event::new(s.time(step, 0), label="reading")
  })
  @clock.audit_events(model, r, d, events, policy)
}

///|
fn status(d : Decision) -> @clock.AuditStatus {
  match d {
    Pass => Passed
    Reject => Exceeded
    Unknown => Insufficient
  }
}

///|
#derive(ToJson)
priv struct Tally {
  mut passed : Int32
  mut exceeded : Int32
  mut insufficient : Int32
}

///|
fn Tally::zero() -> Tally {
  { passed: 0, exceeded: 0, insufficient: 0, }
}

///|
fn Tally::add(self : Tally, result : Decision) -> Unit {
  match result {
    Pass => self.passed += 1
    Reject => self.exceeded += 1
    Unknown => self.insufficient += 1
  }
}

///|
fn compare_case(s : Sample, reports : Tally, events : Tally) -> String? {
  let graph = solve(s)
  let actual = run_audit(s) catch { e => return Some("unexpected error \{e}") }
  let report = actual.report
  let conflict = report.continuity.breaks != 0 ||
    report.reasons.contains("inconsistent_markers")
  if conflict != (graph is None) {
    return Some("feasibility")
  }
  if actual.events.length() != s.queries.length() {
    return Some("event count")
  }
  let counts = Tally::zero()
  for i, row in actual.events.iter2() {
    let (verdict, bound) = assess(s, graph, i)
    let t = s.queries[i]
    if row.number != i + 1 ||
      row.device_time_s != s.time(t, 0) ||
      row.aligned_time_s != s.time(t, s.intercept + t * s.slope_ppm) {
      return Some("event identity or prediction")
    }
    if row.status != status(verdict) {
      return Some("event decision")
    }
    match (bound, row.bounds) {
      (None, None) => ()
      (Some((lo, hi, best, worst)), Some(b)) => {
        if b.earliest_s != s.time(t, lo) || b.latest_s != s.time(t, hi) {
          return Some("timestamp endpoints")
        }
        if b.minimax_error_ms != millis(hi - lo) / 2 {
          return Some("minimax radius")
        }
        if b.best_error_ms != millis(best) || b.worst_error_ms != millis(worst) {
          return Some("absolute error endpoints")
        }
      }
      _ => return Some("bound availability")
    }
    counts.add(verdict)
    events.add(verdict)
  }
  let totals = report.events
  if counts.passed != totals.passed ||
    counts.exceeded != totals.exceeded ||
    counts.insufficient != totals.insufficient ||
    totals.total != s.queries.length() {
    return Some("summary")
  }
  let bad = s.anchors.filter(a => {
    (s.intercept + a.0 * s.slope_ppm - a.1).abs() > s.limit
  })
  guard report.check is Some(check) &&
    check.exceeded_pulses == Some(bad.length()) else {
    return Some("pulse summary")
  }
  let verdict : Decision = if !bad.is_empty() || counts.exceeded > 0 {
    Reject
  } else if counts.insufficient > 0 {
    Unknown
  } else {
    Pass
  }
  if report.status != status(verdict) {
    return Some("report decision")
  }
  reports.add(verdict)
  None
}

///|
// Retain the same kind of discrepancy. Try each one-row deletion until no
// further deletion preserves it, with at least two markers and one query.
fn reduce_case(s : Sample, issue : String) -> Sample {
  let mut best = s
  while true {
    let mut smaller = false
    let n = best.anchors.length()
    let m = best.queries.length()
    for i in 0..<(n + m) {
      let candidate = if i < n && n > 2 {
        let a = best.anchors.copy()
        ignore(a.remove(i))
        { ..best, anchors: a, }
      } else if i >= n && m > 1 {
        let q = best.queries.copy()
        ignore(q.remove(i - n))
        { ..best, queries: q, }
      } else {
        continue
      }
      if compare_case(candidate, Tally::zero(), Tally::zero()) == Some(issue) {
        best = candidate
        smaller = true
        break
      }
    }
    if !smaller {
      break
    }
  }
  best
}

///|
fn main {
  let args = @env.args()
  let replay = match args[:] {
    [.., "--case", n] => {
      let id = @string.parse_int(n) catch { _ => abort("Invalid case number") }
      guard id >= 0 && id < TOTAL else { abort("Case out of range") }
      Some(id)
    }
    [.., "--case"] => abort("Missing case number")
    _ => None
  }
  let start = replay.unwrap_or(0)
  let stop = if replay is Some(_) { start + 1 } else { TOTAL }
  let reports = Tally::zero()
  let events = Tally::zero()
  for id in start..<stop {
    let s = generate(id)
    if compare_case(s, reports, events) is Some(issue) {
      let reduced = reduce_case(s, issue)
      let observation : Json = try {
        let audit = run_audit(reduced)
        Json(audit.events)
      } catch {
        e => Json(e.to_string())
      }
      let info : Json = {
        "case": Json(id),
        "issue": Json(issue),
        "reduced": Json(reduced),
        "graph_ticks": Json(solve(reduced).unwrap_or([])),
        "observed": observation,
      }
      abort(info.stringify())
    }
  }
  let summary : Json = {
    "first_case": Json(start),
    "cases": Json(stop - start),
    "reports": Json(reports),
    "events": Json(events),
    "discrepancies": 0,
  }
  println(summary.stringify(indent=2))
}
