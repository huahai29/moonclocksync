///|
priv struct Stream {
  mut state : UInt32
}

///|
fn Stream::pick(self : Stream, count : Int32) -> Int32 {
  let mut x = self.state
  x = x ^ (x << 13)
  x = x ^ (x >> 17)
  x = x ^ (x << 5)
  self.state = x
  (x % count.reinterpret_as_uint()).reinterpret_as_int()
}

///|
fn Stream::signed(self : Stream, radius : Int32) -> Int32 {
  self.pick(2 * radius + 1) - radius
}

///|
const SCENARIOS : Int32 = 12

///|
const TOTAL : Int32 = 1536 * SCENARIOS

///|
// Case numbers are independent: a failure needs no preceding PRNG state.
fn generate(id : Int32) -> Sample {
  let rng : Stream = { state: (id + 1).reinterpret_as_uint() * 0x9e3779b9U, }
  let kind = id % SCENARIOS
  let n = 3 + rng.pick(6)
  let ppm = match kind {
    0 | 3 => 0
    11 => 999999
    _ => 1 + rng.pick(1000)
  }
  let jitter = if kind == 0 { 0 } else { 1 + rng.pick(512) }
  let bias = rng.signed(300000)
  let sign = if rng.pick(2) == 0 { -1 } else { 1 }
  let mut offset = bias
  let mut t = 0
  let anchors = []
  for i in 0..<n {
    let dt = if i == 0 { 0 } else { 2 * (rng.pick(16) + 1) }
    t += dt
    let reading = match kind {
      1 | 11 => {
        // A feasible walk with independent observation errors. Limit the
        // high-rate walk to half the budget to keep observed times ordered.
        offset += rng.signed(if kind == 11 { dt * ppm / 2 } else { dt * ppm })
        offset + rng.signed(jitter)
      }
      3 => bias + sign * 2 * i * jitter
      _ => bias
    }
    anchors.push((t, reading))
  }
  let gap = rng.pick(n - 1)
  let half = (anchors[gap + 1].0 - anchors[gap].0) / 2
  if kind == 2 {
    // The selected pair violates its closed rate + jitter budget by one tick.
    anchors[gap + 1] = (
      anchors[gap + 1].0,
      bias + sign * (2 * (half * ppm + jitter) + 1),
    )
  }
  let outside = 1 + rng.pick(32)
  let radius = jitter + half * ppm
  let limit = match kind {
    0 => 0
    2 => 2 * radius + 1
    3 => 2 * n * jitter
    5 => radius
    7 => radius - 1
    8 => jitter + outside * ppm - 1
    _ => rng.pick(24000)
  }
  let shift = match kind {
    4 => 4194304 // wrong second
    6 => limit + radius // best == limit inside the selected gap
    9 | 10 => if rng.pick(2) == 0 { 0 } else { limit + jitter + 1 }
    _ => 0
  }
  {
    epoch: [0, 1700000000, -1700000000, rng.signed(10000)][rng.pick(4)],
    anchors,
    queries: [
      t + outside,
      anchors[gap].0 + half,
      -outside,
      anchors[rng.pick(n)].0,
    ],
    ppm,
    jitter,
    limit,
    intercept: bias + shift * sign,
    slope_ppm: if kind == 11 {
      15625 * sign
    } else {
      0
    },
    independent: kind != 10,
    sparse: kind == 9,
  }
}
