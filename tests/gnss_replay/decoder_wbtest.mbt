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
