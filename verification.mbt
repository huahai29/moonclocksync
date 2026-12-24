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
fn solve_3x3(
  a : Array[Array[Double]],
  b : Array[Double],
) -> (Double, Double, Double)? {
  let m = [
    [a[0][0], a[0][1], a[0][2], b[0]],
    [a[1][0], a[1][1], a[1][2], b[1]],
    [a[2][0], a[2][1], a[2][2], b[2]],
  ]
  for col in 0..<3 {
    let mut pivot = col
    let mut best = m[col][col].abs()
    for row in (col + 1)..<3 {
      let cand = m[row][col].abs()
      if cand > best {
        best = cand
        pivot = row
      }
    }
    if !(best.is_finite() && best >= 1.0e-12) {
      return None
    }
    if pivot != col {
      let tmp = m[col]
      m[col] = m[pivot]
      m[pivot] = tmp
    }
    let diag = m[col][col]
    for row in (col + 1)..<3 {
      let factor = m[row][col] / diag
      for k in col..<4 {
        m[row][k] -= factor * m[col][k]
      }
    }
  }
  let x2 = m[2][3] / m[2][2]
  let x1 = (m[1][3] - m[1][2] * x2) / m[1][1]
  let x0 = (m[0][3] - m[0][1] * x1 - m[0][2] * x2) / m[0][0]
  if x0.is_finite() && x1.is_finite() && x2.is_finite() {
    Some((x0, x1, x2))
  } else {
    None
  }
}

///|
fn boundary_tangent(
  pairs : ArrayView[Pair],
  from_start : Bool,
  fallback : Double,
) -> Double {
  let k = pairs.length().min(48)
  if k < 3 {
    return fallback
  }
  let slice = if from_start { pairs[:k] } else { pairs[pairs.length() - k:] }
  let linear_fallback = () => {
    linear_fit(slice.to_owned()).rate catch {
      CalibrationError(_) | InvalidInput(_, _) => fallback
    }
  }
  if k < 6 {
    return linear_fallback()
  }
  let edge = if from_start { slice[0] } else { slice[k - 1] }
  let scale = (slice[k - 1].device_s - slice[0].device_s).abs()
  guard scale > 0.0 && scale.is_finite() else { return linear_fallback() }
  let mut s1 = 0.0
  let mut s2 = 0.0
  let mut s3 = 0.0
  let mut s4 = 0.0
  let mut y0 = 0.0
  let mut y1 = 0.0
  let mut y2 = 0.0
  for pair in slice {
    let u = (pair.device_s - edge.device_s) / scale
    let y = pair.reference_s - edge.reference_s
    if !(u.is_finite() && y.is_finite()) {
      return linear_fallback()
    }
    let u2 = u * u
    s1 += u
    s2 += u2
    s3 += u2 * u
    s4 += u2 * u2
    y0 += y
    y1 += u * y
    y2 += u2 * y
  }
  match
    solve_3x3([[k.to_double(), s1, s2], [s1, s2, s3], [s2, s3, s4]], [
      y0, y1, y2,
    ]) {
    Some((_, c1, _)) => {
      let rate = c1 / scale
      if rate.is_finite() && rate > 0.0 {
        rate
      } else {
        linear_fallback()
      }
    }
    None => linear_fallback()
  }
}

