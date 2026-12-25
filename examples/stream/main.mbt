///|
/// A decoder may split input after any Unicode scalar, even inside a quoted
/// field, an escaped quote or a CRLF. None signals EOF, Some("") does not.
fn example() -> Json raise {
  let reference = @clock.read_log("pulse_id,device_time_s\nA,12\nB,22\nC,32")
  let parts = [
    "event,pulse_id,device_time_s\r", "\n,A,0\r\n\"motor, \"", "", "\"on\"\"\",,5\r\n,B,10\r\n,C,20",
  ].iter()
  let device = @clock.read_log_chunks(() => parts.next(), source="sensor")
  let model = @clock.calibrate(reference, device).model
  let aligned = model.apply_many([5, 1, 5])
  let original = model.invert_many(aligned[:])
  assert_eq(aligned, [17, 13, 17])
  assert_eq(original, [5, 1, 5])
  // Consume complete records without holding a second full CSV string.
  let mut units = 0
  let mut found = false
  for part in @clock.timeline_chunks(reference, device, model) {
    units += part.length()
    if part.contains("17,device,5,,\"motor, \"\"on\"\"\"\n") {
      found = true
    }
  }
  assert_true(found)
  {
    "version": Json(@clock.version()),
    "aligned_s": Json(aligned),
    "original_s": Json(original),
    "csv_code_units": Json(units),
  }
}

///|
fn main {
  println(example().stringify()) catch {
    error => abort("Stream example failed: \{error}")
  }
}
