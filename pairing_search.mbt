///|
/// Exhaustive answers for small traces. Counts include all increasing
/// assignments of at least min_shared, not just the maximum-cardinality ones.
#derive(ToJson)
pub struct PairingSearch {
  status : String
  min_shared : Int32
  max_rate_ppm : Double
  anchor_error_ms : Double
  required : Array[PulseAnchor]
  feasible_count : Int32
  maximum_pairs : Int32
  maximum_count : Int32
  witness : Array[PulseAnchor]?
  alternative : Array[PulseAnchor]?
}

///|
pub extend PairingSearch with ToJson::{to_json}

///|
priv struct SearchState {
  observed : Array[Array[OffsetBand]]
  spread : Array[Array[@bigint.BigInt]]
  min_shared : Int32
  required : Array[PulseAnchor]
  path : Array[PulseAnchor]
  mut count : Int32
  mut maximum_count : Int32
  mut best : Array[PulseAnchor]
  mut other : Array[PulseAnchor]
}

///|
// Keep the first two longest assignments in deterministic traversal order.
fn SearchState::record(self : SearchState) -> Unit {
  self.count += 1
  let n = self.path.length()
  if n > self.best.length() {
    self.other = self.best
    self.best = self.path.copy()
    self.maximum_count = 1
  } else {
    if n == self.best.length() {
      self.maximum_count += 1
    }
    if n > self.other.length() {
      self.other = self.path.copy()
    }
  }
}

///|
// Each child appends its next matched pair. Skipped indices are implicit,
// so a path is not counted twice for different orders of skipping rows.
// The current feasible offset interval captures the entire matched prefix.
fn SearchState::visit(
  self : SearchState,
  r0 : Int32,
  d0 : Int32,
  next : Int32,
  band : OffsetBand?,
) -> Unit {
  let nr = self.observed.length()
  let nd = self.spread.length()
  if next == self.required.length() && self.path.length() >= self.min_shared {
    self.record()
  }
  let needed = (self.min_shared - self.path.length()).max(1)
  let r_end = (nr - needed + 1).max(0)
  let d_end = (nd - needed + 1).max(0)
  for r in r0..<r_end {
    for d in d0..<d_end {
      let mut index = next
      if next < self.required.length() {
        let anchor = self.required[next]
        if r + 1 > anchor.reference_pulse || d + 1 > anchor.device_pulse {
          break
        }
        if (r + 1 == anchor.reference_pulse) != (d + 1 == anchor.device_pulse) {
          continue
        }
        if r + 1 == anchor.reference_pulse {
          index += 1
        }
      }
      let observed = self.observed[r][d]
      let step = match band {
        None => observed
        Some(prev) => prev.expand(self.spread[d0 - 1][d]).intersect(observed)
      }
      if step.lower > step.upper {
        continue
      }
      self.path.push({ reference_pulse: r + 1, device_pulse: d + 1, })
      self.visit(r + 1, d + 1, index, Some(step))
      ignore(self.path.pop())
    }
  }
}

///|
/// Probe up to 10 pulses per side. The actual clock rate may vary inside
/// [1-rate,1+rate]. Each marker has a symmetric reference-time error budget.
/// Without required anchors this can reveal other consistent phase choices.
pub fn probe_edges(
  reference : EdgeTrace,
  device : EdgeTrace,
  max_rate_ppm : Double,
  min_shared~ : Int32 = 3,
  anchor_error_ms~ : Double = 0.0,
  required~ : Array[PulseAnchor] = [],
) -> PairingSearch raise ClockError {
  let rs = reference.pulse_times
  let ds = device.pulse_times
  guard rs.length() <= 10 &&
    ds.length() <= 10 &&
    min_shared >= 2 &&
    min_shared <= 10 else {
    raise InvalidInput(
      "probe-edges", "At most 10 pulses per side and min_shared between 2 and 10",
    )
  }
  guard max_rate_ppm >= 0.0 && max_rate_ppm < 1_000_000.0 else {
    raise InvalidInput("max_rate_ppm", "Expected a rate in [0, 1000000)")
  }
  require_nonnegative(anchor_error_ms, "anchor_error_ms")
  let mut r = 0
  let mut d = 0
  for anchor in required {
    guard anchor.reference_pulse > r &&
      anchor.device_pulse > d &&
      anchor.reference_pulse <= rs.length() &&
      anchor.device_pulse <= ds.length() else {
      raise InvalidInput(
        "anchors", "Required pulse numbers must increase and be in range",
      )
    }
    r = anchor.reference_pulse
    d = anchor.device_pulse
  }
  let bits = (rs + ds).fold(init=0, (n, t) => n.max(clock_precision(t)))
  let units = ClockUnits::new(bits, max_rate_ppm, anchor_error_ms, 0.0)
  let state : SearchState = {
    observed: rs.map(t => ds.map(x => units.observed(x, t))),
    spread: ds.map(x => ds.map(y => units.spread(x, y))),
    min_shared,
    required,
    path: [],
    count: 0,
    maximum_count: 0,
    best: [],
    other: [],
  }
  state.visit(0, 0, 0, None)
  {
    status: match state.count {
      0 => "impossible"
      1 => "unique"
      _ => "ambiguous"
    },
    min_shared,
    max_rate_ppm,
    anchor_error_ms,
    required: required.copy(),
    feasible_count: state.count,
    maximum_pairs: state.best.length(),
    maximum_count: state.maximum_count,
    witness: if state.best.is_empty() {
      None
    } else {
      Some(state.best)
    },
    alternative: if state.other.is_empty() {
      None
    } else {
      Some(state.other)
    },
  }
}
