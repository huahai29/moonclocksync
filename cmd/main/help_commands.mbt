///|
// The JSON catalogue, terminal help and Markdown reference share these
// definitions. Examples are argv vectors from the outset, never shell strings.
#derive(ToJson)
priv struct HelpCommand {
  name : String
  summary : String
  arguments : String
  options : Array[String]
  example : Array[String]
  setup : Array[String]
  note : String
  exit_codes : Array[Int32]
}

///|
fn command_help(
  name : String,
  summary : String,
  arguments : String,
  example : Array[String],
  note : String,
  options~ : Array[String] = [],
  setup~ : Array[String] = [],
  codes~ : Array[Int32] = [0, 2],
) -> HelpCommand {
  let output = if name == "help" {
    []
  } else {
    ["--report-out FILE", "--portable-output"]
  }
  {
    name,
    summary,
    arguments,
    example: [name] + example,
    note,
    options: if options.contains("--receipt") {
      options + ["--bundle-out DIR"] + output
    } else {
      options + output
    },
    setup,
    exit_codes: codes,
  }
}

///|
fn command_list() -> Array[HelpCommand] {
  single_clock_commands() +
  edge_commands() +
  model_commands() +
  joint_commands() +
  delivery_commands()
}

///|
fn paired_logs() -> Array[String] {
  ["examples/reference.csv", "examples/device.csv"]
}

///|
fn audit_gates() -> Array[String] {
  [
    "--min-shared N", "--min-coverage FRACTION", "--min-span-s S", "--max-gap-s S",
    "--anchor-error-ms J",
  ]
}

///|
fn export_options() -> Array[String] {
  [
    "--receipt", "--strict --max-error-ms E", "--evidence CHECK_REF.csv CHECK_DEV.csv",
  ] +
  audit_gates()
}

///|
fn mode_options() -> Array[String] {
  ["--piecewise | --auto", "--config FILE"]
}

///|
fn single_clock_commands() -> Array[HelpCommand] {
  let pair = paired_logs()
  let options = mode_options() + export_options() + ["--max-rate-ppm P"]
  [
    command_help(
      "demo",
      "对比三设备故障与修正后的验收结果",
      "",
      [],
      "内置合成数据，不读取用户记录。用 --html --report-out demo.html 保存可离线打开的演示。",
      options=["--html"],
    ),
    command_help(
      "plan",
      "估算采集所需的最少标记数",
      "DURATION_S --max-error-ms E --max-rate-ppm P",
      [
        "7200", "--max-error-ms", "1", "--max-rate-ppm", "50", "--anchor-error-ms",
        "0.05",
      ],
      "时长用秒，标记数量包含端点。指定 --markers 可核对已有方案。无可行方案或指定方案不达标时返回 3。",
      options=[
        "--anchor-error-ms J", "--model-margin-ms M", "--max-consecutive-losses K",
        "--min-shared N", "--markers N",
      ],
      codes=[0, 2, 3],
    ),
    command_help(
      "align",
      "拟合两台设备并导出时间轴",
      "REFERENCE.csv DEVICE.csv (NEW_TIMELINE.csv | --bundle-out DIR)",
      pair + ["timeline.csv"],
      "至少要有 3 对共同脉冲。默认拟合直线，用 --auto 自动选型。验收选项需 --strict 和误差预算。严格导出还需独立证据。",
      options~,
      codes=[0, 2, 3, 4],
    ),
    command_help(
      "align-sessions",
      "按会话分别校准重启前后的日志",
      "REFERENCE.csv DEVICE.csv (NEW_TIMELINE.csv | --bundle-out DIR)",
      [
        "examples/session-reference.csv", "examples/session-device.csv", "sessions.csv",
      ],
      "两份 CSV 都要有 session_id。严格导出时证据也要按会话标注，全部会话通过才会写出时间轴。",
      options~,
      codes=[0, 2, 3, 4],
    ),
    command_help(
      "verify",
      "用四组留出脉冲评估校准误差",
      "REFERENCE.csv DEVICE.csv",
      pair,
      "至少要有 8 对共同脉冲。命令成功只表示完成验证，需查看各组误差及不可用原因。",
      options=["--config FILE"],
    ),
  ]
}

