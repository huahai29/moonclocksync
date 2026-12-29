///|
// Error-free FastTwoSum, with the larger operand first.
fn sum_tail(a : Double, b : Double, rounded : Double) -> Double {
  if a.abs() >= b.abs() {
    b - (rounded - a)
  } else {
    a - (rounded - b)
  }
}

///|
// Dekker's split. The caller bounds both operands and their product
// so the splitter stays finite and the product tails are representable.
fn product_tail(a : Double, b : Double, rounded : Double) -> Double {
  let p = 134217729.0 * a
  let q = 134217729.0 * b
  let ah = p - (p - a)
  let bh = q - (q - b)
  let al = a - ah
  let bl = b - bh
  ah * bh - rounded + al * bh + ah * bl + al * bl
}

///|
// Preserve the low bits of every intermediate, including x - x0.
// Only return a compensated value when the entire rounding error interval
// rounds to the same Double. Otherwise replay the original ratio exactly.
// Both paths round the same affine map, so switching cannot reverse time.
fn map_clock(
  x : Double,
  x0 : Double,
  y0 : Double,
  rate : Double,
  inverse~ : Bool = false,
  correction~ : Double = 0.0,
) -> Double {
  if rate == 1.0 {
    if x0 == y0 {
      return x + correction
    }
    // With comparable same-sign origins their difference is exact
    // (Sterbenz). Avoid a large detour to the origin on every conversion.
    if correction == 0.0 &&
      (x0 < 0.0) == (y0 < 0.0) &&
      x0.abs().min(y0.abs()) * 2.0 >= x0.abs().max(y0.abs()) {
      return x + (y0 - x0)
    }
  }
  let dx = x - x0
  let scaled = if inverse { dx / rate } else { dx * rate }
  let base = y0 + scaled
  let result = base + correction
  if result.is_finite() &&
    dx.abs() >= 1.0e-140 &&
    dx.abs() <= 1.0e140 &&
    rate >= 1.0e-140 &&
    rate <= 1.0e140 {
    let delta_tail = sum_tail(x, -x0, dx)
    let scaling_tail = if inverse {
      let product = scaled * rate
      (dx - product - product_tail(scaled, rate, product) + delta_tail) / rate
    } else {
      product_tail(dx, rate, scaled) + delta_tail * rate
    }
    let tail = scaling_tail +
      sum_tail(y0, scaled, base) +
      sum_tail(base, correction, result)
    // Every residual is at most a few epsilons of the largest term.
    // Allow 32 eps^2 for accumulating them and rounding the two endpoints.
    let error = scaled.abs().max(y0.abs()).max(correction.abs()) *
      (32.0 * DOUBLE_EPSILON * DOUBLE_EPSILON)
    let lo = result + (tail - error)
    let hi = result + (tail + error)
    if lo == hi {
      return lo
    }
  } else if dx == 0.0 {
    return y0 + correction
  }
  let bits = clock_precision(x)
    .max(clock_precision(x0))
    .max(clock_precision(y0))
    .max(clock_precision(rate))
    .max(clock_precision(correction))
  let delta = ticks(x, bits) - ticks(x0, bits)
  let offset = ticks(y0, bits) + ticks(correction, bits)
  let k = ticks(rate, bits)
  if inverse {
    nearest_ratio((delta << bits) + offset * k, k << bits)
  } else {
    nearest_ratio((offset << bits) + delta * k, 1N << (bits * 2))
  }
}

///|
/// Map one device time. Use apply_many for checked conversion of external data.
pub fn ClockModel::apply(self : ClockModel, time_s : Double) -> Double {
  if !time_s.is_finite() {
    return time_s
  }
  let knots = self.correction_knots
  if knots.is_empty() {
    return map_clock(
      time_s,
      self.device_origin_s,
      self.reference_origin_s,
      self.rate,
    )
  }
  let first = knots[0]
  let last = knots[knots.length() - 1]
  if time_s <= first.device_time_s {
    return map_clock(
      time_s,
      first.device_time_s,
      knot_image(self, first),
      self.start_rate.unwrap_or(self.rate),
    )
  }
  if time_s >= last.device_time_s {
    return map_clock(
      time_s,
      last.device_time_s,
      knot_image(self, last),
      self.end_rate.unwrap_or(self.rate),
    )
  }
  interpolate_time(self, time_s)
}