///|
fn walk_outward(
  anchor : Pair,
  anchor_rate : Double,
  side_pairs : Array[Pair],
  fit : ScreenedFit,
  piecewise : ClockModel?,
  tolerance_s : Double,
) -> Double {
  let accepted : Array[Pair] = [anchor]
  let mut prev = anchor
  let mut fast_rate = anchor_rate
  let mut last_dt : Double? = None
  let mut max_dist = 0.0
  for i, pair in side_pairs.iter2() {
    let dist = (pair.device_s - anchor.device_s).abs()
    let dt = pair.device_s - prev.device_s
    let dr = pair.reference_s - prev.reference_s
    if !(dist.is_finite() && dt.is_finite() && dr.is_finite()) ||
      dt == 0.0 ||
      dr == 0.0 ||
      (dt < 0.0) != (dr < 0.0) {
      break
    }
    let is_gap = match last_dt {
      None => true
      Some(prev_dt) => dt.abs() > 2.0 * prev_dt.abs()
    }
    // Subtracting two timestamps can round a bridge at the cutoff upward.
    let scale = pair.reference_s
      .abs()
      .max(prev.reference_s.abs())
      .max(pair.device_s.abs())
      .max(prev.device_s.abs())
    let accepted_s = inclusive_limit(tolerance_s, scale)
    if is_gap || (dr - fast_rate * dt).abs() > accepted_s {
      let prev_rate = if accepted.length() >= 6 {
        boundary_tangent(accepted[:], false, anchor_rate)
      } else {
        anchor_rate
      }
      let next_rate = boundary_tangent(side_pairs[i:], true, prev_rate)
      let bridge_err = (dr - 0.5 * (prev_rate + next_rate) * dt).abs()
      // A later pulse can line up again after a clock step. It cannot certify
      // continuity across a bridge that has already failed.
      if !(bridge_err <= accepted_s && (next_rate - prev_rate).abs() <= 0.001) {
        break
      }
      fast_rate = next_rate
    } else if accepted.length() >= 8 {
      let base = accepted[accepted.length() - 8]
      let slope = (pair.reference_s - base.reference_s) /
        (pair.device_s - base.device_s)
      if slope.is_finite() && slope > 0.0 {
        fast_rate = slope
      }
    }
    // The model can have a small bias at the training boundary. Track the
    // continuous clock separately from the distance supported by its residual.
    accepted.push(pair)
    prev = pair
    last_dt = Some(dt)
    if best_residual(fit, piecewise, pair) <=
      inclusive_limit(tolerance_s.max(0.0005 * dist), scale) {
      max_dist = dist
    }
  }
  max_dist
}

///|
/// A holdout pulse contributes to the tested distance only when its observed
/// time is consistent with the calibration curve, joint local screening, and
/// step continuity across gaps. Every pulse still contributes to error scores.
fn tested_distances(
  fit : ScreenedFit,
  piecewise : ClockModel?,
  test_set : Array[Pair],
  options : CalibrationOptions,
) -> (Double, Double) {
  let first_pair = fit.inliers[0]
  let last_pair = fit.inliers[fit.inliers.length() - 1]
  let first = first_pair.device_s
  let last = last_pair.device_s
  if test_set
    .iter()
    .all(pair => pair.device_s >= first && pair.device_s <= last) {
    return (0.0, 0.0)
  }
  let first_ref = first_pair.reference_s
  let last_ref = last_pair.reference_s
  let tolerance_s = fit.cutoff_ms.unwrap_or(options.outlier_floor_ms) / 1_000.0
  // The two exterior folds are already ordered. Only mixed folds need a sort.
  let combined = if compare_pairs(test_set[test_set.length() - 1], first_pair) <
    0 {
    test_set + fit.inliers
  } else if compare_pairs(last_pair, test_set[0]) < 0 {
    fit.inliers + test_set
  } else {
    let all = fit.inliers + test_set
    all.sort_by(compare_pairs)
    all
  }
  let (clean, _, _) = screen_pairs(combined, options) catch {
    CalibrationError(_) | InvalidInput(_, _) => return (0.0, 0.0)
  }
  let before_pairs : Array[Pair] = []
  let after_pairs : Array[Pair] = []
  // Merge the sorted subsequence back into the observations. Three consecutive
  // failed observations could describe a separate clock segment. Do not let
  // removing all of them turn a measured discontinuity into an empty gap.
  let mut kept = 0
  let mut skipped = 0
  for pair in combined {
    let usable = kept < clean.length() && clean[kept].id == pair.id
    if usable {
      kept += 1
    }
    if pair.reference_s >= first_ref && pair.reference_s <= last_ref {
      skipped = 0
    } else if usable && pair.device_s < first && pair.reference_s < first_ref {
      before_pairs.push(pair)
      skipped = 0
    } else if usable && pair.device_s > last && pair.reference_s > last_ref {
      after_pairs.push(pair)
      skipped = 0
    } else {
      skipped += 1
      if skipped == 3 {
        if pair.reference_s < first_ref {
          before_pairs.clear()
        } else {
          break
        }
      }
    }
  }
  before_pairs.rev_in_place()
  let before_s = walk_outward(
    first_pair,
    boundary_tangent(fit.inliers[:], true, fit.linear.rate),
    before_pairs,
    fit,
    piecewise,
    tolerance_s,
  )
  let after_s = walk_outward(
    last_pair,
    boundary_tangent(fit.inliers[:], false, fit.linear.rate),
    after_pairs,
    fit,
    piecewise,
    tolerance_s,
  )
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
