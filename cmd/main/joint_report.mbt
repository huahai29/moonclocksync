///|
fn run_sync(options : CommandOptions) -> Unit raise @clock.ClockError {
  let paths = options.paths
  guard (paths.length() == 3 || paths.length() == 4) &&
    options.probe is Some(policy) &&
    policy.max_rate_ppm is Some(ppm) &&
    options.max_error_ms is Some(limit) else {
    raise @clock.InvalidInput(
      "sync", "Expected REFERENCE MARKS.csv EVENTS.csv [OUT.csv] --max-rate-ppm P --max-error-ms E",
    )
  }
  guard (paths.length() == 4 && !options.html) ||
    (paths.length() == 3 && !options.receipt && !options.portable_output) else {
    raise @clock.InvalidInput(
      "sync", "Use --html without OUT.csv and delivery flags only with OUT.csv",
    )
  }
  guard !(options.summary && options.html) else {
    raise @clock.InvalidInput("sync", "Choose either --summary or --html")
  }
  let marks = read_text(paths[1])
  let result = if options.summary {
    let config = @clock.SyncPolicy::new(
      paths[0],
      max_rate_ppm=ppm,
      max_error_ms=limit,
      anchor_error_ms=policy.anchor_error_ms,
    )
    read_chunks(
      paths[2],
      next => config.align_chunks(marks, next),
      limit_mib=128,
    )
  } else {
    @clock.sync_clocks_csv(
      marks,
      read_text(paths[2]),
      paths[0],
      ppm,
      limit,
      anchor_error_ms=policy.anchor_error_ms,
    )
  }
  let ok = gate_passed(result.status)
  if options.html {
    print_report(joint_html(result), false)
    return
  }
  let data = if options.summary { sync_summary(result) } else { Json(result) }
  let report = if ok && paths.length() == 4 {
    publish_csv(paths[3], result.timeline_chunks(), options, data)
  } else {
    data
  }
  print_report(with_generator(report).stringify(indent=2), options.published)
}

///|
fn diagnosis_text(code : String) -> String {
  match code {
    "reference" => "参考时钟"
    "direct" => "直接关联"
    "relay" => "间接关联"
    "disconnected" => "未连通，请补共同脉冲"
    "discontinuity" => "读数不递增，请检查分段"
    "rate_conflict" => "间隔超限，请复核速率与标记"
    "step_or_bad_mark" => "单段异常，请检查跳变或错标"
    "sustained_rate_conflict" => "连续同向超限，请检查漂移"
    "inconsistent_intervals" => "多段异常，请核对脉冲编号"
    "device_behind" => "设备间隔偏短"
    "device_ahead" => "设备间隔偏长"
    "suspected_reset" => "时间回退，疑似重置或乱序"
    "stalled_or_quantized" => "读数重复，检查停钟或分辨率"
    _ => html_text(code)
  }
}

