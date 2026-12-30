///|
const MAX_SPAN_S : Double = 0.09

///|
#derive(FromJson)
priv struct Packet {
  timeout : Bool
  mode : String
  li : String
  stratum : Int32
  sent : Double?
  received : Double?
  transmit : Double?
  arrival : Double?
}

///|
#derive(FromJson)
priv struct Record {
  server : Int32
  probe : Int32
  second : Int32
  packets : Array[Packet]
}

///|
priv struct Exchange {
  id : String
  clock : String
  midpoint : Double
  reference : Double
  half_span : Double
}

///|
priv struct Series {
  server : Int32
  clock : String
  mut records : Int32
  samples : Array[Exchange]
  rejected : Map[String, Array[String]]
}

///|
// Every exchange has two coordinates on each clock. Never compare times
// across clocks until the calibration has been fitted.
fn Packet::exchange(
  self : Packet,
  clock : String,
  id : String,
) -> Result[Exchange, String] {
  if self.timeout {
    return Err("timeout")
  }
  guard self.mode == "server" &&
    self.li is ("no" | "59" | "61") &&
    self.stratum >= 1 &&
    self.stratum <= 15 else {
    return Err("unsynchronized")
  }
  guard self.sent is Some(a) &&
    self.received is Some(b) &&
    self.transmit is Some(c) &&
    self.arrival is Some(d) &&
    a.is_finite() &&
    b.is_finite() &&
    c.is_finite() &&
    d.is_finite() &&
    a > -3939408000.0 &&
    b > -3939408000.0 &&
    a < 355559296.0 &&
    b < 355559296.0 &&
    c < 355559296.0 &&
    d < 355559296.0 &&
    c >= b &&
    d > a else {
    return Err("bad_timestamp")
  }
  let span = d - a
  // Compare arrival to the rounded inclusive endpoint on the same
  // normalized time axis. An extra subtraction can reject decimal ties.
  if d > a + MAX_SPAN_S {
    return Err("long_round_trip")
  }
  Ok({ id, clock, midpoint: a + span / 2, reference: b, half_span: span / 2, })
}

///|
// Use the first valid packet in this measurement. If none pass, assign
// the record once to its first rejected packet's reason.
fn Series::add(self : Series, row : Record) -> Unit {
  let id = self.clock + "-" + row.second.to_string()
  self.records += 1
  let mut reason = "bad_timestamp"
  for i, packet in row.packets.iter2() {
    match packet.exchange(self.clock, id) {
      Ok(sample) => {
        self.samples.push(sample)
        return
      }
      Err(why) => if i == 0 { reason = why }
    }
  }
  if !self.rejected.contains(reason) {
    self.rejected.set(reason, [])
  }
  self.rejected[reason].push(id)
}

///|
// Preserve acquisition order separately for every probe at a destination.
fn group(records : Array[Record]) -> Array[Series] raise {
  let groups : Array[Series] = []
  let mut previous = (0, 0, -1)
  for row in records {
    assert_true(
      row.server > 0 && row.probe > 0 && row.second >= 0 && row.second < 3600,
    )
    let key = (row.server, row.probe, row.second)
    assert_true(key > previous)
    if row.server != previous.0 || row.probe != previous.1 {
      groups.push({
        server: row.server,
        clock: "P\{row.probe}",
        records: 0,
        samples: [],
        rejected: Map([]),
      })
    }
    groups[groups.length() - 1].add(row)
    previous = key
  }
  groups
}
