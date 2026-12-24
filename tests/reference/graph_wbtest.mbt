///|
test "a nonadjacent marker sets the tight upper endpoint" {
  let s = {
    ..generate(0),
    anchors: [(0, 0), (1, 6), (4, 8)],
    queries: [2],
    ppm: 2,
    jitter: 4,
  }
  // At step two the individual intervals are [-8,8], [0,12], [0,16].
  assert_eq(solve(s), Some([(0, 8)]))
}

///|
test "pairwise feasible neighbors can still produce a negative cycle" {
  let s = {
    ..generate(0),
    anchors: [(0, 0), (1, 8), (2, 16)],
    queries: [1],
    ppm: 0,
    jitter: 4,
  }
  assert_true(solve(s) is None)
}

///|
test "the replay set distinguishes exact contact and a single lost tick" {
  for id in [5, 6, 7, 8] {
    let s = generate(id)
    let q = if id == 8 { 0 } else { 1 }
    let (decision, bound) = assess(s, solve(s), q)
    let (_, _, best, worst) = bound.unwrap()
    if id == 5 {
      assert_true(decision is Pass)
      assert_eq(worst, s.limit)
    } else {
      assert_true(decision is Unknown)
      if id == 6 {
        assert_eq(best, s.limit)
      } else {
        assert_eq(worst, s.limit + 1)
      }
    }
  }
}
