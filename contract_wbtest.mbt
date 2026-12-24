///|
fn fails_clock_error(run : () -> Unit raise ClockError) -> Bool {
  try {
    run()
    false
  } catch {
    InvalidInput(_, _) | CalibrationError(_) => true
  }
}

///|
test "version and provenance_json match package metadata format" {
  let ver = version()
  assert_true(!ver.is_empty())
  guard provenance_json() is Object(fields) else {
    fail("expected provenance JSON object")
  }
  assert_eq(fields.get("name"), Some(Json::string("MoonClockSync")))
  assert_eq(fields.get("version"), Some(Json::string(ver)))
  guard fields.get("source_digest") is Some(String(digest)) else {
    fail("expected source_digest string")
  }
  assert_true(digest.has_prefix("sha256:"))
  assert_eq(digest.length(), 71)
}

///|
test "the library accepts the last legal CSV row and rejects oversized strings" {
  let input = "device_time_s\n" + "0\n".repeat(100_000)
  assert_eq(parse_csv(input, "limit").length(), 100_001)
  assert_true(fails_clock_error(() => ignore(parse_csv(input + "1", "limit"))))
  let oversized = String::make(8_388_609, 'a')
  assert_true(fails_clock_error(() => ignore(parse_csv(oversized, "limit"))))
}

///|
test "nonfinite spans, extrapolation distances and segment errors fail before export" {
  let options = CalibrationOptions::default()
  let pulses = (times : Array[Double]) => {
    times.map(t => { id: t.to_string(), device_s: t, reference_s: t, })
  }
  let huge = pulses([-1.0e308, 0.0, 1.0e308])
  let model = linear_fit(pulses([0.0, 1.0, 2.0]))
  assert_true(fails_clock_error(() => ignore(coverage(huge, [], options))))
  assert_true(
    fails_clock_error(() => ignore(fit_piecewise(huge, model, options))),
  )
  let late = [Event::new(1.0e308, label="far future")]
  let early = pulses([-1.6e308, -1.4e308, -1.2e308])
  assert_true(fails_clock_error(() => ignore(coverage(early, late, options))))
  let regular = pulses(Array::makei(24, i => i.to_double()))
  assert_true(
    fails_clock_error(() => {
      ignore(fit_piecewise(regular, { ..model, rate: 1.0e308, }, options))
    }),
  )
}

///|
test "public structs with nonfinite timestamps or invalid models are rejected" {
  let nan = 0.0 / 0.0
  let inf = 1.0 / 0.0
  let valid_ref = read_log("pulse_id,device_time_s\na,1\nb,2\nc,3\n")
  let valid_dev = read_log("pulse_id,device_time_s\na,1\nb,2\nc,3\n")
  let bad_ref : Array[Event] = [{ pulse_id: "a", time_s: nan, label: "", }]
  let bad_dev : Array[Event] = [{ pulse_id: "", time_s: inf, label: "x", }]
  assert_true(fails_clock_error(() => ignore(calibrate(bad_ref, valid_dev))))
  assert_true(fails_clock_error(() => ignore(calibrate(valid_ref, bad_dev))))
  assert_true(fails_clock_error(() => ignore(verify(bad_ref, valid_dev))))
  let good_model = calibrate(valid_ref, valid_dev).model
  assert_true(
    fails_clock_error(() => ignore(timeline_csv(bad_ref, valid_dev, good_model))),
  )
  assert_true(
    fails_clock_error(() => ignore(timeline_csv(valid_ref, bad_dev, good_model))),
  )
  assert_true(fails_clock_error(() => ignore(good_model.invert(nan))))
  assert_true(fails_clock_error(() => ignore(good_model.invert(inf))))

  let invalid_models : Array[ClockModel] = [
    { ..good_model, device_origin_s: nan, },
    { ..good_model, reference_origin_s: inf, },
    { ..good_model, rate: 0.0, },
    { ..good_model, rate: -1.0, },
    { ..good_model, rate: nan, },
    { ..good_model, start_rate: Some(1.0), },
    { ..good_model, end_rate: Some(1.0), },
    {
      ..good_model,
      correction_knots: ReadOnlyArray::from_array([
        { device_time_s: 1.0, correction_s: 0.0, },
        { device_time_s: 1.0, correction_s: 0.0, },
      ]),
    },
    {
      ..good_model,
      correction_knots: ReadOnlyArray::from_array([
        { device_time_s: 1.0, correction_s: nan, },
      ]),
    },
    {
      ..good_model,
      correction_knots: ReadOnlyArray::from_array([
        { device_time_s: 1.0, correction_s: 0.0, },
      ]),
      start_rate: Some(-0.5),
    },
    {
      ..good_model,
      correction_knots: ReadOnlyArray::from_array([
        { device_time_s: 1.0, correction_s: 0.0, },
      ]),
      end_rate: Some(0.0),
    },
    {
      ..good_model,
      correction_knots: ReadOnlyArray::from_array(
        Array::makei(97, i => {
          device_time_s: i.to_double(),
          correction_s: 0.0,
        }),
      ),
    },
  ]
  for model in invalid_models {
    assert_true(fails_clock_error(() => ignore(model.invert(1.0))))
    assert_true(
      fails_clock_error(() => ignore(timeline_csv(valid_ref, valid_dev, model))),
    )
  }
}

