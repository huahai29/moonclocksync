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
      let bridge_err = (dr - median_pair(prev_rate, next_rate) * dt).abs()
      // A later pulse can line up again after a clock step. It cannot certify
      // continuity across a bridge that has already failed.
      if !(bridge_err <= accepted_s &&
        (next_rate - prev_rate).abs() <= 0.001 * prev_rate.min(next_rate)) {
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
    // The distance is in device seconds, but residuals are measured
    // on the reference clock. Multiply the larger factor by 500 ppm
    // first to preserve range when one factor is extremely small.
    let growth = dist.max(anchor_rate) * 0.0005 * dist.min(anchor_rate)
    let allowance = inclusive_limit(tolerance_s.max(growth), scale).min(
      0x7fefffffffffffffUL.reinterpret_as_double(),
    )
    if best_residual(fit, piecewise, pair) <= allowance {
      max_dist = dist
    }
  }
  max_dist
}

///|
fn exterior_pairs(
  observations : Array[Pair],
  clean : Array[Pair],
  first_pair : Pair,
  last_pair : Pair,
) -> (Array[Pair], Array[Pair]) {
  let before_pairs : Array[Pair] = []
  let after_pairs : Array[Pair] = []
  // Merge the sorted subsequence back into the observations. Three consecutive
  // failed observations could describe a separate clock segment. Do not let
  // removing all of them turn a measured discontinuity into an empty gap.
  let mut kept = 0
  let mut skipped = 0
  for pair in observations {
    let usable = kept < clean.length() && clean[kept].id == pair.id
    if usable {
      kept += 1
    }
    // Keep the same tie order as the holdout split. A retained test
    // observation equal to or behind the boundary on either clock must
    // reach walk_outward, where it stops the walk rather than vanishing.
    let before = compare_pairs(pair, first_pair) < 0
    if !before && compare_pairs(pair, last_pair) <= 0 {
      skipped = 0
    } else if usable {
      if before {
        before_pairs.push(pair)
      } else {
        after_pairs.push(pair)
      }
      skipped = 0
    } else {
      skipped += 1
      if skipped == 3 {
        if before {
          before_pairs.clear()
        } else {
          break
        }
      }
    }
  }
  before_pairs.rev_in_place()
  (before_pairs, after_pairs)
}

///|
/// A holdout pulse contributes to the tested distance only when its observed
/// time is consistent with the calibration curve, joint local screening, and
/// step continuity across gaps. Every pulse still contributes to error scores.
fn tested_distances(
  fit : ScreenedFit,
  piecewise : ClockModel?,
  test_set : Array[Pair],
  observations : Array[Pair],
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
  // Rejected training pulses count as failures across the fold boundary.
  // They must never re-enter the fit or supply a tested distance.
  let (before_pairs, after_pairs) = exterior_pairs(
    observations, clean, first_pair, last_pair,
  )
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
