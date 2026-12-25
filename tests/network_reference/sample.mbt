///|
// Times are whole seconds on four unrelated epochs. Every same-clock
// difference fits in 20 seconds. Budgets are exact integer microseconds.
priv struct Trial {
  marks : Array[@clock.ClockMark]
  queries : Array[@clock.DelayQuery]
  ppm : Int32
  jitter : Int32
}

///|
fn trial(seed : Int32) -> Trial {
  let mode = seed % 8
  let index = seed / 8
  let ppm = [0, 1, 17, 79, 256, 512, 200000, 500001][index % 8]
  let jitter = [0, 125, 500, 2000][index / 8 % 4]
  let group = index / 32
  let epochs = [0.0, -1700000000.0, 1700000000.0, -1.0e12]
  let stamp = (c : Int32, t : Int32) => {
    epochs[(c + group) % 4] + (t + index * (c + 2) % 5).to_double()
  }
  let names = ["a", "b", "c", "d"]
  let marks : Array[@clock.ClockMark] = []
  let put = (c : Int32, p : String, t : Int32) => {
    marks.push({ clock: names[c], pulse_id: p, time_s: stamp(c, t), })
  }
  put(0, "left", 0)
  put(1, "left", 0)
  put(2, "right", 6)
  put(3, "right", 6)
  if mode != 1 && mode != 4 {
    put(1, "middle", 3)
    put(2, "middle", 3)
  }
  match mode {
    2 | 3 => {
      // Close the chain with either a discrepancy or a valid alternative.
      put(3, "closing", 8)
      put(0, "closing", if mode == 2 { 9 + group % 3 } else { 8 })
    }
    4 => {
      // A contradiction also invalidates queries in the other component.
      put(2, "bad", 6)
      put(3, "bad", 7)
    }
    5 =>
      for c in 0..<4 {
        put(c, "common", 1)
      }
    6 => {
      put(0, "later", 4)
      put(1, "later", 5)
      put(2, "later", 5)
    }
    7 => {
      // Equal timestamps on a clock collapse to one graph vertex.
      put(1, "tie", 3)
      put(3, "tie", 3)
    }
    _ => ()
  }
  if group % 2 == 1 {
    marks.rev_in_place()
  }
  let queries : Array[@clock.DelayQuery] = []
  let ask = (
    a : Int32,
    t : Int32,
    b : Int32,
    u : Int32,
    min_ms : Double,
    max_ms : Double,
  ) => {
    // Exercise whole-batch pass, insufficient and exceeded decisions.
    let (min_ms, max_ms) = match group % 3 {
      0 => (-50000.0, 50000.0)
      1 if a != b => (-50000.0, 50000.0)
      _ => (min_ms, max_ms)
    }
    queries.push({
      id: "q\{queries.length()}",
      from_clock: names[a],
      from_s: stamp(a, t),
      to_clock: names[b],
      to_s: stamp(b, u),
      min_ms,
      max_ms,
    })
  }
  let x = group - 2
  ask(0, x, 3, 5, -10000, 10000)
  ask(3, 5, 0, x, -1000, 0)
  ask(0, 0, 1, 0, 0, 0)
  ask(0, 0, 0, 1, 1000, 1000)
  ask(2, -1, 2, -1, 0, 0)
  ask(1, 3, 2, 3, -0.25, 0.25)
  ask(0, 2, 1, 2, 2000, 3000)
  ask(3, 10, 2, 1, -4000, 2000)
  { marks, queries, ppm, jitter, }
}