///|
test "read_clock_model validates unknown fields, wrappers, knots, and FromJson errors" {
  let valid_wrapped = @json.parse(
    "{\"generator\":{\"name\":\"MoonClockSync\"},\"calibration\":{\"model\":{\"device_origin_s\":0,\"reference_origin_s\":10,\"rate\":1,\"correction_knots\":[{\"device_time_s\":0,\"correction_s\":0}],\"start_rate\":1,\"end_rate\":1}}}",
  )
  let loaded = read_clock_model(valid_wrapped)
  assert_eq(loaded.reference_origin_s, 10.0)
  assert_eq(loaded.start_rate, Some(1.0))

  let bad_inputs = [
    "123", "{\"calibration\":{\"other\":1}}", "{\"model\":42}", "{\"device_origin_s\":0,\"reference_origin_s\":0,\"rate\":1,\"unknown\":2}",
    "{\"device_origin_s\":0,\"reference_origin_s\":0,\"rate\":1,\"correction_knots\":[{\"device_time_s\":0,\"correction_s\":0,\"extra\":1}]}",
    "{\"device_origin_s\":0,\"reference_origin_s\":0,\"rate\":1,\"correction_knots\":\"bad\"}",
    "{\"device_origin_s\":0,\"reference_origin_s\":0,\"rate\":1,\"correction_knots\":[123]}",
    "{\"device_origin_s\":0,\"reference_origin_s\":0,\"rate\":1,\"start_rate\":1}",
    "{\"device_origin_s\":0,\"reference_origin_s\":0,\"rate\":1,\"correction_knots\":[{\"device_time_s\":0,\"correction_s\":0}],\"start_rate\":0}",
    "{\"device_origin_s\":0,\"reference_origin_s\":0}", "{\"device_origin_s\":0,\"reference_origin_s\":1e308,\"rate\":1,\"correction_knots\":[{\"device_time_s\":1e308,\"correction_s\":1e308}]}",
  ]
  for text in bad_inputs {
    let parsed = @json.parse(text)
    assert_true(fails_clock_error(() => ignore(read_clock_model(parsed))))
    let decode_failed = try {
      let _ : ClockModel = @json.from_json(parsed)
      false
    } catch {
      @json.JsonDecodeError(_) => true
    }
    assert_true(decode_failed)
  }

  let too_many_knots = Array::makei(97, i => {
    Json::object(
      Map([
        ("device_time_s", Json::number(i.to_double())),
        ("correction_s", Json::number(0.0)),
      ]),
    )
  })
  let over_limit = Json::object(
    Map([
      ("device_origin_s", Json::number(0.0)),
      ("reference_origin_s", Json::number(0.0)),
      ("rate", Json::number(1.0)),
      ("correction_knots", Json::array(too_many_knots)),
    ]),
  )
  assert_true(fails_clock_error(() => ignore(read_clock_model(over_limit))))

  let overflow_inverse : ClockModel = {
    device_origin_s: 0.0,
    reference_origin_s: 0.0,
    rate: 1.0e-300,
    correction_knots: [],
    start_rate: None,
    end_rate: None,
  }
  assert_true(fails_clock_error(() => ignore(overflow_inverse.invert(1.0e300))))
}

