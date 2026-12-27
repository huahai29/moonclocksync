///|
test "bundle size counts UTF-8 bytes and one newline at the inclusive limit" {
  for (text, bytes) in [("", 1), ("A", 2), ("时", 4), ("🔬测量", 11)] {
    assert_true(bundle_report_fits(text, bytes))
    assert_false(bundle_report_fits(text, bytes - 1))
  }
}
