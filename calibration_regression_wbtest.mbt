///|
fn audit_logs(
  count : Int32,
  reference_time : (Int32) -> Double,
  device_time : (Int32) -> Double,
  device_rows~ : String = "",
) -> (Array[Event], Array[Event]) raise ClockError {
  let reference = StringBuilder()
  let device = StringBuilder()
  reference.write_string("pulse_id,device_time_s,event\n")
  device.write_string("pulse_id,device_time_s,event\n")
  for i in 0..<count {
    reference.write_string("\{i},\{reference_time(i)},\n")
    device.write_string("\{i},\{device_time(i)},\n")
  }
  device.write_string(device_rows)
  (read_log(reference.to_string()), read_log(device.to_string()))
}

///|
test "extreme midpoint does not contaminate healthy residuals" {
  for extreme in [1.0e18, 1.0e308] {
    let (reference, device) = audit_logs(
      120,
      i => 100.0 + i.to_double() * 2.0,
      i => {
        if i == 60 {
          extreme
        } else if i == 12 {
          12.01
        } else {
          i.to_double()
        }
      },
    )
    let fitted = calibrate(reference, device)
    assert_eq(fitted.rejected_ids.length(), 2)
    assert_true(fitted.rejected_ids.contains("12"))
    assert_true(fitted.rejected_ids.contains("60"))
    assert_true((fitted.model.rate - 2.0).abs() < 0.0000000001)
  }
}

///|
test "ordinary OLS overflow preserves screened folds and auto validation" {
  let (reference, device) = audit_logs(120, i => 100.0 + i.to_double() * 2.0, i => {
    if i == 110 {
      1.0e155
    } else {
      i.to_double()
    }
  })
  let report = verify(reference, device)
  assert_true(report.interleaved.offset_and_drift is None)
  assert_true(report.interleaved.offset_and_drift_unavailable is Some(_))
  assert_true(report.interleaved.screened_linear is Some(_))
  assert_true(report.interleaved.piecewise is Some(_))
  let result = calibrate_auto(reference, device)
  guard result.auto_selection is Some(selection) else {
    fail("missing automatic selection")
  }
  assert_true(selection.validation is Some(_))
  assert_eq(result.rejected_ids, ["110"])
  assert_eq(result.coverage.device_rows_after, 1)
  assert_eq(result.coverage.max_event_after_s, 0.0)
}

///|
test "an overflowing baseline score only removes that score" {
  let (reference, device) = audit_logs(120, i => i.to_double() * 1.0e-100, i => {
    if i == 2 {
      1.0e307
    } else {
      i.to_double()
    }
  })
  let report = verify(reference, device)
  assert_true(report.interleaved.offset_only is None)
  assert_true(report.interleaved.offset_only_unavailable is Some(_))
  assert_true(report.interleaved.screened_linear is Some(_))
  assert_true(report.interleaved.piecewise is Some(_))
  assert_eq(report.final_fifth.test_count, 24)
}

///|
fn curved_reference(i : Int32) -> Double {
  curved_time(i.to_double())
}

///|
fn curved_time(t : Double) -> Double {
  18.0 + t * 1.00004 + t * t * 0.00000025
}

///|
test "unpaired and rejected pulses remain visible without forcing event extrapolation" {
  let (reference, device) = audit_logs(
    480,
    curved_reference,
    i => if i == 479 { 2000.0 } else { i.to_double() },
    device_rows="unpaired,2500,\n",
  )
  let fitted = calibrate_auto(reference, device)
  let support = fitted.coverage
  assert_eq(fitted.rejected_ids, ["479"])
  assert_eq(support.device_rows_after, 2)
  assert_eq(support.max_after_s, 2022.0)
  assert_eq(support.max_event_after_s, 0.0)
  assert_true(
    fitted.auto_selection is Some(selection) &&
    selection.selected_model == "piecewise",
  )
}

///|
test "bad held-out timestamps cannot enlarge the tested horizon" {
  let (reference, device) = audit_logs(
    480,
    curved_reference,
    i => if i == 479 { 2000.0 } else { i.to_double() },
    device_rows=",1990,late event\n",
  )
  let report = verify(reference, device).final_fifth
  assert_eq(report.test_count, 96)
  assert_true(
    report.tested_after_anchor_s is Some(distance) && distance <= 96.0,
  )
  assert_true(
    report.screened_linear is Some(errors) && errors.max_ms > 1_000_000.0,
  )
  let fitted = calibrate_auto(reference, device)
  assert_eq(fitted.coverage.max_event_after_s, 1512.0)
  assert_true(
    fitted.auto_selection is Some(selection) &&
    selection.selected_model == "linear",
  )
}