///|
fn edge_commands() -> Array[HelpCommand] {
  let edge_files = [
    "examples/edge-reference.csv", "examples/edge-device.csv", "examples/edge-anchors.csv",
    "5",
  ]
  let edges = ["--max-rate-ppm P", "--refine", "--extrapolate-s S"]
  [
    command_help(
      "probe-edges",
      "枚举无编号脉冲的可行配对",
      "REFERENCE.csv DEVICE.csv [ANCHORS.csv] --max-rate-ppm P",
      [
        "examples/edge-reference.csv", "examples/edge-device.csv", "--max-rate-ppm",
        "50", "--anchor-error-ms", "5",
      ],
      "适合小样本。可选锚点会限制可行方案。查看 feasible_count 和 maximum_count 判断是否仍有歧义。",
      options=["--min-shared N", "--anchor-error-ms J"],
    ),
    command_help(
      "match-edges",
      "在可信锚点之间匹配无编号脉冲",
      "REFERENCE.csv DEVICE.csv ANCHORS.csv TOLERANCE_MS",
      edge_files,
      "锚点用从 1 开始的脉冲序号。容差用毫秒。细化或外推需提供 --max-rate-ppm。两类候选移相仅供复核，不改变配对。",
      options=edges,
    ),
    command_help(
      "verify-edges",
      "对无编号脉冲配对后做留出验证",
      "REFERENCE.csv DEVICE.csv ANCHORS.csv TOLERANCE_MS",
      [
        "examples/verify-edge-reference.csv", "examples/verify-edge-device.csv",
        "examples/verify-edge-anchors.csv", "1",
      ],
      "至少需要 8 对脉冲。示例以首尾两个可信锚点推断另 7 对。留出验证只能评价给定配对的校准误差。",
      options=edges + ["--config FILE"],
    ),
    command_help(
      "align-edges",
      "匹配无编号脉冲并导出时间轴",
      "REFERENCE.csv DEVICE.csv ANCHORS.csv TOLERANCE_MS (NEW_TIMELINE.csv | --bundle-out DIR)",
      edge_files + ["edge-timeline.csv"],
      "至少要有 3 对匹配。--max-rate-ppm 同时约束配对和严格验收。验收参数需 --strict，独立证据用带编号的脉冲。",
      options=edges + mode_options() + export_options(),
      codes=[0, 2, 3, 4],
    ),
  ]
}

///|
fn model_commands() -> Array[HelpCommand] {
  let checks = [
      "--independent", "--training REF.csv DEV.csv", "--max-rate-ppm P",
    ] +
    audit_gates()
  let inspect = checks + ["--events DEVICE.csv", "--session ID", "--strict"]
  let evidence = [
      "examples/nominal-model.json", "examples/audit-reference.csv", "examples/audit-device.csv",
      "--training",
    ] +
    paired_logs() +
    [
      "--events", "examples/device.csv", "--independent", "--max-error-ms", "1",
      "--max-rate-ppm", "100", "--anchor-error-ms", "0.05",
    ]
  [
    command_help(
      "apply",
      "把已保存的模型应用到新事件",
      "MODEL.json DEVICE.csv (NEW_TIMELINE.csv | --bundle-out DIR)",
      ["examples/nominal-model.json", "examples/measurements.csv", "reused.csv"],
      "设备表可省略 pulse_id。--strict 对每个待转换行验收，需提供独立证据，按需补充原训练日志。",
      options=export_options() +
        ["--max-rate-ppm P", "--training REF.csv DEV.csv"],
      codes=[0, 2, 3, 4],
    ),
    command_help(
      "check-model",
      "用另一组脉冲检查固定模型",
      "MODEL.json REFERENCE.csv DEVICE.csv",
      [
        "examples/nominal-model.json", "examples/check-reference.csv", "examples/check-device.csv",
        "--max-error-ms", "3",
      ],
      "未给预算时只报告误差。给定 --max-error-ms 时超限返回 3。其余验收参数需同时启用 --strict 和预算。严格模式下用 --session ID 选择多会话报告中的一段。",
      options=["--max-error-ms E", "--strict", "--session ID"] + checks,
      codes=[0, 2, 3, 4],
    ),
    command_help(
      "audit",
      "复核模型的独立证据和事件精度",
      "MODEL.json CHECK_REF.csv CHECK_DEV.csv --max-error-ms E",
      evidence,
      "默认执行严格验收。--independent 表示已核实证据独立性，多会话模型可用 --session 选择指定会话。",
      options=inspect,
      codes=[0, 2, 3, 4],
    ),
    command_help(
      "explain",
      "定位一条事件的误差来源和补采建议",
      "MODEL.json CHECK_REF.csv CHECK_DEV.csv --event N --max-error-ms E",
      evidence + ["--event", "1"],
      "按输入顺序从 1 开始数普通事件，跳过脉冲行。退出码反映整份验收结论。多会话模型须指定 --session。",
      options=inspect,
      codes=[0, 2, 3, 4],
    ),
    command_help(
      "diff",
      "比较新旧模型的事件变动和验收结论",
      "OLD.json NEW.json CHECK_REF.csv CHECK_DEV.csv --max-error-ms E",
      ["examples/shifted-model.json"] + evidence,
      "两个模型共用同一批核验数据，退出码取决于新模型。多会话模型须指定 --session。",
      options=inspect,
      codes=[0, 2, 3, 4],
    ),
  ]
}