///|
fn joint_html(r : @clock.JointReport) -> String {
  let (style, label) = report_status(r.status)
  let advice = match r.reason {
    "within_budget" =>
      "所有事件均在误差预算内。区间重叠时，估计顺序不能证明真实先后。"
    "disconnected" =>
      "有时钟未连接到参考端。请补充相同编号的共同脉冲，再导出时间轴。"
    "clock_discontinuity" =>
      "请先核对采集顺序和分辨率。重启前后应分段处理，避免跨重置校准。"
    "inconsistent_clocks" =>
      "记录与给定约束矛盾。请沿冲突回路复核标记、速率与读数误差，未自动删除任何设备。"
    _ =>
      "部分事件无法保证精度。请在这些事件附近补采同步脉冲，再导出时间轴。"
  }
  let out = StringBuilder()
  out.write_string(
    (
      $|<!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
      $|<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
      $|<title>联合校准 · MoonClockSync</title><style>\{report_css}
      $|article{margin-top:20px}section{padding:18px 22px}section+section{border-top:1px solid #e4ecef}
      $|.line{display:grid;grid-template-columns:1fr 1.25fr 1.6fr 1.35fr;gap:16px;align-items:center}
      $|.line small{margin:0 0 2px}.line span{min-width:0}.line .pill{display:inline-block}
      $|@media(max-width:720px){.line{grid-template-columns:1fr 1fr;gap:10px}section{padding:14px}}
      $|</style><main><header>MoonClockSync<span>v\{@clock.version()}</span></header>
      $|<div class="title"><h1>多设备联合校准</h1><span class="pill \{style}">\{label}</span></div><p class="lead">\{advice}</p>
      $|<div class="stats"><div>参考时钟<b>\{html_text(r.reference)}</b></div><div>设备数<b>\{r.devices.length()}</b></div>
      $|<div>速率上限<b>\{r.max_rate_ppm} ppm</b></div><div>误差预算<b>\{r.max_error_ms} ms</b></div></div>
      $|<article><section><h2>设备诊断</h2><small>单读数误差 ±\{r.anchor_error_ms} ms · 首尾修正率仅用于排查</small></section>
    ),
  )
  for d in r.devices {
    let rate = match d.correction_ppm {
      None => "—"
      Some(x) => "\{display_ms(x)} ppm"
    }
    out.write_string(
      (
        $|<section class="line"><strong>\{html_text(d.clock)}</strong><span><small>共同 / 全部脉冲</small>\{d.shared_with_reference} / \{d.marks}</span>
        $|<span><small>与参考端的关系</small>\{diagnosis_text(d.diagnosis)}</span><span><small>首尾修正率</small>\{rate}</span></section>
      ),
    )
  }
  out.write_string("</article>")
  if !r.faults.is_empty() || !r.conflict.is_empty() {
    out.write_string("<article><section><h2>异常证据</h2>")
    for f in r.faults {
      let excess = match f.excess_ms {
        Some(x) => " · 至少超出 \{x} ms"
        None => ""
      }
      out.write_string(
        (
          $|<p><b>\{html_text(f.clock)}</b> · \{html_text(f.from_pulse)} (\{f.from_s} s) → \{html_text(f.to_pulse)} (\{f.to_s} s) · \{diagnosis_text(f.reason)}\{excess}</p>
        ),
      )
    }
    if !r.conflict.is_empty() {
      let path = Array::makei(r.conflict.length(), i => i)
      out.write_string(
        "<p>冲突回路<br>\{evidence_path(r.conflict,path)}</p>",
      )
    }
    for clock in r.repair_candidates {
      out.write_string(
        "<p>移除 \{html_text(clock)} 后约束可行，仍需核对连通性和真实故障来源。</p>",
      )
    }
    out.write_string("</section></article>")
  }
  if !r.events.is_empty() {
    let mut failed = 0
    for e in r.events {
      if e.status != Passed {
        failed += 1
      }
    }
    out.write_string(
      "<article><section><h2>事件时间轴</h2><small>共 \{r.events.length()} 条，\{failed} 条无法保证精度。优先展示未通过事件，最多 100 条，完整数据见 JSON。</small></section>",
    )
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
        out.write_string(
          (
            $|<section class="line"><span><small>\{html_text(e.clock)}</small><strong>\{html_text(e.id)}</strong></span>
            $|<span><small>校准时间 (s)</small>\{e.aligned_time_s}</span><span><small>可行区间 (s)</small>[\{e.earliest_s}, \{e.latest_s}]</span>
            $|<span><small>最坏误差 (ms)</small>\{e.worst_error_ms} <b class="pill \{css}">\{status}</b></span></section>
          ),
        )
        shown += 1
      }
    }
    out.write_string("</article>")
  }
  out.write_string(
    "<footer>结论仅在脉冲编号正确、时钟连续、速率与读数误差假设成立时有效。</footer></main></html>",
  )
  out.to_string()
}
