///|
/// The grid has N-1 equal intervals, with both endpoints guaranteed to survive.
#derive(ToJson)
pub struct MarkerGrid {
  markers : Int32
  min_retained : Int32
  period_floor_s : Double
  period_upper_s : Double
  worst_gap_upper_s : Double
  worst_error_ms : Double
  within_budget : Bool
  enough_markers : Bool
}

///|
pub extend MarkerGrid with ToJson::{to_json}

///|
/// A worst-case design under explicit assumptions, not an audit of a fitted model.
#derive(ToJson)
pub struct SyncPlan {
  duration_s : Double
  max_rate_ppm : Double
  max_error_ms : Double
  anchor_error_ms : Double
  model_margin_ms : Double
  max_consecutive_losses : Int32
  min_shared : Int32
  protected_endpoints : Bool
  max_gap_s : Double?
  reason : String
  recommended : MarkerGrid?
  candidate : MarkerGrid?
}

///|
pub extend SyncPlan with ToJson::{to_json}

///|
priv struct GridBudget {
  duration : @bigint.BigInt
  scale : @bigint.BigInt
  base : @bigint.BigInt
  limit : @bigint.BigInt
  rate : @bigint.BigInt
  burst : Int32
  required : Int32
}

///|
fn GridBudget::evaluate(
  self : GridBudget,
  markers : Int32,
) -> MarkerGrid raise ClockError {
  let count = markers - 1
  let retained = 2 + (count - 1) / self.burst
  let n = @bigint.BigInt::from_int(count)
  let gap = self.duration * @bigint.BigInt::from_int(count.min(self.burst))
  let error = self.base * n * 2N + self.rate * gap
  {
    markers,
    min_retained: retained,
    period_floor_s: clock_ratio(self.duration, self.scale * n),
    period_upper_s: clock_ratio(self.duration, self.scale * n, upper=true),
    worst_gap_upper_s: clock_ratio(gap, self.scale * n, upper=true),
    worst_error_ms: clock_ratio(
      error,
      2000N * self.scale * self.scale * n,
      upper=true,
    ),
    within_budget: error <= self.limit * n * 2N,
    enough_markers: retained >= self.required,
  }
}

///|
/// Smallest uniform grid satisfying the size and precision requirements.
/// The first and last marks must survive. A run of k lost interior marks
/// permits a gap of k+1 intervals. A supplied candidate is checked separately.
pub fn plan_sync(
  duration_s : Double,
  max_rate_ppm : Double,
  max_error_ms : Double,
  anchor_error_ms~ : Double = 0.0,
  model_margin_ms~ : Double = 0.0,
  max_consecutive_losses~ : Int32 = 0,
  min_shared~ : Int32 = 3,
  markers? : Int32,
) -> SyncPlan raise ClockError {
  guard duration_s.is_finite() && duration_s > 0.0 else {
    raise InvalidInput("duration_s", "Expected a finite positive duration")
  }
  require_nonnegative(model_margin_ms, "model_margin_ms")
  let policy = {
    ..AuditPolicy::new(max_error_ms),
    max_rate_ppm: Some(max_rate_ppm),
    anchor_error_ms,
    min_shared,
  }
  policy.validate()
  guard max_consecutive_losses >= 0 && max_consecutive_losses <= 99998 else {
    raise InvalidInput("max_consecutive_losses", "Expected 0 to 99998")
  }
  let u = ClockUnits::new(
    clock_precision(duration_s).max(clock_precision(model_margin_ms)),
    max_rate_ppm,
    anchor_error_ms,
    max_error_ms,
  )
  let base = u.jitter + ((ticks(model_margin_ms, u.bits) * 1000N) << u.bits)
  let burst = max_consecutive_losses + 1
  let grid : GridBudget = {
    duration: ticks(duration_s, u.bits),
    scale: 1N << u.bits,
    base,
    limit: u.limit,
    rate: u.ppm,
    burst,
    required: min_shared,
  }
  let candidate = if markers is Some(m) {
    guard m >= 2 && m <= 100000 else {
      raise InvalidInput("markers", "Expected 2 to 100000")
    }
    Some(grid.evaluate(m))
  } else {
    None
  }
  let budget = (u.limit - base) * 2N
  let spread = grid.duration * u.ppm
  // Clip to this recording. Zero rate and a tight but attainable budget
  // therefore never require division by zero.
  let max_gap_s = if budget < 0N {
    None
  } else if spread <= budget {
    Some(duration_s)
  } else {
    Some(clock_ratio(budget, u.ppm * grid.scale))
  }
  let (reason, recommended) = if budget < 0N {
    ("fixed_error_exceeds_limit", None)
  } else if budget == 0N && spread > 0N {
    ("no_drift_budget", None)
  } else {
    // n intervals give 1 + ceil(n / burst) retained markers in the worst case.
    let b = @bigint.BigInt::from_int(burst)
    let by_count = @bigint.BigInt::from_int(min_shared - 2) * b + 1N
    let by_gap = if spread <= budget {
      1N
    } else {
      (spread * b + budget - 1N) / budget
    }
    let n = if by_gap > by_count { by_gap } else { by_count }
    if n > 99999N {
      ("marker_limit_exceeded", None)
    } else {
      ("feasible", Some(grid.evaluate(n.to_int() + 1)))
    }
  }
  {
    duration_s,
    max_rate_ppm,
    max_error_ms,
    anchor_error_ms,
    model_margin_ms,
    max_consecutive_losses,
    min_shared,
    protected_endpoints: true,
    max_gap_s,
    reason,
    recommended,
    candidate,
  }
}

