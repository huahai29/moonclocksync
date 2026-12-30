///|
/// A named event on one continuous device clock. IDs are unique per batch.
#derive(Eq, Debug)
pub(all) struct ClockEvent {
  id : String
  clock : String
  time_s : Double
}

///|
/// Worst error includes rounding of the actual binary64 aligned timestamp.
#derive(ToJson)
pub struct JointEvent {
  id : String
  clock : String
  device_time_s : Double
  aligned_time_s : Double
  earliest_s : Double
  latest_s : Double
  worst_error_ms : Double
  status : AuditStatus
}

///|
pub extend JointEvent with ToJson::{to_json}

///|
/// The estimated order is not proof of the true order for overlapping bands.
/// No partial timeline is returned for inconsistent or disconnected clocks.
#derive(ToJson)
pub struct JointReport {
  reference : String
  max_rate_ppm : Double
  max_error_ms : Double
  anchor_error_ms : Double
  status : AuditStatus
  reason : String
  devices : Array[ClockHealth]
  faults : Array[ClockFault]
  conflict : Array[NetworkNode]
  repair_candidates : Array[String]
  events : ArrayView[JointEvent]
}

///|
pub extend JointReport with ToJson::{to_json}

///|
/// Map all devices to one reference. Per-clock marks must be in acquisition
/// order. Every observation, including the reference, has its own error band.
/// A candidate removal is diagnostic only and is never applied to the fit.
pub fn sync_clocks(
  marks : ArrayView[ClockMark],
  events : ArrayView[ClockEvent],
  reference : String,
  max_rate_ppm : Double,
  max_error_ms : Double,
  anchor_error_ms~ : Double = 0.0,
) -> JointReport raise ClockError {
  let policy = SyncPolicy::new(
    reference,
    max_rate_ppm~,
    max_error_ms~,
    anchor_error_ms~,
  )
  policy.align_batch(marks, events, large=false)
}

///|
/// Named parameters avoid swapping the rate limit with the time budget.
#derive(Eq, Debug)
pub struct SyncPolicy {
  reference : String
  max_rate_ppm : Double
  max_error_ms : Double
  anchor_error_ms : Double
}

///|
/// All rates are relative to the reference. Each mark has its own error.
pub fn SyncPolicy::new(
  reference : String,
  max_rate_ppm~ : Double,
  max_error_ms~ : Double,
  anchor_error_ms~ : Double = 0,
) -> SyncPolicy raise ClockError {
  guard network_id(reference) else {
    raise InvalidInput("reference", "Invalid clock ID")
  }
  guard max_rate_ppm >= 0 && max_rate_ppm < 1000000 else {
    raise InvalidInput("max_rate_ppm", "Expected a rate in [0, 1000000)")
  }
  require_nonnegative(anchor_error_ms, "anchor_error_ms")
  require_nonnegative(max_error_ms, "max_error_ms")
  { reference, max_rate_ppm, max_error_ms, anchor_error_ms, }
}

///|
priv struct JointFit {
  units : ClockUnits
  rows : Map[String, Array[(Double, Int32)]]
  bands : Array[OffsetBand?]
  nodes : Array[NetworkNode]
  lower_next : Array[Int32]
  upper_prev : Array[Int32]
}

///|
fn SyncPolicy::prepare(
  self : SyncPolicy,
  marks : ArrayView[ClockMark],
  large~ : Bool,
) -> SyncSnapshot raise ClockError {
  let { reference, max_rate_ppm, max_error_ms, anchor_error_ms, } = self
  let mark_limit = if large { 2048 } else { 512 }
  let device_limit = if large { 32 } else { 16 }
  guard marks.length() > 0 && marks.length() <= mark_limit else {
    raise InvalidInput("sync", "Expected 1..\{mark_limit} marks")
  }
  // Share the validated device names with the CSV decoder.
  let clocks : Map[String, String] = Map([])
  let seen : Map[(String, String), Bool] = Map([])
  let mut bits = 0
  for m in marks {
    let key = (m.clock, m.pulse_id)
    guard network_id(m.clock) &&
      network_id(m.pulse_id) &&
      m.time_s.is_finite() &&
      !seen.contains(key) else {
      raise InvalidInput("sync", "Invalid mark or duplicate clock/pulse pair")
    }
    clocks.set(m.clock, m.clock)
    seen.set(key, true)
    bits = bits.max(clock_precision(m.time_s))
  }
  guard clocks.contains(reference) && clocks.length() <= device_limit else {
    raise InvalidInput(
      "sync",
      "Expected a known reference and at most \{device_limit} clocks",
    )
  }
  let u = ClockUnits::new(bits, max_rate_ppm, anchor_error_ms, max_error_ms)
  let (devices, faults, broken) = diagnose_clocks(marks, reference, u)
  let result : JointReport = {
    reference,
    max_rate_ppm,
    max_error_ms,
    anchor_error_ms,
    status: Insufficient,
    reason: "clock_discontinuity",
    devices,
    faults,
    conflict: [],
    repair_candidates: [],
    events: [],
  }
  let graph = reference_graph(marks, reference, u)
  if broken {
    graph.mark_isolated(reference, devices)
    return { clocks, header: result, fit: None, }
  }
  let h = match graph.potentials() {
    Feasible(h) => h
    Inconsistent(cycle) => {
      graph.mark_isolated(reference, devices)
      let conflict = cycle.map(i => graph.nodes[i])
      let candidates = graph.removable_clocks(reference, cycle)
      return {
        clocks,
        header: {
          ..result,
          reason: "inconsistent_clocks",
          conflict,
          repair_candidates: candidates,
        },
        fit: None,
      }
    }
  }
  let origin = graph.times[reference][0]
  let (bands, lower_next, upper_prev) = graph.joint_bands(origin, h, u)
  let mut disconnected = false
  for i, d in devices.iter2() {
    if bands[graph.times[d.clock][0].1] is None {
      disconnected = true
      devices[i] = { ..d, diagnosis: "disconnected", }
    }
  }
  if disconnected {
    return { clocks, header: { ..result, reason: "disconnected", }, fit: None, }
  }
  {
    clocks,
    header: result,
    fit: Some({
      units: u,
      rows: graph.times,
      bands,
      nodes: graph.nodes,
      lower_next,
      upper_prev,
    }),
  }
}
