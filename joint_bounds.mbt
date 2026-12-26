///|
// A reference is a coordinate system. Its rate is exactly one and the
// reference readings still have the same pulse jitter as other devices.
fn reference_graph(
  marks : ArrayView[ClockMark],
  reference : String,
  u : ClockUnits,
) -> ClockGraph {
  let g = ClockGraph::build(marks, [], u)
  let rows = g.times[reference]
  for i in 1..<rows.length() {
    let (a, start) = rows[i - 1]
    let (b, end) = rows[i]
    g.link(start, end, u.micros(b) - u.micros(a), 0N)
  }
  g
}

///|
// Run Dijkstra once in each direction, independent of the event count.
fn all_distances(
  arcs : Array[Array[ClockArc]],
  root : Int32,
) -> Array[@bigint.BigInt?] {
  let d : Array[@bigint.BigInt?] = Array::make(arcs.length(), None)
  let queue = @priority_queue.from_array([(0N, root)])
  d[root] = Some(0N)
  while queue.pop() is Some((negative, i)) {
    if d[i] != Some(-negative) {
      continue
    }
    for arc in arcs[i] {
      let cost = arc.cost - negative
      if d[arc.dest] is Some(old) && old <= cost {
        continue
      }
      d[arc.dest] = Some(cost)
      queue.push((-cost, arc.dest))
    }
  }
  d
}

///|
fn ClockGraph::joint_bands(
  self : ClockGraph,
  origin : (Double, Int32),
  h : Array[@bigint.BigInt],
  u : ClockUnits,
) -> Array[OffsetBand?] {
  self.reweight(h)
  let back = Array::makei(self.nodes.length(), _ => [])
  for a, arcs in self.edges.iter2() {
    for edge in arcs {
      back[edge.dest].push({ dest: a, cost: edge.cost, })
    }
  }
  let (t, root) = origin
  let base = u.micros(t) - h[root]
  let upper = all_distances(self.edges, root)
  let lower = all_distances(back, root)
  Array::makei(self.nodes.length(), i => {
    if upper[i] is Some(hi) && lower[i] is Some(lo) {
      Some({ lower: base + h[i] - lo, upper: base + h[i] + hi, })
    } else {
      None
    }
  })
}

///|
// Each adjacent clock interval is a two-sided rate constraint. Inserting
// a query point splits one edge without changing the feasible marker set.
fn interpolate_band(
  rows : Array[(Double, Int32)],
  bands : Array[OffsetBand?],
  t : Double,
  u : ClockUnits,
  shift : Int32,
) -> OffsetBand {
  let at = u.micros(t)
  fn project(index : Int32) -> OffsetBand {
    let (x, i) = rows[index]
    let original = bands[i].unwrap()
    let band = if shift == 0 {
      original
    } else {
      { lower: original.lower << shift, upper: original.upper << shift, }
    }
    let delta = at - u.micros(x)
    let radius = u.spread(t, x)
    { lower: band.lower + delta - radius, upper: band.upper + delta + radius, }
  }
  let mut a = 0
  let mut b = rows.length()
  while a < b {
    let mid = (a + b) / 2
    if rows[mid].0 < t {
      a = mid + 1
    } else {
      b = mid
    }
  }
  if a == 0 {
    return project(0)
  }
  let left = project(a - 1)
  if a == rows.length() {
    return left
  }
  left.intersect(project(a))
}

///|
fn joint_event(
  e : ClockEvent,
  u : ClockUnits,
  b : OffsetBand,
) -> JointEvent raise ClockError {
  let earliest_s = u.display(b.lower, 1000000, upper=false)
  let latest_s = u.display(b.upper, 1000000, upper=true)
  let aligned_time_s = nearest_ratio(
    b.lower + b.upper,
    2000000N << (2 * u.bits),
  )
  // The rounded midpoint may have a finer scale than the inputs. Evaluate
  // both errors against that stored value before any display rounding.
  let bits = 2 * u.bits
  let extra = (clock_precision(aligned_time_s) - bits).max(0)
  let predicted = ticks(aligned_time_s, bits + extra) * 1000000N
  let early = predicted - (b.lower << extra)
  let late = (b.upper << extra) - predicted
  let worst = if early > late { early } else { late }
  {
    id: e.id,
    clock: e.clock,
    device_time_s: e.time_s,
    aligned_time_s,
    earliest_s,
    latest_s,
    worst_error_ms: clock_ratio(worst, 1000N << (bits + extra), upper=true),
    status: if worst <= u.limit << extra {
      Passed
    } else {
      Insufficient
    },
  }
}
