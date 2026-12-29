///|
// Trigger only when the nearest-rank P95 exceeds the configured floor.
// A sudden change of residual is evidence against smooth interpolation.
fn drift_underfit(
  pairs : Array[Pair],
  coarse : ClockModel,
  floor_s : Double,
) -> Bool {
  let mut previous = 0.0
  let mut outside = 0
  for i, pair in pairs.iter2() {
    let residual = pair.reference_s - coarse.apply(pair.device_s)
    if !residual.is_finite() || (i > 0 && (residual - previous).abs() > floor_s) {
      return false
    }
    if residual.abs() > floor_s {
      outside += 1
    }
    previous = residual
  }
  outside > pairs.length() / 20
}

///|
fn drift_improves(trial : ErrorSummary, best : ErrorSummary) -> Bool {
  trial.median_ms <= best.median_ms &&
  trial.max_ms <= best.max_ms &&
  trial.p95_ms < best.p95_ms &&
  trial.p95_ms <= best.p95_ms * 0.9
}

///|
// This inner split selects grid density only. Its input is always the
// screened training set for the current fit, never the outer test fold.
fn refine_drift(
  inliers : Array[Pair],
  linear : ClockModel,
  base : ClockModel,
  first_count : Int32,
  options : CalibrationOptions,
  grid~ : (Array[Pair], ClockModel, Int32, CalibrationOptions) -> ClockModel raise ClockError = fit_grid,
) -> ClockModel raise ClockError {
  let train : Array[Pair] = []
  let check : Array[Pair] = []
  // Rotate the withheld position so periodic drift isn't sampled at a
  // single phase. Both endpoints remain in training to keep bin edges fixed.
  for i, pair in inliers.iter2() {
    if i % 7 == 1 + i / 7 % 5 && i + 1 < inliers.length() {
      check.push(pair)
    } else {
      train.push(pair)
    }
  }
  let limit = (train.length() / options.min_window_pulses).min(96)
  let inner_linear = linear_fit(train)
  let inner = grid(train, inner_linear, first_count, options)
  let mut best = base
  let mut score = model_errors(inner, check)
  let mut full_score = model_errors(base, inliers)
  for n = first_count * 2; n <= limit; n = n * 2 {
    // Failure at a finer density must not discard improvements already
    // validated on both the holdout and the complete training set.
    let (trial_score, full, updated_score) = try {
      let trial = grid(train, inner_linear, n, options)
      // Every fine bin must be supported, even after withholding pulses.
      // Never bridge an empty region by increasing model flexibility.
      if trial.correction_knots.length() != n {
        break
      }
      let trial_score = model_errors(trial, check)
      if !drift_improves(trial_score, score) {
        break
      }
      let full = grid(inliers, linear, n, options)
      let updated_score = model_errors(full, inliers)
      if !drift_improves(updated_score, full_score) {
        break
      }
      (trial_score, full, updated_score)
    } catch {
      CalibrationError(_) | InvalidInput(_, _) => break
    }
    best = full
    score = trial_score
    full_score = updated_score
  }
  best
}
