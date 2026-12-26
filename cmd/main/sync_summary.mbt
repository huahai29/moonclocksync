///|
// Avoid materializing the million-row JSON tree. Preserve structural
// diagnostics and show the worst estimate, even when export is blocked.
fn sync_summary(r : @clock.JointReport) -> Json {
  let mut failed = 0
  let mut worst : @clock.JointEvent? = None
  for e in r.events {
    if e.status != Passed {
      failed += 1
    }
    if worst is Some(w) && w.worst_error_ms >= e.worst_error_ms {
      continue
    }
    worst = Some(e)
  }
  {
    "reference": Json(r.reference),
    "max_rate_ppm": Json(r.max_rate_ppm),
    "max_error_ms": Json(r.max_error_ms),
    "anchor_error_ms": Json(r.anchor_error_ms),
    "status": Json(r.status),
    "reason": Json(r.reason),
    "devices": Json(r.devices),
    "faults": Json(r.faults),
    "conflict": Json(r.conflict),
    "repair_candidates": Json(r.repair_candidates),
    "aligned_count": Json(r.events.length()),
    "insufficient_count": Json(failed),
    "worst_event": match worst {
      Some(row) => Json(row)
      None => Json::null()
    },
  }
}
