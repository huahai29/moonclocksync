///|
/// Absolute errors in milliseconds. P95 is the nearest-rank percentile
/// and max_ms includes every held-out or validation pulse.
#derive(ToJson)
pub struct ErrorSummary {
  median_ms : Double
  p95_ms : Double
  max_ms : Double
}

///|
/// Scores for a single train/test split. A failed baseline does not cancel
/// other scores. The corresponding unavailable field explains a missing
/// score. Tested distances concern extrapolation, not error sampling.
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
/// Four train/test splits in reference-clock order. The first, middle
/// and final fifths test contiguous gaps, while interleaved tests every
/// fifth pulse starting at the third.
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
// FastTwoSum for r + (-d). Subtract the larger operand from the
// rounded offset first, so the returned tail is exact for finite offsets.
fn offset_tail(p : Pair, rounded : Double) -> Double {
  if p.reference_s.abs() >= p.device_s.abs() {
    p.reference_s - rounded - p.device_s
  } else {
    p.reference_s - (rounded + p.device_s)
  }
}

///|
fn offset_ticks(p : Pair, bits : Int32) -> @bigint.BigInt {
  ticks(p.reference_s, bits) - ticks(p.device_s, bits)
}

///|
fn compare_offsets(a : Pair, b : Pair) -> Int32 {
  let x = a.reference_s - a.device_s
  let y = b.reference_s - b.device_s
  if x != y {
    return x.compare(y)
  }
  if x.is_finite() {
    return offset_tail(a, x).compare(offset_tail(b, y))
  }
  // The operands are finite even if both offsets overflow to the same infinity.
  let bits = pair_precision(a).max(pair_precision(b))
  offset_ticks(a, bits).compare(offset_ticks(b, bits))
}

///|
// Sort offsets without rounding ties together. Keep the two middle
// observations separate until subtracting the test offset: a median at a
// remote epoch can be many orders of magnitude larger than its residual.
fn offset_errors(
  training : Array[Pair],
  test_set : Array[Pair],
) -> ErrorSummary raise ClockError {
  let ordered = training.copy()
  ordered.sort_by(compare_offsets)
  let a = ordered[(ordered.length() - 1) / 2]
  let b = ordered[ordered.length() / 2]
  let mut bits = pair_precision(a).max(pair_precision(b))
  for p in test_set {
    bits = bits.max(pair_precision(p))
  }
  let twice_center = offset_ticks(a, bits) + offset_ticks(b, bits)
  let scale = 1N << bits
  // These are absolute errors in half-ticks. Rank first, then round
  // only the three reported statistics (including the even median).
  let errors = test_set.map(p => {
    (twice_center - (offset_ticks(p, bits) << 1)).abs()
  })
  errors.sort()
  let n = errors.length()
  let max_ms = nearest_ratio(errors[n - 1] * 500N, scale)
  guard max_ms.is_finite() else {
    raise CalibrationError("Validation error overflowed")
  }
  {
    median_ms: nearest_ratio(
      (errors[(n - 1) / 2] + errors[n / 2]) * 250N,
      scale,
    ),
    p95_ms: nearest_ratio(errors[n - n / 20 - 1] * 500N, scale),
    max_ms,
  }
}

///|
fn evaluate(
  observations : Array[Pair],
  training : Array[Pair],
  test_set : Array[Pair],
  options : CalibrationOptions,
) -> Holdout {
  let (offset_only, offset_only_unavailable) = score(() => {
    offset_errors(training, test_set)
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
    fit, piecewise_model, test_set, observations, options,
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
    interleaved: evaluate(pairs, interleaved_train, interleaved_test, options),
    final_fifth: evaluate(
      pairs,
      pairs[:final_cutoff].to_owned(),
      pairs[final_cutoff:].to_owned(),
      options,
    ),
    middle_fifth: evaluate(
      pairs,
      gap_train,
      pairs[gap_start:gap_end].to_owned(),
      options,
    ),
    first_fifth: evaluate(
      pairs,
      pairs[first_cutoff:].to_owned(),
      pairs[:first_cutoff].to_owned(),
      options,
    ),
  }
}

///|
/// Requires at least eight shared pulse IDs. Training-only screening never
/// removes a held-out observation from the reported errors.
/// Compare the operational models and two unscreened baselines on four holdouts.
pub fn verify(
  reference : Array[Event],
  device : Array[Event],
) -> Verification raise ClockError {
  verify_matched(pair_logs(reference, device), CalibrationOptions::default())
}

///|
/// Use the same validated options in each training split. Matching, fold
/// membership and test observations are identical to verify.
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
