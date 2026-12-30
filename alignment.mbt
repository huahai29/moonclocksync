///|
/// A fitted model, its optional audit, and a single-use snapshot of the
/// merged CSV. With a policy the stream exists only if the audit passed.
/// Without a policy the stream is unverified and audit is None.
pub struct LogAlignment {
  calibration : Calibration
  audit : AuditReport?
  timeline : Iter[String]?
}

///|
/// Fit one continuous recording and optionally gate its entire timeline.
/// Evidence is a separate (reference, device) pair of validation logs.
/// The caller must explicitly attest independence in the policy. Only
/// ordinary events from the training device log are assessed. Validation
/// rows never enter the fit or the output.
pub fn align_logs(
  reference : Array[Event],
  device : Array[Event],
  mode~ : CalibrationMode = Linear,
  options~ : CalibrationOptions = CalibrationOptions::default(),
  policy? : AuditPolicy,
  evidence? : (Array[Event], Array[Event]),
) -> LogAlignment raise ClockError {
  align_recording(reference, device, mode, options, policy, evidence, false)
}

///|
/// Align unnumbered edges while treating their generated IDs as local to this match.
pub fn EdgeMatch::align(
  self : EdgeMatch,
  mode~ : CalibrationMode = Linear,
  options~ : CalibrationOptions = CalibrationOptions::default(),
  policy? : AuditPolicy,
  evidence? : (Array[Event], Array[Event]),
) -> LogAlignment raise ClockError {
  align_recording(
    self.reference,
    self.device,
    mode,
    options,
    policy,
    evidence,
    true,
  )
}

///|
fn align_recording(
  reference : Array[Event],
  device : Array[Event],
  mode : CalibrationMode,
  options : CalibrationOptions,
  policy : AuditPolicy?,
  evidence : (Array[Event], Array[Event])?,
  generated : Bool,
) -> LogAlignment raise ClockError {
  guard policy is Some(_) || evidence is None else {
    raise InvalidInput(
      "evidence", "Validation evidence requires an audit policy",
    )
  }
  let calibration = calibrate_configured(reference, device, mode, options)
  let audit = if policy is Some(gate) {
    let (r, d) = evidence.unwrap_or(([], []))
    Some(
      assess_recording(
        calibration.model,
        r,
        d,
        device,
        gate,
        training=(reference, device),
        reported_training_breaks=calibration.continuity.breaks,
        require_training=false,
        generated~,
      ).report,
    )
  } else {
    None
  }
  let timeline = match audit {
    None | Some({ status: Passed, .. }) =>
      Some(timeline_chunks(reference, device, calibration.model))
    _ => None
  }
  { calibration, audit, timeline, }
}
