///|
let report_csp : String = "default-src 'none';style-src 'unsafe-inline';base-uri 'none';form-action 'none'"

///|
// Standalone HTML. Only numerical scale positions enter CSS; user strings
// are isolated in text nodes. Native details keep the file usable offline.
fn html_text(value : String) -> String {
  value
  .replace_all(old="&", new="&amp;")
  .replace_all(old="<", new="&lt;")
  .replace_all(old=">", new="&gt;")
  .replace_all(old="\"", new="&quot;")
  .replace_all(old="'", new="&#39;")
}

///|
fn report_status(status : @clock.AuditStatus) -> (String, String) {
  match status {
    Passed => ("pass", "通过")
    Insufficient => ("open", "证据不足")
    Exceeded => ("over", "超限")
  }
}

///|
fn rounded_display(n : Double) -> Double {
  if n.abs() >= 0.0001 && n.abs() < 100000.0 {
    let v = (n.abs() * 10000.0 + 0.5).to_int().to_double() / 10000.0
    if n < 0 {
      -v
    } else {
      v
    }
  } else {
    n
  }
}

///|
fn display_ms(n : Double) -> String {
  rounded_display(n).to_string()
}

///|
// Preserve all comparisons with either limit and avoid collapsing a
// nonempty interval into a single displayed value.
fn display_range(lo : Double, hi : Double, d : @clock.DelayBound) -> String {
  let q = d.query
  let a = rounded_display(lo)
  let b = rounded_display(hi)
  fn same_side(x : Double, rounded : Double) -> Bool {
    x.compare(q.min_ms) == rounded.compare(q.min_ms) &&
    x.compare(q.max_ms) == rounded.compare(q.max_ms)
  }
  // Even an outward-rounded binary64 endpoint can coincide with a limit
  // which the exact interval strictly excludes.
  if d.reason == "above_maximum" && lo == q.max_ms {
    return "&gt; \{q.max_ms}"
  }
  if d.reason == "below_minimum" && hi == q.min_ms {
    return "&lt; \{q.min_ms}"
  }
  let compact = same_side(lo, a) && same_side(hi, b) && (lo == hi || a != b)
  if hi == lo {
    (if compact { a } else { lo }).to_string()
  } else if compact {
    "\{a} – \{b}"
  } else {
    "\{lo} – \{hi}"
  }
}

///|
fn evidence_path(
  nodes : Array[@clock.NetworkNode],
  path : Array[Int32],
) -> String {
  let b = StringBuilder()
  for i, j in path.iter2() {
    if i > 0 {
      b.write_string(" → ")
    }
    let n = nodes[j]
    if n.pulse_id is Some(id) {
      b.write_string("<strong>脉冲 \{html_text(id)}</strong>")
    } else {
      b.write_string("\{html_text(n.clock.unwrap())} @ \{n.time_s.unwrap()} s")
    }
  }
  b.to_string()
}

///|
priv struct DelayAxis {
  low : Double
  high : Double
}

///|
// Normalize before subtracting so an extreme signed range stays finite.
fn DelayAxis::bar(
  self : DelayAxis,
  lo : Double,
  hi : Double,
  style : String,
) -> String {
  let scale = self.low.abs().max(self.high.abs())
  let width = self.high / scale - self.low / scale
  let left = (lo / scale - self.low / scale) / width * 100.0
  let right = (self.high / scale - hi / scale) / width * 100.0
  "<i class='\{style}' style='left:\{left}%;right:\{right}%'></i>"
}

///|
fn add_delay(
  out : StringBuilder,
  d : @clock.DelayBound,
  nodes : Array[@clock.NetworkNode],
  axis : DelayAxis,
) -> Unit {
  let (style, label) = report_status(d.status)
  let q = d.query
  let window = axis.bar(q.min_ms, q.max_ms, "window")
  let (range, interval) = match (d.lower_ms, d.upper_ms) {
    (Some(lo), Some(hi)) => {
      let numbers = display_range(lo, hi, d)
      ("\{numbers} ms", axis.bar(lo, hi, "bound"))
    }
    _ => ("无连接", "")
  }
  let msg = match d.reason {
    "disconnected" =>
      "没有可用的同步路径。请补充一组能连接两个时钟的脉冲。"
    "below_minimum" =>
      "整个区间均低于允许下限。请检查事件顺序和设备编号。"
    "above_maximum" =>
      "整个区间均高于允许上限。请检查响应时间和脉冲对应关系。"
    "overlaps_limit" =>
      "区间跨过允许边界。可在事件附近补充同步脉冲后再判定。"
    _ =>
      "在给定漂移和读数误差范围内，所有可行延迟都落在允许区间内。"
  }
  out.write_string(
    (
      $|<details class="\{style}"><summary>
      $|<span><b>\{html_text(q.id)}</b><small>\{html_text(q.from_clock)} → \{html_text(q.to_clock)}</small></span>
      $|<span class="track" aria-hidden="true">\{window}\{interval}</span>
      $|<span class="value">\{range}<small>允许 \{q.min_ms} – \{q.max_ms} ms</small></span>
      $|<span class="pill">\{label}</span><span class="arrow" aria-hidden="true">⌄</span></summary>
      $|<section><b>\{msg}</b><p>起点 \{html_text(q.from_clock)} @ \{q.from_s} s　终点 \{html_text(q.to_clock)} @ \{q.to_s} s</p>
    ),
  )
  if d.lower_ms is Some(lo) && d.upper_ms is Some(hi) {
    out.write_string(
      (
        $|<p>下界 \{lo} ms · 反向路径<br>\{evidence_path(nodes,d.lower_path)}</p>
        $|<p>上界 \{hi} ms · 正向路径<br>\{evidence_path(nodes,d.upper_path)}</p>
      ),
    )
  }
  out.write_string("</section></details>")
}

