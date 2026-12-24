///|
#derive(ToJson)
pub struct ClockBreak {
  before_id : String
  after_id : String
  kind : String
  before_device_s : Double
  after_device_s : Double
  before_reference_s : Double
  after_reference_s : Double
}

///|
pub extend ClockBreak with ToJson::{to_json}

///|
#derive(ToJson)
pub struct ClockContinuity {
  breaks : Int32
  first_break : ClockBreak?
}

///|
pub extend ClockContinuity with ToJson::{to_json}

///|
// Use all shared pairs in reference order, *including* those later rejected
// by robust screening. A break is evidence to investigate, not a new epoch.
fn inspect_continuity(
  pairs : Array[Pair],
  model : ClockModel,
  noise_ms : Double?,
  rate_ppm : Double?,
) -> ClockContinuity {
  let mut first_break = None
  let mut breaks = 0
  for i in 1..<pairs.length() {
    let a = pairs[i - 1]
    let b = pairs[i]
    let dr = b.reference_s - a.reference_s
    let dd = b.device_s - a.device_s
    let kind = if dr <= 0.0 {
      "reference_tie"
    } else if dd <= 0.0 {
      "device_nonincreasing"
    } else if !dd.is_finite() || !dr.is_finite() {
      "interval_overflow"
    } else if noise_ms is Some(noise) && rate_ppm is Some(ppm) {
      let units = ClockUnits::new(
        pair_precision(a).max(pair_precision(b)),
        ppm,
        noise,
        0.0,
      )
      let observed = units.observed(a.device_s, a.reference_s)
      let reachable = observed.expand(units.spread(a.device_s, b.device_s))
      let next = units.observed(b.device_s, b.reference_s)
      if reachable.lower > next.upper || reachable.upper < next.lower {
        "interval_jump"
      } else {
        continue
      }
    } else if noise_ms is Some(noise) {
      let expected = model.apply(b.device_s) - model.apply(a.device_s)
      let allowed = 2.0 * (noise / 1000.0)
      if !expected.is_finite() ||
        !allowed.is_finite() ||
        (dr - expected).abs() > inclusive_limit(allowed, dr.max(dd)) {
        "interval_jump"
      } else {
        continue
      }
    } else {
      continue
    }
    breaks += 1
    if first_break is None {
      first_break = Some(ClockBreak::{
        before_id: a.id,
        after_id: b.id,
        kind,
        before_device_s: a.device_s,
        after_device_s: b.device_s,
        before_reference_s: a.reference_s,
        after_reference_s: b.reference_s,
      })
    }
  }
  { breaks, first_break, }
}
