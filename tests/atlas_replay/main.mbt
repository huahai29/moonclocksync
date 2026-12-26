///|
// Only disk access and the expected file digest cross the host boundary.
extern "js" fn read_timing(path : String, digest : String) -> String =
  #| (path, digest) => {
  #|   const fs = process.getBuiltinModule("node:fs");
  #|   const crypto = process.getBuiltinModule("node:crypto");
  #|   const raw = Buffer.alloc(43310 + 1);
  #|   const fd = fs.openSync(path, fs.constants.O_RDONLY | (fs.constants.O_NONBLOCK ?? 0));
  #|   let used = 0;
  #|   try {
  #|     if (!fs.fstatSync(fd).isFile()) throw new Error("Expected a regular file");
  #|     while (used < raw.length) {
  #|       const n = fs.readSync(fd, raw, used, raw.length - used, null);
  #|       if (!n) break;
  #|       used += n;
  #|     }
  #|   } finally { fs.closeSync(fd); }
  #|   if (used !== raw.length - 1) throw new Error("Unexpected Atlas fixture length");
  #|   const data = raw.subarray(0, used);
  #|   if (crypto.createHash("sha256").update(data).digest("hex") !== digest)
  #|     throw new Error("Unexpected Atlas timing fixture");
  #|   return data.toString("ascii");
  #| }

///|
const RATE : Double = 100.0

///|
const JITTER_MS : Double = 50.0

///|
const BUDGET_MS : Double = 108.0

///|
const MIN_SAMPLES : Int32 = 6

///|
const DIGEST : String = "ddfef4236b13f6b735b6ba53d14910c8236932c8d92e1355e961aa43374f6846"

///|
// Interleave independent probes in reference-time order. Only the next
// even sample of each probe may be selected. A reset within one probe
// therefore cannot be hidden by sorting the complete set of timestamps.
fn training(probes : Array[Series]) -> Array[@clock.ClockMark] {
  let marks : Array[@clock.ClockMark] = []
  let next = Array::make(probes.length(), 0)
  while true {
    let mut index = -1
    for i, probe in probes.iter2() {
      if next[i] < probe.samples.length() &&
        (
          index < 0 ||
          probe.samples[next[i]].reference <
          probes[index].samples[next[index]].reference
        ) {
        index = i
      }
    }
    if index < 0 {
      break
    }
    let x = probes[index].samples[next[index]]
    marks.push({ clock: "server", pulse_id: x.id, time_s: x.reference, })
    marks.push({ clock: x.clock, pulse_id: x.id, time_s: x.midpoint, })
    next[index] += 2
  }
  marks
}

///|
fn evaluate(probes : Array[Series]) -> Json raise {
  let policy = @clock.SyncPolicy::new(
    "server",
    max_rate_ppm=RATE,
    anchor_error_ms=JITTER_MS,
    max_error_ms=BUDGET_MS,
  )
  let marks = training(probes)
  let snapshot = policy.fit(marks)
  let events : Array[@clock.ClockEvent] = []
  let truth : Map[String, Exchange] = Map([])
  for probe in probes {
    for i = 1; i < probe.samples.length(); i = i + 2 {
      let x = probe.samples[i]
      events.push({ id: x.id, clock: x.clock, time_s: x.midpoint, })
      truth.set(x.id, x)
    }
  }
  let report = snapshot.align(events)
  assert_eq(Json(report), Json(policy.align(marks, events)))
  let missed = []
  let adjusted_misses = []
  let insufficient = []
  let shifted_inside = []
  let mut peak = 0.0
  let mut peak_id = ""
  let mut max_bound = 0.0
  for e in report.events {
    let x = truth[e.id]
    let t = x.reference
    if t < e.earliest_s || t > e.latest_s {
      missed.push(e.id)
    }
    // The server received the request somewhere inside the local
    // send/arrival span. Convert its half width to reference seconds.
    let allowance = x.half_span * (1.0 + RATE / 1_000_000.0)
    let left = e.earliest_s - allowance
    let right = e.latest_s + allowance
    if t < left || t > right {
      adjusted_misses.push(e.id)
    }
    if t + 1.0 >= left && t + 1.0 <= right {
      shifted_inside.push(e.id)
    }
    let error = (e.aligned_time_s - t).abs() * 1000
    if error > peak || peak_id.is_empty() {
      peak_id = x.id
      peak = error
    }
    max_bound = max_bound.max(e.worst_error_ms)
    if e.status != Passed {
      insufficient.push(e.id)
    }
  }
  // Joint projection is atomic. A failed fit cannot silently turn into
  // a perfect score over an empty subset.
  assert_true(
    report.events.is_empty() || report.events.length() == events.length(),
  )
  let unscored = if report.events.is_empty() {
    events.map(e => e.id)
  } else {
    []
  }
  let controls : Array[Json] = []
  for probe in probes {
    let bad = marks.copy()
    let pulse = probe.samples[0].id
    for i, m in bad.iter2() {
      if m.clock == "server" && m.pulse_id == pulse {
        bad[i] = { ..m, time_s: m.time_s + 1, }
        break
      }
    }
    let shifted = policy.fit(bad).align(events)
    controls.push({
      "pulse": Json(pulse),
      "status": Json(shifted.status),
      "reason": Json(shifted.reason),
      "conflict": Json(shifted.conflict),
      "faults": Json(shifted.faults),
    })
  }
  {
    "probes": Json(probes.map(p => p.clock)),
    "training_pairs": Json(marks.length() / 2),
    "withheld": Json(events.length()),
    "evaluated": Json(report.events.length()),
    "status": Json(report.status),
    "reason": Json(report.reason),
    "conflict": Json(report.conflict),
    "faults": Json(report.faults),
    "unscored": Json(unscored),
    "insufficient": Json(insufficient),
    "outside": Json(missed),
    "outside_with_half_span": Json(adjusted_misses),
    "peak_observed_ms": if peak_id.is_empty() {
      Json::null()
    } else {
      Json(peak)
    },
    "peak_id": if peak_id.is_empty() {
      Json::null()
    } else {
      Json(peak_id)
    },
    "max_bound_ms": if peak_id.is_empty() {
      Json::null()
    } else {
      Json(max_bound)
    },
    "shifted_holdouts_still_inside": Json(shifted_inside),
    "shifted_training": Json(controls),
  }
}