///|
fn network_html(report : @clock.NetworkReport) -> String {
  let mut lower = 0.0
  let mut upper = 0.0
  let mut passed = 0
  let mut failed = 0
  for d in report.delays {
    lower = lower.min(d.lower_ms.unwrap_or(0.0)).min(d.query.min_ms)
    upper = upper.max(d.upper_ms.unwrap_or(0.0)).max(d.query.max_ms)
    if d.status == Passed {
      passed += 1
    }
    if d.status == Exceeded {
      failed += 1
    }
  }
  let axis : DelayAxis = if lower == upper {
    { low: -1, high: 1, }
  } else {
    { low: lower, high: upper, }
  }
  let (style, label) = report_status(report.status)
  let msg = if !report.conflict_cycle.is_empty() {
    "同步观测互相矛盾，已停止判定。"
  } else {
    "\{passed} 项通过　·　\{failed} 项超限　·　\{report.delays.length()-passed-failed} 项证据不足"
  }
  let out = StringBuilder()
  out.write_string(
    (
      $|<!doctype html><html lang="zh-CN"><head><meta charset="utf-8">
      $|<meta name="viewport" content="width=device-width, initial-scale=1">
      $|<meta http-equiv="Content-Security-Policy" content="\{report_csp}">
      $|<title>跨设备延迟报告 · MoonClockSync</title><style>\{report_css}</style></head><body><main>
      $|<header><svg width="34" height="26" viewBox="0 0 34 26" aria-hidden="true"><path d="M1 14H8L12 3L19 23L24 10L27 14H33" stroke="#087965" fill="none" stroke-width="3" stroke-linejoin="round"/></svg>
      $|MoonClockSync <span>v\{@clock.version()}</span></header>
      $|<div class="title \{style}"><h1>跨设备延迟报告</h1><span class="pill">\{label}</span></div>
      $|<p class="lead">\{msg}</p>
      $|<div class="stats"><span>设备时钟<b>\{report.clocks} 台</b></span><span>脉冲观测<b>\{report.observations} 条</b></span><span>单钟速率偏差<b>±\{report.max_rate_ppm} ppm</b></span><span>单次读数误差<b>±\{report.anchor_error_ms} ms</b></span></div>
    ),
  )
  if report.conflict_cycle.is_empty() {
    out.write_string(
      (
        $|<div class="key"><h2>延迟区间</h2><span><i></i>允许范围</span><span><i></i>可行延迟</span></div>
        $|<article><div class="head"><span>事件 / 时钟</span><span class="axis"><span>\{display_ms(axis.low)}</span><span>\{display_ms(axis.low/2+axis.high/2)}</span><span>\{display_ms(axis.high)} ms</span></span><span>可行延迟</span><span>判定</span></div>
      ),
    )
    for d in report.delays {
      add_delay(out, d, report.nodes, axis)
    }
    out.write_string(
      "</article><footer>点击任一行查看完整数值与约束路径。表中区间为近似显示，判定使用舍入前的精确边界。</footer>",
    )
  } else {
    out.write_string(
      (
        $|<article><section><h2>冲突回路</h2><p>\{evidence_path(report.nodes,report.conflict_cycle)}</p>
        $|<p>请核对这些脉冲的编号、时钟重启记录和误差设置。冲突消除前，整批查询均不输出界限。</p></section></article>
      ),
    )
  }
  out.write_string(
    "<footer>延迟按终点减起点计算。结论以时钟连续、脉冲对应正确及上述误差假设成立为前提。</footer></main></body></html>",
  )
  out.to_string()
}
