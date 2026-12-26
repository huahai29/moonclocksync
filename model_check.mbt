///|
#derive(ToJson)
pub struct PulseError {
  pulse_id : String
  device_time_s : Double
  reference_time_s : Double
  aligned_time_s : Double
  signed_error_ms : Double
}

///|
pub extend PulseError with ToJson::{to_json}

///|
#derive(ToJson)
pub struct ModelCheck {
  matched_pulses : Int32
  reference_only_pulses : Int32
  device_only_pulses : Int32
  errors : ErrorSummary
  worst_pulse : PulseError
  max_error_ms : Double?
  exceeded_pulses : Int32?
  passed : Bool?
}

///|
pub extend ModelCheck with ToJson::{to_json}

///|
/// Score a fixed model on every shared pulse, without screening or refitting.
/// Positive signed error means the mapped device time is late. A supplied
/// limit applies to each absolute error, including the worst observation.
pub fn check_model(
  model : ClockModel,
  reference : Array[Event],
  device : Array[Event],
  max_error_ms? : Double,
) -> ModelCheck raise ClockError {
  validate_model(model)
  if max_error_ms is Some(limit) {
    guard limit.is_finite() && limit >= 0.0 else {
      raise InvalidInput(
        "max_error_ms", "Expected a finite nonnegative limit in milliseconds",
      )
    }
  }
  let matched = pair_logs(reference, device)
  score_model(model, matched, max_error_ms)
}

///|
// Strict pulse checks use the same binary64 inputs and closed limits as
// event bounds. Rounding the nonnegative magnitude up to a Double preserves
// the exact <= comparison against any representable limit.
fn strict_pulse_error(
  aligned : Double,
  observed : Double,
) -> Double raise ClockError {
  guard aligned.is_finite() else {
    raise CalibrationError("Validation error overflowed")
  }
  if aligned == observed {
    return 0.0
  }
  let bits = clock_precision(aligned).max(clock_precision(observed))
  let delta = ticks(aligned, bits) - ticks(observed, bits)
  let ms = clock_ratio(delta.abs() * 1000N, 1N << bits, upper=true)
  if delta < 0N {
    -ms
  } else {
    ms
  }
}

///|
// Two distinct binary64 distances may have the same millisecond display.
// Order the endpoints for a positive difference, then compare the exact
// subtraction tails. Equal distances keep the earlier record.
fn farther(a : Double, b : Double, x : Double, y : Double) -> Bool {
  compare_offsets({ id: "", reference_s: a.max(b), device_s: a.min(b), }, {
    id: "",
    reference_s: x.max(y),
    device_s: x.min(y),
  }) >
  0
}

///|
fn score_model(
  model : ClockModel,
  matched : MatchedPulses,
  max_error_ms : Double?,
  strict~ : Bool = false,
) -> ModelCheck raise ClockError {
  guard !matched.pairs.is_empty() else {
    raise CalibrationError(
      "Checking a saved model requires at least one shared pulse",
    )
  }
  let mut worst = matched.pairs[0]
  let mut worst_signed_ms = 0.0
  let mut worst_aligned = worst.reference_s
  let mut exceeded = 0
  let errors = matched.pairs.map(pair => {
    let aligned = model.apply(pair.device_s)
    let signed_ms = if strict {
      strict_pulse_error(aligned, pair.reference_s)
    } else {
      (aligned - pair.reference_s) * 1_000.0
    }
    if signed_ms.abs() > worst_signed_ms.abs() ||
      (
        signed_ms != 0.0 &&
        signed_ms.abs() == worst_signed_ms.abs() &&
        farther(aligned, pair.reference_s, worst_aligned, worst.reference_s)
      ) {
      worst_aligned = aligned
      worst = pair
      worst_signed_ms = signed_ms
    }
    if max_error_ms is Some(limit) {
      let accepted = if strict {
        limit
      } else {
        inclusive_limit(
          limit,
          aligned.abs().max(pair.reference_s.abs()) * 1_000.0,
        )
      }
      if signed_ms.abs() > accepted {
        exceeded += 1
      }
    }
    signed_ms.abs()
  })
  {
    matched_pulses: matched.pairs.length(),
    reference_only_pulses: matched.reference_only,
    device_only_pulses: matched.device_only,
    errors: summarize_errors(errors),
    worst_pulse: {
      pulse_id: worst.id,
      device_time_s: worst.device_s,
      reference_time_s: worst.reference_s,
      aligned_time_s: worst_aligned,
      signed_error_ms: worst_signed_ms,
    },
    max_error_ms,
    exceeded_pulses: max_error_ms.map(_ => exceeded),
    passed: max_error_ms.map(_ => exceeded == 0),
  }
}
