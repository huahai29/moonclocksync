///|
test "saved affine conversions preserve small times and recover finite cross-epoch values" {
  for epoch in [1700000000.0, 1.0e18, -1.0e18] {
    for rate in [0.5, 1.0, 2.0] {
      let m = read_clock_model({
        "device_origin_s": Json(epoch),
        "reference_origin_s": Json(epoch * rate),
        "rate": Json(rate),
      })
      for t in [-1.0, -1.0e-8, 0.0, 1.0e-8, 1.0] {
        assert_eq(m.apply(t), t * rate)
        assert_eq(m.invert(t * rate), t)
      }
    }
  }
  let m = read_clock_model({
    "device_origin_s": -1.0e308,
    "reference_origin_s": -5.0e307,
    "rate": 0.5,
  })
  assert_eq(m.apply(1.0e308), 5.0e307)
  assert_eq(m.invert(5.0e307), 1.0e308)
}

///|
test "knot correction survives cancellation and supports both exterior branches" {
  let m = read_clock_model({
    "device_origin_s": 0,
    "reference_origin_s": 1.0e18,
    "rate": 2,
    "correction_knots": [
      { "device_time_s": 1, "correction_s": -1.0e18 },
      { "device_time_s": 3, "correction_s": -1.0e18 },
    ],
  })
  for t in [-1.0, 0.0, 1.0, 1.5, 3.0, 4.0] {
    assert_eq(m.apply(t), t * 2)
    assert_eq(m.invert(t * 2), t)
  }
}

///|
test "interpolation avoids cancellation across zero and underflow at a zero endpoint" {
  let m = read_clock_model({
    "device_origin_s": 0,
    "reference_origin_s": 0,
    "rate": 2,
    "correction_knots": [
      { "device_time_s": -1.0e18, "correction_s": 0 },
      { "device_time_s": 1.0e18, "correction_s": 0 },
    ],
  })
  assert_eq(m.apply(1), 2)
  assert_eq(m.invert(2), 1)
  let wide = read_clock_model({
    "device_origin_s": 0,
    "reference_origin_s": 0,
    "rate": 2,
    "correction_knots": [
      { "device_time_s": 0, "correction_s": 0 },
      { "device_time_s": 1.0e300, "correction_s": 0 },
    ],
  })
  assert_eq(wide.apply(1.0e-100), 2.0e-100)
  assert_eq(wide.invert(2.0e-100), 1.0e-100)
}

///|
test "adjacent double conversion stays nondecreasing on both sides of each fallback boundary" {
  for origin in [1700000000.0, -1700000000.0] {
    for rate in [0.625, 0.99995, 1.00002, 1.125] {
      let m = read_clock_model({
        "device_origin_s": Json(origin),
        "reference_origin_s": Json(origin),
        "rate": Json(rate),
      })
      for sign in [-1.0, 1.0] {
        let target = sign * origin.abs() / 64.0
        let mut x = origin + (target - origin) / rate
        let mut y = origin + (target - origin) * rate
        for _ in 0..<256 {
          x = adjacent_float(x, false)
          y = adjacent_float(y, false)
        }
        for _ in 0..<512 {
          let next_x = adjacent_float(x, true)
          let next_y = adjacent_float(y, true)
          assert_true(m.apply(x) <= m.apply(next_x))
          assert_true(m.invert(y) <= m.invert(next_y))
          x = next_x
          y = next_y
        }
      }
    }
  }
}

///|
test "negative segments stay accurate and monotone at adjacent knots" {
  let m = read_clock_model({
    "device_origin_s": 0,
    "reference_origin_s": 0,
    "rate": 2,
    "correction_knots": [
      { "device_time_s": -1.0e18, "correction_s": 0 },
      { "device_time_s": -1.0, "correction_s": 0 },
      { "device_time_s": 1.0, "correction_s": 0 },
      { "device_time_s": 1.0e18, "correction_s": 0 },
    ],
  })
  assert_eq(m.apply(-2.0), -4.0)
  assert_eq(m.invert(-4.0), -2.0)
  for t in [-1.0e18, -1.0, 0.0, 1.0, 1.0e18] {
    let left = adjacent_float(t, false)
    let right = adjacent_float(t, true)
    assert_true(m.apply(left) <= m.apply(t) && m.apply(t) <= m.apply(right))
    assert_true(
      m.invert(left * 2) <= m.invert(t * 2) &&
      m.invert(t * 2) <= m.invert(right * 2),
    )
  }
  assert_true(!m.apply(0.0 / 0.0).is_finite())
}