///|
test "smooth local drift is retained as signal instead of screened as an outlier" {
  let (reference, device) = audit_logs(
    1000,
    i => {
      let drift = (i - 799).max(0).to_double()
      125.0 + i.to_double() + 0.000001 * drift * drift
    },
    i => i.to_double(),
  )
  let linear = calibrate(reference, device)
  let fitted = calibrate_piecewise(reference, device)
  assert_true(fitted.rejected_ids.is_empty())
  assert_eq(fitted.coverage.usable_pulses, 1000)
  let t = 925.0
  let expected = 125.0 + t + 0.000001 * 126.0 * 126.0
  assert_true(
    (fitted.model.apply(t) - expected).abs() <
    (linear.model.apply(t) - expected).abs(),
  )
}

///|
test "80 evenly spaced pulses supply enough piecewise windows" {
  let (reference, device) = audit_logs(80, i => i.to_double(), i => {
    i.to_double()
  })
  let fitted = calibrate_piecewise(reference, device)
  assert_eq(fitted.model.correction_knots.length(), 10)
  assert_eq(fitted.model.apply(25.5), 25.5)
  assert_true(verify(reference, device).interleaved.piecewise is Some(_))
}

///|
test "screening failure has its own diagnostic and keeps ordinary baselines" {
  let (reference, device) = audit_logs(8, i => i.to_double() * 0.0001, i => {
    (if i == 4 { 3 } else { i }).to_double() * 0.0001
  })
  let fold = verify(reference, device).interleaved
  assert_true(fold.offset_and_drift is Some(_))
  assert_true(fold.screened_linear is None)
  assert_true(
    fold.screened_unavailable is Some(reason) && reason.contains("Pulse order"),
  )
  assert_true(fold.piecewise_unavailable is None)
}

///|
test "boundary gaps do not amplify local residual jitter into false rejections" {
  let jitter = (i : Int32) => if i % 2 == 0 { 0.00005 } else { -0.00005 }
  let (lead_ref, lead_dev) = audit_logs(
    81,
    i => (if i == 0 { 0.0 } else { 999.0 + i.to_double() }) + jitter(i),
    i => if i == 0 { 0.0 } else { 999.0 + i.to_double() },
  )
  assert_true(calibrate(lead_ref, lead_dev).rejected_ids.is_empty())

  let (trail_ref, trail_dev) = audit_logs(
    81,
    i => (if i == 80 { 1079.0 } else { i.to_double() }) + jitter(i),
    i => if i == 80 { 1079.0 } else { i.to_double() },
  )
  assert_true(calibrate(trail_ref, trail_dev).rejected_ids.is_empty())

  let (bad_ref, bad_dev) = audit_logs(
    81,
    i => {
      let base = if i == 0 { 0.0 } else { 999.0 + i.to_double() }
      base + (if i == 0 { 0.05 } else { jitter(i) })
    },
    i => if i == 0 { 0.0 } else { 999.0 + i.to_double() },
  )
  assert_eq(calibrate(bad_ref, bad_dev).rejected_ids, ["0"])
}

///|
test "burst rechecking cannot project small jitter across a remote boundary gap" {
  for reverse in [false, true] {
    for count in [1, 5, 10] {
      let index = (i : Int32) => if reverse { 159 - i } else { i }
      let stamp = (i : Int32) => {
        let k = index(i)
        let t = k.to_double() + (if k < count { 0.0 } else { 2000.0 })
        if reverse {
          -t
        } else {
          t
        }
      }
      let (reference, device) = audit_logs(
        160,
        i => stamp(i) + (index(i) % 16).to_double() * 0.000005,
        i => {
          stamp(i) + (if index(i) >= 12 && index(i) <= 14 { 0.01 } else { 0.0 })
        },
      )
      let expected = if reverse {
        ["145", "146", "147"]
      } else {
        ["12", "13", "14"]
      }
      assert_eq(calibrate(reference, device).rejected_ids, expected)
    }
  }
}

