///|
#derive(ToJson)
pub struct ErrorSummary {
  median_ms : Double
  max_ms : Double
}

///|
#derive(ToJson)
pub struct Holdout {
  training_count : Int32
  test_count : Int32
  offset_only : ErrorSummary
  offset_and_drift : ErrorSummary
  piecewise : ErrorSummary?
  piecewise_unavailable : String?
}

///|
#derive(ToJson)
pub struct Verification {
  matched_pulses : Int32
  reference_only_pulses : Int32
  device_only_pulses : Int32
  interleaved : Holdout
  final_fifth : Holdout
  middle_fifth : Holdout
}

///|
fn summarize_errors(errors : Array[Double]) -> ErrorSummary raise ClockError {
  guard errors.iter().all(value => value.is_finite()) else {
    raise CalibrationError("Validation error overflowed")
  }
  let median_ms = median(errors)
  { median_ms, max_ms: errors[errors.length() - 1], }
}

///|
fn model_errors(
  model : ClockModel,
  test_set : Array[Pair],
) -> ErrorSummary raise ClockError {
  summarize_errors(
    test_set.map(pair => {
      (model.apply(pair.device_s) - pair.reference_s).abs() * 1_000.0
    }),
  )
}

///|
fn evaluate(
  training : Array[Pair],
  test_set : Array[Pair],
) -> Holdout raise ClockError {
  let model = linear_fit(training)
  let offset = median(training.map(pair => pair.reference_s - pair.device_s))
  let (piecewise, piecewise_unavailable) : (ErrorSummary?, String?) = try {
    let (_, fitted, _, _) = fit_screened(training, true)
    (Some(model_errors(fitted, test_set)), None)
  } catch {
    CalibrationError(reason) | InvalidInput(_, reason) => (None, Some(reason))
  }
  {
    training_count: training.length(),
    test_count: test_set.length(),
    offset_only: summarize_errors(
      test_set.map(pair => {
        (pair.device_s - pair.reference_s + offset).abs() * 1_000.0
      }),
    ),
    offset_and_drift: model_errors(model, test_set),
    piecewise,
    piecewise_unavailable,
  }
}

///|
/// Compare offset, linear drift, and piecewise drift on three held-out splits.
pub fn verify(
  reference : Array[Event],
  device : Array[Event],
) -> Verification raise ClockError {
  let (pairs, reference_only_pulses, device_only_pulses) = pair_logs(
    reference, device,
  )
  guard pairs.length() >= 8 else {
    raise CalibrationError("Verification needs at least 8 shared pulses")
  }
  let interleaved_train : Array[Pair] = []
  let interleaved_test : Array[Pair] = []
  let gap_start = pairs.length() * 2 / 5
  let gap_end = pairs.length() * 3 / 5
  let gap_train : Array[Pair] = []
  for i, pair in pairs.iter2() {
    if i % 5 == 2 {
      interleaved_test.push(pair)
    } else {
      interleaved_train.push(pair)
    }
    if i < gap_start || i >= gap_end {
      gap_train.push(pair)
    }
  }
  let cutoff = pairs.length() * 4 / 5
  {
    matched_pulses: pairs.length(),
    reference_only_pulses,
    device_only_pulses,
    interleaved: evaluate(interleaved_train, interleaved_test),
    final_fifth: evaluate(pairs[:cutoff].to_owned(), pairs[cutoff:].to_owned()),
    middle_fifth: evaluate(gap_train, pairs[gap_start:gap_end].to_owned()),
  }
}

///|
pub extend ErrorSummary with ToJson::{to_json}

///|
pub extend Holdout with ToJson::{to_json}

///|
pub extend Verification with ToJson::{to_json}
