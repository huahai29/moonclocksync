///|
// A finite binary64 value x is an integer divided by 2^precision(x).
// No decimal re-parsing or fixed grid: subnormals and large epochs work too.
fn clock_precision(x : Double) -> Int32 {
  if x == 0.0 {
    return 0
  }
  let exp = (x.abs().reinterpret_as_uint64() >> 52).to_int().max(1)
  (1075 - exp).max(0)
}

///|
fn ticks(x : Double, bits : Int32) -> @bigint.BigInt {
  if x == 0.0 {
    return 0N
  }
  let raw = x.abs().reinterpret_as_uint64()
  let exponent = (raw >> 52).to_int()
  let fraction = raw & 0x000fffffffffffffUL
  let significand = if exponent == 0 {
    fraction
  } else {
    fraction | 0x0010000000000000UL
  }
  let value = @bigint.BigInt::from_uint64(significand) <<
    (bits + exponent.max(1) - 1075)
  if x < 0.0 {
    -value
  } else {
    value
  }
}

///|
// Coordinates in seconds and rates in ppm use a shared 2^bits denominator.
// Differences times rates are microseconds over 2^(2*bits). This makes the
// closed-bound comparisons independent of the reporting precision of Double.
priv struct ClockUnits {
  bits : Int32
  ppm : @bigint.BigInt
  jitter : @bigint.BigInt
  limit : @bigint.BigInt
}

///|
fn ClockUnits::new(
  precision : Int32,
  ppm : Double,
  noise_ms : Double,
  limit_ms : Double,
) -> ClockUnits {
  let bits = precision
    .max(clock_precision(ppm))
    .max(clock_precision(noise_ms))
    .max(clock_precision(limit_ms))
  {
    bits,
    ppm: ticks(ppm, bits),
    jitter: (ticks(noise_ms, bits) * 1000N) << bits,
    limit: (ticks(limit_ms, bits) * 1000N) << bits,
  }
}

///|
fn ClockUnits::micros(self : ClockUnits, t : Double) -> @bigint.BigInt {
  (ticks(t, self.bits) * 1000000N) << self.bits
}

///|
fn ClockUnits::spread(
  self : ClockUnits,
  a : Double,
  b : Double,
) -> @bigint.BigInt {
  (ticks(a, self.bits) - ticks(b, self.bits)).abs() * self.ppm
}

///|
// Directed rounding of a nonnegative rational. Determine the exponent by
// integer comparison, then divide at the actual ULP (including subnormals).
fn clock_ratio(
  num : @bigint.BigInt,
  den : @bigint.BigInt,
  upper~ : Bool = false,
) -> Double raise ClockError {
  if num == 0N {
    return 0.0
  }
  let exp = num.bit_length() - den.bit_length()
  let below = num << (-exp).max(0) < den << exp.max(0)
  let shift = (exp - (if below { 53 } else { 52 })).max(-1074)
  let a = num << (-shift).max(0)
  let b = den << shift.max(0)
  let q = a / b
  let n = if upper && q * b < a { q + 1N } else { q }
  let value = @math.scalbn(n.to_double(), shift)
  guard value.is_finite() else {
    raise CalibrationError(
      "Clock bound cannot be represented as a finite number",
    )
  }
  value
}

///|
fn ClockUnits::display(
  self : ClockUnits,
  value : @bigint.BigInt,
  divisor : Int32,
  upper~ : Bool,
) -> Double raise ClockError {
  let denominator = @bigint.BigInt::from_int(divisor) << (2 * self.bits)
  if value < 0N {
    -clock_ratio(-value, denominator, upper=!upper)
  } else {
    clock_ratio(value, denominator, upper~)
  }
}

///|
priv struct OffsetBand {
  lower : @bigint.BigInt
  upper : @bigint.BigInt
}

///|
fn OffsetBand::expand(self : OffsetBand, spread : @bigint.BigInt) -> OffsetBand {
  { lower: self.lower - spread, upper: self.upper + spread, }
}

///|
fn OffsetBand::intersect(self : OffsetBand, other : OffsetBand) -> OffsetBand {
  {
    lower: if self.lower > other.lower {
      self.lower
    } else {
      other.lower
    },
    upper: if self.upper < other.upper {
      self.upper
    } else {
      other.upper
    },
  }
}

///|
fn ClockUnits::observed(
  self : ClockUnits,
  d : Double,
  r : Double,
) -> OffsetBand {
  let offset = self.micros(r) - self.micros(d)
  { lower: offset - self.jitter, upper: offset + self.jitter, }
}

///|
// Rounding is monotone, so only a tie with the supplied limit can change
// the decision. Compare the original binary64 coordinates exactly on ties.
fn compare_duration(a : Double, b : Double, limit : Double) -> Int32 {
  let distance = (a - b).abs()
  if distance != limit || a == 0.0 || b == 0.0 || a == b {
    return distance.compare(limit)
  }
  let bits = clock_precision(a)
    .max(clock_precision(b))
    .max(clock_precision(limit))
  (ticks(a, bits) - ticks(b, bits)).abs().compare(ticks(limit, bits))
}