///|
fn replay(records : Array[Record]) -> Json raise {
  let groups = group(records)
  let selection : Array[Json] = []
  let by_server : Map[Int32, Array[Series]] = Map([])
  let rejected : Map[String, Int32] = Map([])
  let mut accepted = 0
  let mut included = 0
  for probe in groups {
    let eligible = probe.samples.length() >= MIN_SAMPLES
    accepted += probe.samples.length()
    for reason, ids in probe.rejected.iter2() {
      rejected.set(reason, rejected.get(reason).unwrap_or(0) + ids.length())
    }
    selection.push({
      "server": Json(probe.server),
      "probe": Json(probe.clock),
      "records": Json(probe.records),
      "accepted": Json(probe.samples.length()),
      "rejected": Json(probe.rejected),
      "eligible": Json(eligible),
    })
    if eligible {
      included += probe.samples.length()
      if !by_server.contains(probe.server) {
        by_server.set(probe.server, [])
      }
      by_server[probe.server].push(probe)
    }
  }
  let results : Array[Json] = []
  for server, probes in by_server.iter2() {
    results.push({ "server": Json(server), "joint": evaluate(probes) })
  }
  {
    "generator": @clock.provenance_json(),
    "measurement": 80845985,
    "start_utc": "2024-11-01T00:00:00Z",
    "stop_exclusive_utc": "2024-11-01T01:00:00Z",
    "timing_sha256": Json(DIGEST),
    "records": Json(records.length()),
    "accepted": Json(accepted),
    "included": Json(included),
    "rejected_counts": Json(rejected),
    "min_valid_records": Json(MIN_SAMPLES),
    "max_round_trip_s": Json(MAX_SPAN_S),
    "max_rate_ppm": Json(RATE),
    "anchor_error_ms": Json(JITTER_MS),
    "max_error_ms": Json(BUDGET_MS),
    "selection": Json(selection),
    "groups": Json(results),
  }
}

///|
// Preserve the measured result, including the over-budget event. Check
// the regression only after printing, so a failure remains diagnosable.
fn matches_baseline(report : Json) -> Bool {
  guard report
    is {
      "records": 236,
      "accepted": 217,
      "included": 217,
      "rejected_counts": { "timeout": 19, .. },
      "groups": [
        { "server": 1, "joint": first, .. },
        { "server": 2, "joint": second, .. },
      ],
      ..
    } else {
    return false
  }
  for group in [first, second] {
    guard group
      is {
        "outside": [],
        "outside_with_half_span": [],
        "unscored": [],
        "shifted_holdouts_still_inside": [],
        "shifted_training": Array(controls),
        "probes": Array(probes),
        ..
      } else {
      return false
    }
    if controls.length() != probes.length() ||
      !controls.iter().all(c => c is { "reason": "inconsistent_clocks", .. }) {
      return false
    }
  }
  first
  is {
    "probes": ["P2", "P3", "P4"],
    "status": "insufficient",
    "reason": "uncertainty_exceeds_budget",
    "insufficient": ["P3-3270"],
    "training_pairs": 82,
    "evaluated": 80,
    ..
  } &&
  second
  is {
    "probes": ["P1"],
    "status": "passed",
    "reason": "within_budget",
    "insufficient": [],
    "training_pairs": 28,
    "evaluated": 27,
    ..
  }
}

///|
fn main {
  guard @env.args()[2:] is [folder] else {
    abort("Expected a RIPE Atlas fixture directory")
  }
  let text = read_timing("\{folder}/timing.json", DIGEST)
  let report = replay(@json.from_json(@json.parse(text))) catch {
    _ => abort("Invalid RIPE Atlas replay")
  }
  println(report.stringify(indent=2))
  if !matches_baseline(report) {
    abort("RIPE Atlas replay changed")
  }
}
