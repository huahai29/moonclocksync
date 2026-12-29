///|
test "one epoch per hardware clock, fractional bias and GPS epoch subtraction" {
  let header = "# Raw,a,TimeNanos,b,c,FullBiasNanos,BiasNanos,d,e,f,HardwareClockDiscontinuityCount,Svid"
  let a = "Raw,1,10000000000,,,-1155937562915873645,0.25,,,,2,2"
  let b = "Raw,2,11000000000,,,-1155937562915873646,0.75,,,,2,2"
  let (r, d) = decode("\{header}\n\{a}\n\{a}\n\{b}\n")
  assert_eq(r.length(), 2)
  assert_eq(d[1].time_s, 1.0)
  assert_eq(r[1].time_s, 1.0000000005)
  assert_eq(r[1].pulse_id, "2")
  for
    invalid in [
      "Raw,2,11000000000,,,-1155937562915873646,0.75,,,,3,2", "Raw,1,10000000000,,,-1155937562915873645,0.75,,,,2,7",
      "Raw,1,1000,,,-1155937562915873645,0.25,,,,2,7",
    ] {
    let result = Some(decode("\{header}\n\{a}\n\{invalid}\n")) catch {
      _ => None
    }
    assert_true(result is None)
  }
}

///|
test "malformed and unrepresentable GNSS intervals fail without trapping" {
  let header = "# Raw,a,TimeNanos,b,c,FullBiasNanos,BiasNanos,d,e,f,HardwareClockDiscontinuityCount,Svid"
  fn row(d : Int64, bias : Int64, fine : Double) -> String {
    "Raw,1,\{d},,,\{bias},\{fine},,,,2,2"
  }
  let first = row(0L, 0L, 0.0)
  let limit = @int64.MAX_VALUE
  let low = @int64.MIN_VALUE
  let z = 18014398509481984L
  for
    text in [
      "# Raw,foo\n",
      "\{header}\n\{row(low,low,0)}\n\{row(limit,limit-1L,0)}",
      "\{header}\n\{row(0L,limit,0)}\n\{row(1L,low,0)}",
      "\{header}\n\{first}\n\{row(limit,-1L,0)}",
      "\{header}\n\{first}\n\{row(z,0L,0)}\n\{row(z+1L,-10L,0)}",
      "\{header}\n\{row(0L,0L,1.0e308)}\n\{row(1L,0L,-1.0e308)}",
    ] {
    let result = Some(decode(text)) catch { _ => None }
    assert_true(result is None)
  }
  assert_eq(difference(low + 1L, 1L), low)
  assert_eq(difference(limit - 1L, -1L), limit)
}
