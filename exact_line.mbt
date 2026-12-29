///|
// An observation is exact only when the unrounded affine expression
// equals the stored reference time. Comparing apply(x) with y would
// also accept points up to half a reference tick off the line.
fn exact_affine_point(origin : Pair, point : Pair, rate : Double) -> Bool {
  if rate == 1.0 {
    return compare_offsets(origin, point) == 0
  }
  let dx = point.device_s - origin.device_s
  let dy = point.reference_s - origin.reference_s
  if dx == 0.0 {
    return dy == 0.0
  }
  // The same safe split range as map_clock. When both differences
  // are exact, the product and its tail suffice even for long logs.
  if dx.abs() >= 1.0e-140 &&
    dx.abs() <= 1.0e140 &&
    rate >= 1.0e-140 &&
    rate <= 1.0e140 &&
    dy.is_finite() &&
    sum_tail(point.device_s, -origin.device_s, dx) == 0.0 &&
    sum_tail(point.reference_s, -origin.reference_s, dy) == 0.0 {
    return dx * rate == dy && product_tail(dx, rate, dy) == 0.0
  }
  let bits = pair_precision(origin).max(pair_precision(point))
  let k = clock_precision(rate)
  let x = ticks(point.device_s, bits) - ticks(origin.device_s, bits)
  let y = ticks(point.reference_s, bits) - ticks(origin.reference_s, bits)
  y << k == x * ticks(rate, k)
}

///|
// A centroid can lie between two ticks, even on a noiseless line. An
// endpoint slope is only a proposal. Preserve the OLS fit unless every
// observation agrees with the proposed line in exact arithmetic.
fn preserve_exact_line(
  pairs : Array[Pair],
  center : Pair,
  fitted_rate : Double,
) -> (Double, Double, Double) {
  let a = pairs[0]
  let b = pairs[pairs.length() - 1]
  let dx = b.device_s - a.device_s
  let dy = b.reference_s - a.reference_s
  let rate = if dx <= 0.0 || dy <= 0.0 {
    fitted_rate
  } else if dx.is_finite() &&
    dy.is_finite() &&
    sum_tail(b.device_s, -a.device_s, dx) == 0.0 &&
    sum_tail(b.reference_s, -a.reference_s, dy) == 0.0 {
    dy / dx
  } else {
    let bits = pair_precision(a).max(pair_precision(b))
    nearest_ratio(
      ticks(b.reference_s, bits) - ticks(a.reference_s, bits),
      ticks(b.device_s, bits) - ticks(a.device_s, bits),
    )
  }
  if rate > 0.0 &&
    rate.is_finite() &&
    (rate != fitted_rate || !exact_affine_point(a, center, rate)) &&
    exact_affine_point(a, b, rate) &&
    pairs.iter().all(p => exact_affine_point(a, p, rate)) {
    let anchor = pairs[pairs.length() / 2]
    (anchor.device_s, anchor.reference_s, rate)
  } else {
    (center.device_s, center.reference_s, fitted_rate)
  }
}
