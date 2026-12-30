///|
/// Descriptive endpoint correction, not a fitted or certified rate.
#derive(ToJson)
pub struct ClockHealth {
  clock : String
  marks : Int32
  shared_with_reference : Int32
  diagnosis : String
  correction_ppm : Double?
}

///|
pub extend ClockHealth with ToJson::{to_json}

///|
/// A local contradiction with the reference; excess is a lower bound.
#derive(ToJson)
pub struct ClockFault {
  clock : String
  reason : String
  from_pulse : String
  to_pulse : String
  from_s : Double
  to_s : Double
  excess_ms : Double?
}

///|
pub extend ClockFault with ToJson::{to_json}

///|
fn clock_health(
  rows : Array[ClockMark],
  reference : String,
  times : Map[String, (Double, Int32)],
  u : ClockUnits,
  faults : Array[ClockFault],
) -> (ClockHealth, Bool) {
  let clock = rows[0].clock
  let common = rows.filter(m => times.contains(m.pulse_id))
  let mut diagnosis = if clock == reference {
    "reference"
  } else if common.is_empty() {
    "relay"
  } else {
    "direct"
  }
  fn record(
    a : ClockMark,
    b : ClockMark,
    reason : String,
    excess : Double?,
  ) -> Unit {
    faults.push({
      clock,
      reason,
      from_pulse: a.pulse_id,
      to_pulse: b.pulse_id,
      from_s: a.time_s,
      to_s: b.time_s,
      excess_ms: excess,
    })
  }
  for i in 1..<rows.length() {
    let a = rows[i - 1]
    let b = rows[i]
    if b.time_s <= a.time_s {
      record(
        a,
        b,
        if b.time_s < a.time_s {
          "suspected_reset"
        } else {
          "stalled_or_quantized"
        },
        None,
      )
      diagnosis = "discontinuity"
    }
  }
  let broken = diagnosis == "discontinuity"
  let mut correction = None
  if !broken && clock != reference && common.length() >= 2 {
    fn delta(a : ClockMark, b : ClockMark) -> @bigint.BigInt {
      u.micros(times[b.pulse_id].0) -
      u.micros(times[a.pulse_id].0) -
      (u.micros(b.time_s) - u.micros(a.time_s))
    }
    fn interval_fault(
      a : ClockMark,
      b : ClockMark,
      behind : Bool,
      excess : @bigint.BigInt,
    ) -> Unit {
      // An optional display overflow must not erase a contradiction.
      let ms = Some(u.display(excess, 1000, upper=false)) catch { _ => None }
      record(a, b, if behind { "device_behind" } else { "device_ahead" }, ms)
    }
    let first = common[0]
    let last = common[common.length() - 1]
    // Keep local fault evidence within a continuous reference segment.
    // A reset can be visible on the reference alone, between common marks.
    fn same_segment(i : Int32, j : Int32) -> Bool {
      times[common[i].pulse_id].1 == times[common[j].pulse_id].1
    }
    let segment = times[first.pulse_id].1
    if common.iter().all(m => times[m.pulse_id].1 == segment) {
      let rate = nearest_ratio(
        delta(first, last) * 1000000N,
        u.micros(last.time_s) - u.micros(first.time_s),
      )
      if rate.is_finite() {
        correction = Some(rate)
      }
    }
    // In each continuous segment, the worst earlier endpoint for the
    // positive (negative) residual minimizes (maximizes) offset minus
    // (plus) allowed drift. Track both in one pass with exact integers.
    let mut low = 0
    let mut high = 0
    let mut cumulative = None
    let mut prev = 0
    let mut prev_sign = false
    for i in 1..<common.length() {
      let a = common[i - 1]
      let b = common[i]
      if !same_segment(i - 1, i) {
        low = i
        high = i
        continue
      }
      let up = delta(common[low], b) - u.spread(common[low].time_s, b.time_s)
      let down = -delta(common[high], b) -
        u.spread(common[high].time_s, b.time_s)
      let extra = (if up > down { up } else { down }) - 4N * u.jitter
      if extra > 0N && cumulative is None {
        cumulative = Some(
          (if up > down { low } else { high }, i, up > down, extra),
        )
      }
      if up < 0N {
        low = i
      }
      if down < 0N {
        high = i
      }
      let residual = delta(a, b)
      // Both devices have two independently noisy pulse readings.
      let excess = residual.abs() - u.spread(a.time_s, b.time_s) - 4N * u.jitter
      if excess <= 0N {
        continue
      }
      let sign = residual > 0N
      diagnosis = if prev == 0 {
        // A lone usable interval cannot distinguish a step from drift.
        if (i > 1 && same_segment(i - 2, i - 1)) ||
          (i + 1 < common.length() && same_segment(i, i + 1)) {
          "step_or_bad_mark"
        } else {
          "rate_conflict"
        }
      } else if prev == i - 1 &&
        sign == prev_sign &&
        diagnosis != "inconsistent_intervals" {
        "sustained_rate_conflict"
      } else {
        "inconsistent_intervals"
      }
      prev = i
      prev_sign = sign
      interval_fault(a, b, sign, excess)
    }
    if prev == 0 && cumulative is Some((i, j, behind, extra)) {
      diagnosis = "rate_conflict"
      interval_fault(common[i], common[j], behind, extra)
    }
  }
  (
    {
      clock,
      marks: rows.length(),
      shared_with_reference: common.length(),
      diagnosis,
      correction_ppm: correction,
    },
    broken,
  )
}