///|
test "tested distances preserve smooth nonlinear drift horizons" {
  let (curved_ref, curved_dev) = audit_logs(480, curved_reference, i => {
    i.to_double()
  })
  let curved_report = verify(curved_ref, curved_dev)
  assert_eq(curved_report.first_fifth.tested_before_anchor_s, Some(96.0))
  assert_eq(curved_report.final_fifth.tested_after_anchor_s, Some(96.0))

  let (drift_ref, drift_dev) = audit_logs(
    1000,
    i => {
      let drift = (i - 799).max(0).to_double()
      125.0 + i.to_double() + 0.000001 * drift * drift
    },
    i => i.to_double(),
  )
  let drift_report = verify(drift_ref, drift_dev)
  assert_true(
    drift_report.final_fifth.tested_after_anchor_s is Some(distance) &&
    distance >= 195.0,
  )
}

///|
test "coherent step jump after a gap does not count as tested extrapolation" {
  let gap_time = (i : Int32) => {
    (if i >= 384 { 200.0 } else { 0.0 }) + i.to_double()
  }
  for jump_s in [0.5, 0.005] {
    let (ref_jumped, dev_jumped) = audit_logs(
      480,
      i => curved_time(gap_time(i)) + (if i >= 384 { jump_s } else { 0.0 }),
      gap_time,
      device_rows=",733,event after jump\n",
    )
    let report = verify(ref_jumped, dev_jumped)
    assert_eq(report.final_fifth.tested_after_anchor_s, Some(0.0))
    let auto = calibrate_auto(ref_jumped, dev_jumped)
    assert_true(
      auto.auto_selection is Some(sel) && sel.selected_model == "linear",
    )
  }

  let (ref_clean, dev_clean) = audit_logs(
    480,
    i => curved_time(gap_time(i)),
    gap_time,
  )
  let clean_report = verify(ref_clean, dev_clean)
  assert_true(
    clean_report.final_fifth.tested_after_anchor_s is Some(distance) &&
    distance >= 290.0,
  )
}

///|
test "frequency change across a long gap still catches jumps and preserves smooth curves" {
  let jump_time = (i : Int32) => {
    if i < 384 {
      i.to_double()
    } else {
      584.0 + (i - 384).to_double() * 5.0
    }
  }
  let (ref_jump, dev_jump) = audit_logs(
    480,
    i => curved_time(jump_time(i)) + (if i >= 384 { 0.005 } else { 0.0 }),
    jump_time,
    device_rows=",1209,late event\n",
  )
  assert_eq(
    verify(ref_jump, dev_jump).final_fifth.tested_after_anchor_s,
    Some(0.0),
  )
  let auto = calibrate_auto(ref_jump, dev_jump)
  assert_true(
    auto.auto_selection is Some(sel) && sel.selected_model == "linear",
  )

  let fast_time = (i : Int32) => {
    if i < 384 {
      i.to_double()
    } else {
      584.0 + (i - 384).to_double() * 0.5
    }
  }
  let (ref_smooth, dev_smooth) = audit_logs(
    480,
    i => curved_time(fast_time(i)),
    fast_time,
  )
  let smooth_report = verify(ref_smooth, dev_smooth)
  assert_true(
    smooth_report.final_fifth.tested_after_anchor_s is Some(distance) &&
    distance >= 245.0,
  )
}

///|
test "a negative clock step cannot be masked by later curvature on either side" {
  for before in [false, true] {
    let (reference, device) = audit_logs(
      720,
      i => {
        let shifted = if before { i < 144 } else { i >= 576 }
        curved_reference(i) - (if shifted { 0.005 } else { 0.0 })
      },
      i => i.to_double(),
      device_rows=if before { ",-40,early\n" } else { ",759,late\n" },
    )
    let auto = calibrate_auto(reference, device).auto_selection.unwrap()
    let report = auto.validation.unwrap()
    if before {
      assert_eq(report.first_fifth.tested_before_anchor_s, Some(0.0))
    } else {
      assert_eq(report.final_fifth.tested_after_anchor_s, Some(0.0))
    }
    assert_eq(auto.selected_model, "linear")
  }
}

///|
test "a recovered clock does not erase a discontinuity inside a holdout" {
  let (reference, device) = audit_logs(
    480,
    i => curved_reference(i) + (if i >= 410 && i < 440 { 0.005 } else { 0.0 }),
    i => i.to_double(),
    device_rows=",519,late\n",
  )
  let auto = calibrate_auto(reference, device).auto_selection.unwrap()
  let fold = auto.validation.unwrap().final_fifth
  let distance = fold.tested_after_anchor_s.unwrap()
  assert_true(distance > 0.0 && distance < 27.0)
  assert_eq(fold.test_count, 96)
  assert_true(fold.screened_linear.unwrap().max_ms > 5.0)
  assert_eq(auto.selected_model, "linear")
}

