///|
test "read UTF-8 BOM, reordered columns, quotes and multiline labels" {
  let rows = @moonclocksync.read_log(
    "\u{FEFF}event,device_time_s,pulse_id\r\n\"电流上升, \"\"A\"\"\r\n第二行\",-1.5e-2,\r\n,bad ignored,pulse".replace(
      old="bad ignored",
      new="2",
    ),
  )
  assert_eq(rows.length(), 2)
  assert_eq(rows[0].label, "电流上升, \"A\"\n第二行")
  assert_eq(rows[0].time_s, -0.015)
  assert_eq(rows[1].pulse_id, "pulse")
}

///|
test "reject bad CSV, duplicate IDs, and non-finite timestamps" {
  for
    text in [
      "pulse_id,device_time_s\na,1\na,2\n", "pulse_id,device_time_s\na,1e999\n",
      "pulse_id,device_time_s\na,\"1\n", "pulse_id,device_time_s\na,1,extra\n", "pulse_id,device_time_s\n,1\n",
    ] {
    let failed = try {
      ignore(@moonclocksync.read_log(text))
      false
    } catch {
      @moonclocksync.InvalidInput(_, _) => true
      _ => false
    }
    assert_true(failed)
  }
}
