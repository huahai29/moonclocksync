///|
fn align(
  reference : Array[@clock.Event],
  device : Array[@clock.Event],
  output : String,
  options : CommandOptions,
  matching? : Json,
) -> Json raise @clock.ClockError {
  let evidence = match options.evidence {
    Some(_) => Some(load_evidence(options))
    None => None
  }
  let result = @clock.align_logs(
    reference,
    device,
    mode=options.mode,
    options=options.calibration(),
    policy?=options.strict,
    evidence?,
  )
  let fitted = result.calibration
  let report : Json = match matching {
    Some(info) => { "matching": info, "calibration": Json(fitted) }
    None => Json(fitted)
  }
  if result.audit is Some(audit) {
    if report is Object(fields) {
      fields.set("audit", Json(audit))
    }
    ignore(gate_passed(audit.status))
  }
  match result.timeline {
    Some(csv) => publish_csv(output, csv, options, report)
    None => report
  }
}

///|
fn match_edge_files(
  reference : String,
  device : String,
  anchors : String,
  tolerance : Double,
  options : CommandOptions,
) -> (@clock.EdgeMatch, Json) raise @clock.ClockError {
  let (matched, extra) = @clock.match_edges_with_phase_checks(
    load_edges(reference),
    load_edges(device),
    load_anchors(anchors),
    tolerance,
    options.edge,
  )
  let report = Json(matched.report)
  if options.edge.max_rate_ppm is Some(_) && report is Object(fields) {
    fields.set("additional_phase_alternatives", Json(extra))
  }
  (matched, report)
}
