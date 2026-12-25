///|
/// A named event on one continuous device clock. IDs are unique per batch.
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
fn joint_units(
  marks : ArrayView[ClockMark],
  events : ArrayView[ClockEvent],
  reference : String,
  ppm : Double,
  noise : Double,
  limit : Double,
) -> ClockUnits raise ClockError {
  guard marks.length() > 0 &&
    marks.length() <= 512 &&
    events.length() > 0 &&
    events.length() <= 100000 else {
    raise InvalidInput("sync", "Expected 1..512 marks and 1..100000 events")
  }
  guard ppm >= 0 && ppm < 1000000 else {
    raise InvalidInput("max_rate_ppm", "Expected a rate in [0, 1000000)")
  }
  require_nonnegative(noise, "anchor_error_ms")
  require_nonnegative(limit, "max_error_ms")
  let clocks : Map[String, Bool] = Map([])
  let seen : Map[(String, String), Bool] = Map([])
  let ids : Map[String, Bool] = Map([])
  let mut bits = 0
  for m in marks {
    let key = (m.clock, m.pulse_id)
    guard network_id(m.clock) &&
      network_id(m.pulse_id) &&
      m.time_s.is_finite() &&
      !seen.contains(key) else {
      raise InvalidInput("sync", "Invalid mark or duplicate clock/pulse pair")
    }
    clocks.set(m.clock, true)
    seen.set(key, true)
    bits = bits.max(clock_precision(m.time_s))
  }
  guard clocks.contains(reference) && clocks.length() <= 16 else {
    raise InvalidInput(
      "sync", "Expected a known reference and at most 16 clocks",
    )
  }
  for e in events {
    guard network_id(e.id) &&
      !ids.contains(e.id) &&
      clocks.contains(e.clock) &&
      e.time_s.is_finite() else {
      raise InvalidInput(
        "sync", "Duplicate event ID, unknown clock or invalid event",
      )
    }
    ids.set(e.id, true)
    bits = bits.max(clock_precision(e.time_s))
  }
  ClockUnits::new(bits, ppm, noise, limit)
}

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
  let u = joint_units(
    marks, events, reference, max_rate_ppm, anchor_error_ms, max_error_ms,
  )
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
  if broken {
    return result
  }
  let graph = reference_graph(marks, reference, u)
  let h = match graph.potentials() {
    Feasible(h) => h
    Inconsistent(cycle) => {
      let conflict = cycle.map(i => graph.nodes[i])
      let candidates = removable_clocks(marks, reference, conflict, u)
      return {
        ..result,
        reason: "inconsistent_clocks",
        conflict,
        repair_candidates: candidates,
      }
    }
  }
  let origin = graph.times[reference][0]
  let bands = graph.joint_bands(origin, h, u)
  let mut disconnected = false
  for i, d in devices.iter2() {
    if bands[graph.times[d.clock][0].1] is None {
      disconnected = true
      devices[i] = { ..d, diagnosis: "disconnected", }
    }
  }
  if disconnected {
    return { ..result, reason: "disconnected", }
  }
  let timeline : Array[JointEvent] = []
  let mut passed = true
  for e in events {
    let row = if e.clock == reference {
      joint_event(e, u, {
        lower: u.micros(e.time_s),
        upper: u.micros(e.time_s),
      })
    } else {
      joint_event(
        e,
        u,
        interpolate_band(graph.times[e.clock], bands, e.time_s, u),
      )
    }
    if row.status != Passed {
      passed = false
    }
    timeline.push(row)
  }
  // ID breaks ties reproducibly without suggesting a causal order.
  timeline.sort_by((a, b) => {
    let cmp = a.aligned_time_s.compare(b.aligned_time_s)
    if cmp == 0 {
      a.id.compare(b.id)
    } else {
      cmp
    }
  })
  if passed {
    { ..result, events: timeline[:], status: Passed, reason: "within_budget", }
  } else {
    { ..result, events: timeline[:], reason: "uncertainty_exceeds_budget", }
  }
}