///|
test "CalibrationOptions JSON round-trip and validation rejects invalid values" {
  let custom : CalibrationOptions = {
    mad_multiplier: 4.5,
    outlier_floor_ms: 0.25,
    window_count: Some(10),
    min_window_pulses: 5,
    long_gap_multiplier: 3.0,
    auto_min_p95_ratio: 0.2,
    auto_min_p95_ms: 0.005,
    local_end_rates: true,
  }
  let round_tripped : CalibrationOptions = @json.from_json(Json(custom))
  assert_eq(round_tripped.mad_multiplier, 4.5)
  assert_eq(round_tripped.outlier_floor_ms, 0.25)
  assert_eq(round_tripped.window_count, Some(10))
  assert_eq(round_tripped.min_window_pulses, 5)
  assert_eq(round_tripped.long_gap_multiplier, 3.0)
  assert_eq(round_tripped.auto_min_p95_ratio, 0.2)
  assert_eq(round_tripped.auto_min_p95_ms, 0.005)
  assert_eq(round_tripped.local_end_rates, true)

  let bad_json = [
    "[]", "{\"unknown_key\":1}", "{\"mad_multiplier\":0}", "{\"outlier_floor_ms\":0}",
    "{\"min_window_pulses\":1}", "{\"min_window_pulses\":1.5}", "{\"window_count\":2}",
    "{\"window_count\":97}", "{\"long_gap_multiplier\":0.5}", "{\"auto_min_p95_ratio\":1.5}",
    "{\"auto_min_p95_ms\":-0.1}", "{\"local_end_rates\":\"yes\"}",
  ]
  for text in bad_json {
    let parsed = @json.parse(text)
    assert_true(
      fails_clock_error(() => ignore(read_calibration_options(parsed))),
    )
    let decode_failed = try {
      let _ : CalibrationOptions = @json.from_json(parsed)
      false
    } catch {
      @json.JsonDecodeError(_) => true
    }
    assert_true(decode_failed)
  }

  let log = read_log(
    "pulse_id,device_time_s\na,0\nb,1\nc,2\nd,3\ne,4\nf,5\ng,6\nh,7\n",
  )
  let auto_configured = calibrate_configured(
    log,
    log,
    Auto,
    CalibrationOptions::default(),
  )
  assert_true(auto_configured.auto_selection is Some(_))
  let verified = verify_configured(log, log, CalibrationOptions::default())
  assert_eq(verified.matched_pulses, 8)
}

