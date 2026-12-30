///|
// Edge a -> b of cost w means T[b] - T[a] <= w. Costs use a single
// clock tick scale for the whole graph, even across widely separated epochs.
priv struct ClockArc {
  dest : Int32
  mut cost : @bigint.BigInt
}

///|
priv struct ClockGraph {
  nodes : Array[NetworkNode]
  edges : Array[Array[ClockArc]]
  times : Map[String, Array[(Double, Int32)]]
  index : Map[(String, UInt64), Int32]
  mut relaxations_left : Int32
  endpoints : Array[(Int32, Int32)]
}

///|
fn ClockGraph::add_node(self : ClockGraph, node : NetworkNode) -> Int32 {
  let i = self.nodes.length()
  self.nodes.push(node)
  self.edges.push([])
  i
}

///|
fn ClockGraph::instant(self : ClockGraph, clock : String, t : Double) -> Int32 {
  let key = (clock, if t == 0 { 0UL } else { t.reinterpret_as_uint64() })
  if self.index.get(key) is Some(i) {
    return i
  }
  let i = self.add_node({ clock: Some(clock), time_s: Some(t), pulse_id: None, })
  self.index.set(key, i)
  match self.times.get(clock) {
    None => self.times.set(clock, [(t, i)])
    Some(xs) => xs.push((t, i))
  }
  i
}

///|
fn ClockGraph::link(
  self : ClockGraph,
  a : Int32,
  b : Int32,
  delta : @bigint.BigInt,
  radius : @bigint.BigInt,
) -> Unit {
  self.edges[a].push({ dest: b, cost: delta + radius, })
  self.edges[b].push({ dest: a, cost: radius - delta, })
}

///|
fn ClockGraph::build(
  marks : ArrayView[ClockMark],
  queries : ArrayView[DelayQuery],
  u : ClockUnits,
) -> ClockGraph {
  let g : ClockGraph = {
    nodes: [],
    edges: [],
    index: Map([]),
    times: Map([]),
    relaxations_left: 40_000_000,
    endpoints: [],
  }
  let pulses : Map[String, Int32] = Map([])
  for m in marks {
    let pulse = match pulses.get(m.pulse_id) {
      Some(i) => i
      None => {
        let i = g.add_node({
          clock: None,
          time_s: None,
          pulse_id: Some(m.pulse_id),
        })
        pulses.set(m.pulse_id, i)
        i
      }
    }
    g.link(pulse, g.instant(m.clock, m.time_s), 0N, u.jitter)
  }
  for q in queries {
    let a = g.instant(q.from_clock, q.from_s)
    let b = g.instant(q.to_clock, q.to_s)
    g.endpoints.push((a, b))
  }
  // Only adjacent intervals are necessary: all other differences are sums.
  for _, rows in g.times.iter2() {
    rows.sort_by((a, b) => a.0.compare(b.0))
    for i in 1..<rows.length() {
      let (a, start) = rows[i - 1]
      let (b, end) = rows[i]
      g.link(start, end, u.micros(b) - u.micros(a), u.spread(a, b))
    }
  }
  g
}

///|
priv enum Potentials {
  Feasible(Array[@bigint.BigInt])
  Inconsistent(Array[Int32])
}

///|
// A predecessor edge a -> b keeps h[b] >= h[a] + cost, since h[a] can
// only decrease after the relaxation. Every predecessor cycle has at
// least one strict inequality (the last vertex updated lowered its label
// after its successor was set). Thus the directed cycle has negative cost.
fn predecessor_cycle(prev : Array[Int32], start : Int32) -> Array[Int32] {
  let cycle = [start]
  let mut v = prev[start]
  while v != start {
    cycle.push(v)
    v = prev[v]
  }
  cycle.push(start)
  cycle.rev_in_place()
  cycle
}

///|
// Follow each predecessor at most once per check, including disconnected
// components. Reaching a vertex from a different traversal is not a cycle.
fn cycle_start(prev : Array[Int32]) -> Int32? {
  let seen = Array::make(prev.length(), -1)
  for root in 0..<prev.length() {
    let mut v = root
    while v >= 0 && seen[v] < 0 {
      seen[v] = root
      v = prev[v]
    }
    if v >= 0 && seen[v] == root {
      return Some(v)
    }
  }
  None
}

