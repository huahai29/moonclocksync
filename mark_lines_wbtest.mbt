///|
test "locate mark records by physical start line through ignored columns" {
  let csv = "\u{FEFF}\r\nclock,note,device_time_s,pulse_id\r\n\r\n" +
    " R ,\"a\r\nb\",100,x\rD,\"e\"\"f\",0,x\nD,,1,y"
  let marks = read_clock_marks_with_lines(csv)
  assert_eq(marks.map(entry => entry.1), [4, 6, 7])
  assert_eq(marks[0].0.clock, "R")
  assert_eq(marks[1].0.pulse_id, "x")
  assert_eq(marks[2].0.time_s, 1.0)
}

///|
test "mark locations use the large mark limit and reject ambiguous sessions" {
  let body = StringBuilder()
  body.write_string("clock,pulse_id,device_time_s\n")
  for i in 0..<2048 {
    body.write_string("D,p\{i},\{i}\n")
  }
  let table = body.to_string()
  let marks = read_clock_marks_with_lines(table)
  assert_eq(marks[2047].1, 2049)
  for
    input in [
      table + "D,p2048,2048\n",
      "clock,pulse_id,device_time_s,session_id\n",
    ] {
    let failed = try {
      ignore(read_clock_marks_with_lines(input))
      false
    } catch {
      InvalidInput(_, _) => true
      _ => false
    }
    assert_true(failed)
  }
}
