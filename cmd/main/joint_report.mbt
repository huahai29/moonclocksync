///|
fn prepare_sync(
  options : CommandOptions,
) -> (() -> String raise @clock.ClockError) raise @clock.ClockError {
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
    (
      paths.length() == 3 &&
      !options.receipt &&
      (!options.portable_output || options.report_out is Some(_))
    ) else {
    raise @clock.InvalidInput(
      "sync", "Use --html without OUT.csv and delivery flags only with OUT.csv",
    )
  }
  guard !(options.summary && options.html) else {
    raise @clock.InvalidInput("sync", "Choose either --summary or --html")
  }
  () => {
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
      return joint_html(result, marks)
    }
    let data = if options.summary { sync_summary(result) } else { Json(result) }
    let report = if ok && paths.length() == 4 {
      publish_csv(paths[3], result.timeline_chunks(), options, data)
    } else {
      data
    }
    render_report(report, options)
  }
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
fn joint_header(
  heading : String,
  status : String,
  note : String,
  extra_css~ : String = "",
) -> String {
  (
    $|<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
    $|<meta http-equiv="Content-Security-Policy" content="\{report_csp}">
    $|<title>\{heading} · MoonClockSync</title><style>\{report_css}\{joint_css}\{extra_css}</style></head><body><main>
    $|<header><svg aria-hidden="true" width="34" height="26" viewBox="0 0 34 26" fill="none" stroke="#087965" stroke-width="3" stroke-linejoin="round"><path d="M1 14H8L12 3L19 23L24 10L27 14H33"/></svg>
    $|MoonClockSync<span>v\{@clock.version()}</span></header>
    $|<div class="title"><h1>\{heading}</h1>\{status}</div><p class="lead">\{note}</p>
  )
}

///|
fn joint_limits(r : @clock.JointReport) -> String {
  (
    $|<div class="stats"><div>参考时钟<b>\{html_text(r.reference)}</b></div><div>单读数误差<b>±\{r.anchor_error_ms} ms</b></div>
    $|<div>速率上限<b>\{r.max_rate_ppm} ppm</b></div><div>误差预算<b>\{r.max_error_ms} ms</b></div></div>
  )
}

///|
let joint_footer : String = "<footer>结论仅在脉冲编号正确、时钟连续、速率与读数误差假设成立时有效。</footer></main></body></html>"

///|
fn joint_html(
  r : @clock.JointReport,
  marks : String,
) -> String raise @clock.ClockError {
  let (style, label) = report_status(r.status)
  let (advice, step) = match r.reason {
    "within_budget" =>
      (
        "所有事件均在误差预算内。区间重叠时，估计顺序不能证明真实先后。",
        "保留相同参数，去掉 --html 并指定新的 CSV 路径和 --receipt。把 JSON 保存为回执，再用 verify-receipt 校验。",
      )
    "disconnected" =>
      (
        "有时钟未连接到参考端，已阻止整批导出。", "找出标为未连通的设备，在它与参考端或已连通设备之间补充实际共同脉冲。",
      )
    "clock_discontinuity" =>
      (
        "同一时钟的后续读数没有递增，已阻止整批导出。", "先对照标记表行号检查采集顺序和时间分辨率。重启前后应分段处理，避免跨重置校准。",
      )
    "inconsistent_clocks" =>
      (
        "标记与给定约束矛盾，已阻止整批导出。", "沿冲突回路对照原始采集记录，复核标记、速率与读数误差。仅在证据充分时更正数据，保留同一预算复验。",
      )
    _ =>
      (
        "部分事件无法保证精度，已阻止整批导出。", "在未通过事件附近补采共同脉冲，再用相同的预算复验。",
      )
  }
  let out = StringBuilder()
  out.write_string(
    joint_header(
      "多设备联合校准",
      "<span class=\"pill \{style}\">\{label}</span>",
      advice,
    ),
  )
  out.write_string(joint_limits(r))
  if !r.faults.is_empty() || !r.conflict.is_empty() {
    // Reuse the already-read text, never reopen a path to locate a row.
    out.write_string(
      joint_evidence(r, @clock.read_clock_marks_with_lines(marks)),
    )
  }
  out.write_string(
    "<article><section><h2>设备诊断 · \{r.devices.length()} 台</h2><small>首尾修正率仅用于排查</small></section>",
  )
  for d in r.devices {
    let rate = match d.correction_ppm {
      None => "—"
      Some(x) => "\{display_ms(x)} ppm"
    }
    out.write_string(
      (
        $|<section class="line"><strong>\{html_text(d.clock)}</strong><div><small>共同 / 全部脉冲</small>\{d.shared_with_reference} / \{d.marks}</div>
        $|<div><small>与参考端的关系</small>\{diagnosis_text(d.diagnosis)}</div><div><small>首尾修正率</small>\{rate}</div></section>
      ),
    )
  }
  out.write_string("</article>")
  out.write_string(joint_timeline(r))
  out.write_string(
    "<article><section><h2>下一步</h2><p>\{step}</p></section></article>",
  )
  out.write_string(joint_footer)
  out.to_string()
}
