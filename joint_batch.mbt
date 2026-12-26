///|
/// Resolve up to one million events in memory, with a single shared fit.
pub fn SyncPolicy::align(
  self : SyncPolicy,
  marks : ArrayView[ClockMark],
  events : ArrayView[ClockEvent],
) -> JointReport raise ClockError {
  self.align_batch(marks, events, large=true)
}

///|
fn SyncPolicy::align_batch(
  self : SyncPolicy,
  marks : ArrayView[ClockMark],
  events : ArrayView[ClockEvent],
  large~ : Bool,
) -> JointReport raise ClockError {
  self.prepare(marks, large~).collect_array(events, large~)
}

///|
fn SyncSnapshot::collect_array(
  self : SyncSnapshot,
  events : ArrayView[ClockEvent],
  large~ : Bool,
) -> JointReport raise ClockError {
  self.collect(
    emit => {
      for e in events {
        emit(e)
      }
    },
    large~,
  )
}

///|
// Event precision is unknown when fitting from chunks. Promote only the
// two endpoint bands needed by the current event, never round to the
// marker grid. Clock coordinates scale by 2^(2*bits), ppm by 2^bits.
fn JointFit::project(
  self : JointFit,
  e : ClockEvent,
  reference : String,
  support : Array[Int32]?,
) -> JointEvent raise ClockError {
  if e.clock == reference {
    return {
      id: e.id,
      clock: e.clock,
      device_time_s: e.time_s,
      aligned_time_s: e.time_s,
      earliest_s: e.time_s,
      latest_s: e.time_s,
      worst_error_ms: 0,
      status: Passed,
    }
  }
  let base = self.units
  let extra = (clock_precision(e.time_s) - base.bits).max(0)
  let shift = 2 * extra
  let u : ClockUnits = if extra == 0 {
    base
  } else {
    {
      bits: base.bits + extra,
      ppm: base.ppm << extra,
      jitter: base.jitter << shift,
      limit: base.limit << shift,
    }
  }
  let band = interpolate_band(
    self.rows[e.clock],
    self.bands,
    e.time_s,
    u,
    shift,
    support,
  )
  joint_event(e, u, band)
}

///|
fn compare_events(a : JointEvent, b : JointEvent) -> Int32 {
  let cmp = a.aligned_time_s.compare(b.aligned_time_s)
  if cmp == 0 {
    a.id.compare(b.id)
  } else {
    cmp
  }
}

///|
// Share the graph, uniqueness check and all-or-nothing gate between
// array and CSV callers. Keep just one event representation after parsing.
fn SyncSnapshot::collect(
  self : SyncSnapshot,
  read : ((ClockEvent) -> Unit raise ClockError) -> Unit raise ClockError,
  large~ : Bool,
  support? : Array[Int32],
) -> JointReport raise ClockError {
  let { clocks, header: result, fit, } = self
  let timeline : Array[JointEvent] = []
  let ids : @hashset.HashSet[String] = @hashset.from_array([])
  let count_limit = if large { 1_000_000 } else { 100_000 }
  let mut passed = true
  let mut sorted = true
  read(e => {
    guard ids.length() < count_limit else {
      raise InvalidInput("sync", "Too many events (maximum \{count_limit})")
    }
    guard network_id(e.id) &&
      ids.insert_and_check(e.id) &&
      clocks.contains(e.clock) &&
      e.time_s.is_finite() else {
      raise InvalidInput(
        "sync", "Duplicate event ID, unknown clock or invalid event",
      )
    }
    // A disconnected graph still requires a syntactically valid input.
    if fit is Some(model) {
      let row = model.project(e, result.reference, support)
      if row.status != Passed {
        passed = false
      }
      if sorted &&
        !timeline.is_empty() &&
        compare_events(timeline[timeline.length() - 1], row) > 0 {
        sorted = false
      }
      timeline.push(row)
    }
  })
  guard ids.length() > 0 else {
    raise InvalidInput("sync", "Expected at least one event")
  }
  if fit is None {
    return result
  }
  if !sorted {
    timeline.sort_by(compare_events)
  }
  if passed {
    { ..result, events: timeline[:], status: Passed, reason: "within_budget", }
  } else {
    { ..result, events: timeline[:], reason: "uncertainty_exceeds_budget", }
  }
}
