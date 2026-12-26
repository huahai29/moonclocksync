///|
test "Win32 components reject device stems without banning ordinary names" {
  for
    name in [
      "", ".", "..", "file.", "file ", "x\u{0}y", "x\u{1F}y", "x:y", "a/b", "a\\b",
      "CON", "prn", "Aux.csv", "NUL .csv", "conin$", "ConOut$.csv",
    ] {
    assert_false(windows_component(name))
  }
  for port in "123456789¹²³" {
    assert_false(windows_component("com\{port}"))
    assert_false(windows_component("LpT\{port}.csv.gz"))
  }
  for
    name in [
      ".csv", ".NUL", "CON-data", "com10.csv", "LPT12", "AUXILIARY", "RUNNER~1",
      "结果 01.csv", "🔬.csv",
    ] {
    assert_true(windows_component(name))
  }
}

///|
// Exercise receipt accounting independently of the current input file limits.
extern "js" fn synthetic_stage(size : Double) -> Stage =
  #| size => ({size})

///|
test "receipt byte counts stay exact above Int32 and reject unsafe sums" {
  for size in [2_147_483_648.0, 9_007_199_254_740_991.0] {
    let stage = synthetic_stage(size)
    assert_eq(stage.byte_count(), size)
    assert_eq(Json(stage.byte_count()).stringify(), size.to_string())
  }
  let full = synthetic_stage(9_007_199_254_740_991.0)
  assert_eq(full.write("x"), "output byte count overflow")
}
