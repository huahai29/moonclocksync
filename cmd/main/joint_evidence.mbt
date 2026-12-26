///|
// Use the same canonical zero as the constraint graph.
fn reading_key(clock : String, t : Double) -> (String, UInt64) {
  (clock, if t == 0 { 0UL } else { t.reinterpret_as_uint64() })
}

///|
// A physical CSV line belongs to a reading, not the shared pulse vertex.
// Clock/pulse is unique in a validated report. Only a continuous clock can
// participate in a conflict cycle, so (clock,time) is unique there too.
fn joint_evidence(
  r : @clock.JointReport,
  records : Array[(@clock.ClockMark, Int32)],
) -> String {
  if r.faults.is_empty() && r.conflict.is_empty() {
    return ""
  }
  let lines : Map[(String, String), Int32] = Map([])
  let readings : Map[(String, UInt64), (String, Int32)] = Map([])
  for (m, line) in records {
    lines.set((m.clock, m.pulse_id), line)
    readings.set(reading_key(m.clock, m.time_s), (m.pulse_id, line))
  }
  let out = StringBuilder()
  out.write_string(
    (
      #|<article class="evidence"><section><h2>异常证据</h2>
      #|<small>行号指向标记 CSV 中记录开始的物理行，从 1 计数，包含表头和空行。</small></section>
    ),
  )
  for fault in r.faults {
    let clock = fault.clock
    let a = fault.from_pulse
    let b = fault.to_pulse
    let item = diagnosis_text(fault.reason)
    out.write_string(
      (
        $|<section class="fault"><div><strong>\{html_text(clock)}</strong> · \{item}
        $|<small>标记表第 \{lines[(clock,a)]}、\{lines[(clock,b)]} 行</small></div>
        $|<div>\{html_text(a)} · \{fault.from_s} s <span aria-hidden="true">→</span> \{html_text(b)} · \{fault.to_s} s
      ),
    )
    if fault.reason is ("device_behind" | "device_ahead") {
      out.write_string(
        "<small>参考端 \{html_text(r.reference)} · 第 \{lines[(r.reference,a)]}、\{lines[(r.reference,b)]} 行</small>",
      )
    }
    out.write_string("</div><div>")
    if fault.excess_ms is Some(ms) {
      // Rounding a lower bound up would overstate a guaranteed excess.
      // Label a rounded estimate explicitly and keep the exact value available.
      if rounded_display(ms) == ms {
        out.write_string("<small>间隔至少超出</small><b>\{ms} ms</b>")
      } else {
        out.write_string(
          "<small>超出量下界约为</small><b title=\"\{ms} ms\">\{display_ms(ms)} ms</b>",
        )
      }
    } else {
      out.write_string("请回查原始记录")
    }
    out.write_string("</div></section>")
  }
  if !r.conflict.is_empty() {
    out.write_string(
      (
        $|<details><summary>冲突回路 · \{r.conflict.length() - 1} 条约束<span class="arrow">⌄</span></summary>
        $|<section><p>沿箭头检查每条读数和脉冲关联。回到起点时约束互相矛盾，单凭这条回路无法确定哪一行有误。</p>
        $|<ol class="trace">
      ),
    )
    for node in r.conflict {
      if node.pulse_id is Some(pulse) {
        out.write_string("<li><strong>脉冲 \{html_text(pulse)}</strong></li>")
      } else if node.clock is Some(clock) && node.time_s is Some(t) {
        let (id, line) = readings[reading_key(clock, t)]
        out.write_string(
          "<li>\{html_text(clock)} · \{html_text(id)} · \{t} s <small>标记表第 \{line} 行</small></li>",
        )
      }
    }
    out.write_string("</ol></section></details>")
    out.write_string("<section>")
    if r.repair_candidates.is_empty() {
      out.write_string(
        "没有仅移除一台非参考设备就能消除全部矛盾的方案。请检查多处读数。",
      )
    } else {
      out.write_string("<b>优先排查</b>")
      for clock in r.repair_candidates {
        out.write_string(" <strong>\{html_text(clock)}</strong>")
      }
      out.write_string(
        "<p>分别移除其中任意一台设备可消除矛盾，但仍可能使其他设备失去连接。未自动删除任何设备或标记。</p>",
      )
    }
    out.write_string("</section>")
  }
  out.write_string("</article>")
  out.to_string()
}

///|
// Show up to 100 rows. Draw the meter only from the reported budget and
// bound; never infer acceptance from a rounded label or a saturated bar.
fn joint_timeline(r : @clock.JointReport) -> String {
  if r.events.is_empty() {
    return ""
  }
  let mut failed = 0
  for e in r.events {
    if e.status != Passed {
      failed += 1
    }
  }
  let out = StringBuilder()
  out.write_string(
    (
      $|<article><section><h2>事件时间轴</h2>
      $|<small>共 \{r.events.length()} 条，\{failed} 条无法保证精度。误差条以 \{r.max_error_ms} ms 为满格。</small>
    ),
  )
  if r.events.length() > 100 || failed > 0 {
    out.write_string(
      "<small>优先展示未通过事件，最多 100 条。去掉 --html 可查看完整 JSON。</small>",
    )
  }
  out.write_string("</section>")
  let mut shown = 0
  for passed in [false, true] {
    for e in r.events {
      if shown >= 100 {
        break
      }
      if (e.status == Passed) != passed {
        continue
      }
      let (css, status) = report_status(e.status)
      let width = if e.worst_error_ms == 0.0 {
        0.0
      } else if e.worst_error_ms >= r.max_error_ms {
        100.0
      } else {
        e.worst_error_ms / r.max_error_ms * 100.0
      }
      out.write_string(
        (
          $|<section class="line \{css}">
          $|<div><b>\{html_text(e.id)}</b><small>\{html_text(e.clock)} · \{e.device_time_s} s</small></div>
          $|<div><small>校准时间 (s)</small>\{e.aligned_time_s}</div>
          $|<div><small>可行区间 (s)</small>[\{e.earliest_s}, \{e.latest_s}]</div>
          $|<div><small>最坏误差 (ms)</small>\{e.worst_error_ms} <span class="pill \{css}">\{status}</span>
          $|<div class="meter" aria-hidden="true"><i style="width:\{width}%"></i></div></div></section>
        ),
      )
      shown += 1
    }
  }
  out.write_string("</article>")
  out.to_string()
}