///|
fn interpolate_segment(
  x : Double,
  start_x : Double,
  end_x : Double,
  start_y : Double,
  end_y : Double,
) -> Double {
  if x == end_x {
    return end_y
  }
  if start_x == start_y && end_x == end_y {
    return x
  }
  // Equal rounded spans can hide distinct slopes. Check their tails
  // before dispatching an exact translation to the affine fast path.
  let width = end_x - start_x
  let height = end_y - start_y
  let width_tail = sum_tail(end_x, -start_x, width)
  let height_tail = sum_tail(end_y, -start_y, height)
  if width.is_finite() && width == height && width_tail == height_tail {
    return map_clock(x, start_x, start_y, 1.0)
  }
  // Compensate both differences, the product and the division. These
  // bounds keep the product in [1e-160, 1e160] and its quotient normal.
  let dx = x - start_x
  if dx >= 1.0e-80 && width <= 1.0e80 && height >= 1.0e-80 && height <= 1.0e80 {
    let product = dx * height
    let dy = product / width
    let back = dy * width
    let result = start_y + dy
    let numerator_tail = product_tail(dx, height, product) +
      sum_tail(x, -start_x, dx) * height +
      dx * height_tail
    let remainder = product -
      back +
      numerator_tail -
      product_tail(dy, width, back) -
      dy * width_tail
    let tail = remainder / width + sum_tail(start_y, dy, result)
    // The omitted products of tails and the rounding of first-order
    // corrections are O(eps^2). Replay exactly near rounding boundaries.
    let error = dy.max(start_y.abs()) *
      (128.0 * DOUBLE_EPSILON * DOUBLE_EPSILON)
    let lo = result + (tail - error)
    let hi = result + (tail + error)
    if lo == hi {
      return lo
    }
  }
  let bits = clock_precision(x)
    .max(clock_precision(start_x))
    .max(clock_precision(end_x))
    .max(clock_precision(start_y))
    .max(clock_precision(end_y))
  let x0 = ticks(start_x, bits)
  let length = ticks(end_x, bits) - x0
  let t = ticks(x, bits) - x0
  nearest_ratio(
    (length - t) * ticks(start_y, bits) + t * ticks(end_y, bits),
    length << bits,
  )
}

///|
fn knot_image(model : ClockModel, knot : CorrectionKnot) -> Double {
  map_clock(
    knot.device_time_s,
    model.device_origin_s,
    model.reference_origin_s,
    model.rate,
    correction=knot.correction_s,
  )
}

///|
fn knot_rate(
  model : ClockModel,
  left : CorrectionKnot,
  right : CorrectionKnot,
) -> Double {
  (knot_image(model, right) - knot_image(model, left)) /
  (right.device_time_s - left.device_time_s)
}

///|
/// Map a batch in input order after checking the model once. Reject the
/// whole batch on a non-finite argument or result. Empty views are valid.
pub fn ClockModel::apply_many(
  self : ClockModel,
  times : ArrayView[Double],
) -> Array[Double] raise ClockError {
  validate_model(self)
  Array::makei(times.length(), i => {
    let time = times[i]
    guard time.is_finite() else {
      raise InvalidInput("device_time_s", "Nonfinite time at index \{i}")
    }
    let aligned = self.apply(time)
    guard aligned.is_finite() else {
      raise CalibrationError("Clock conversion overflowed at index \{i}")
    }
    aligned
  })
}

///|
/// Invert a batch, including unordered samples. Validate all knots once,
/// then binary-search by corrected reference time for each sample.
pub fn ClockModel::invert_many(
  self : ClockModel,
  times : ArrayView[Double],
) -> Array[Double] raise ClockError {
  validate_model(self)
  Array::makei(times.length(), i => {
    let time = times[i]
    guard time.is_finite() else {
      raise InvalidInput("reference_time_s", "Nonfinite time at index \{i}")
    }
    self.invert_finite(time)
  })
}

///|
/// Map a reference time back to the device with the same knots and endpoint rates.
pub fn ClockModel::invert(
  self : ClockModel,
  reference_time_s : Double,
) -> Double raise ClockError {
  guard reference_time_s.is_finite() else {
    raise InvalidInput("reference_time_s", "Expected a finite number")
  }
  validate_model(self)
  self.invert_finite(reference_time_s)
}

///|
// Both callers have validated the model and timestamp.
fn ClockModel::invert_finite(
  self : ClockModel,
  reference_time_s : Double,
) -> Double raise ClockError {
  let knots = self.correction_knots
  let inverse = if knots.is_empty() {
    map_clock(
      reference_time_s,
      self.reference_origin_s,
      self.device_origin_s,
      self.rate,
      inverse=true,
    )
  } else {
    let first = knots[0]
    let last = knots[knots.length() - 1]
    if reference_time_s <= knot_image(self, first) {
      map_clock(
        reference_time_s,
        knot_image(self, first),
        first.device_time_s,
        self.start_rate.unwrap_or(self.rate),
        inverse=true,
      )
    } else if reference_time_s >= knot_image(self, last) {
      map_clock(
        reference_time_s,
        knot_image(self, last),
        last.device_time_s,
        self.end_rate.unwrap_or(self.rate),
        inverse=true,
      )
    } else {
      let mut lo = 0
      let mut hi = knots.length() - 1
      while hi - lo > 1 {
        let mid = lo + (hi - lo) / 2
        if reference_time_s <= knot_image(self, knots[mid]) {
          hi = mid
        } else {
          lo = mid
        }
      }
      interpolate_segment(
        reference_time_s,
        knot_image(self, knots[lo]),
        knot_image(self, knots[hi]),
        knots[lo].device_time_s,
        knots[hi].device_time_s,
      )
    }
  }
  guard inverse.is_finite() else {
    raise CalibrationError("Inverse clock conversion produced a nonfinite time")
  }
  inverse
}
