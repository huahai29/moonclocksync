///|
test "demo computes a real contradiction and reuses exactly the same budget" {
  let d = demo_result()
  assert_eq(d.before.reason, "inconsistent_clocks")
  assert_eq(d.before.events.length(), 0)
  assert_eq(d.before.repair_candidates, ["DAQ"])
  assert_eq(d.before.max_rate_ppm, d.after.max_rate_ppm)
  assert_eq(d.before.anchor_error_ms, d.after.anchor_error_ms)
  assert_eq(d.before.max_error_ms, d.after.max_error_ms)
  assert_eq(d.original.time_s, 20.02)
  assert_eq(d.verified.time_s, 20.0)
  assert_eq(d.line, 9)
  assert_eq(d.frame.aligned_time_s, 107.0)
  assert_eq(d.frame.worst_error_ms, 0.55)
  assert_true(demo_json(d).stringify().contains("synthetic_relay"))
  let page = demo_html(d)
  for
    token in [
      "合成样例", "标记表第 7、9 行", "参考端 PLC · 第 3、4 行",
      "第 9 行", "DAQ", "冲突回路", "可行区间", "107", "verify-receipt",
    ] {
    assert_true(page.contains(token))
  }
  assert_true(page.contains("超出量下界约为"))
  assert_true(page.contains("19.299 ms"))
  assert_false(page.contains("<script"))
}

///|
test "sync evidence refers to actual physical lines with multiline and blank rows" {
  let marks = "clock,pulse_id,device_time_s,note\r\n" +
    "R,a,-0,\"two\r\nlines\"\r\n\r\nR,b,1,\r\n" +
    "<D>,a,-0,\r\n<D>,b,2,\r\n"
  let events = "id,clock,device_time_s\nexposure,<D>,0"
  let report = @clock.sync_clocks_csv(marks, events, "R", 0, 1)
  let html = joint_html(report, marks)
  assert_true(html.contains("标记表第 6、7 行"))
  assert_true(html.contains("参考端 R · 第 2、5 行"))
  assert_true(html.contains("&lt;D&gt;"))
  assert_false(html.contains("<D>"))
  assert_true(html.contains("冲突回路"))
  for n in [2, 5, 6, 7] {
    assert_true(html.contains("标记表第 \{n} 行"))
  }
}

///|
test "sync HTML distinguishes a clock reset and a zero-budget uncertainty" {
  let h = "clock,pulse_id,device_time_s\nR,x,0\nD,x,0\n"
  let events = "id,clock,device_time_s\nframe,D,1"
  let bad = h + "D,<script>,0\n"
  let failed = joint_html(@clock.sync_clocks_csv(bad, events, "R", 0, 0), bad)
  assert_true(failed.contains("标记表第 3、4 行"))
  assert_true(failed.contains("&lt;script&gt;"))
  assert_false(failed.contains("<script>"))
  assert_false(failed.contains("冲突回路"))
  let wide = joint_html(@clock.sync_clocks_csv(h, events, "R", 1, 0), h)
  assert_true(wide.contains("width:100%"))
  assert_true(wide.contains("补采共同脉冲"))
  let exact = joint_html(@clock.sync_clocks_csv(h, events, "R", 0, 0), h)
  assert_true(exact.contains("width:0%"))
  for page in [exact, wide] {
    assert_false(page.contains("NaN"))
    assert_false(page.contains("Infinity"))
  }
}
