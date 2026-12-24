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
fn score_model(
  model : ClockModel,
  matched : MatchedPulses,
  max_error_ms : Double?,
) -> ModelCheck raise ClockError {
  guard !matched.pairs.is_empty() else {
    raise CalibrationError(
      "Checking a saved model requires at least one shared pulse",
    )
  }
  let mut worst = matched.pairs[0]
  let mut worst_signed_ms = 0.0
  let mut exceeded = 0
  let errors = matched.pairs.map(pair => {
    let aligned = model.apply(pair.device_s)
    let signed_ms = (aligned - pair.reference_s) * 1_000.0
    if signed_ms.abs() > worst_signed_ms.abs() {
      worst = pair
      worst_signed_ms = signed_ms
    }
    if max_error_ms is Some(limit) &&
      signed_ms.abs() >
      inclusive_limit(
        limit,
        aligned.abs().max(pair.reference_s.abs()) * 1_000.0,
      ) {
      exceeded += 1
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
      aligned_time_s: model.apply(worst.device_s),
      signed_error_ms: worst_signed_ms,
    },
    max_error_ms,
    exceeded_pulses: max_error_ms.map(_ => exceeded),
    passed: max_error_ms.map(_ => exceeded == 0),
  }
}
