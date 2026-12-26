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
