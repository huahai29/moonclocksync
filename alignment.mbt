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
  guard policy is Some(_) || evidence is None else {
    raise InvalidInput(
      "evidence", "Validation evidence requires an audit policy",
    )
  }
  let calibration = calibrate_configured(reference, device, mode, options)
  let audit = if policy is Some(gate) {
    let (r, d) = evidence.unwrap_or(([], []))
    Some(calibration.audit(r, d, gate, training=(reference, device)))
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
