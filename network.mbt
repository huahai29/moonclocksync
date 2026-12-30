///|
/// A timestamp on a continuous clock. Equal pulse IDs across clocks
/// denote one physical instant; each observation has its own jitter budget.
#derive(Eq, Debug)
pub(all) struct ClockMark {
  clock : String
  pulse_id : String
  time_s : Double
}

///|
/// Test the signed duration to - from against a closed interval in ms.
/// The endpoints need not be on the same clock.
#derive(ToJson)
pub(all) struct DelayQuery {
  id : String
  from_clock : String
  from_s : Double
  to_clock : String
  to_s : Double
  min_ms : Double
  max_ms : Double
}

///|
pub extend DelayQuery with ToJson::{to_json}

///|
/// Paths index this table from zero. A latent pulse has only pulse_id.
/// A local observation or event has clock and time_s.
#derive(ToJson)
pub struct NetworkNode {
  clock : String?
  time_s : Double?
  pulse_id : String?
}

///|
pub extend NetworkNode with ToJson::{to_json}

///|
/// Follow upper_path from the start to the end; lower_path goes in reverse.
/// Missing bounds mean disconnected clocks, never a zero length interval.
#derive(ToJson)
pub struct DelayBound {
  query : DelayQuery
  status : AuditStatus
  reason : String
  lower_ms : Double?
  upper_ms : Double?
  lower_path : Array[Int32]
  upper_path : Array[Int32]
}

///|
pub extend DelayBound with ToJson::{to_json}

///|
/// An inconsistent input invalidates the whole batch. conflict_cycle
/// repeats its start vertex and witnesses a negative sum of edge weights.
#derive(ToJson)
pub struct NetworkReport {
  status : AuditStatus
  reason : String
  max_rate_ppm : Double
  anchor_error_ms : Double
  clocks : Int32
  observations : Int32
  nodes : Array[NetworkNode]
  delays : Array[DelayBound]
  conflict_cycle : Array[Int32]
}

///|
pub extend NetworkReport with ToJson::{to_json}

///|
fn network_id(s : String) -> Bool {
  s.length() > 0 && s.length() <= 128 && s.trim() == s[:]
}

///|
fn network_units(
  marks : ArrayView[ClockMark],
  queries : ArrayView[DelayQuery],
  ppm : Double,
  jitter : Double,
) -> ClockUnits raise ClockError {
  guard marks.length() > 0 &&
    marks.length() <= 512 &&
    queries.length() > 0 &&
    queries.length() <= 128 else {
    raise InvalidInput(
      "network", "Expected 1..512 observations and 1..128 queries",
    )
  }
  guard ppm >= 0 && ppm < 1000000 else {
    raise InvalidInput("max_rate_ppm", "Expected a rate in [0, 1000000)")
  }
  require_nonnegative(jitter, "anchor_error_ms")
  let known : Map[(String, String), Bool] = Map([])
  let clocks : Map[String, Bool] = Map([])
  let mut bits = 0
  for m in marks {
    guard network_id(m.clock) &&
      network_id(m.pulse_id) &&
      m.time_s.is_finite() &&
      !known.contains((m.clock, m.pulse_id)) else {
      raise InvalidInput(
        "network", "Invalid mark or duplicate clock/pulse pair",
      )
    }
    known.set((m.clock, m.pulse_id), true)
    clocks.set(m.clock, true)
    bits = bits.max(clock_precision(m.time_s))
  }
  let ids : Map[String, Bool] = Map([])
  for q in queries {
    guard network_id(q.id) &&
      !ids.contains(q.id) &&
      clocks.contains(q.from_clock) &&
      clocks.contains(q.to_clock) &&
      q.from_s.is_finite() &&
      q.to_s.is_finite() &&
      q.min_ms.is_finite() &&
      q.max_ms.is_finite() &&
      q.min_ms <= q.max_ms else {
      raise InvalidInput(
        "network", "Invalid delay query, duplicate ID or unknown clock",
      )
    }
    ids.set(q.id, true)
    bits = bits
      .max(clock_precision(q.from_s))
      .max(clock_precision(q.to_s))
      .max(clock_precision(q.min_ms))
      .max(clock_precision(q.max_ms))
  }
  ClockUnits::new(bits, ppm, jitter, 0.0)
}

///|
/// Compute tight delay bounds under a per-clock rate limit and per-reading
/// error. Queries are never used as constraints. No absolute epoch is needed.
pub fn bound_delays(
  marks : ArrayView[ClockMark],
  queries : ArrayView[DelayQuery],
  max_rate_ppm : Double,
  anchor_error_ms~ : Double = 0.0,
) -> NetworkReport raise ClockError {
  let units = network_units(marks, queries, max_rate_ppm, anchor_error_ms)
  let graph = ClockGraph::build(marks, queries, units)
  let initial : NetworkReport = {
    status: Passed,
    reason: "within_limits",
    max_rate_ppm,
    anchor_error_ms,
    clocks: graph.times.length(),
    observations: marks.length(),
    nodes: graph.nodes,
    delays: [],
    conflict_cycle: [],
  }
  let h = match graph.potentials() {
    Feasible(values) => values
    Inconsistent(conflict_cycle) =>
      return {
        ..initial,
        status: Insufficient,
        reason: "inconsistent_clocks",
        conflict_cycle,
      }
  }
  graph.reweight(h)
  let mut status = Passed
  for i, q in queries.iter2() {
    let (a, b) = graph.endpoints[i]
    let result = graph.delay(q, a, b, units, h)
    initial.delays.push(result)
    if result.status == Exceeded || status == Passed {
      status = result.status
    }
  }
  let reason = match status {
    Passed => "within_limits"
    Insufficient => "unresolved_delays"
    Exceeded => "outside_limits"
  }
  { ..initial, status, reason, }
}
