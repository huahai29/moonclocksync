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
fn adjacent_phases(
  reference : MatchSide,
  device : MatchSide,
  tolerance_s : Double,
  bound : Double?,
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
    if !dr.is_finite() || !dd.is_finite() {
      continue
    }
    if bound is Some(rate) {
      let width = dd * rate
      let slack = inclusive_limit(width, dr.max(dd)) - width
      if before_cone_boundary((r0, d0), (r1, d1), slack, rate, false) ||
        !before_cone_boundary((r0, d0), (r1, d1), slack, rate, true) {
        continue
      }
    }
    let mut worst = 0.0
    let limit = inclusive_limit(tolerance_s, dr)
    let mut admissible = true
    for p in moved {
      let observed = reference.times[p.reference_pulse - 1] - r0
      let elapsed = device.times[p.device_pulse - 1] - d0
      let predicted = if dr == dd { elapsed } else { elapsed / dd * dr }
      guard chord_residual(
          (r0, d0),
          (r1, d1),
          (
            reference.times[p.reference_pulse - 1],
            device.times[p.device_pulse - 1],
          ),
          (observed - predicted).abs(),
          limit,
        )
        is Some(residual) else {
        admissible = false
        break
      }
      worst = worst.max(residual)
    }
    if admissible && (worst * 1000.0).is_finite() {
      alternatives.push(PhaseAlternative::{
        reference_shift: shift,
        pairs: moved.length(),
        first,
        last,
        max_residual_ms: worst * 1000.0,
      })
    }
  }
  alternatives
}
