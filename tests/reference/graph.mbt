///|
// All offsets and errors are integer multiples of 2^-22 seconds. One step
// along the device timeline is 10^6 ticks, so a rate in integer ppm permits
// exactly that many ticks of offset change per step.
#derive(ToJson)
priv struct Sample {
  epoch : Int32
  anchors : Array[(Int32, Int32)] // device step, measured offset in ticks
  queries : Array[Int32]
  ppm : Int32
  jitter : Int32
  limit : Int32
  intercept : Int32
  slope_ppm : Int32
  independent : Bool
  sparse : Bool
}

///|
// d[i][j] is a bound on x_j - x_i. Include every marker, each query,
// and a final vertex fixed at zero. Every pair of times gets a rate edge.
// The only absent edges initially connect queries and the zero vertex.
fn solve(s : Sample) -> Array[(Int32, Int32)]? {
  let times = s.anchors.map(a => a.0) + s.queries
  let zero = times.length()
  let size = zero + 1
  let inf = 1_000_000_000
  let d = Array::makei(size, _ => Array::make(size, inf))
  d[zero][zero] = 0
  for i, t in times.iter2() {
    for j, u in times.iter2() {
      d[i][j] = (t - u).abs() * s.ppm
    }
  }
  for i, (_, offset) in s.anchors.iter2() {
    d[i][zero] = s.jitter - offset
    d[zero][i] = s.jitter + offset
  }
  // Floyd–Warshall closure. A negative cycle contradicts the measurements.
  // All generated finite distances have magnitude below inf; skip sentinels.
  for k in 0..<size {
    for i in 0..<size {
      if d[i][k] == inf {
        continue
      }
      for j in 0..<size {
        if d[k][j] != inf {
          d[i][j] = d[i][j].min(d[i][k] + d[k][j])
          if i == j && d[i][i] < 0 {
            return None
          }
        }
      }
    }
  }
  // Each endpoint is attained by the corresponding shortest-path potential.
  Some(
    Array::makei(s.queries.length(), q => {
      let i = s.anchors.length() + q
      (-d[i][zero], d[zero][i])
    }),
  )
}

///|
priv enum Decision {
  Pass
  Reject
  Unknown
}

///|
fn assess(
  s : Sample,
  graph : Array[(Int32, Int32)]?,
  i : Int32,
) -> (Decision, (Int32, Int32, Int32, Int32)?) {
  guard s.independent && graph is Some(bounds) else { return (Unknown, None) }
  let (lo, hi) = bounds[i]
  let predicted = s.intercept + s.queries[i] * s.slope_ppm
  let best = (predicted - predicted.clamp(min=lo, max=hi)).abs()
  let worst = (predicted - lo).abs().max((predicted - hi).abs())
  let endpoints = Some((lo, hi, best, worst))
  if best > s.limit {
    (Reject, endpoints)
  } else if s.sparse {
    (Unknown, None)
  } else if worst <= s.limit {
    (Pass, endpoints)
  } else {
    (Unknown, endpoints)
  }
}
