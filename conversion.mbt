///|
// An affine conversion is monotone in x, but cancellation against the
// output origin can erase *all* the significant digits near zero. Replay
// that interval as a rational. The fixed switch interval is in OUTPUT
// coordinates: clipping to it prevents a reversal at either handoff.
// With extreme origins even the subtraction can overflow. In that case
// evaluate the whole branch exactly, independent of the queried x.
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
  let result = y0 + scaled + correction
  let scale = y0.abs().max(correction.abs())
  let boundary = scale / 64.0
  let extreme = x0.abs().max(scale) >= 1.0e290 ||
    (scale > 0.0 && scale < 1.0e-290)
  if !extreme && result.abs() > boundary {
    return result
  }
  let bits = clock_precision(x)
    .max(clock_precision(x0))
    .max(clock_precision(y0))
    .max(clock_precision(rate))
    .max(clock_precision(correction))
  let delta = ticks(x, bits) - ticks(x0, bits)
  let offset = ticks(y0, bits) + ticks(correction, bits)
  let k = ticks(rate, bits)
  let exact = if inverse {
    nearest_ratio((delta << bits) + offset * k, k << bits)
  } else {
    nearest_ratio((offset << bits) + delta * k, 1N << (bits * 2))
  }
  if extreme {
    exact
  } else {
    exact.clamp(min=-boundary, max=boundary)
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
  // Anchor at the end nearer zero so the two terms add with the same
  // sign. A segment crossing zero cannot do this. Extreme scale ratios
  // can also underflow the interpolation fraction before multiplication.
  let span = end_y - start_y
  if start_y > 0.0 && start_y * 1.0e290 >= span {
    let fraction = (x - start_x) / (end_x - start_x)
    return (start_y + fraction * span).min(end_y)
  }
  if end_y < 0.0 && -end_y * 1.0e290 >= span {
    let fraction = (end_x - x) / (end_x - start_x)
    return (end_y - fraction * span).max(start_y)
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
