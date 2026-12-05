///|
#derive(ToJson)
pub struct ModelSelection {
  selected_model : String
  reason : String
  validation : Verification?
}

///|
pub extend ModelSelection with ToJson::{to_json}

///|
fn non_regression(holdout : Holdout) -> Bool {
  guard (holdout.screened_linear, holdout.piecewise)
    is (Some(linear), Some(piecewise)) else {
    return false
  }
  let epsilon_ms = 0.000001
  piecewise.median_ms <= linear.median_ms + epsilon_ms &&
  piecewise.p95_ms <= linear.p95_ms + epsilon_ms
}

///|
fn material_improvement(holdout : Holdout) -> Bool {
  guard (holdout.screened_linear, holdout.piecewise)
    is (Some(linear), Some(piecewise)) else {
    return false
  }
  linear.p95_ms - piecewise.p95_ms >= 0.001 &&
  piecewise.p95_ms <= 0.9 * linear.p95_ms
}

///|
fn extrapolation_reason(
  distance : Double,
  tested : Double?,
  holdout : Holdout,
  edge : String,
) -> String? {
  if distance <= 0.0 {
    return None
  }
  guard tested is Some(seconds) && distance <= seconds else {
    return Some(
      "Device rows extend past the tested \{edge} extrapolation distance.",
    )
  }
  if !non_regression(holdout) {
    return Some(
      "Piecewise does not match linear median and P95 on the \{edge} holdout.",
    )
  }
  None
}

///|
fn linear_fallback_reason(
  report : Verification,
  coverage : CalibrationCoverage,
) -> String? {
  if !(non_regression(report.interleaved) && non_regression(report.middle_fifth)) {
    return Some(
      "Piecewise could not match linear median and P95 on both interior holdouts.",
    )
  }
  if !(material_improvement(report.interleaved) ||
    material_improvement(report.middle_fifth)) {
    return Some(
      "Piecewise did not improve interior P95 by at least 10% and 1 microsecond.",
    )
  }
  if extrapolation_reason(
      coverage.max_event_before_s,
      report.first_fifth.tested_before_anchor_s,
      report.first_fifth,
      "first",
    )
    is Some(reason) {
    return Some(reason)
  }
  extrapolation_reason(
    coverage.max_event_after_s,
    report.final_fifth.tested_after_anchor_s,
    report.final_fifth,
    "final",
  )
}

///|
fn choose_model(
  matched : MatchedPulses,
  fitted : ScreenedFit,
  support : CalibrationCoverage,
) -> (ClockModel, ModelSelection) {
  let report = verify_matched(matched) catch {
    CalibrationError(reason) | InvalidInput(_, reason) =>
      return (
        fitted.linear,
        {
          selected_model: "linear",
          reason: "Validation unavailable. \{reason}",
          validation: None,
        },
      )
  }
  if linear_fallback_reason(report, support) is Some(reason) {
    return (
      fitted.linear,
      { selected_model: "linear", reason, validation: Some(report), },
    )
  }
  let model = fit_piecewise(fitted.inliers, fitted.linear) catch {
    CalibrationError(reason) | InvalidInput(_, reason) =>
      return (
        fitted.linear,
        {
          selected_model: "linear",
          reason: "Full-data piecewise fit unavailable. \{reason}",
          validation: Some(report),
        },
      )
  }
  (
    model,
    {
      selected_model: "piecewise",
      reason: "Piecewise improved interior P95 and matched the relevant holdouts.",
      validation: Some(report),
    },
  )
}

///|
/// Select piecewise only when held-out improvements justify the extra flexibility.
pub fn calibrate_auto(
  reference : Array[Event],
  device : Array[Event],
) -> Calibration raise ClockError {
  let matched = pair_logs(reference, device)
  let fitted = fit_screened(matched.pairs)
  let support = coverage(fitted.inliers, device)
  let (model, selection) = choose_model(matched, fitted, support)
  build_calibration(matched, fitted, model, support, device, Some(selection))
}
