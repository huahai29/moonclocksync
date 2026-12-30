///|
fn align(
  reference : Array[@clock.Event],
  device : Array[@clock.Event],
  output : String,
  options : CommandOptions,
  matching? : (@clock.EdgeMatch, Json),
) -> Json raise @clock.ClockError {
  let evidence = match options.evidence {
    Some(_) => Some(load_evidence(options))
    None => None
  }
  let result = if matching is Some((matched, _)) {
    matched.align(
      mode=options.mode,
      options=options.calibration(),
      policy?=options.strict,
      evidence?,
    )
  } else {
    @clock.align_logs(
      reference,
      device,
      mode=options.mode,
      options=options.calibration(),
      policy?=options.strict,
      evidence?,
    )
  }
  let fitted = result.calibration
  let report : Json = match matching {
    Some((_, info)) => { "matching": info, "calibration": Json(fitted) }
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
  if report is Object(fields) {
    fields.set("pulse_id_source", "generated")
  }
  if options.edge.max_rate_ppm is Some(_) && report is Object(fields) {
    fields.set("additional_phase_alternatives", Json(extra))
  }
  (matched, report)
}
