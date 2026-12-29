///|
test "PX4 UTC records use signed relative time before centering integer epochs" {
  let header = "timestamp,time_utc_usec,a,b,c,d,e,f,g,h,i,j,k,l,m,n,o,p,q,timestamp_time_relative,tag"
  let a = "95000,1581933170999989,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,-2,0"
  let b = "96000,1581933171000990,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,3,0"
  let (reference, device) = decode("\{header}\n\{a}\n\{b}\n")
  assert_eq(reference[1].time_s, 0.001001)
  assert_eq(device[1].time_s, 0.001005)
  assert_eq(device[1].pulse_id, "2")
  let bad = Some(decode("\{header}\n\{b}\n\{a}\n")) catch { _ => None }
  assert_true(bad is None)
}

///|
test "PX4 raw boot time and signed correction cannot wrap" {
  let header = "timestamp,time_utc_usec,a,b,c,d,e,f,g,h,i,j,k,l,m,n,o,p,q,timestamp_time_relative,tag"
  for
    x in [(@int64.MIN_VALUE, -2L), (@int64.MAX_VALUE, 1L), (-1L, 2L), (1L, -2L)] {
    let line = "\{x.0},1581933170999989,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,\{x.1},0"
    let result = Some(decode("\{header}\n\{line}\n")) catch { _ => None }
    assert_true(result is None)
  }
}
