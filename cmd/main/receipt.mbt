///|
// Validate only the two fields that can be verified from the file.
// The sender's fsync or cleanup status cannot be reconstructed here.
fn receipt_fields(path : String) -> (Double, String) raise @clock.ClockError {
  let report = read_json(path, limit_mib=64)
  guard report is Object(fields) &&
    fields.get("receipt") is Some(Object(receipt)) else {
    raise @clock.InvalidInput(path, "Expected a report with --receipt")
  }
  // Reject rounded fractions or exponents pretending to be integer counts.
  guard receipt.get("bytes") is Some(Number(bytes, repr=Some(text))) &&
    bytes > 0 &&
    bytes <= 9_007_199_254_740_991.0 &&
    text.iter().all(c => c >= '0' && c <= '9') else {
    raise @clock.InvalidInput(
      path, "Expected a positive safe integer in receipt.bytes",
    )
  }
  guard receipt.get("sha256") is Some(String(digest)) &&
    digest.length() == 64 &&
    digest.iter().all(c => c.is_ascii_hexdigit()) else {
    raise @clock.InvalidInput(
      path, "Expected 64 hexadecimal digits in receipt.sha256",
    )
  }
  (bytes, digest.to_lower())
}

///|
fn verify_receipt(
  report : String,
  path : String,
) -> Json raise @clock.ClockError {
  let (bytes, sha256) = receipt_fields(report)
  let input = open_input(path, 0)
  let digest = input.digest()
  let close_error = input.close()
  if digest.strip_prefix("E") is Some(error) {
    raise @clock.InvalidInput(path, error.to_owned())
  }
  guard close_error.is_empty() else {
    raise @clock.InvalidInput(path, close_error)
  }
  let count = input.byte_count()
  let passed = count == bytes && digest == sha256
  if !passed {
    set_exit_code(3)
  }
  {
    "passed": Json(passed),
    "bytes_match": Json(bytes == count),
    "sha256_match": Json(sha256 == digest),
    "expected": { "bytes": Json(bytes), "sha256": Json(sha256) },
    "actual": { "bytes": Json(count), "sha256": Json(digest) },
  }
}
