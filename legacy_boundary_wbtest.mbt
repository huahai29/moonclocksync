///|
test "screening distinguishes overflow in residuals from overflow around their median" {
  // All six inputs are finite. Two forward half-record differences establish
  // a positive rate in spite of the damaged clock. In the second log only,
  // three residuals survive (-12.5, 13.5, -11.5 in units of 1e307 s), but
  // subtracting the median overflows for the positive one.
  for
    (times, expected) in [
      ([-12, 11, -10, -11, 12, 10], "finite residuals"),
      ([12, -5, 10, -12, -2, 11], "finite local deviations"),
    ] {
    let (reference, device) = audit_logs(6, i => i.to_double() * 1.0e307, i => {
      times[i].to_double() * 1.0e307
    })
    let reason = try {
      ignore(calibrate(reference, device))
      ""
    } catch {
      CalibrationError(reason) => reason
      InvalidInput(_, _) => ""
    }
    assert_true(reason.contains(expected))
  }
}

///|
test "auto retains successful holdouts when the full record loses its last supported window" {
  let times = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 25, 26, 27]
  let (reference, device) = audit_logs(
    times.length(),
    i => {
      let t = times[i].to_double()
      let fault = if i == 15 { 0.001 } else { 0.0 }
      t * 10.0 + t * t * 0.000025 + fault
    },
    i => times[i].to_double() * 10.0,
  )
  let options = { ..CalibrationOptions::default(), min_window_pulses: 3, }
  // Both interior splits retain the three anchors after the gap. Screening
  // the full log rejects the final pulse, leaving just two in the last bin.
  let fitted = calibrate_configured(reference, device, Auto, options)
  let selection = fitted.auto_selection.unwrap()
  let validation = selection.validation.unwrap()
  for fold in [validation.interleaved, validation.middle_fifth] {
    assert_true(
      fold.piecewise.unwrap().p95_ms < fold.screened_linear.unwrap().p95_ms,
    )
  }
  assert_eq(fitted.rejected_ids, ["15"])
  assert_eq(selection.selected_model, "linear")
  assert_true(selection.reason.contains("Full-data piecewise fit unavailable"))
  assert_true(selection.reason.contains("at least three windows"))
  assert_true(fitted.model.correction_knots.is_empty())
  let linear = calibrate_configured(reference, device, Linear, options)
  assert_eq(fitted.model.to_json(), linear.model.to_json())
}

///|
test "a long gap can bias only one endpoint of a healthy isolated pair" {
  // A quadratic clock has linear instantaneous drift. Its two flanking
  // secants determine the exact mean rate across the missing interval.
  for sign in [-1.0, 1.0] {
    for gap in [60, 70, 80, 90, 100, 120, 130] {
      let stamp = (i : Int32) => {
        let k = if sign < 0 { 9 - i } else { i }
        let t = if k < 8 { 10 * k } else { 70 + gap + (k - 8) * 10 }
        t.to_double() * sign
      }
      let edge = if sign < 0 { 0 } else { 9 }
      for fault in [0.0, 0.01, -0.01] {
        let (reference, device) = audit_logs(
          10,
          i => {
            let t = stamp(i)
            t + 1.0e-7 * t * t + (if i == edge { fault } else { 0.0 })
          },
          stamp,
        )
        let fit = calibrate(reference, device)
        if fault == 0 {
          assert_eq(fit.rejected_ids, [])
          assert_eq(fit.coverage.long_gaps, 1)
        } else {
          assert_true(fit.rejected_ids.contains(edge.to_string()))
        }
      }
    }
  }
}
