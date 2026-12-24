///|
#derive(ToJson)
pub struct AnchorGap {
  start_device_s : Double
  end_device_s : Double
  duration_s : Double
}

///|
pub extend AnchorGap with ToJson::{to_json}

///|
#derive(ToJson)
pub struct CalibrationCoverage {
  usable_pulses : Int32
  median_anchor_spacing_s : Double
  largest_anchor_gap : AnchorGap
  long_gap_threshold_s : Double?
  long_gaps : Int32
  device_rows_before : Int32
  device_rows_after : Int32
  device_rows_in_long_gaps : Int32
  device_rows_in_knotted_region : Int32?
  max_before_s : Double
  max_after_s : Double
  max_event_before_s : Double
  max_event_after_s : Double
}

///|
pub extend CalibrationCoverage with ToJson::{to_json}

///|
fn inside_gap(gaps : Array[AnchorGap], time_s : Double) -> Bool {
  // Search by right endpoint, then check the left endpoint of that gap.
  let mut left = 0
  let mut right = gaps.length()
  while left < right {
    let mid = left + (right - left) / 2
    if gaps[mid].end_device_s <= time_s {
      left = mid + 1
    } else {
      right = mid
    }
  }
  left < gaps.length() && gaps[left].start_device_s < time_s
}

///|
fn coverage(
  inliers : Array[Pair],
  device : Array[Event],
  options : CalibrationOptions,
) -> CalibrationCoverage raise ClockError {
  let spacings = Array::makei(inliers.length() - 1, i => {
    inliers[i + 1].device_s - inliers[i].device_s
  })
  let first = inliers[0].device_s
  let last = inliers[inliers.length() - 1].device_s
  guard (last - first).is_finite() else {
    raise CalibrationError("Calibration coverage span overflowed")
  }
  let mut largest = {
    start_device_s: first,
    end_device_s: inliers[1].device_s,
    duration_s: spacings[0],
  }
  let spacing = median_in_place(spacings)
  let threshold = spacing * options.long_gap_multiplier
  // Rounding affects both the gap and the cadence used to derive the
  // threshold. Never hide a difference of half a sampling period or more.
  let resolution = first.abs().max(last.abs()) * DOUBLE_EPSILON
  let gap_slack = (resolution * (options.long_gap_multiplier + 1.0)).min(
    spacing * 0.5,
  )
  let long_gaps : Array[AnchorGap] = []
  for i in 1..<inliers.length() {
    let start_device_s = inliers[i - 1].device_s
    let end_device_s = inliers[i].device_s
    let duration_s = end_device_s - start_device_s
    if duration_s > largest.duration_s {
      largest = { start_device_s, end_device_s, duration_s, }
    }
    if duration_s - threshold > gap_slack {
      long_gaps.push({ start_device_s, end_device_s, duration_s, })
    }
  }
  let mut device_rows_before = 0
  let mut device_rows_after = 0
  let mut device_rows_in_long_gaps = 0
  let mut max_before_s = 0.0
  let mut max_after_s = 0.0
  let mut max_event_before_s = 0.0
  let mut max_event_after_s = 0.0
  for row in device {
    let time_s = row.time_s
    if time_s < first {
      device_rows_before += 1
      let distance = first - time_s
      max_before_s = max_before_s.max(distance)
      if row.pulse_id.is_empty() {
        max_event_before_s = max_event_before_s.max(distance)
      }
    } else if time_s > last {
      device_rows_after += 1
      let distance = time_s - last
      max_after_s = max_after_s.max(distance)
      if row.pulse_id.is_empty() {
        max_event_after_s = max_event_after_s.max(distance)
      }
    } else if inside_gap(long_gaps, time_s) {
      device_rows_in_long_gaps += 1
    }
  }
  guard max_before_s.is_finite() && max_after_s.is_finite() else {
    raise CalibrationError(
      "Distance outside the calibration interval overflowed",
    )
  }
  {
    usable_pulses: inliers.length(),
    median_anchor_spacing_s: spacing,
    largest_anchor_gap: largest,
    long_gap_threshold_s: if threshold.is_finite() {
      Some(threshold)
    } else {
      None
    },
    long_gaps: long_gaps.length(),
    device_rows_before,
    device_rows_after,
    device_rows_in_long_gaps,
    device_rows_in_knotted_region: None,
    max_before_s,
    max_after_s,
    max_event_before_s,
    max_event_after_s,
  }
}

///|
fn with_knot_coverage(
  report : CalibrationCoverage,
  model : ClockModel,
  device : Array[Event],
) -> CalibrationCoverage {
  let knots = model.correction_knots
  if knots.is_empty() {
    return report
  }
  let first = knots[0].device_time_s
  let last = knots[knots.length() - 1].device_time_s
  let count = device.fold(init=0, (sum, event) => {
    if event.time_s >= first && event.time_s <= last {
      sum + 1
    } else {
      sum
    }
  })
  { ..report, device_rows_in_knotted_region: Some(count), }
}
