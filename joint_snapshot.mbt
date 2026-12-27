///|
/// An owned snapshot of the marks, policy and joint calibration outcome for
/// one recording. No event IDs or per-batch results are retained. The same
/// snapshot accepts both in-memory and chunked event batches.
/// Kept as a public struct with private fields for source compatibility.
#warnings("-pub_struct_all_private")
pub struct SyncSnapshot {
  priv clocks : Map[String, String]
  priv header : JointReport
  priv fit : JointFit?
}

///|
/// Prepare up to 2,048 marks on 32 devices once. Invalid inputs raise a
/// ClockError. Resets, contradictions and disconnected clocks instead
/// produce a diagnostic snapshot: each valid batch returns Insufficient.
pub fn SyncPolicy::fit(
  self : SyncPolicy,
  marks : ArrayView[ClockMark],
) -> SyncSnapshot raise ClockError {
  self.prepare(marks, large=true)
}

///|
/// Prepare the same snapshot from clock,pulse_id,device_time_s CSV.
pub fn SyncPolicy::fit_csv(
  self : SyncPolicy,
  marks_csv : String,
) -> SyncSnapshot raise ClockError {
  self.prepare_csv(marks_csv, large=true)
}

///|
/// Align an independent batch of 1..1,000,000 events. Each batch validates
/// its own IDs and clocks and is sorted by aligned time then event ID.
pub fn SyncSnapshot::align(
  self : SyncSnapshot,
  events : ArrayView[ClockEvent],
) -> JointReport raise ClockError {
  self.collect_array(events, large=true).isolated()
}

///|
/// Align one independent id,clock,device_time_s CSV stream. None ends the
/// batch. Invalid rows or producer errors discard only this batch.
pub fn SyncSnapshot::align_chunks(
  self : SyncSnapshot,
  next : () -> String? raise ClockError,
) -> JointReport raise ClockError {
  self.collect_csv(next, large=true).isolated()
}

///|
// The four public arrays have immutable elements. Copy each array, even
// when empty, so clients cannot modify the diagnostic template. The event
// view already belongs to the current batch. One-shot calls need no copies.
fn JointReport::isolated(self : JointReport) -> JointReport {
  {
    ..self,
    devices: self.devices.copy(),
    faults: self.faults.copy(),
    conflict: self.conflict.copy(),
    repair_candidates: self.repair_candidates.copy(),
  }
}
