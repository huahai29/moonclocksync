///|
#derive(ToJson)
pub struct ErrorSummary {
  median_ms : Double
  p95_ms : Double
  max_ms : Double
}

///|
#derive(ToJson)
pub struct Holdout {
  training_count : Int32
  test_count : Int32
  offset_only : ErrorSummary
  offset_and_drift : ErrorSummary
  screened_linear : ErrorSummary?
  screened_training_pulses : Int32?
  tested_before_anchor_s : Double?
  tested_after_anchor_s : Double?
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
  first_fifth : Holdout
}

///|
fn summarize_errors(errors : Array[Double]) -> ErrorSummary raise ClockError {
  guard errors.iter().all(value => value.is_finite()) else {
    raise CalibrationError("Validation error overflowed")
  }
  let median_ms = median(errors)
  let count = errors.length()
  // Nearest-rank percentile, without floating-point index rounding.
  {
    median_ms,
    p95_ms: errors[count - count / 20 - 1],
    max_ms: errors[count - 1],
  }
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
  let holdout = {
    training_count: training.length(),
    test_count: test_set.length(),
    offset_only: summarize_errors(
      test_set.map(pair => {
        (pair.device_s - pair.reference_s + offset).abs() * 1_000.0
      }),
    ),
    offset_and_drift: model_errors(model, test_set),
    screened_linear: None,
    screened_training_pulses: None,
    tested_before_anchor_s: None,
    tested_after_anchor_s: None,
    piecewise: None,
    piecewise_unavailable: None,
  }
  let fit = fit_screened(training) catch {
    CalibrationError(reason) | InvalidInput(_, reason) =>
      return { ..holdout, piecewise_unavailable: Some(reason), }
  }
  let screened_linear = model_errors(fit.linear, test_set)
  let first = fit.inliers[0].device_s
  let last = fit.inliers[fit.inliers.length() - 1].device_s
  let (tested_before_anchor_s, tested_after_anchor_s) = test_set.fold(
    init=(0.0, 0.0),
    (distances, pair) => {
      (
        distances.0.max(first - pair.device_s),
        distances.1.max(pair.device_s - last),
      )
    },
  )
  let screened = {
    ..holdout,
    screened_linear: Some(screened_linear),
    screened_training_pulses: Some(fit.inliers.length()),
    tested_before_anchor_s: Some(tested_before_anchor_s),
    tested_after_anchor_s: Some(tested_after_anchor_s),
  }
  // Both operational models train on the same screened anchors. Every holdout
  // pulse is scored, including points the fit would have rejected in training.
  let piecewise = fit_piecewise(fit.inliers, fit.linear) catch {
    CalibrationError(reason) | InvalidInput(_, reason) =>
      return { ..screened, piecewise_unavailable: Some(reason), }
  }
  { ..screened, piecewise: Some(model_errors(piecewise, test_set)), }
}

///|
fn verify_matched(matched : MatchedPulses) -> Verification raise ClockError {
  let pairs = matched.pairs
  let count = pairs.length()
  guard count >= 8 else {
    raise CalibrationError("Verification needs at least 8 shared pulses")
  }
  let interleaved_train : Array[Pair] = []
  let interleaved_test : Array[Pair] = []
  let gap_start = count * 2 / 5
  let gap_end = count * 3 / 5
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
  let first_cutoff = count / 5
  let final_cutoff = count * 4 / 5
  {
    matched_pulses: count,
    reference_only_pulses: matched.reference_only,
    device_only_pulses: matched.device_only,
    interleaved: evaluate(interleaved_train, interleaved_test),
    final_fifth: evaluate(
      pairs[:final_cutoff].to_owned(),
      pairs[final_cutoff:].to_owned(),
    ),
    middle_fifth: evaluate(gap_train, pairs[gap_start:gap_end].to_owned()),
    first_fifth: evaluate(
      pairs[first_cutoff:].to_owned(),
      pairs[:first_cutoff].to_owned(),
    ),
  }
}

///|
/// Compare the operational models and two unscreened baselines on four holdouts.
pub fn verify(
  reference : Array[Event],
  device : Array[Event],
) -> Verification raise ClockError {
  verify_matched(pair_logs(reference, device))
}

///|
pub extend ErrorSummary with ToJson::{to_json}

///|
pub extend Holdout with ToJson::{to_json}

///|
pub extend Verification with ToJson::{to_json}
