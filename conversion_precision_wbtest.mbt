///|
test "affine mapping preserves distinguishable neighbouring timestamps far from both origins" {
  let k = 1.00006103515625
  for scale in [1.0, 536870912.0] {
    let model = {
      ..audit_identity(),
      device_origin_s: 2147483648.0 * scale,
      reference_origin_s: 2147614720.0 * scale,
      rate: k,
    }
    for x in [67108864.0, 67108864.00000006, 67108864.00000012] {
      let t = x * scale
      assert_eq(model.apply(t), t * k)
      assert_eq(model.invert(t * k), t)
    }
  }
}

///|
test "an exact long evenly sampled line does not gain drift from summation" {
  let k = 1.00006103515625
  let points = Array::makei(16_000, i => {
    let t = i.to_double()
    { id: "", device_s: t, reference_s: k * t, }
  })
  let m = linear_fit(points)
  assert_eq(m.rate, k)
  assert_eq(m.apply(0.0), 0.0)
  assert_eq(m.apply(15999.0), 15999.0 * k)
}

///|
test "a stalled held-out clock at the training boundary stops extrapolation" {
  let normal = (i : Int32) => i.to_double() / 4096.0
  for idx in [3, 16] {
    let stalled = (i : Int32) => {
      if i == idx {
        normal(if idx == 3 { 4 } else { 15 })
      } else {
        normal(i)
      }
    }
    for ref_fault in [false, true] {
      let (r, d) = if ref_fault {
        audit_logs(20, stalled, normal)
      } else {
        audit_logs(20, normal, stalled)
      }
      let report = verify(r, d)
      if idx == 3 {
        assert_eq(report.first_fifth.tested_before_anchor_s, Some(0.0))
      } else {
        assert_eq(report.final_fifth.tested_after_anchor_s, Some(0.0))
      }
    }
  }
}

///|
test "a large MAD multiplier remains usable for small finite deviations" {
  let jitter = 1.0 / 1048576.0
  let (center, limit) = screening_cutoff([-jitter, 0.0, jitter], {
    ..CalibrationOptions::default(),
    mad_multiplier: 1.5e308,
  })
  assert_eq(center, 0.0)
  assert_eq(limit, 1.5e308 * jitter * 1.4826)
  assert_true((limit * 1000.0).is_finite())
}