///|
test "coordinate transforms round exact halfway results to even" {
  let m = read_clock_model({
    "device_origin_s": 1.0e18,
    "reference_origin_s": 5.0e17,
    "rate": 0.5,
  })
  let tiny = adjacent_float(0.0, true)
  assert_eq(m.apply(tiny), 0.0)
  assert_eq(m.apply(tiny * 3), tiny * 2)
  assert_eq(m.apply(-tiny * 5), -tiny * 2)
  assert_eq(m.invert(tiny), tiny * 2)
  let off = read_clock_model({
    "device_origin_s": 1700000000,
    "reference_origin_s": 1700000002,
    "rate": 1,
  })
  let t = adjacent_float(300000000, true)
  assert_eq(off.apply(t), t + 2)
  assert_eq(off.invert(t + 2), t)
}

///|
test "plain and strict readers reject competing or malformed model wrappers" {
  let model = Json(audit_identity())
  let another : Json = {
    "device_origin_s": 0,
    "reference_origin_s": 100,
    "rate": 1,
  }
  let valid : Array[Json] = [
    model,
    { "model": model, "extra": 1 },
    { "calibration": { "model": model }, "matching": {} },
  ]
  for source in valid {
    assert_eq(read_clock_model(source).apply(10), 10.0)
    assert_eq(read_audit_source(source).model.apply(10), 10.0)
  }
  let competing : Array[Json] = [
    { "model": model, "calibration": { "model": another } },
    { "model": model, "calibration": null },
    { "model": model, "calibration": false },
    {
      "model": model,
      "device_origin_s": 0,
      "reference_origin_s": 100,
      "rate": 1,
    },
    {
      "calibration": {
        "model": model,
        "device_origin_s": 0,
        "reference_origin_s": 100,
        "rate": 1,
      },
    },
  ]
  for source in competing {
    assert_true(fails_clock_error(() => ignore(read_clock_model(source))))
    assert_true(fails_clock_error(() => ignore(read_audit_source(source))))
  }
}

///|
test "checked conversions preserve order and are identical to scalar calls on every branch" {
  let piece = read_clock_model({
    "device_origin_s": 0,
    "reference_origin_s": 0,
    "rate": 2,
    "start_rate": 4,
    "end_rate": 1,
    "correction_knots": [
      { "device_time_s": -2, "correction_s": -1 },
      { "device_time_s": 0, "correction_s": 0 },
      { "device_time_s": 3, "correction_s": 2 },
    ],
  })
  let raw = [1.0e308, 4.0, -2.0, 3.0, 1.5, 0.0, -1.0, 1.5, -4.0, 1.0e308]
  for
    model in [
      piece,
      audit_identity(),
      {
        ..audit_identity(),
        device_origin_s: 1.0e18,
        reference_origin_s: 5.0e17,
        rate: 0.5,
      },
    ] {
    let data = raw[1:9]
    let values = model.apply_many(data)
    let back = model.invert_many(values[:])
    for i, t in data.iter2() {
      assert_eq(values[i], model.apply(t))
      assert_eq(back[i], model.invert(values[i]))
      assert_eq(back[i], t)
    }
    assert_true(model.apply_many([]).is_empty())
    assert_true(model.invert_many([]).is_empty())
  }
}

///|
test "invalid models, nonfinite times and overflows fail before returning a batch" {
  let clock = audit_identity()
  let broken = { ..clock, rate: 0.0, }
  assert_true(fails_clock_error(() => ignore(broken.apply_many([]))))
  assert_true(fails_clock_error(() => ignore(broken.invert_many([]))))
  for bad in [0.0 / 0.0, 1.0 / 0.0, -1.0 / 0.0] {
    assert_true(fails_clock_error(() => ignore(clock.apply_many([0, bad]))))
    assert_true(fails_clock_error(() => ignore(clock.invert_many([0, bad]))))
  }
  let fast = { ..clock, rate: 2.0, }
  let slow = { ..clock, rate: 0.5, }
  assert_true(fails_clock_error(() => ignore(fast.apply_many([0, 1.0e308]))))
  assert_true(fails_clock_error(() => ignore(slow.invert_many([0, -1.0e308]))))
}