///|
test "three consecutive failed observations bound both holdout directions" {
  for width in [2, 3, 16, 24] {
    let (reference, device) = audit_logs(
      480,
      i => {
        let bad = (i >= 70 - width && i < 70) || (i >= 410 && i < 410 + width)
        curved_reference(i) + (if bad { 0.005 } else { 0.0 })
      },
      i => i.to_double(),
    )
    let report = verify(reference, device)
    let expected = if width == 2 { 96.0 } else { 26.0 }
    assert_eq(report.first_fifth.tested_before_anchor_s, Some(expected))
    assert_eq(report.final_fifth.tested_after_anchor_s, Some(expected))
    assert_eq(report.first_fifth.test_count, 96)
    assert_eq(report.final_fifth.test_count, 96)
  }
}

///|
test "screening preserves clean neighbours around short timestamp bursts" {
  for start in [0, 12, 53] {
    for width in [2, 4, 7] {
      let (reference, device) = audit_logs(
        60,
        i => 20.0 + i.to_double() * 1.000075,
        i => {
          i.to_double() +
          (if i >= start && i < start + width { 0.02 } else { 0.0 })
        },
      )
      let fitted = calibrate(reference, device)
      assert_eq(
        fitted.rejected_ids,
        Array::makei(width, j => (start + j).to_string()),
      )
      assert_true((fitted.drift_ppm - 75.0).abs() < 1.0e-7)
      assert_eq(fitted.coverage.usable_pulses, 60 - width)
    }
  }
}

///|
test "an isolated bad pulse on each side of a burst does not erase good neighbours" {
  let faults = [17, 25, 26, 27, 28, 29, 30, 31, 43]
  for direction in [-1.0, 1.0] {
    let (reference, device) = audit_logs(
      60,
      i => 120.5 + 5.0 * i.to_double() * 1.000075,
      i => {
        let delta = if i == 43 {
          -0.022
        } else if faults.contains(i) {
          0.015
        } else {
          0.0
        }
        5.0 * i.to_double() + delta * direction
      },
    )
    let calibration = calibrate(reference, device)
    assert_eq(calibration.rejected_ids, faults.map(i => i.to_string()))
    assert_true((calibration.drift_ppm - 75.0).abs() < 1.0e-7)
  }
}

///|
test "near the recording boundary a previous burst cannot overwhelm the clean majority" {
  for mirror in [true, false] {
    let faults : Array[String] = []
    let (reference, device) = audit_logs(
      240,
      i => 12.0 + 1.00003 * i.to_double(),
      i => {
        let k = if mirror { 239 - i } else { i }
        if (k >= 100 && k < 124) || (k >= 190 && k < 214) {
          faults.push(i.to_string())
          i.to_double() + 0.005
        } else {
          i.to_double()
        }
      },
    )
    let result = calibrate(reference, device)
    assert_eq(result.rejected_ids.length(), 48)
    assert_eq(result.rejected_ids, faults)
  }
}

///|
test "coincident reference timestamps cannot change holdouts when logs are permuted" {
  let (reference, device) = audit_logs(
    40,
    i => if i == 7 { 6.0 } else { i.to_double() },
    i => i.to_double(),
  )
  let original = verify(reference, device)
  let reversed = verify(reference, Array::makei(40, i => device[39 - i]))
  assert_eq(Json(original), Json(reversed))
}

///|
test "timestamps on the configured screening threshold have a closed boundary" {
  for sign in [1.0, -1.0] {
    let (reference, device) = audit_logs(90, i => i.to_double(), i => {
      let shift = if [8, 20, 30, 50, 75].contains(i) {
        0.001
      } else if i == 60 {
        0.001000001
      } else {
        0.0
      }
      i.to_double() + sign * shift
    })
    let fitted = calibrate(reference, device)
    assert_eq(fitted.outlier_cutoff_ms, Some(1.0))
    assert_eq(fitted.rejected_ids, ["60"])
  }
}

