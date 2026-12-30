///|
fn model_number(
  fields : Map[String, Json],
  field : String,
) -> Double raise ClockError {
  guard fields.get(field) is Some(value) else {
    raise InvalidInput(field, "Required model field is missing")
  }
  numeric_json(value, field)
}

///|
fn endpoint_rate(
  fields : Map[String, Json],
  field : String,
) -> Double? raise ClockError {
  match fields.get(field) {
    None | Some(Null) => None
    Some(value) => {
      let number = numeric_json(value, field)
      guard number > 0.0 else {
        raise InvalidInput(field, "Expected a positive rate")
      }
      Some(number)
    }
  }
}

///|
fn has_affine_fields(fields : Map[String, Json]) -> Bool {
  fields.contains("rate") ||
  fields.contains("start_rate") ||
  fields.contains("end_rate") ||
  fields.contains("correction_knots") ||
  fields.contains("device_origin_s") ||
  fields.contains("reference_origin_s")
}

///|
/// Load and validate either a serialized model or an alignment report.
pub fn read_clock_model(value : Json) -> ClockModel raise ClockError {
  guard value is Object(outer) else {
    raise InvalidInput("model", "Expected a JSON object")
  }
  guard !outer.contains("sessions") else {
    raise InvalidInput(
      "sessions", "A session report cannot be used as a single model",
    )
  }
  let report = match outer.get("calibration") {
    None => outer
    Some(Object(report)) if !outer.contains("model") &&
      !report.contains("sessions") &&
      !report.contains("calibration") => report
    _ =>
      raise InvalidInput(
        "calibration", "Expected a calibration object without a competing model",
      )
  }
  let value = match report.get("model") {
    Some(model) => {
      guard !has_affine_fields(outer) && !has_affine_fields(report) else {
        raise InvalidInput(
          "model", "A report cannot also be a standalone clock model",
        )
      }
      model
    }
    None if !outer.contains("calibration") => value
    None => raise InvalidInput("calibration", "Missing model")
  }
  guard value is Object(fields) else {
    raise InvalidInput("model", "Expected a model JSON object")
  }
  for key, _ in fields.iter2() {
    match key {
      "device_origin_s"
      | "reference_origin_s"
      | "rate"
      | "correction_knots"
      | "start_rate"
      | "end_rate" => ()
      _ => raise InvalidInput("model", "Unknown model field: \{key}")
    }
  }
  let knots : Array[CorrectionKnot] = []
  match fields.get("correction_knots") {
    None => ()
    Some(Array(items)) => {
      guard items.length() <= 96 else {
        raise InvalidInput(
          "correction_knots", "At most 96 correction knots are supported",
        )
      }
      for item in items {
        guard item is Object(knot) else {
          raise InvalidInput(
            "correction_knots", "Each knot must be a JSON object",
          )
        }
        for key, _ in knot.iter2() {
          match key {
            "device_time_s" | "correction_s" => ()
            _ =>
              raise InvalidInput(
                "correction_knots",
                "Unknown knot field: \{key}",
              )
          }
        }
        knots.push({
          device_time_s: model_number(knot, "device_time_s"),
          correction_s: model_number(knot, "correction_s"),
        })
      }
    }
    _ => raise InvalidInput("correction_knots", "Expected an array")
  }
  let rate = model_number(fields, "rate")
  guard rate > 0.0 else {
    raise InvalidInput("rate", "Expected a positive rate")
  }
  let start_rate = endpoint_rate(fields, "start_rate")
  let end_rate = endpoint_rate(fields, "end_rate")
  guard knots.length() > 0 || (start_rate is None && end_rate is None) else {
    raise InvalidInput("model", "Endpoint rates require correction knots")
  }
  let model = {
    device_origin_s: model_number(fields, "device_origin_s"),
    reference_origin_s: model_number(fields, "reference_origin_s"),
    rate,
    correction_knots: ReadOnlyArray::from_array(knots[:]),
    start_rate,
    end_rate,
  }
  validate_model(model)
  model
}

///|
fn validate_model(model : ClockModel) -> Unit raise ClockError {
  guard model.device_origin_s.is_finite() else {
    raise InvalidInput("device_origin_s", "Expected a finite number")
  }
  guard model.reference_origin_s.is_finite() else {
    raise InvalidInput("reference_origin_s", "Expected a finite number")
  }
  guard model.rate.is_finite() && model.rate > 0.0 else {
    raise InvalidInput("rate", "Expected a positive rate")
  }
  guard model.correction_knots.length() <= 96 else {
    raise InvalidInput(
      "correction_knots", "At most 96 correction knots are supported",
    )
  }
  if model.start_rate is Some(rate) {
    guard rate.is_finite() && rate > 0.0 else {
      raise InvalidInput("start_rate", "Expected a positive rate")
    }
  }
  if model.end_rate is Some(rate) {
    guard rate.is_finite() && rate > 0.0 else {
      raise InvalidInput("end_rate", "Expected a positive rate")
    }
  }
  guard !model.correction_knots.is_empty() ||
    (model.start_rate is None && model.end_rate is None) else {
    raise InvalidInput("model", "Endpoint rates require correction knots")
  }
  validate_knots(model)
}

///|
fn validate_knots(model : ClockModel) -> Unit raise ClockError {
  let knots = model.correction_knots
  for i, knot in knots.iter2() {
    guard knot.device_time_s.is_finite() &&
      knot.correction_s.is_finite() &&
      knot_image(model, knot).is_finite() else {
      raise CalibrationError("Nonfinite corrected knot time")
    }
    if i > 0 {
      let span = knot.device_time_s - knots[i - 1].device_time_s
      let rate = knot_rate(model, knots[i - 1], knot)
      guard span.is_finite() && span > 0.0 && rate.is_finite() && rate > 0.0 else {
        raise CalibrationError(
          "Piecewise correction would reverse event order or produce an invalid rate",
        )
      }
    }
  }
}

///|
pub impl @json.FromJson for ClockModel with fn from_json(value, path) {
  read_clock_model(value) catch {
    InvalidInput(field, reason) =>
      raise @json.JsonDecodeError((path, "\{field}: \{reason}"))
    CalibrationError(reason) => raise @json.JsonDecodeError((path, reason))
  }
}

///|
pub extend ClockModel with @json.FromJson::{from_json}
