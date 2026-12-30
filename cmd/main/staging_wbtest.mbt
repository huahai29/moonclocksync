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
test "receipt byte counts stay exact above Int32 and reject bad_name sums" {
  for size in [2_147_483_648.0, 9_007_199_254_740_991.0] {
    let stage = synthetic_stage(size)
    assert_eq(stage.byte_count(), size)
    assert_eq(Json(stage.byte_count()).stringify(), size.to_string())
  }
  let full = synthetic_stage(9_007_199_254_740_991.0)
  assert_eq(full.write("x"), "output byte count overflow")
}

///|
test "owner markers bind one basename and a strict positive pid to a staged identity" {
  let marker = owner_record(709, "温度 🔬.csv", "5:81", "5:12", "file")
  assert_eq(
    parse_owner(marker, "5:81", "5:12"),
    Some((709, "温度 🔬.csv", "file")),
  )
  assert_eq(parse_owner(marker, "5:82", "5:12"), None)
  for malformed in ["", marker + "!", marker + "\n", "\u{FEFF}" + marker] {
    assert_eq(parse_owner(malformed, "5:81", "5:12"), None)
  }
  for pid in ["-1", "0", "+709", "000709", "1e3", "2147483648", "1.0", "1 2"] {
    let bad = marker.replace_all(old="709", new=pid)
    assert_eq(parse_owner(bad, "5:81", "5:12"), None)
  }
  for
    bad_name in [
      ".", "..", "../x", "D:\\x", "\\\\server\\x", "/etc/file", "out:stream", "COM¹.csv",
      "x\n", "x\r", "x\u{7F}", "x\u{0}", "x\u{2028}", "NUL.txt",
    ] {
    assert_eq(owner_record(709, bad_name, "5:81", "5:12", "file"), "")
    let bad = marker.replace_all(old="温度 🔬.csv", new=bad_name)
    assert_eq(parse_owner(bad, "5:81", "5:12"), None)
  }
}

///|
test "directory delivery binds both identities and preserves untyped v1 records" {
  let legacy = "moonclocksync.stage.v1\n709\n5:81\nout\n"
  assert_eq(parse_owner(legacy, "5:81", "5:12"), Some((709, "out", "")))
  assert_eq(parse_owner(legacy, "5:82", "5:12"), None)
  let marker = owner_record(709, "out", "5:81", "5:12", "directory")
  assert_eq(
    parse_owner(marker, "5:81", "5:12"),
    Some((709, "out", "directory")),
  )
  assert_eq(parse_owner(marker, "5:81", "5:13"), None)
  assert_eq(parse_owner(marker, "5:82", "5:12"), None)
  for kind in ["", "Directory", "dir", "directory\nfile"] {
    let bad = marker.replace_all(old="directory", new=kind)
    assert_eq(parse_owner(bad, "5:81", "5:12"), None)
  }
  assert_eq(owner_record(709, "out", "5:0", "5:12", "directory"), "")
  assert_eq(owner_record(709, "out", "5:81", "5:0", "directory"), "")
}

///|
test "local file names and JSON budgets are checked before host access" {
  for name in ["C:\\data\\x.csv", "../data/x", "./a.csv", "d:/data"] {
    assert_true(windows_local(name))
  }
  for
    name in [
      "//server/share",
      "a.csv:extra",
      "x:y",
      "C:local",
      "x\u{2028}x",
      "x\u{7F}",
      "x".repeat(256),
    ] {
    assert_false(windows_local(name))
  }
  check_json_budget("sample", "[\"\\\"{{{{\"]", budget=1)
  for bad in ["[".repeat(65), "]"] {
    let result = Ok(check_json_budget("sample", bad)) catch { e => Err(e) }
    assert_true(result is Err(_))
  }
  assert_true(
    (Ok(check_json_budget("sample", "[0,0]", budget=1)) catch { e => Err(e) })
    is Err(_),
  )
}