///|
test "CSV, Event, EdgeLog, and EdgeMatching error boundaries are covered" {
  // Event::new validation
  assert_true(fails_clock_error(() => ignore(Event::new(0.0 / 0.0, label="x"))))
  assert_true(fails_clock_error(() => ignore(Event::new(1.0))))

  // Missing header, duplicate header, trailing quote text, >256 columns
  assert_true(fails_clock_error(() => ignore(read_log("   \n\n"))))
  assert_true(
    fails_clock_error(() => {
      ignore(read_log("pulse_id,pulse_id,device_time_s\na,b,1\n"))
    }),
  )
  assert_true(
    fails_clock_error(() => {
      ignore(read_log("pulse_id,device_time_s\n\"a\"x,1\n"))
    }),
  )
  let wide = StringBuilder()
  for i in 0..<257 {
    if i > 0 {
      wide.write_char(',')
    }
    wide.write_string("c\{i}")
  }
  assert_true(fails_clock_error(() => ignore(read_log(wide.to_string()))))

  // Missing required columns in read_log and read_device_log
  assert_true(fails_clock_error(() => ignore(read_log("pulse_id\na\n"))))
  assert_true(fails_clock_error(() => ignore(read_log("device_time_s\n1\n"))))
  assert_true(fails_clock_error(() => ignore(read_device_log("event\nhi\n"))))
  assert_true(
    fails_clock_error(() => ignore(read_device_log("device_time_s\n1\n"))),
  )

  // CSV quote escaping and aligned time overflow
  let q_ref = [Event::new(1.0, pulse_id="a", label="say \"hi\"")]
  let q_dev = [Event::new(1.0, pulse_id="a")]
  let id_model : ClockModel = {
    device_origin_s: 0.0,
    reference_origin_s: 0.0,
    rate: 1.0,
    correction_knots: [],
    start_rate: None,
    end_rate: None,
  }
  let exported = timeline_csv(q_ref, q_dev, id_model)
  assert_true(exported.contains("\"say \"\"hi\"\"\""))
  let big_model = { ..id_model, rate: 1.0e300, }
  let big_dev = [Event::new(1.0e300, pulse_id="a")]
  assert_true(
    fails_clock_error(() => ignore(timeline_csv([], big_dev, big_model))),
  )

  // Duplicate reference pulse IDs passed directly to pair_logs
  let dup_ref = [
    Event::new(1.0, pulse_id="p1"),
    Event::new(2.0, pulse_id="p1"),
    Event::new(3.0, pulse_id="p2"),
  ]
  assert_true(fails_clock_error(() => ignore(calibrate(dup_ref, dup_ref))))

  // Edge log and anchor error paths
  assert_true(fails_clock_error(() => ignore(read_edge_log("other\n1\n"))))
  assert_true(
    fails_clock_error(() => ignore(read_pulse_anchors("reference_pulse\n1\n"))),
  )
  assert_true(
    fails_clock_error(() => {
      ignore(read_pulse_anchors("reference_pulse,device_pulse\nabc,1\n"))
    }),
  )
  assert_true(
    fails_clock_error(() => {
      ignore(read_pulse_anchors("reference_pulse,device_pulse\n0,1\n"))
    }),
  )
  assert_true(
    fails_clock_error(() => ignore(EdgeTrace::from_pulse_times([1.0, 1.0]))),
  )

  // Edge matching option validation and rate-bound rejection
  let trace = EdgeTrace::from_pulse_times([0.0, 1.0, 2.0])
  let anchors = [
    { reference_pulse: 1, device_pulse: 1, },
    { reference_pulse: 3, device_pulse: 3, },
  ]
  assert_true(
    fails_clock_error(() => {
      ignore(
        match_edges_configured(trace, trace, anchors, 1.0, {
          ..EdgeMatchingOptions::default(),
          extrapolate_s: -1.0,
        }),
      )
    }),
  )
  assert_true(
    fails_clock_error(() => {
      ignore(
        match_edges_configured(trace, trace, anchors, 1.0, {
          ..EdgeMatchingOptions::default(),
          max_rate_ppm: Some(0.0),
        }),
      )
    }),
  )
  assert_true(
    fails_clock_error(() => {
      ignore(
        match_edges_configured(trace, trace, anchors, 1.0, {
          ..EdgeMatchingOptions::default(),
          refine: true,
        }),
      )
    }),
  )
  let fast = EdgeTrace::from_pulse_times([0.0, 2.0, 4.0])
  assert_true(
    fails_clock_error(() => {
      ignore(
        match_edges_configured(fast, trace, anchors, 1.0, {
          ..EdgeMatchingOptions::default(),
          max_rate_ppm: Some(100.0),
        }),
      )
    }),
  )
}

