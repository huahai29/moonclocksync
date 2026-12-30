///|
// Independent outputs acquire the real publication method and directory
// sync result only after the CSV is committed. Pre-encode the rest once,
// reserving enough bytes for the longest valid receipt and the final LF.
priv struct ReceiptBody {
  prefix : String
  indent : Int32
}

///|
fn file_receipt(
  strategy : String,
  bytes : Double,
  digest : String,
  dir_sync : String,
  cleaned : Bool,
) -> Json {
  {
    "method": Json(strategy),
    "bytes": Json(bytes),
    "sha256": Json(digest),
    "file_synced": true,
    "directory_sync": Json(dir_sync),
    "staging_cleaned": Json(cleaned),
  }
}

///|
// Both fragments are nonempty JSON objects rendered at the same depth.
// Replace the second object's opening brace with a comma. No user string
// is interpolated as JSON or searched for a delimiter.
fn ReceiptBody::finish(self : ReceiptBody, receipt : Json) -> String {
  let tail : Json = { "receipt": receipt }
  let encoded = tail.stringify(indent=self.indent)
  self.prefix + "," + encoded[1:].to_owned()
}

///|
fn prepare_receipt_body(
  report : Json,
  source : String,
  limit : Int32,
) -> ReceiptBody raise @clock.ClockError {
  guard report is Object(fields) && !fields.contains("receipt") else {
    raise @clock.InvalidInput(
      source, "Expected a report object without a receipt",
    )
  }
  let full = with_generator(report)
  // Stage counts are safe integers. An exclusive copy, unsupported sync
  // and a failed cleanup are the longest spellings of their respective fields.
  let longest : Json = {
    "receipt": file_receipt(
      "exclusive_copy",
      9007199254740991.0,
      "0".repeat(64),
      "unsupported",
      false,
    ),
  }
  for indent in [2, 0] {
    let body = full.stringify(indent~)
    let closing = if indent == 0 { "}" } else { "\n}" }
    guard body.strip_suffix(closing[:]) is Some(prefix) else {
      raise @clock.InvalidInput(source, "Expected a complete JSON report")
    }
    let reserve = utf8_byte_count(longest.stringify(indent~))
    if utf8_byte_count(body) - closing.length() < limit - reserve {
      // Reserve structural separators for the final receipt as well.
      check_json_budget(source, body, budget=5_999_980)
      return { prefix: prefix.to_owned(), indent, }
    }
  }
  raise @clock.InvalidInput(
    source, "Receipt report exceeds 64 MiB even without indentation. Use smaller batches or sync --summary",
  )
}

///|
// A saved calibration must fit the reader even without a receipt.
// Count the generator and reserve one byte for the final newline.
fn encode_calibration_report(
  report : Json,
  source : String,
  limit : Int32,
) -> String raise @clock.ClockError {
  let full = with_generator(report)
  for indent in [2, 0] {
    let text = full.stringify(indent~)
    if utf8_byte_count(text) < limit {
      check_json_budget(source, text)
      return text
    }
  }
  raise @clock.InvalidInput(
    source, "Calibration report exceeds 64 MiB even without indentation. Use smaller batches",
  )
}

///|
fn render_report(
  report : Json,
  options : CommandOptions,
) -> String raise @clock.ClockError {
  if options.delivery is FilePublished(Some(text)) {
    text
  } else if options.delivery is StagedBundle(_) {
    // The embedded receipt is complete. Retry without indentation before
    // commit_bundle applies the final byte check (including the LF).
    let full = with_generator(report)
    let pretty = full.stringify(indent=2)
    if bundle_report_fits(pretty, 64 * 1024 * 1024) {
      pretty
    } else {
      full.stringify()
    }
  } else if options.reusable_report || options.delivery is CheckedBundle(_) {
    encode_calibration_report(
      report,
      options.report_out.unwrap_or("stdout"),
      64 * 1024 * 1024,
    )
  } else {
    with_generator(report).stringify(indent=2)
  }
}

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
