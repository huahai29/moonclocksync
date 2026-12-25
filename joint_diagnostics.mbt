///|
/// Descriptive endpoint correction, not a fitted or certified rate.
#derive(ToJson)
pub struct ClockHealth {
  clock : String
  marks : Int32
  shared_with_reference : Int32
  diagnosis : String
  correction_ppm : Double?
}

///|
pub extend ClockHealth with ToJson::{to_json}

///|
/// A local contradiction with the reference; excess is a lower bound.
#derive(ToJson)
pub struct ClockFault {
  clock : String
  reason : String
  from_pulse : String
  to_pulse : String
  from_s : Double
  to_s : Double
  excess_ms : Double?
}

///|
pub extend ClockFault with ToJson::{to_json}

///|
fn clock_health(
  rows : Array[ClockMark],
  reference : String,
  times : Map[String, Double],
  u : ClockUnits,
  faults : Array[ClockFault],
) -> (ClockHealth, Bool) raise ClockError {
  let clock = rows[0].clock
  let common = rows.filter(m => times.contains(m.pulse_id))
  let mut diagnosis = if clock == reference {
    "reference"
  } else if common.is_empty() {
    "relay"
  } else {
    "direct"
  }
  fn record(
    a : ClockMark,
    b : ClockMark,
    reason : String,
    excess : Double?,
  ) -> Unit {
    faults.push({
      clock,
      reason,
      from_pulse: a.pulse_id,
      to_pulse: b.pulse_id,
      from_s: a.time_s,
      to_s: b.time_s,
      excess_ms: excess,
    })
  }
  for i in 1..<rows.length() {
    let a = rows[i - 1]
    let b = rows[i]
    if b.time_s <= a.time_s {
      record(
        a,
        b,
        if b.time_s < a.time_s {
          "suspected_reset"
        } else {
          "stalled_or_quantized"
        },
        None,
      )
      diagnosis = "discontinuity"
    }
  }
  let broken = diagnosis == "discontinuity"
  let mut correction = None
  if !broken && clock != reference && common.length() >= 2 {
    fn delta(a : ClockMark, b : ClockMark) -> @bigint.BigInt {
      u.micros(times[b.pulse_id]) -
      u.micros(times[a.pulse_id]) -
      (u.micros(b.time_s) - u.micros(a.time_s))
    }
    let first = common[0]
    let last = common[common.length() - 1]
    let rate = nearest_ratio(
      delta(first, last) * 1000000N,
      u.micros(last.time_s) - u.micros(first.time_s),
    )
    if rate.is_finite() {
      correction = Some(rate)
    }
    let mut prev = 0
    let mut prev_sign = false
    for i in 1..<common.length() {
      let a = common[i - 1]
      let b = common[i]
      let residual = delta(a, b)
      // Both devices have two independently noisy pulse readings.
      let excess = residual.abs() - u.spread(a.time_s, b.time_s) - 4N * u.jitter
      if excess <= 0N {
        continue
      }
      let sign = residual > 0N
      diagnosis = if prev == 0 {
        if common.length() == 2 {
          "rate_conflict"
        } else {
          "step_or_bad_mark"
        }
      } else if prev == i - 1 &&
        sign == prev_sign &&
        diagnosis != "inconsistent_intervals" {
        "sustained_rate_conflict"
      } else {
        "inconsistent_intervals"
      }
      prev = i
      prev_sign = sign
      record(
        a,
        b,
        if sign {
          "device_behind"
        } else {
          "device_ahead"
        },
        Some(u.display(excess, 1000, upper=false)),
      )
    }
  }
  (
    {
      clock,
      marks: rows.length(),
      shared_with_reference: common.length(),
      diagnosis,
      correction_ppm: correction,
    },
    broken,
  )
}

///|
fn diagnose_clocks(
  marks : ArrayView[ClockMark],
  reference : String,
  u : ClockUnits,
) -> (Array[ClockHealth], Array[ClockFault], Bool) raise ClockError {
  let by_clock : Map[String, Array[ClockMark]] = Map([])
  let times : Map[String, Double] = Map([])
  for m in marks {
    if !by_clock.contains(m.clock) {
      by_clock.set(m.clock, [])
    }
    by_clock[m.clock].push(m)
    if m.clock == reference {
      times.set(m.pulse_id, m.time_s)
    }
  }
  let faults = []
  let devices = []
  let mut broken = false
  for _, rows in by_clock.iter2() {
    let (device, stop) = clock_health(rows, reference, times, u, faults)
    devices.push(device)
    broken = broken || stop
  }
  (devices, faults, broken)
}

///|
// Any single clock whose removal resolves all conflicts must occur on
// this witness cycle. Feasibility after removal need not imply connectivity.
fn removable_clocks(
  marks : ArrayView[ClockMark],
  reference : String,
  conflict : Array[NetworkNode],
  u : ClockUnits,
) -> Array[String] {
  let seen : Map[String, Bool] = Map([])
  let names = []
  for n in conflict {
    if n.clock is Some(name) && name != reference && !seen.contains(name) {
      seen.set(name, true)
      let rest = marks.to_owned().filter(m => m.clock != name)
      if reference_graph(rest, reference, u).potentials() is Feasible(_) {
        names.push(name)
      }
    }
  }
  names.sort()
  names
}
