///|
test "offset baseline keeps small holdout errors across different clock origins" {
  for epoch in [-1.7e9, 1.7e9, -1.0e18, 1.0e18] {
    let wide = epoch.abs() > 1.0e10
    let step = if wide { 256.0 } else { 1.0 }
    let changed = if wide { 1.0 } else { 1.0e-8 }
    let (near, far) = audit_logs(
      10,
      i => i.to_double() * step + (if i % 5 == 2 { changed } else { 0.0 }),
      i => epoch + i.to_double() * step,
    )
    let expected = (near[2].time_s - 2.0 * step) * 1000.0
    for (r, d) in [(near, far), (far, near)] {
      let fold = verify(r, d).interleaved
      assert_eq(fold.offset_only.unwrap().max_ms, expected)
      assert_eq(fold.offset_only.unwrap().median_ms, expected)
    }
  }
}

///|
test "offset baseline ranks sub-tick differences and averages both middle offsets" {
  // Each high part of the offset rounds to the same large number.
  // Training offsets (in order) relative to it are 5, -8, 9, 3, -1, 11, 0, 2.
  // Their median is 2.5. The two held-out errors are 0.5 s and 3.5 s.
  let bias = [5.0, -8.0, 2.0, 9.0, 3.0, -1.0, 11.0, 6.0, 0.0, 2.0]
  for epoch in [1.0e18, -1.0e18] {
    let (near, far) = audit_logs(10, i => 256.0 * i.to_double() + bias[i], i => {
      epoch + 256.0 * i.to_double()
    })
    for (r, d) in [(near, far), (far, near)] {
      let score = verify(r, d).interleaved.offset_only.unwrap()
      assert_eq(score.median_ms, 2000.0)
      assert_eq(score.max_ms, 3500.0)
      assert_eq(score.p95_ms, 3500.0)
    }
  }
}

///|
test "offset baseline subtracts before rounding two over-range offsets" {
  let (r, d) = audit_logs(10, i => 1.0e308 + i.to_double() * 1.0e293, i => {
    -1.0e308 + i.to_double() * 1.0e293
  })
  assert_eq(verify(r, d).interleaved.offset_only.unwrap().max_ms, 0.0)
}

///|
test "offset baseline rounds the even error median only once" {
  let zero : Pair = { id: "0", device_s: 0.0, reference_s: 0.0, }
  let errors = offset_errors([zero, zero, zero], [
    { ..zero, reference_s: 0.0001, },
    { ..zero, reference_s: 0.0002, },
  ])
  assert_eq(errors.median_ms, 0.15)
}
