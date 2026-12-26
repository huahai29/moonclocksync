///|
fn demo_html(d : DemoResult) -> String {
  let before = d.original
  let verified = d.verified
  let header = joint_header(
    "三设备故障复验",
    "<span class=\"pill pass\">合成样例</span>",
    "一条采集器读数被错写。对照已知原始记录，只替换这一处读数，在相同误差预算下复验全部事件。",
    extra_css=demo_css,
  )
  (
    $|\{header}\{joint_limits(d.after)}
    $|<article class="route" aria-label="参考端经采集器连接相机，连线标明共同脉冲编号">
    $|<div class="node"><svg aria-hidden="true" viewBox="0 0 24 24"><rect x="3" y="4" width="18" height="13" rx="2"/><path d="M7 21H17M12 17V21M6 11H9L11 7L14 14L16 11H18"/></svg>
    $|<b>PLC</b><small>参考端</small></div>
    $|<div class="link">p1–p3</div>
    $|<div class="node"><svg aria-hidden="true" viewBox="0 0 24 24"><rect x="3" y="3" width="18" height="7" rx="2"/><rect x="3" y="14" width="18" height="7" rx="2"/><path d="M7 6.5H8M7 17.5H8M12 10V14M16 6.5H17M16 17.5H17"/></svg>
    $|<b>DAQ</b><small>采集器</small></div>
    $|<div class="link">q1–q3</div>
    $|<div class="node"><svg aria-hidden="true" viewBox="0 0 24 24"><path d="M2 8Q2 6 4 6H7L9 3H15L17 6H20Q22 6 22 8V18Q22 20 20 20H4Q2 20 2 18Z"/><circle cx="12" cy="13" r="4"/></svg>
    $|<b>Camera</b><small>相机</small></div></article>
    $|<div class="review-head"><h2 id="change">标记表第 \{d.line} 行 · \{html_text(before.clock)} / \{html_text(before.pulse_id)}</h2><small>选择一侧查看对应证据</small></div>
    $|<div class="choice" aria-labelledby="change">
    $|<input type="radio" id="raw" name="record" aria-controls="raw-view" checked>
    $|<label for="raw" class="over"><span class="stage">故障记录 <span class="pill over">阻止导出</span></span>
    $|<span class="reading">\{before.time_s} s</span><span class="caption">时钟约束矛盾，整批事件未对齐。</span></label>
    $|<input type="radio" id="checked" name="record" aria-controls="checked-view">
    $|<label for="checked" class="pass"><span class="stage">对照复验 <span class="pill pass">通过</span></span>
    $|<span class="reading">\{verified.time_s} s</span><span class="caption">\{d.after.events.length()} 条事件均通过。曝光最坏误差 \{d.frame.worst_error_ms} ms。</span></label>
    $|<div id="raw-view" class="context">
    $|<p>请核对 p2 和 p3 在 PLC 与 DAQ 上的间隔。本例已知第 \{d.line} 行的正确读数来自合成对照。处理现场日志时，必须先取得独立证据，不能仅凭冲突推算替换值。</p>
    $|\{joint_evidence(d.before, d.marked)}
    $|</div>
    $|<div id="checked-view" class="context">
    $|<p>已按合成对照复原第 \{d.line} 行。相机在本地 \{d.frame.device_time_s} s 曝光，对应参考端 <strong>\{d.frame.aligned_time_s} s</strong>。同一组标记的其余读数、事件和阈值保持不变。</p>
    $|\{joint_timeline(d.after)}
    $|</div></div>
    $|<article class="commands"><details><summary>在源码目录复现并核验交付<span class="arrow">⌄</span></summary><section>
    $|<p>内置演示不写文件。以下命令使用源码中的 CSV。请在运行前确认 demo-timeline.csv 和 demo-receipt.json 都不存在，Shell 重定向会覆盖同名文件。</p>
    $|<p>1. 复现冲突，预期退出码 4</p><pre><code>\{html_text(demo_before_command)}</code></pre>
    $|<p>2. 使用已知正确的对照导出时间轴和回执</p><pre><code>\{html_text(demo_export_command)}</code></pre>
    $|<p>3. 复核字节数与 SHA-256，预期 passed 为 true</p><pre><code>\{html_text(demo_verify_command)}</code></pre></section></details></article>
    $|\{joint_footer}
  )
}
