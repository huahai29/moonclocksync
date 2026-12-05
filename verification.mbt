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
  offset_only : ErrorSummary?
  offset_only_unavailable : String?
  offset_and_drift : ErrorSummary?
  offset_and_drift_unavailable : String?
  screened_linear : ErrorSummary?
  screened_unavailable : String?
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
  let median_ms = median_in_place(errors)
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
fn score(run : () -> ErrorSummary raise ClockError) -> (ErrorSummary?, String?) {
  (Some(run()), None) catch {
    CalibrationError(reason) | InvalidInput(_, reason) => (None, Some(reason))
  }
}

///|
fn best_residual(
  fit : ScreenedFit,
  piecewise : ClockModel?,
  pair : Pair,
) -> Double {
  let linear_err = (fit.linear.apply(pair.device_s) - pair.reference_s).abs()
  match piecewise {
    Some(model) =>
      linear_err.min((model.apply(pair.device_s) - pair.reference_s).abs())
    None => linear_err
  }
}

///|
/// A holdout pulse contributes to the tested distance only when its observed
/// time is consistent with the calibration curve and joint local screening.
/// Every pulse still contributes to the error scores below.
fn tested_distances(
  fit : ScreenedFit,
  piecewise : ClockModel?,
  test_set : Array[Pair],
  options : CalibrationOptions,
) -> (Double, Double) {
  let first = fit.inliers[0].device_s
  let last = fit.inliers[fit.inliers.length() - 1].device_s
  if test_set
    .iter()
    .all(pair => pair.device_s >= first && pair.device_s <= last) {
    return (0.0, 0.0)
  }
  let first_ref = fit.inliers[0].reference_s
  let last_ref = fit.inliers[fit.inliers.length() - 1].reference_s
  let tolerance_s = fit.cutoff_ms.unwrap_or(options.outlier_floor_ms) / 1_000.0
  let combined = fit.inliers.copy()
  for pair in test_set {
    combined.push(pair)
  }
  combined.sort_by((a, b) => a.reference_s.compare(b.reference_s))
  let screened_ids : Map[String, Bool]? = try {
    let (inliers, _, _) = screen_pairs(combined, options)
    let ids : Map[String, Bool] = Map([])
    for pair in inliers {
      ids.set(pair.id, true)
    }
    Some(ids)
  } catch {
    CalibrationError(_) | InvalidInput(_, _) => None
  }
  let mut before_s = 0.0
  let mut after_s = 0.0
  for pair in test_set {
    let before = first - pair.device_s
    let after = pair.device_s - last
    if !(before.is_finite() && after.is_finite()) {
      continue
    }
    let residual = best_residual(fit, piecewise, pair)
    let distance_out = before.max(after).max(0.0)
    let accepted = match screened_ids {
      Some(ids) =>
        ids.contains(pair.id) &&
        residual <= tolerance_s.max(0.01 * distance_out)
      None => residual <= tolerance_s
    }
    if accepted {
      if before > 0.0 && pair.reference_s < first_ref {
        before_s = before_s.max(before)
      }
      if after > 0.0 && pair.reference_s > last_ref {
        after_s = after_s.max(after)
      }
    }
  }
  (before_s, after_s)
}

///|
fn evaluate(
  training : Array[Pair],
  test_set : Array[Pair],
  options : CalibrationOptions,
) -> Holdout {
  let (offset_only, offset_only_unavailable) = score(() => {
    let offset = median_in_place(
      training.map(pair => pair.reference_s - pair.device_s),
    )
    summarize_errors(
      test_set.map(pair => {
        (pair.device_s - pair.reference_s + offset).abs() * 1_000.0
      }),
    )
  })
  let (offset_and_drift, offset_and_drift_unavailable) = score(() => {
    model_errors(linear_fit(training), test_set)
  })
  let holdout = {
    training_count: training.length(),
    test_count: test_set.length(),
    offset_only,
    offset_only_unavailable,
    offset_and_drift,
    offset_and_drift_unavailable,
    screened_linear: None,
    screened_unavailable: None,
    screened_training_pulses: None,
    tested_before_anchor_s: None,
    tested_after_anchor_s: None,
    piecewise: None,
    piecewise_unavailable: None,
  }
  let fit = fit_screened(training, options) catch {
    CalibrationError(reason) | InvalidInput(_, reason) =>
      return { ..holdout, screened_unavailable: Some(reason), }
  }
  let (screened_linear, screened_unavailable) = score(() => {
    model_errors(fit.linear, test_set)
  })
  // Both operational models train on the same screened anchors.
  let mut piecewise_model : ClockModel? = None
  let mut piecewise : ErrorSummary? = None
  let mut piecewise_unavailable : String? = None
  try {
    let model = fit_piecewise(fit.inliers, fit.linear, options)
    piecewise_model = Some(model)
    piecewise = Some(model_errors(model, test_set))
  } catch {
    CalibrationError(reason) | InvalidInput(_, reason) =>
      piecewise_unavailable = Some(reason)
  }
  let (before_s, after_s) = tested_distances(
    fit, piecewise_model, test_set, options,
  )
  {
    ..holdout,
    screened_linear,
    screened_unavailable,
    screened_training_pulses: Some(fit.inliers.length()),
    tested_before_anchor_s: Some(before_s),
    tested_after_anchor_s: Some(after_s),
    piecewise,
    piecewise_unavailable,
  }
}

///|
fn verify_matched(
  matched : MatchedPulses,
  options : CalibrationOptions,
) -> Verification raise ClockError {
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
    interleaved: evaluate(interleaved_train, interleaved_test, options),
    final_fifth: evaluate(
      pairs[:final_cutoff].to_owned(),
      pairs[final_cutoff:].to_owned(),
      options,
    ),
    middle_fifth: evaluate(
      gap_train,
      pairs[gap_start:gap_end].to_owned(),
      options,
    ),
    first_fifth: evaluate(
      pairs[first_cutoff:].to_owned(),
      pairs[:first_cutoff].to_owned(),
      options,
    ),
  }
}

///|
/// Compare the operational models and two unscreened baselines on four holdouts.
pub fn verify(
  reference : Array[Event],
  device : Array[Event],
) -> Verification raise ClockError {
  verify_matched(pair_logs(reference, device), CalibrationOptions::default())
}

///|
pub fn verify_configured(
  reference : Array[Event],
  device : Array[Event],
  options : CalibrationOptions,
) -> Verification raise ClockError {
  options.validate()
  verify_matched(pair_logs(reference, device), options)
}

///|
pub extend ErrorSummary with ToJson::{to_json}

///|
pub extend Holdout with ToJson::{to_json}

///|
pub extend Verification with ToJson::{to_json}
