///|
// One vertex per reading or endpoint, including duplicates. Eliminate the
// unknown physical pulse times: their jitter intervals intersect iff every
// pair of readings is at most twice the jitter apart. All pairs on a clock
// have direct rate bounds. No latent vertices or shortest-path heap.
priv struct Reading {
  clock : String
  time : Double
  pulse : String?
}

///|
const UNREACHABLE : Int32 = 1000000000

///|
fn cost(a : Double, b : Double, ppm : Int32) -> Int32 {
  let dt = (b - a).to_int()
  dt * 1000000 + dt.abs() * ppm
}

///|
fn closure(t : Trial) -> Array[Array[Int32]]? {
  let pts : Array[Reading] = t.marks.map(m => {
    clock: m.clock,
    time: m.time_s,
    pulse: Some(m.pulse_id),
  })
  for q in t.queries {
    pts.push({ clock: q.from_clock, time: q.from_s, pulse: None, })
    pts.push({ clock: q.to_clock, time: q.to_s, pulse: None, })
  }
  let n = pts.length()
  let d = Array::makei(n, i => {
    Array::makei(n, j => {
      let a = pts[i]
      let b = pts[j]
      if a.clock == b.clock {
        cost(a.time, b.time, t.ppm)
      } else if a.pulse is Some(_) && a.pulse == b.pulse {
        2 * t.jitter
      } else {
        UNREACHABLE
      }
    })
  })
  // At most 28 vertices, each arc bounded by 30 million microseconds.
  // Stop at the first negative diagonal, before accumulating any cycle.
  for k in 0..<n {
    for i in 0..<n {
      if d[i][k] == UNREACHABLE {
        continue
      }
      for j in 0..<n {
        if d[k][j] == UNREACHABLE {
          continue
        }
        let via = d[i][k] + d[k][j]
        if via < d[i][j] {
          if i == j {
            return None
          }
          d[i][j] = via
        }
      }
    }
  }
  Some(d)
}

///|
// Independent outward rounding: compare the nearest binary64 mantissa
// times 1000 to the rescaled exact integer. Both products fit UInt64
// since the normalized mantissa is less than 2^53. No BigInt division.
fn outward(us : Int32, upper : Bool) -> Double {
  if us == 0 {
    return 0.0
  }
  let magnitude = us.abs()
  let ms = magnitude.to_double() / 1000.0
  let raw = ms.reinterpret_as_uint64()
  let shift = 1075 - (raw >> 52).to_int()
  let value = ((raw & 0x000fffffffffffffUL) | 0x0010000000000000UL) * 1000UL
  let target = magnitude.to_uint64() << shift
  let up = if us < 0 { !upper } else { upper }
  let rounded = if up && value < target {
    (raw + 1UL).reinterpret_as_double()
  } else if !up && value > target {
    (raw - 1UL).reinterpret_as_double()
  } else {
    ms
  }
  if us < 0 {
    -rounded
  } else {
    rounded
  }
}
