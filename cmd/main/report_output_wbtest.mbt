///|
test "report output chunks never split a non-BMP character" {
  for size in [0, 16382, 16383, 16384, 32766, 32767] {
    let text = "a".repeat(size) + "🔬测量"
    let chunks = report_chunks(text).collect()
    assert_eq(chunks.join(""), text + "\n")
    for chunk in chunks {
      assert_true(chunk.length() <= 16384)
      let c = chunk[0]
      assert_true(c < 0xdc00 || c > 0xdfff)
    }
  }
}

///|
test "receipt preflight counts UTF-8 including the final LF and preserves JSON" {
  let report : Json = { "测量": ["🕰️", "report }\n, \"receipt\""] }
  let longest = file_receipt(
    "exclusive_copy",
    9007199254740991.0,
    "0".repeat(64),
    "unsupported",
    false,
  )
  let complete = with_generator(report)
  if complete is Object(fields) {
    fields.set("receipt", longest)
  }
  let pretty = complete.stringify(indent=2)
  let compact = complete.stringify()
  let pretty_cap = utf8_byte_count(pretty) + 1
  let compact_cap = utf8_byte_count(compact) + 1
  assert_eq(
    prepare_receipt_body(report, "out", pretty_cap).finish(longest),
    pretty,
  )
  for cap in [pretty_cap - 1, compact_cap] {
    assert_eq(prepare_receipt_body(report, "out", cap).finish(longest), compact)
  }
  let overflow = try {
    ignore(prepare_receipt_body(report, "out", compact_cap - 1))
    false
  } catch {
    @clock.InvalidInput("out", _) => true
    _ => false
  }
  assert_true(overflow)
}

///|
test "reusable calibration reports count UTF-8 and the final LF without a receipt" {
  let report : Json = { "model": { "note": "测量🌡️\n\"}" } }
  let full = with_generator(report)
  let pretty = full.stringify(indent=2)
  let compact = full.stringify()
  let bytes = utf8_byte_count(compact)
  assert_eq(
    encode_calibration_report(report, "out", utf8_byte_count(pretty) + 1),
    pretty,
  )
  assert_eq(encode_calibration_report(report, "out", bytes + 1), compact)
  let rejected = try {
    ignore(encode_calibration_report(report, "out", bytes))
    false
  } catch {
    @clock.InvalidInput("out", _) => true
    _ => false
  }
  assert_true(rejected)
}
