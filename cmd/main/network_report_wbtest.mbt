///|
test "summary preserves threshold decisions even within a display digit" {
  let data = "clock,pulse_id,device_time_s\nA,p,0\nB,p,0\n"
  let h = "id,from_clock,from_s,to_clock,to_s,min_ms,max_ms\n"
  let report = @clock.bound_delays_csv(
    data,
    h + "above,A,0,B,0.00100004,0,1\nbelow,A,0,B,-0.00100004,-1,0\n",
    0,
  )
  let html = network_html(report)
  assert_true(html.contains("1.00004 ms<small>"))
  assert_true(html.contains("-1.00004"))
  assert_true(!html.contains("1 – 1 ms"))
  let overlaps = @clock.bound_delays_csv(data, h + "cross,A,0,B,0.001,0,1", 1)
  assert_true(network_html(overlaps).contains("1.000001"))
}

///|
test "exactly exceeded limits are explicit when their outward bound touches a limit" {
  let data = "clock,pulse_id,device_time_s\nA,p,0\nB,p,0\n"
  let h = "id,from_clock,from_s,to_clock,to_s,min_ms,max_ms\n"
  // 0.001 binary64 seconds is just over one millisecond.
  let q = h + "above,A,0,B,0.001,0,1\nbelow,A,0,B,-0.001,-1,0\n"
  let html = network_html(@clock.bound_delays_csv(data, q, 0))
  assert_true(html.contains("&gt; 1 ms<small>"))
  assert_true(html.contains("&lt; -1 ms<small>"))
}