///|
fn joint_commands() -> Array[HelpCommand] {
  let relay = ["PLC", "examples/sync-marks.csv"]
  let limits = [
    "--max-rate-ppm", "50", "--anchor-error-ms", "0.05", "--max-error-ms", "1",
  ]
  [
    command_help(
      "sync",
      "把多台设备的事件统一到指定时钟",
      "REFERENCE MARKS.csv EVENTS.csv [NEW_TIMELINE.csv | --bundle-out DIR] --max-rate-ppm P --max-error-ms E",
      relay + ["examples/sync-events.csv"] + limits,
      "REFERENCE 是时钟名称。--summary 支持百万条事件。--html 不可与 CSV 输出或 --summary 同用。单独请求回执需指定 CSV 输出。整批通过才允许交付时间轴。",
      options=["--anchor-error-ms J", "--html | --summary", "--receipt"],
      codes=[0, 2, 4],
    ),
    command_help(
      "trace-sync",
      "沿约束路径复核单个事件的上下界",
      "REFERENCE MARKS.csv CLOCK TIME_S --max-rate-ppm P --max-error-ms E",
      relay + ["Camera", "55"] + limits,
      "CLOCK 和 TIME_S 是设备名和本地秒数。按 lower_path 从事件追到参考端，按 upper_path 从参考端追到事件。mark_line 为 CSV 起始物理行。",
      options=["--anchor-error-ms J"],
      codes=[0, 2, 4],
    ),
    command_help(
      "network",
      "求两台设备之间的响应延迟区间",
      "MARKS.csv QUERIES.csv --max-rate-ppm P",
      [
        "examples/network-marks.csv", "examples/network-queries.csv", "--max-rate-ppm",
        "50", "--anchor-error-ms", "0.05",
      ],
      "查询表给出起止读数和允许的延迟范围。区间确定超限返回 3，无法证明达标返回 4。可用 --html 展开约束路径。",
      options=["--anchor-error-ms J", "--html"],
      codes=[0, 2, 3, 4],
    ),
  ]
}

///|
fn delivery_commands() -> Array[HelpCommand] {
  [
    command_help(
      "verify-receipt",
      "核对收到的时间轴字节数和 SHA-256",
      "REPORT.json TIMELINE.csv",
      ["receipt.json", "delivered.csv"],
      "先用 --receipt 生成带回执的 JSON。字节核验不验证签发人或校准精度。文件不匹配时返回 3。",
      setup=["align", "--report-out", "receipt.json"] +
        paired_logs() +
        ["delivered.csv", "--receipt"],
      codes=[0, 2, 3],
    ),
    command_help(
      "inspect-staging",
      "只读查看暂存目录和可能的残留",
      "DIRECTORY",
      [".", "--details"],
      "--details 显示可获得的进程和目标线索。进程号可能复用，无法仅凭此结果判断能否安全删除。",
      options=["--details"],
    ),
    command_help(
      "help",
      "查看命令帮助或导出机器可读的目录",
      "[COMMAND]",
      ["sync"],
      "用 help --json 读取完整目录。COMMAND --help 和 --help COMMAND 可直接查看某个命令。",
      options=["--json"],
    ),
  ]
}
