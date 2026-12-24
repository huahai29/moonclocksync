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
fn adjacent_phases(
  reference : MatchSide,
  device : MatchSide,
  tolerance_s : Double,
  bound : Double?,
) -> Array[PhaseAlternative] {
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
    let dr = reference.times[last.reference_pulse - 1] - r0
    let dd = device.times[last.device_pulse - 1] - d0
    if !dr.is_finite() || !dd.is_finite() {
      continue
    }
    if bound is Some(rate) &&
      (dr - dd).abs() > inclusive_limit(dd * rate, dr.max(dd)) {
      continue
    }
    let mut worst = 0.0
    for p in moved {
      let observed = reference.times[p.reference_pulse - 1] - r0
      let elapsed = device.times[p.device_pulse - 1] - d0
      let predicted = if dr == dd { elapsed } else { elapsed / dd * dr }
      worst = worst.max((observed - predicted).abs())
      if worst > inclusive_limit(tolerance_s, dr) {
        break
      }
    }
    if worst <= inclusive_limit(tolerance_s, dr) && (worst * 1000.0).is_finite() {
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
