///|
/// A single-event report and exact constraint witnesses for its displayed
/// time bounds. The lower path runs from event to reference, the upper path
/// from reference to event. If calibration failed, both paths are empty.
#derive(ToJson)
pub struct SyncEvidence {
  report : JointReport
  lower_path : Array[NetworkNode]
  upper_path : Array[NetworkNode]
}

///|
pub extend SyncEvidence with ToJson::{to_json}

///|
/// Trace one observation without solving the graph again. Pulse nodes name a
/// shared latent instant. Consecutive local times on the same device express
/// a rate bound. Equal optima give one valid witness per endpoint.
pub fn SyncSnapshot::explain(
  self : SyncSnapshot,
  event : ClockEvent,
) -> SyncEvidence raise ClockError {
  let support = []
  let report = self
    .collect(emit => emit(event), large=true, support~)
    .isolated()
  guard self.fit is Some(model) else {
    return { report, lower_path: [], upper_path: [], }
  }
  let point : NetworkNode = {
    clock: Some(event.clock),
    time_s: Some(event.time_s),
    pulse_id: None,
  }
  if event.clock == report.reference {
    return { report, lower_path: [point], upper_path: [point], }
  }
  fn trace(start : Int32, parents : Array[Int32]) -> Array[NetworkNode] {
    let path = []
    // Do not duplicate the event when its instant is itself an observation.
    if model.nodes[start].time_s != point.time_s {
      path.push(point)
    }
    let mut node = start
    while node >= 0 {
      let step = model.nodes[node]
      path.push(step)
      // Every reference reading has an exact coordinate. Earlier reference
      // steps would add no information about this endpoint.
      if step.clock == Some(report.reference) {
        break
      }
      node = parents[node]
    }
    path
  }
  validate_support(support, model.nodes.length())
  let lower_path = trace(support[0], model.lower_next)
  let upper_path = trace(support[1], model.upper_prev)
  upper_path.rev_in_place()
  { report, lower_path, upper_path, }
}

///|
fn validate_support(
  support : Array[Int32],
  size : Int32,
) -> Unit raise ClockError {
  guard support.length() == 2 && support.iter().all(i => i >= 0 && i < size) else {
    raise CalibrationError("Missing clock constraint witness")
  }
}
