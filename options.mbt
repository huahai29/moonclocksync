///|
#derive(ToJson)
pub(all) struct CalibrationOptions {
  mad_multiplier : Double
  outlier_floor_ms : Double
  window_count : Int32?
  min_window_pulses : Int32
  long_gap_multiplier : Double
  auto_min_p95_ratio : Double
  auto_min_p95_ms : Double
  local_end_rates : Bool
}

///|
pub fn CalibrationOptions::default() -> CalibrationOptions {
  {
    mad_multiplier: 6.0,
    outlier_floor_ms: 1.0,
    window_count: None,
    min_window_pulses: 8,
    long_gap_multiplier: 5.0,
    auto_min_p95_ratio: 0.1,
    auto_min_p95_ms: 0.001,
    local_end_rates: false,
  }
}

///|
fn CalibrationOptions::validate(
  self : CalibrationOptions,
) -> Unit raise ClockError {
  guard self.mad_multiplier.is_finite() && self.mad_multiplier > 0.0 else {
    raise InvalidInput(
      "mad_multiplier", "Expected a finite positive multiplier",
    )
  }
  guard self.outlier_floor_ms.is_finite() &&
    self.outlier_floor_ms / 1_000.0 > 0.0 else {
    raise InvalidInput(
      "outlier_floor_ms", "Expected a finite positive threshold",
    )
  }
  guard self.min_window_pulses >= 2 && self.min_window_pulses <= 100_000 else {
    raise InvalidInput(
      "min_window_pulses", "Expected an integer between 2 and 100000",
    )
  }
  if self.window_count is Some(count) {
    guard count >= 3 && count <= 96 else {
      raise InvalidInput("window_count", "Expected an integer between 3 and 96")
    }
  }
  guard self.long_gap_multiplier.is_finite() && self.long_gap_multiplier >= 1.0 else {
    raise InvalidInput(
      "long_gap_multiplier", "Expected a finite multiplier of at least 1",
    )
  }
  guard self.auto_min_p95_ratio >= 0.0 && self.auto_min_p95_ratio <= 1.0 else {
    raise InvalidInput(
      "auto_min_p95_ratio", "Expected a fraction between 0 and 1",
    )
  }
  guard self.auto_min_p95_ms.is_finite() && self.auto_min_p95_ms >= 0.0 else {
    raise InvalidInput(
      "auto_min_p95_ms", "Expected a finite nonnegative threshold",
    )
  }
}

///|
fn numeric_json(value : Json, field : String) -> Double raise ClockError {
  guard value is Number(number, ..) && number.is_finite() else {
    raise InvalidInput(field, "Expected a finite JSON number")
  }
  if value is Number(_, repr=Some(text)) {
    guard text.length() <= MAX_NUMBER_UNITS else {
      raise InvalidInput(
        field,
        "JSON number exceeds \{MAX_NUMBER_UNITS} characters",
      )
    }
    if number == 0.0 && nonzero_mantissa(text[:]) {
      raise InvalidInput(field, "Nonzero JSON number underflowed to zero")
    }
  }
  number
}

///|
fn option_number(
  fields : Map[String, Json],
  field : String,
  fallback : Double,
) -> Double raise ClockError {
  match fields.get(field) {
    None => fallback
    Some(value) => numeric_json(value, field)
  }
}

///|
// A JSON token like 3.000000000000000001 rounds to exactly 3 in binary64.
// Check the decimal point against the last significant digit before conversion.
fn integral_mantissa(text : String) -> Bool {
  let mut fractional = 0
  let mut trailing_zeros = 0
  let mut after_point = false
  for i, c in text.iter2() {
    if c == 'e' || c == 'E' {
      let exponent = @string.parse_int(text[i + 1:], radix=10) catch {
        _ => return false
      }
      return exponent >= fractional - trailing_zeros
    } else if c == '.' {
      after_point = true
    } else {
      if after_point {
        fractional += 1
      }
      trailing_zeros = if c == '0' { trailing_zeros + 1 } else { 0 }
    }
  }
  trailing_zeros >= fractional
}

///|
fn json_count(
  value : Json,
  field : String,
  limit~ : Int32 = 100_000,
) -> Int32 raise ClockError {
  let number = numeric_json(value, field)
  guard number >= 0.0 && number <= limit.to_double() && number == number.floor() else {
    raise InvalidInput(field, "Expected an integer between 0 and \{limit}")
  }
  if number != 0.0 &&
    value is Number(_, repr=Some(text)) &&
    !integral_mantissa(text) {
    raise InvalidInput(field, "Expected an integral JSON number")
  }
  number.to_int()
}

///|
pub fn read_calibration_options(
  value : Json,
) -> CalibrationOptions raise ClockError {
  guard value is Object(fields) else {
    raise InvalidInput("config", "Expected a JSON object")
  }
  for key, _ in fields.iter2() {
    match key {
      "mad_multiplier"
      | "outlier_floor_ms"
      | "window_count"
      | "min_window_pulses"
      | "long_gap_multiplier"
      | "auto_min_p95_ratio"
      | "auto_min_p95_ms"
      | "local_end_rates" => ()
      _ => raise InvalidInput("config", "Unknown option: \{key}")
    }
  }
  let defaults = CalibrationOptions::default()
  let options = {
    mad_multiplier: option_number(
      fields,
      "mad_multiplier",
      defaults.mad_multiplier,
    ),
    outlier_floor_ms: option_number(
      fields,
      "outlier_floor_ms",
      defaults.outlier_floor_ms,
    ),
    window_count: match fields.get("window_count") {
      None | Some(Null) => None
      Some(value) => Some(json_count(value, "window_count"))
    },
    min_window_pulses: match fields.get("min_window_pulses") {
      None => defaults.min_window_pulses
      Some(value) => json_count(value, "min_window_pulses")
    },
    long_gap_multiplier: option_number(
      fields,
      "long_gap_multiplier",
      defaults.long_gap_multiplier,
    ),
    auto_min_p95_ratio: option_number(
      fields,
      "auto_min_p95_ratio",
      defaults.auto_min_p95_ratio,
    ),
    auto_min_p95_ms: option_number(
      fields,
      "auto_min_p95_ms",
      defaults.auto_min_p95_ms,
    ),
    local_end_rates: match fields.get("local_end_rates") {
      None | Some(False) => false
      Some(True) => true
      _ => raise InvalidInput("local_end_rates", "Expected a boolean")
    },
  }
  options.validate()
  options
}

///|
#derive(Eq, Debug)
pub(all) enum CalibrationMode {
  Linear
  Piecewise
  Auto
}

///|
pub fn calibrate_configured(
  reference : Array[Event],
  device : Array[Event],
  mode : CalibrationMode,
  options : CalibrationOptions,
) -> Calibration raise ClockError {
  options.validate()
  match mode {
    Linear => calibrate_with(reference, device, false, options)
    Piecewise => calibrate_with(reference, device, true, options)
    Auto => calibrate_auto_with(reference, device, options)
  }
}

///|
pub extend CalibrationOptions with ToJson::{to_json}

///|
pub impl @json.FromJson for CalibrationOptions with fn from_json(value, path) {
  read_calibration_options(value) catch {
    InvalidInput(field, reason) =>
      raise @json.JsonDecodeError((path, "\{field}: \{reason}"))
    CalibrationError(reason) => raise @json.JsonDecodeError((path, reason))
  }
}

///|
pub extend CalibrationOptions with @json.FromJson::{from_json}
