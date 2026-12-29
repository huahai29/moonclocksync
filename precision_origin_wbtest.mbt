///|
test "strict zero budget survives translations between clocks with different epoch resolution" {
  let step = 1.0 + 1.0 / 4194304.0
  let policy = {
    ..AuditPolicy::new(0.0, independent=true),
    max_rate_ppm: Some(0.0),
  }
  for sign in [-1.0, 1.0] {
    let epoch = sign * 1700000000.0
    for n in [4, 5, 8] {
      let xs = Array::makei(n, i => i.to_double() * step)
      let ys = xs.map(x => epoch + x)
      let extra = [11.0 * step, 13.0 * step, 15.0 * step]
      let later = extra.map(x => epoch + x)
      for reverse in [false, true] {
        let (d, r, ed, er) = if reverse {
          (ys, xs, later, extra)
        } else {
          (xs, ys, extra, later)
        }
        let fit = align_logs(
          audit_points(r),
          audit_points(d),
          policy~,
          evidence=(audit_points(er, prefix="q"), audit_points(ed, prefix="q")),
        )
        assert_eq(fit.audit.unwrap().status, Passed)
        assert_true(fit.timeline is Some(_))
        let m = fit.calibration.model
        assert_eq(m.rate, 1.0)
        assert_eq(m.apply_many(d[:]), r)
        assert_eq(m.invert_many(er[:]), ed)
      }
    }
  }
}

///|
test "translation detection checks every exact offset after integer-moment fallback" {
  for exponent in [-600, 600] {
    let scale = @math.scalbn(1.0, exponent)
    let points = Array::makei(4, i => {
      let t = i.to_double() * (1.0 + 1.0 / 4194304.0)
      {
        id: i.to_string(),
        device_s: t * scale,
        reference_s: (1700000000.0 + t) * scale,
      }
    })
    let m = linear_fit(points)
    for p in points {
      assert_eq(m.apply(p.device_s), p.reference_s)
      assert_eq(m.invert(p.reference_s), p.device_s)
    }
  }
  // Unit slope alone does not justify dropping the mean offset of noisy data.
  let (r, d) = audit_logs(3, i => if i == 1 { 1.375 } else { i.to_double() }, i => {
    i.to_double()
  })
  let m = calibrate(r, d).model
  assert_eq(m.rate, 1.0)
  assert_eq(m.apply(10.0), 10.125)
}

///|
test "redundant translation knots preserve strict scores and both conversion directions" {
  for sign in [-1.0, 1.0] {
    for scale in [1.0, 67108864.0] {
      let a = if sign < 0.0 { -22.0 * scale } else { 0.0 }
      let b = a + 22.0 * scale
      let offset = sign * scale
      let m : ClockModel = {
        ..audit_identity(),
        reference_origin_s: offset,
        correction_knots: [
          { device_time_s: a, correction_s: 0.0, },
          { device_time_s: b, correction_s: 0.0, },
        ],
      }
      let xs = Array::makei(23, i => a + scale * i.to_double())
      let ys = xs.map(x => x + offset)
      assert_eq(m.apply_many(xs[:]), ys)
      assert_eq(m.invert_many(ys[:]), xs)
      let outcome = audit_model(
        m,
        audit_points(ys),
        audit_points(xs),
        AuditPolicy::new(0.0, independent=true),
      )
      assert_eq(outcome.status, Passed)
    }
  }
}

///|
test "interpolation distinguishes equal rounded spans and rounds a non-unit slope once" {
  assert_eq(interpolate_segment(0, -1.0e308, 1.0e308, -1.5e308, 1.5e308), 0.0)
  assert_eq(interpolate_segment(-2, -1.0e18, 0, -1.0e18, 1), -1.0)
  for n in [3, 11, 22, 51, 103] {
    let width = n.to_double()
    for i in 1..<n {
      let t = i.to_double()
      let want = (width + t * 17.0) / width
      assert_eq(interpolate_segment(t, 0, width, 1, 18), want)
      assert_eq(interpolate_segment(-t, -width, 0, -18, -1), -want)
    }
  }
}
