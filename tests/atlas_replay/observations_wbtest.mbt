///|
fn reply(t : Double, offset~ : Double = 0.0) -> Packet {
  {
    timeout: false,
    mode: "server",
    li: "no",
    stratum: 1,
    sent: Some(t),
    received: Some(t + 0.03 + offset),
    transmit: Some(t + 0.031 + offset),
    arrival: Some(t + 0.06),
  }
}

///|
fn row(
  second : Int32,
  packets : Array[Packet],
  server~ : Int32 = 1,
  probe~ : Int32 = 1,
) -> Record {
  { server, probe, second, packets, }
}

///|
test "packet checks stay on each clock and include the 90 ms boundary" {
  let p = reply(2.0, offset=-1000.0)
  assert_true(p.exchange("P", "a") is Ok(_))
  for
    packet in [
      { ..p, li: "unknown", },
      { ..p, mode: "other", },
      { ..p, stratum: 0, },
      { ..p, stratum: 16, },
    ] {
    assert_true(packet.exchange("P", "a") is Err("unsynchronized"))
  }
  for
    packet in [
      { ..p, arrival: None, },
      { ..p, sent: Some(-3939408000.0), },
      { ..p, transmit: Some(-2000.0), },
      { ..p, received: Some(0.0 / 0.0), },
      { ..p, arrival: Some(2.0), },
    ] {
    assert_true(packet.exchange("P", "a") is Err("bad_timestamp"))
  }
  let limit = { ..p, arrival: Some(2.09), }
  let late = { ..p, arrival: Some(2.090001), }
  assert_true(limit.exchange("P", "a") is Ok(_))
  assert_true(late.exchange("P", "a") is Err("long_round_trip"))
}

///|
test "select only the first valid exchange and count rejection reasons per record" {
  let p = reply(0.0)
  let timeout = { ..p, timeout: true, }
  let bad = { ..p, sent: None, }
  let records = [
    row(0, [timeout, bad, p, reply(3.0)]),
    row(1, [timeout, bad]),
    row(2, [bad]),
  ]
  let probe = group(records)[0]
  assert_eq(probe.samples.length(), 1)
  assert_eq(probe.samples[0].midpoint, 0.03)
  assert_eq(probe.rejected["timeout"], ["P1-1"])
  assert_eq(probe.rejected["bad_timestamp"], ["P1-2"])
  assert_true(
    replay(records) is { "accepted": 1, "included": 0, "groups": [], .. },
  )
}

///|
test "combine eligible probes at one destination and never pool destinations" {
  let records = []
  for server in 1..<=2 {
    for probe in 1..<=3 {
      let count = if probe == 3 { 5 } else { 6 }
      for t in 0..<count {
        let start = (t * 10 + probe).to_double()
        records.push(
          row(t, [reply(start, offset=server.to_double())], server~, probe~),
        )
      }
    }
  }
  let report = replay(records)
  assert_true(
    report
    is {
      "accepted": 34,
      "included": 24,
      "groups": [
        {
          "server": 1,
          "joint": { "training_pairs": 6, "withheld": 6, "outside": [], .. },
          ..
        },
        {
          "server": 2,
          "joint": { "training_pairs": 6, "withheld": 6, "outside": [], .. },
          ..
        },
      ],
      ..
    },
  )
}

///|
test "unexpected held-out times never move the fitted bounds" {
  let records = Array::makei(6, i => row(i, [reply(i.to_double())]))
  // One observation is outside both intervals, a second misses only
  // the unexpanded interval. Neither participates in fitting.
  records[1] = row(1, [reply(1.0, offset=1.0)])
  records[3] = row(3, [reply(3.0, offset=0.12)])
  let probes = group(records)
  let pulses = training(probes).map(m => m.pulse_id)
  assert_eq(pulses, ["P1-0", "P1-0", "P1-2", "P1-2", "P1-4", "P1-4"])
  assert_true(
    evaluate(probes)
    is {
      "status": "passed",
      "outside": ["P1-1", "P1-3"],
      "outside_with_half_span": ["P1-1"],
      "shifted_holdouts_still_inside": [],
      "shifted_training": [{ "reason": "inconsistent_clocks", .. }],
      ..
    },
  )
}

///|
test "conflicts retain unscored holdouts, not a fabricated zero error" {
  let records = Array::makei(6, i => row(i, [reply(i.to_double())]))
  records[2] = row(2, [reply(2.0, offset=1.0)])
  assert_true(
    evaluate(group(records))
    is {
      "status": "insufficient",
      "reason": "inconsistent_clocks",
      "evaluated": 0,
      "unscored": ["P1-1", "P1-3", "P1-5"],
      "peak_observed_ms": Null,
      "max_bound_ms": Null,
      ..
    },
  )
}

///|
test "90 ms includes the rounded endpoint and excludes the next reading" {
  let packet : Packet = {
    timeout: false,
    mode: "server",
    li: "no",
    stratum: 2,
    sent: Some(1),
    received: Some(1),
    transmit: Some(1),
    arrival: Some(1.09),
  }
  assert_true(packet.exchange("c", "e") is Ok(_))
  let after = { ..packet, arrival: Some(1.0900000000000003), }
  assert_true(after.exchange("c", "e") is Err("long_round_trip"))
  let huge = { ..packet, arrival: Some(1.0e308), }
  assert_true(huge.exchange("c", "e") is Err("bad_timestamp"))
}
