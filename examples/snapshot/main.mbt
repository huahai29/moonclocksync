///|
fn example() -> Json raise {
  let policy = @clock.SyncPolicy::new(
    "PLC",
    max_rate_ppm=50,
    max_error_ms=1,
    anchor_error_ms=0.05,
  )
  let snapshot = policy.fit_csv(
    "clock,pulse_id,device_time_s\nPLC,p,100\nDAQ,p,0\nDAQ,q,2\nCamera,q,50\n",
  )
  let frame : @clock.ClockEvent = { id: "frame", clock: "Camera", time_s: 55, }
  let near = snapshot.align([frame])
  assert_eq(near.status, Passed)
  assert_eq(near.events[0].aligned_time_s, 107)
  assert_eq(near.events[0].worst_error_ms, 0.55)
  let evidence = snapshot.explain(frame)
  assert_eq(Json(evidence.report), Json(near))
  let mut chunk = Some("id,clock,device_time_s\nframe,Camera,75\n")
  let far = snapshot.align_chunks(() => {
    let part = chunk
    chunk = None
    part
  })
  assert_eq(far.status, Insufficient)
  assert_eq(far.events[0].worst_error_ms, 1.55)
  assert_eq(Json(snapshot.align([frame])), Json(near))
  {
    "version": Json(@clock.version()),
    "lower_path": Json(evidence.lower_path),
    "upper_path": Json(evidence.upper_path),
    "near": Json(near.events[0]),
    "far": Json(far.events[0]),
  }
}

///|
fn main {
  println(example().stringify()) catch {
    e => abort("Snapshot example failed: \{e}")
  }
}
