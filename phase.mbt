///|
/// A counterfactual obtained by moving every matched reference index by
/// one. The original trusted anchors stay unchanged in the actual solution.
#derive(ToJson)
pub struct PhaseAlternative {
  reference_shift : Int32
  pairs : Int32
  first : PulseAnchor
  last : PulseAnchor
  max_residual_ms : Double
}

///|
pub extend PhaseAlternative with ToJson::{to_json}

///|
fn matched_indices(
  reference : MatchSide,
  device : MatchSide,
) -> Array[PulseAnchor] {
  let pairs : Array[PulseAnchor] = []
  let mut r = 0
  for d, id in device.ids.iter2() {
    if id.is_empty() {
      continue
    }
    while r < reference.ids.length() && reference.ids[r] != id {
      r += 1
    }
    if r == reference.ids.length() {
      return []
    }
    pairs.push({ reference_pulse: r + 1, device_pulse: d + 1, })
    r += 1
  }
  pairs
}

///|
// These spans may exceed the largest Double. Apply both caps of
// inclusive_limit to the excess in integer ticks, without summing huge
// floats or interpreting a non-finite slack as an IEEE significand.
fn phase_rate_allowed(
  first : (Double, Double),
  last : (Double, Double),
  rate : Double,
) -> Bool {
  let bits = clock_precision(first.0)
    .max(clock_precision(first.1))
    .max(clock_precision(last.0))
    .max(clock_precision(last.1))
  let dr = ticks(last.0, bits) - ticks(first.0, bits)
  let dd = ticks(last.1, bits) - ticks(first.1, bits)
  let k = clock_precision(rate)
  let width = dd * ticks(rate, k)
  let excess = ((dr - dd).abs() << k) - width
  // The margin is min(width / 1e9, 4 * epsilon * max(dr, dd)).
  let span = if dr > dd { dr } else { dd }
  excess <= 0N || (excess * 1000000000N <= width && excess << 50 <= span << k)
}

///|
fn adjacent_phases(
  reference : MatchSide,
  device : MatchSide,
  tolerance_s : Double,
  bound : Double?,
  noisy? : (Double, Double, Array[PhaseAlternative]),
) -> Array[PhaseAlternative] raise ClockError {
  let pairs = matched_indices(reference, device)
  let alternatives = []
  for shift in [-1, 1] {
    let moved : Array[PulseAnchor] = []
    for p in pairs {
      let index = p.reference_pulse + shift
      if index > 0 && index <= reference.times.length() {
        moved.push({ ..p, reference_pulse: index, })
      }
    }
    if moved.length() < 3 {
      continue
    }
    let first = moved[0]
    let last = moved[moved.length() - 1]
    let r0 = reference.times[first.reference_pulse - 1]
    let d0 = device.times[first.device_pulse - 1]
    let r1 = reference.times[last.reference_pulse - 1]
    let d1 = device.times[last.device_pulse - 1]
    let dr = r1 - r0
    let dd = d1 - d0
    let start = (r0, d0)
    let end = (r1, d1)
    let direct = match bound {
      None => true
      Some(rate) => phase_rate_allowed(start, end, rate)
    }
    if !direct && noisy is None {
      continue
    }
    let mut worst = 0.0
    let limit = inclusive_limit(tolerance_s, dr)
    let mut admissible = true
    for p in moved {
      let r = reference.times[p.reference_pulse - 1]
      let d = device.times[p.device_pulse - 1]
      let measured = if dr.is_finite() && dd.is_finite() {
        let elapsed = d - d0
        let predicted = if dr == dd { elapsed } else { elapsed / dd * dr }
        chord_residual(start, end, (r, d), (r - r0 - predicted).abs(), limit)
      } else {
        exact_chord_residual(start, end, (r, d), limit)
      }
      guard measured is Some(residual) else {
        admissible = false
        break
      }
      worst = worst.max(residual)
    }
    if !admissible {
      continue
    }
    let target = if direct {
      alternatives
    } else {
      // A separately labelled possibility: the chord itself is too steep,
      // but all observations may admit one common clock after measurement
      // noise. An internal marker cannot spend its tolerance twice.
      guard noisy is Some((ppm, noise_ms, extra)) else { continue }
      let points : Array[Pair] = moved.map(p => {
        id: "",
        reference_s: reference.times[p.reference_pulse - 1],
        device_s: device.times[p.device_pulse - 1],
      })
      guard consistent_markers(points, ppm, noise_ms) else { continue }
      extra
    }
    let max_residual_ms = worst * 1000.0
    guard max_residual_ms.is_finite() else {
      raise CalibrationError(
        "Adjacent phase residual overflowed in milliseconds",
      )
    }
    target.push(PhaseAlternative::{
      reference_shift: shift,
      pairs: moved.length(),
      first,
      last,
      max_residual_ms,
    })
  }
  alternatives
}
