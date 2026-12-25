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
      let ya = model.apply(a.device_s)
      let yb = model.apply(b.device_s)
      // A small discontinuity can disappear when two long intervals are
      // independently rounded. Compare their difference before rounding.
      if !ya.is_finite() ||
        !yb.is_finite() ||
        residual_jump(a.reference_s, b.reference_s, ya, yb, noise) {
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

///|
fn residual_jump(
  r0 : Double,
  r1 : Double,
  y0 : Double,
  y1 : Double,
  noise_ms : Double,
) -> Bool {
  if r0 == y0 && r1 == y1 {
    return false
  }
  let bits = clock_precision(r0)
    .max(clock_precision(r1))
    .max(clock_precision(y0))
    .max(clock_precision(y1))
    .max(clock_precision(noise_ms))
  let left = ticks(r0, bits) - ticks(y0, bits)
  let right = ticks(r1, bits) - ticks(y1, bits)
  (right - left).abs() * 500N > ticks(noise_ms, bits)
}