///|
/// A conditional one-marker test. Does not weaken or replace audit decisions.
#derive(ToJson)
pub struct EventGuidance {
  action : String
  target_device_s : Double?
  search_from_s : Double?
  search_to_s : Double?
  max_distance_s : Double?
  max_offset_mismatch_at_target_ms : Double?
}

///|
pub extend EventGuidance with ToJson::{to_json}

///|
// Round toward the interior of a candidate time range. Clipping is safe
// because it contains the (finite) event time.
fn search_endpoint(
  value : @bigint.BigInt,
  denominator : @bigint.BigInt,
  lower~ : Bool,
) -> Double raise ClockError {
  let largest = 0x7fefffffffffffffUL.reinterpret_as_double()
  let magnitude = if value.abs() >= ticks(largest, 0) * denominator {
    largest
  } else {
    clock_ratio(value.abs(), denominator, upper=lower != (value < 0N))
  }
  if value < 0N {
    -magnitude
  } else {
    magnitude
  }
}

///|
/// A new marker at d with measured offset o is sufficient for this event
/// only if |o-(aligned-t)| + jitter + rate*|t-d| fits the error budget.
/// The two maxima are alternatives, not independent allowances.
pub fn AuditedEvents::guidance(
  self : AuditedEvents,
  number : Int32,
) -> EventGuidance raise ClockError {
  let e = self.explain(number)
  let p = self.report.policy
  let fallback : EventGuidance = {
    action: "review_evidence",
    target_device_s: None,
    search_from_s: None,
    search_to_s: None,
    max_distance_s: None,
    max_offset_mismatch_at_target_ms: None,
  }
  if e.status == Passed {
    return { ..fallback, action: "event_within_limit", }
  }
  if self.report.status == Exceeded {
    return { ..fallback, action: "review_model_and_pairing", }
  }
  guard e.bounds is Some(_) && p.max_rate_ppm is Some(ppm) else {
    let action = match e.reason {
      "insufficient_coverage" => "restore_coverage"
      "rate_bound_missing" => "establish_rate_bound"
      _ => "review_evidence"
    }
    return { ..fallback, action, }
  }
  let u = ClockUnits::new(
    clock_precision(e.device_time_s),
    ppm,
    p.anchor_error_ms,
    p.max_error_ms,
  )
  let budget = u.limit - u.jitter
  if budget < 0N {
    return { ..fallback, action: "improve_marker_precision", }
  }
  let scale = 1N << u.bits
  let (radius, start, end) = if ppm == 0.0 {
    (None, None, None)
  } else {
    let center = ticks(e.device_time_s, u.bits) * u.ppm
    let den = u.ppm * scale
    (
      Some(search_endpoint(budget, den, lower=false)),
      Some(search_endpoint(center - budget, den, lower=true)),
      Some(search_endpoint(center + budget, den, lower=false)),
    )
  }
  {
    action: "seek_independent_marker",
    target_device_s: Some(e.device_time_s),
    search_from_s: start,
    search_to_s: end,
    max_distance_s: radius,
    max_offset_mismatch_at_target_ms: Some(
      clock_ratio(budget, 1000N * scale * scale),
    ),
  }
}
