///|
let report_help : String =
  #|默认向标准输出写报告。--report-out FILE 将报告改写到新文件，拒绝覆盖。
  #|文件系统不支持硬链接时，单文件可加 --portable-output 允许独占复制。
  #|导出时间轴时可用 --bundle-out DIR 替代 CSV 路径，整目录提交 timeline.csv 和带回执的 report.json。
  #|此模式不能与 --report-out、--portable-output 或 --html 同用。验收受阻时仅向标准输出写诊断。
  #|除 demo 和 plan 外，业务命令可用 -- 结束选项。后面的参数全部按位置处理。

///|
let unit_help : String = "时间戳和时长用秒，误差和容差用毫秒，速率偏差用 ppm。"

///|
fn exit_meaning(code : Int32) -> String {
  match code {
    0 => "命令完成，需按报告内容判断校准结果"
    2 => "输入、计算或文件交付失败，查看标准错误"
    3 => "方案不达标、误差超限或回执不符"
    _ => "证据不足，不能确认达标"
  }
}

///|
fn write_exit_help(out : StringBuilder, codes : Array[Int32]) -> Unit {
  out.write_string("\n退出码")
  for code in codes {
    out.write_string("\n  \{code}  \{exit_meaning(code)}")
  }
}

///|
fn usage() -> String {
  let out = StringBuilder()
  out.write_string("MoonClockSync \{@clock.version()}\n")
  out.write_string(
    "用 help COMMAND 或 COMMAND --help 查看参数、示例和退出码。\n",
  )
  out.write_string(
    "用 help --json 读取命令目录，--version 查看版本。\n",
  )
  for command in command_list() {
    out.write_string("\n  \{command.name}")
    if !command.arguments.is_empty() {
      out.write_string(" \{command.arguments}")
    }
    out.write_string("\n    \{command.summary}")
  }
  out.write_string(
    "\n\n导出 CSV 时可用 --receipt 保留回执。\n\{report_help}\n\{unit_help}\n",
  )
  write_exit_help(out, [0, 2, 3, 4])
  out.to_string()
}

///|
fn write_example(out : StringBuilder, args : Array[String]) -> Unit {
  out.write_string("\n  moon run --target js cmd/main --")
  for arg in args {
    out.write_string(" \{arg}")
  }
}

///|
fn detailed_help(name : String) -> String raise @clock.ClockError {
  for command in command_list() {
    if name != command.name {
      continue
    }
    let out = StringBuilder()
    out.write_string(
      "MoonClockSync \{@clock.version()} · \{command.summary}\n\n",
    )
    out.write_string("  \{name}")
    if !command.arguments.is_empty() {
      out.write_string(" \{command.arguments}")
    }
    out.write_string("\n\n可选参数")
    for item in command.options {
      out.write_string("\n  \{item}")
    }
    out.write_string("\n\n\{command.note}\n")
    if name != "help" {
      if command.options.contains("--receipt") {
        out.write_string(
          "导出 CSV 时可用 --receipt 在 JSON 报告中保留回执。\n",
        )
      }
      out.write_string("\{report_help}\n\{unit_help}\n")
    }
    out.write_string("\n在源码根目录运行")
    if !command.setup.is_empty() {
      write_example(out, command.setup)
    }
    write_example(out, command.example)
    out.write_string("\n")
    write_exit_help(out, command.exit_codes)
    return out.to_string()
  }
  raise @clock.InvalidInput(
    "help", "未知命令。请运行 help 查看命令目录。",
  )
}

///|
fn help_json() -> Json {
  let codes : Map[String, Json] = Map([])
  for code in [0, 2, 3, 4] {
    codes.set(code.to_string(), Json(exit_meaning(code)))
  }
  with_generator({
    "schema_version": 1,
    "version": Json(@clock.version()),
    "reports": Json(report_help),
    "units": Json(unit_help),
    "exit_codes": Json::object(codes),
    "commands": Json(command_list()),
  })
}

///|
// Match only complete help requests. A flag value or a path after -- may
// literally be "--help". Never rewrite the rest of the command line.
fn help_request(args : ArrayView[String]) -> String? raise @clock.ClockError {
  match args {
    [] | ["-h"] | ["--help"] | ["help"] => Some(usage())
    ["help", "--json"] => Some(help_json().stringify(indent=2))
    ["help", "--help"] => Some(detailed_help("help"))
    ["help", name] | ["--help", name] | [name, "--help"] =>
      Some(detailed_help(name))
    ["help", ..] =>
      raise @clock.InvalidInput(
        "help", "请使用 help [COMMAND] 或 help --json。",
      )
    _ => None
  }
}

///|
fn show_help(args : ArrayView[String]) -> Bool raise @clock.ClockError {
  if help_request(args) is Some(text) {
    print_report(text, false)
    true
  } else {
    false
  }
}