///|
fn diagnose_clocks(
  marks : ArrayView[ClockMark],
  reference : String,
  u : ClockUnits,
) -> (Array[ClockHealth], Array[ClockFault], Bool) {
  let by_clock : Map[String, Array[ClockMark]] = Map([])
  let times : Map[String, (Double, Int32)] = Map([])
  let mut segment = 0
  for m in marks {
    if !by_clock.contains(m.clock) {
      by_clock.set(m.clock, [])
    }
    let rows = by_clock[m.clock]
    if m.clock == reference {
      if !rows.is_empty() && m.time_s <= rows[rows.length() - 1].time_s {
        segment += 1
      }
      times.set(m.pulse_id, (m.time_s, segment))
    }
    rows.push(m)
  }
  let faults = []
  let devices = []
  let mut broken = false
  for _, rows in by_clock.iter2() {
    let (device, stop) = clock_health(rows, reference, times, u, faults)
    devices.push(device)
    broken = broken || stop
  }
  (devices, faults, broken)
}

///|
// A single repair must hit every negative cycle. Removing a clock drops
// only its own vertices and incident arcs; orphan pulse vertices do not
// affect feasibility. Reuse the original graph and exact tick scale.
fn ClockGraph::removable_clocks(
  self : ClockGraph,
  reference : String,
  cycle : Array[Int32],
) -> Array[String] raise ClockError {
  fn witnesses(path : Array[Int32]) -> Map[String, Bool] {
    let clocks : Map[String, Bool] = Map([])
    for i in path {
      if self.nodes[i].clock is Some(name) && name != reference {
        clocks.set(name, true)
      }
    }
    clocks
  }
  let mut pending = witnesses(cycle).keys().collect()
  let names = []
  while pending.pop() is Some(name) {
    match self.potentials(exclude=name) {
      Feasible(_) => names.push(name)
      Inconsistent(other) => {
        let required = witnesses(other)
        pending = pending.filter(c => required.contains(c))
      }
    }
  }
  names.sort()
  names
}

///|
// A conflict or a reset prevents shortest-path inference. Check topology
// independently before calling any clock without direct marks a relay.
fn ClockGraph::mark_isolated(
  self : ClockGraph,
  reference : String,
  devices : Array[ClockHealth],
) -> Unit {
  let root = self.times[reference][0].1
  let reached = Array::make(self.nodes.length(), false)
  reached[root] = true
  let pending = [root]
  while pending.pop() is Some(i) {
    for edge in self.edges[i] {
      if !reached[edge.dest] {
        reached[edge.dest] = true
        pending.push(edge.dest)
      }
    }
  }
  for i, d in devices.iter2() {
    if d.diagnosis == "relay" && !reached[self.times[d.clock][0].1] {
      devices[i] = { ..d, diagnosis: "disconnected", }
    }
  }
}