///|
// Bellman-Ford with a zero-cost source per vertex. Alternate scan order
// to propagate constraints along chronological chains in either direction.
// A periodic O(V) predecessor check can stop long before the V-pass bound.
fn ClockGraph::potentials(
  self : ClockGraph,
  exclude? : String,
) -> Potentials raise ClockError {
  let n = self.nodes.length()
  let h = Array::make(n, 0N)
  let prev = Array::make(n, -1)
  let active = Array::make(n, true)
  let blocked = Array::make(n, false)
  if exclude is Some(clock) {
    for (_, i) in self.times[clock] {
      blocked[i] = true
      active[i] = false
    }
  }
  let mut last = -1
  for pass in 0..<n {
    last = -1
    for i in 0..<n {
      let a = if pass % 2 == 0 { n - 1 - i } else { i }
      if !active[a] {
        continue
      }
      active[a] = false
      // The initial feasibility pass and every exclusion share one budget.
      self.relaxations_left -= self.edges[a].length()
      guard self.relaxations_left >= 0 else {
        raise CalibrationError(
          "Clock graph exceeded the relaxation budget. Split the recording",
        )
      }
      for edge in self.edges[a] {
        if blocked[edge.dest] {
          continue
        }
        let alt = h[a] + edge.cost
        if alt < h[edge.dest] {
          h[edge.dest] = alt
          active[edge.dest] = true
          prev[edge.dest] = a
          last = edge.dest
        }
      }
    }
    if last < 0 {
      return Feasible(h)
    }
    if pass % 4 == 3 && cycle_start(prev) is Some(start) {
      return Inconsistent(predecessor_cycle(prev, start))
    }
  }
  // An update on pass V gives a chain leading into a negative cycle.
  for _ in 0..<n {
    last = prev[last]
  }
  Inconsistent(predecessor_cycle(prev, last))
}

///|
// Johnson potentials make every edge nonnegative. Reweight only after
// ruling out conflicts, and undo the endpoint shift exactly once per path.
fn ClockGraph::reweight(self : ClockGraph, h : Array[@bigint.BigInt]) -> Unit {
  for a, arcs in self.edges.iter2() {
    for edge in arcs {
      edge.cost = edge.cost + h[a] - h[edge.dest]
    }
  }
}

///|
fn ClockGraph::shortest(
  self : ClockGraph,
  source : Int32,
  target : Int32,
  h : Array[@bigint.BigInt],
) -> (@bigint.BigInt, Array[Int32])? {
  let n = self.nodes.length()
  let dist : Array[@bigint.BigInt?] = Array::make(n, None)
  let prev = Array::make(n, -1)
  // The standard library queue is a max-heap, so keys are negated.
  let heap = @priority_queue.from_array([(0N, source)])
  dist[source] = Some(0N)
  while heap.pop() is Some((key, a)) {
    let d = -key
    if dist[a] != Some(d) {
      continue
    }
    if a == target {
      let path = [a]
      let mut v = a
      while v != source {
        v = prev[v]
        path.push(v)
      }
      path.rev_in_place()
      return Some((d + h[target] - h[source], path))
    }
    for edge in self.edges[a] {
      let alt = d + edge.cost
      if dist[edge.dest] is Some(old) && old <= alt {
        continue
      }
      dist[edge.dest] = Some(alt)
      prev[edge.dest] = a
      heap.push((-alt, edge.dest))
    }
  }
  None
}

///|
fn ClockGraph::delay(
  self : ClockGraph,
  q : DelayQuery,
  a : Int32,
  b : Int32,
  u : ClockUnits,
  h : Array[@bigint.BigInt],
) -> DelayBound raise ClockError {
  guard self.shortest(a, b, h) is Some((hi, upper_path)) else {
    return {
      query: q,
      status: Insufficient,
      reason: "disconnected",
      lower_ms: None,
      upper_ms: None,
      lower_path: [],
      upper_path: [],
    }
  }
  // Every constraint has a reverse edge, hence connectivity is symmetric.
  let (reverse, lower_path) = self.shortest(b, a, h).unwrap()
  let lo = -reverse
  let min = (ticks(q.min_ms, u.bits) * 1000N) << u.bits
  let max = (ticks(q.max_ms, u.bits) * 1000N) << u.bits
  let (status, reason) : (AuditStatus, String) = if hi < min {
    (Exceeded, "below_minimum")
  } else if lo > max {
    (Exceeded, "above_maximum")
  } else if lo >= min && hi <= max {
    (Passed, "within_limits")
  } else {
    (Insufficient, "overlaps_limit")
  }
  {
    query: q,
    status,
    reason,
    lower_ms: Some(u.display(lo, 1000, upper=false)),
    upper_ms: Some(u.display(hi, 1000, upper=true)),
    lower_path,
    upper_path,
  }
}