///|
test "remaining numerical boundary guards in CSV, screening, piecewise, coverage, auto, and edge matching" {
  // csv.mbt: parse_double accepts NaN/Infinity strings; read_timestamp must reject them
  assert_true(
    fails_clock_error(() => ignore(read_log("pulse_id,device_time_s\na,NaN\n"))),
  )
  assert_true(
    fails_clock_error(() => {
      ignore(read_log("pulse_id,device_time_s\na,Infinity\n"))
    }),
  )

  // calibration.mbt: screen_pairs rejects when majority of split-pair slopes are non-positive
  let reversed_ref = Array::makei(8, i => {
    Event::new(i.to_double(), pulse_id="r\{i}")
  })
  let reversed_dev = Array::makei(8, i => {
    Event::new((10 - i).to_double(), pulse_id="r\{i}")
  })
  assert_true(
    fails_clock_error(() => ignore(calibrate(reversed_ref, reversed_dev))),
  )

  // calibration.mbt: fall back to the center when neighbour spans are zero
  let tied_ref = Array::makei(10, i => {
    let t = if i < 7 { 1.0 } else { i.to_double() }
    Event::new(t, pulse_id="t\{i}")
  })
  let tied_dev = Array::makei(10, i => {
    Event::new(i.to_double(), pulse_id="t\{i}")
  })
  assert_true(fails_clock_error(() => ignore(calibrate(tied_ref, tied_dev))))

  // piecewise.mbt: pulses clustered into only 2 windows fail min-3-populated-windows check
  let clustered_ref : Array[Event] = []
  let clustered_dev : Array[Event] = []
  for i in 0..<24 {
    let t = if i < 12 { i.to_double() } else { 1000.0 + i.to_double() }
    clustered_ref.push(Event::new(t, pulse_id="c\{i}"))
    clustered_dev.push(Event::new(t, pulse_id="c\{i}"))
  }
  assert_true(
    fails_clock_error(() => {
      ignore(calibrate_piecewise(clustered_ref, clustered_dev))
    }),
  )

  // automatic.mbt: first_fifth extrapolation distance rejection
  let curve_ref : Array[Event] = []
  let curve_dev : Array[Event] = []
  for i in 0..<240 {
    let t = i.to_double()
    curve_ref.push(
      Event::new(18.0 + t * 1.00004 + t * t * 0.00000025, pulse_id="a\{i}"),
    )
    curve_dev.push(Event::new(t, pulse_id="a\{i}"))
  }
  curve_dev.push(Event::new(-500.0, label="early event"))
  let early_auto = calibrate_auto(curve_ref, curve_dev)
  guard early_auto.auto_selection is Some(sel) else {
    fail("expected auto_selection")
  }
  assert_eq(sel.selected_model, "linear")
  assert_true(sel.reason.contains("first"))

  // edge_matching.mbt: span overflow and non-finite rate_ppm
  let extreme_ref = EdgeTrace::from_pulse_times([-1.0e308, 0.0, 1.0e308])
  let normal_dev = EdgeTrace::from_pulse_times([0.0, 1.0, 2.0])
  let end_anchors = [
    { reference_pulse: 1, device_pulse: 1, },
    { reference_pulse: 3, device_pulse: 3, },
  ]
  assert_true(
    fails_clock_error(() => {
      ignore(match_edges(extreme_ref, normal_dev, end_anchors, 5.0))
    }),
  )
  let huge_ref = EdgeTrace::from_pulse_times([0.0, 1.0e300, 2.0e300])
  let tiny_dev = EdgeTrace::from_pulse_times([0.0, 1.0e-10, 2.0e-10])
  let huge_match = match_edges(huge_ref, tiny_dev, end_anchors, 5.0)
  assert_eq(huge_match.report.intervals[0].rate_ppm, None)

  // coverage.mbt: long_gap_threshold_s becomes None when spacing * multiplier overflows
  let huge_cov_ref = [
    Event::new(0.0, pulse_id="h1"),
    Event::new(1.0e150, pulse_id="h2"),
    Event::new(2.0e150, pulse_id="h3"),
  ]
  let huge_cov = calibrate_configured(huge_cov_ref, huge_cov_ref, Linear, {
    ..CalibrationOptions::default(),
    long_gap_multiplier: 1.0e200,
  })
  assert_eq(huge_cov.coverage.long_gap_threshold_s, None)

  // verification.mbt: walk_outward tail gap after >= 6 accepted pulses triggers boundary_tangent
  let gap_ref : Array[Event] = []
  let gap_dev : Array[Event] = []
  for i in 0..<200 {
    let t = if i >= 170 { i.to_double() + 30.0 } else { i.to_double() }
    gap_ref.push(Event::new(10.0 + t * 1.00002, pulse_id="g\{i}"))
    gap_dev.push(Event::new(t, pulse_id="g\{i}"))
  }
  let gap_ver = verify(gap_ref, gap_dev)
  assert_true(
    gap_ver.final_fifth.tested_after_anchor_s is Some(dist) && dist > 60.0,
  )
}