///|
test "nonfinite drift and threshold arithmetic never reach a report" {
  let (reference, device) = audit_logs(3, i => i.to_double() * 1.0e150, i => {
    i.to_double() * 1.0e-155
  })
  assert_true(fails_clock_error(() => ignore(calibrate(reference, device))))
  let (ref_jitter, dev_jitter) = audit_logs(
    40,
    i => i.to_double() + (if i % 2 == 0 { 0.1 } else { -0.1 }),
    i => i.to_double(),
  )
  assert_true(
    fails_clock_error(() => {
      ignore(
        calibrate_configured(ref_jitter, dev_jitter, Linear, {
          ..CalibrationOptions::default(),
          mad_multiplier: 1.0e308,
        }),
      )
    }),
  )
}

///|
test "an exact one-ULP epoch offset survives rounding of the mean origin" {
  let tick = 1.0 / 4194304.0
  for epoch in [1700000000.0, -1700000000.0] {
    for n in [4, 8, 120] {
      let device = Array::makei(n, i => {
        Event::new(epoch + i.to_double() * (1.0 + tick), pulse_id=i.to_string())
      })
      let reference = device.map(d => {
        Event::new(d.time_s + tick, pulse_id=d.pulse_id)
      })
      let fit = calibrate(reference, device)
      assert_eq(fit.model.rate, 1.0)
      assert_eq(fit.model.reference_origin_s - fit.model.device_origin_s, tick)
      let check = check_model(fit.model, reference, device, max_error_ms=0.0)
      assert_eq(check.exceeded_pulses, Some(0))
    }
  }
}

///|
test "a two-pulse shift cannot bias short fits or eject a healthy neighbour" {
  for count in [10, 8, 9, 12, 15, 16, 20, 24] {
    for start in 0..<(count - 1) {
      for sign in [-1.0, 1.0] {
        let (reference, device) = audit_logs(
          count,
          i => 20.0 + i.to_double() * 1.000075,
          i => {
            i.to_double() +
            (if i == start || i == start + 1 { sign * 0.02 } else { 0.0 })
          },
        )
        let fitted = calibrate(reference, device)
        assert_eq(fitted.rejected_ids, [
          start.to_string(),
          (start + 1).to_string(),
        ])
        assert_true((fitted.drift_ppm - 75.0).abs() < 1.0e-7)
        // The edge of a recording may be a real step, not a temporary fault.
        let ends = if start == 0 || start + 2 == count { 1 } else { 2 }
        assert_eq(fitted.continuity.breaks, ends)
      }
    }
  }
}

///|
test "short fits retain smooth curvature and ordinary jitter" {
  for count in [8, 10, 12, 16, 24] {
    for curvature in [-0.000045, 0.0, 0.000045] {
      let (reference, device) = audit_logs(
        count,
        i => {
          let t = i.to_double()
          let jitter = (i % 3 - 1).to_double() * 0.00005
          20.0 + t * 1.000075 + curvature * t * t + jitter
        },
        i => i.to_double(),
      )
      assert_true(calibrate(reference, device).rejected_ids.is_empty())
    }
  }
}

///|
test "two remote pulses survive a smooth change in rate but expose a clock jump" {
  for count in [10, 80] {
    for leading in [true, false] {
      let remote = (i : Int32) => if leading { i < 2 } else { i >= count - 2 }
      let stamp = (i : Int32) => {
        i.to_double() +
        (if remote(i) { if leading { -300.0 } else { 300.0 } } else { 0.0 })
      }
      for step in [0.0, -0.02, 0.02] {
        let (reference, device) = audit_logs(
          count,
          i => curved_time(stamp(i)) + (if remote(i) { step } else { 0.0 }),
          stamp,
        )
        let fitted = calibrate(reference, device)
        if step == 0.0 {
          assert_true(fitted.rejected_ids.is_empty())
          assert_eq(fitted.coverage.long_gaps, 1)
        } else {
          let start = if leading { 0 } else { count - 2 }
          assert_eq(fitted.rejected_ids, [
            start.to_string(),
            (start + 1).to_string(),
          ])
          assert_true(fitted.continuity.breaks > 0)
        }
      }
    }
  }
}

///|
test "even medians retain subnormal ticks and never overflow finite endpoints" {
  let tick = 5.0e-324
  let huge = 1.7976931348623157e308
  for sign in [1.0, -1.0] {
    let small = sign * tick
    let large = sign * huge
    assert_eq(median_in_place([small, small]), small)
    assert_eq(median_in_place([small, 3.0 * small]), 2.0 * small)
    assert_eq(median_in_place([large, large]), large)
  }
  assert_eq(median_in_place([huge, -huge]), 0.0)
}
