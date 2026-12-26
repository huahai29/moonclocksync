# MoonClockSync

[![CI](https://github.com/huahai29/moonclocksync/actions/workflows/ci.yml/badge.svg)](https://github.com/huahai29/moonclocksync/actions/workflows/ci.yml)

MoonClockSync 用同步脉冲对齐设备日志，逐条判断事件的时间精度。采集前可以规划最少需要多少标记。采集后可以拟合时钟、对照独立标记验收，也可以在多台设备之间直接求出响应延迟的上下界。

时钟校准、同步脉冲匹配、CSV 处理和误差验证均由 MoonBit 实现。命令行工具使用 JavaScript 编译目标，并通过 Node.js 读写文件。工具可离线运行，无需安装第三方依赖包。

[API 指南](docs/API指南.md) · [接口契约与阈值](docs/接口契约.md) · [CLI 安全交付](docs/CLI安全交付.md) · [性能基准](docs/性能基准.md) · [0.12.0 验收](docs/0.12.0验收.md) · [验证记录](docs/验证记录.md) · [更新记录](CHANGELOG.md) · [路线图](ROADMAP.md) · [贡献指南](CONTRIBUTING.md)

## 先看一次故障复验

在 0.15.0 源码根目录用 MoonBit SDK 和 Node.js 22.3+ 运行。请使用新的文件名，Shell 重定向会覆盖同名文件。

```sh
moon run --target js cmd/main -- demo --html > demo.html
```

打开 `demo.html`，切换「故障记录」和「对照复验」。合成样例中，标记表第 9 行错了 20 ms，整批导出被阻止。用已知正确的读数复验后，4 条事件都通过。真实记录必须另找独立证据核实读数。[如何复现并核对交付回执](docs/故障复验.md)

| 想解决的问题 | 从这里开始 |
| --- | --- |
| 两份日志如何对齐 | [快速开始](#快速开始) |
| 同一录制有多批事件 | [只拟合一次，逐批验收](docs/校准快照.md) |
| 误差上界由哪些读数决定 | [追溯单个事件](docs/联合校准.md#追溯单个事件) |
| 真实观测落在区间内，为什么仍不能交付 | [四探头授时回放](docs/网络授时回放.md) |
| 复用能节省多少时间 | [快照基准](docs/快照基准.md) · [0.15.0 验收](docs/0.15.0验收.md) |

## 让三台设备使用同一时间轴

从 0.13.0 起，`sync` 允许相机通过采集器间接连接控制器。以下命令需要包含此版本的源码，在项目根目录运行。请使用新的输出文件名。

```sh
moon run --target js cmd/main -- sync PLC examples/sync-marks.csv examples/sync-events.csv --max-rate-ppm 50 --anchor-error-ms 0.05 --max-error-ms 1 --html > sync.html
```

打开 `sync.html`，相机第 55 秒的曝光映射到控制器第 107 秒，最坏误差为 **0.55 ms**。将标记表换成 `examples/sync-faults.csv`，可查看异常区间和冲突回路。若要导出 CSV，请用 `timeline.csv --receipt` 替换 `--html > sync.html`。时钟回退、约束矛盾、未连通或精度不足时会阻止导出。详见[联合校准](docs/联合校准.md)与[0.13.0 验收](docs/0.13.0验收.md)。

若只想查清 0.55 ms 的来源，用同一组标记直接查询单个事件。

```sh
moon run --target js cmd/main -- trace-sync PLC examples/sync-marks.csv Camera 55 --max-rate-ppm 50 --anchor-error-ms 0.05 --max-error-ms 1
```

沿 `lower_path` 从相机查到 PLC，标记表中依次经过第 11、6、5、2 行。四次读数合计贡献 0.20 ms，两个设备合计跨越 7 秒，速率误差再贡献 0.35 ms。

### 一次导出百万条事件

使用 0.14.0 或更高版本的源码，在项目根目录执行以下命令。`--summary` 逐块读取事件，报告只保留数量、最坏事件和诊断。CSV 仍含所有事件。请为两个输出使用新路径。

```sh
moon run --target js cmd/main -- sync PLC examples/sync-marks.csv examples/sync-events.csv batch.csv --summary --receipt --max-rate-ppm 50 --anchor-error-ms 0.05 --max-error-ms 1 > batch.json
moon run --target js cmd/main -- verify-receipt batch.json batch.csv
```

此模式和 `SyncPolicy` 支持 32 台设备、2,048 条标记和 1,000,000 条事件。为保证整批排序和校验，内存随事件数增长。[三设备回放](docs/三设备回放.md)对两次公开录制做了 4,710 次留出比较。参考[0.14.0 验收与性能数据](docs/0.14.0验收.md)和 [MoonBit 示例](examples/sync/main.mbt)。

## 三台设备间的延迟能否达标

控制器和相机都连到采集器，彼此没有共同的同步信号。下面的例子从两组不同的标记推导触发到曝光的延迟。进入源码根目录运行，依赖为 MoonBit SDK 和 Node.js 22.3 以上版本。

```sh
moon run --target js cmd/main -- network examples/network-marks.csv examples/network-queries.csv --max-rate-ppm 50 --anchor-error-ms 0.05 --html > delays.html
```

用浏览器打开 `delays.html`。在每台时钟速率偏差不超过 50 ppm、每条标记读数误差不超过 0.05 ms 的假设下，第一条响应约为 **5.6997 至 6.3003 ms**，满足 0 至 10 ms 要求。展开行可查看正反向约束路径。去掉 `--html > delays.html` 可直接读取 JSON。请使用新的输出文件名，Shell 重定向会覆盖同名文件。

[跨设备延迟、冲突诊断与退出码](docs/跨设备延迟.md) · [双探头真实回放](docs/多时钟回放.md) · [两台设备对齐](#快速开始)

## 在 MoonBit 项目中使用

在已有 MoonBit 项目的根目录添加依赖。核心库支持 `js`、`wasm-gc`、`wasm` 和 `native`，只依赖 MoonBit 标准库。

```sh
moon add huahai29/moonclocksync
```

在调用方的 `moon.pkg` 中将库导入为 `@clock`。以下是一个可执行包的完整配置。已有 `import` 块时，只需添加对应的导入行。

```moonbit
import {
  "huahai29/moonclocksync" @clock,
}

pkgtype(kind: "executable")
```

将以下代码保存为同一目录下的 `main.mbt`，在该目录运行 `moon run . --target wasm-gc`。两台设备记录了相同的三个脉冲，参考时钟始终快 12 秒。程序将设备的第 5 秒换算为参考时钟的第 17 秒。

```moonbit
fn main {
  try {
    let reference = @clock.read_log("pulse_id,device_time_s\nA,12\nB,22\nC,32")
    let device = @clock.read_log("pulse_id,device_time_s\nA,0\nB,10\nC,20")
    let fit = @clock.calibrate(reference, device)
    println(fit.model.apply(5.0))
  } catch {
    @clock.InvalidInput(source, message) => println("\{source}: \{message}")
    @clock.CalibrationError(message) => println(message)
  }
}
```

`calibrate` 用共有脉冲估计时差和速率。`model.apply` 映射到参考时间，`model.invert` 反查设备时间。若要判断换算结果能否达到指定精度，请用独立脉冲进行[严格验收](#严格验收)。

`moon add` 安装 Mooncakes 已发布的核心库。`bound_delays` 等跨设备接口需要 0.12.0 或更高版本，若已发布版本较早，可在当前源码中运行 `moon run --target native examples/network`。下文的 CLI、数据回放和测试命令在 [GitHub 源码仓库](https://github.com/huahai29/moonclocksync) 根目录中运行，CLI 还需要 Node.js 22.3 或更高版本。

### 批量换算和分块读写

0.11.0 起可以使用 `model.apply_many`、`model.invert_many` 批量换算时间戳，也可以用 `read_log_chunks` 逐块读入日志，再遍历 `timeline_chunks` 输出完整记录。有序单会话时间轴可线性归并，严格倒序时按相反方向遍历。`moon add` 获取已发布版本。若安装的版本较早，可在本仓库运行以下示例。

```sh
moon run --target native examples/stream
```

示例将 `[5, 1, 5]` 秒转换为 `[17, 13, 17]` 秒并反向核对，还检查了跨块的引号和换行。分块接口减少中间字符串和行缓存，拟合和排序仍需在内存中进行。

## 采集前要打多少个同步标记

假设录制 2 小时、相对速率偏差不超过 50 ppm、独立标记误差不超过 0.05 ms，目标是 1 ms。先按首尾标记可靠、采用最近标记偏移估计时间的条件规划。

```sh
moon run --target js cmd/main -- plan 7200 --max-rate-ppm 50 --max-error-ms 1 --anchor-error-ms 0.05
moon run --target js cmd/main -- plan 7200 --max-rate-ppm 50 --max-error-ms 1 --anchor-error-ms 0.05 --max-consecutive-losses 1 --markers 191
```

| 条件 | 推荐等距标记数（含首尾） | 理想周期约值 | 推荐方案最坏误差上界 |
| --- | ---: | ---: | ---: |
| 全部保留 | 191 | 37.895 s | 0.99737 ms |
| 允许连续丢失 1 个内部标记 | 380 | 18.997 s | 0.99987 ms |

第二条命令会返回 **3**。给定的 191 点方案在丢失一个内部标记时不再达标，报告仍会给出 380 点的推荐方案。表中周期仅供阅读，设置设备时要看 `period_floor_s` 并按硬件刻度向下取整，保留终点。

若使用拟合模型，需用 `--model-margin-ms` 为事件的预测偏移与最近留存标记实测偏移之差预留预算。无法提前保证这一项时，规划结果只用于设计间距。实际使用必须核对独立标记、时钟连续性和模型误差。详见[规划假设、计算与边界](docs/接口契约.md#9-采集前的等距标记规划)。

## 严格验收

普通命令保留原来的校准和导出流程。需要阻止错误结果写入时，使用 `--strict`，给出误差上限和**未参与配对、筛选、拟合或选模**的独立标记。独立标记必须有可靠的 `pulse_id`。每对标记都要通过，不剔除验收点。

严格验收以读入的双精度时间和模型实际输出为准。脉冲与事件使用相同的误差上限，恰好等于上限时通过，超出即拒绝。十进制秒换算可能落在门限两侧，详见[临界值示例](docs/接口契约.md#8-读取检查与比较已保存的模型)。

```sh
moon run --target js cmd/main -- align examples/reference.csv examples/device.csv verified.csv --strict --evidence examples/audit-reference.csv examples/audit-device.csv --max-error-ms 1 --max-rate-ppm 100 --anchor-error-ms 0.05
```

退出码 `0` 表示通过，`3` 表示超限，`4` 表示证据不足，`2` 表示输入或执行错误。严格对齐只在通过后写入新文件。验收脉冲数量、双方覆盖比例、时间跨度、最大间隔和时钟连续性均可核查，见[接口契约](docs/接口契约.md)。

在这个例子中，设备事件位于第 3 和第 4 个验收标记之间。按给定的连续时基、相对速率和测量误差假设，最坏误差约为 0.354 ms。若缺少速率上限，有普通事件的严格验收会返回 `4`。请根据设备规格或独立测量设置参数。

## 保存模型的验收、解释和对比

示例提供[标称模型](examples/nominal-model.json)和[偏晚 4 ms 的旧模型](examples/shifted-model.json)。两者使用相同的独立标记、训练数据和事件。下面四条命令可分别运行。

```sh
moon run --target js cmd/main -- audit examples/nominal-model.json examples/audit-reference.csv examples/audit-device.csv --training examples/reference.csv examples/device.csv --events examples/device.csv --independent --max-error-ms 1 --max-rate-ppm 100 --anchor-error-ms 0.05
moon run --target js cmd/main -- explain examples/nominal-model.json examples/audit-reference.csv examples/audit-device.csv --training examples/reference.csv examples/device.csv --events examples/device.csv --event 1 --independent --max-error-ms 1 --max-rate-ppm 100 --anchor-error-ms 0.05
moon run --target js cmd/main -- diff examples/shifted-model.json examples/nominal-model.json examples/audit-reference.csv examples/audit-device.csv --training examples/reference.csv examples/device.csv --events examples/device.csv --independent --max-error-ms 1 --max-rate-ppm 100 --anchor-error-ms 0.05
moon run --target js cmd/main -- apply examples/nominal-model.json examples/measurements.csv checked.csv --strict --training examples/reference.csv examples/device.csv --evidence examples/audit-reference.csv examples/audit-device.csv --max-error-ms 1 --max-rate-ppm 100 --anchor-error-ms 0.05
```

| 命令 | 如何核对输出 |
| --- | --- |
| `audit` | `training_checked` 为真，6 对独立标记和 1 条普通事件通过。 |
| `explain` | 从 1 开始数普通事件。第 1 条在 `m3` 和 `m4` 之间，最坏误差约 0.354 ms。 |
| `diff` | 新时间比旧时间早 4 ms，`newly_passed` 为 1。退出码取决于新模型的整体验收。 |
| `apply --strict` | 逐行验证 [3 条新数据](examples/measurements.csv)，通过后才写出 `checked.csv`。换用 `examples/device.csv` 会返回 4，因为 60 s 和 70 s 的两行位于 40 s 的标记缺口内，无法保证 1 ms 精度。 |

`--events` 指定需要验收的普通事件，默认从验收设备文件取。`apply --strict` 检查所有要转换的行，包括带脉冲 ID 的行。独立性需要使用者核实。提供 `--training` 时，工具可发现复用编号、时间或原始时钟跳变。只有保存的模型时，报告明确标记 `training_checked: false`。如果完整报告已记录训练复用或合并时序冲突，须补上原始训练日志复核。若同一文件同时包含会话列表和单独的模型，工具拒绝读取，避免误用其他会话的校准结果。多会话报告可用 `audit` 整体验收，用 `--session ID` 选择单段解释或对比。

### 出现证据不足时如何处理

`explain` 的 `guidance.action` 提示下一步。若建议补采，先查看 `search_from_s` 和 `search_to_s`。例如设备在第 2 秒和第 100 秒有精确标记，目标事件在第 51 秒，速率上限为 50 ppm，当前模型和标记偏移均为零。此时最坏误差为 2.45 ms，`minimax_error_ms` 也为 2.45 ms，调整当前预测无法缩小证据缺口。要达到 1 ms，可查找第 31 至 71 秒内偏移相同的独立标记。

偏移不同时，允许距离会缩短。补上实测记录后须重新验收。缺失的历史标记不能靠拟合值补造。[示例代码](examples/audit/main.mbt) · [补采计算](docs/接口契约.md#10-事件可达误差和补采建议)

## 设备重启与脉冲歧义

同一台设备重启后可能再次读到相同的时间。两份 CSV 给每条记录填写 `session_id`，在每段内分别用至少三个共有脉冲拟合，所有段使用同一参考时基。下面两次 `1.25 s` 分别对齐到 `1.25 s` 和 `119.25 s`。

```sh
moon run --target js cmd/main -- align-sessions examples/session-reference.csv examples/session-device.csv sessions.csv
moon run --target js cmd/main -- probe-edges examples/edge-reference.csv examples/edge-device.csv --max-rate-ppm 50 --anchor-error-ms 5 --min-shared 3
```

`probe-edges` 为每侧最多 10 个脉冲穷举满足速率与测量误差约束的配对。可追加一个已确认的锚点 CSV。检查 `feasible_count`、`maximum_count`、`witness` 和 `alternative`，判断观测能否唯一确定对应关系。长录制继续使用 `match-edges`。

## 语言分工与模块

| 语言 | 在项目中做什么 |
| --- | --- |
| MoonBit | 同步规划、独立图求解器、全部时钟校准、异常筛选、分段插值/反演、留出验证、模型验收、无编号脉冲配对与 CSV 状态机 |
| JavaScript | 命令行文件读写与独占发布（`cmd/main`），以及工具链、覆盖率与跨平台一致性校验脚本 |
| Python | 仅用于 CLI 集成测试、发布包检查、独立高精数值对照与可选 IBL 公开数据下载，不参与运行时计算 |

| 模块 | 职责 | 关键文件 |
| --- | --- | --- |
| 解析与导出 | CSV 状态机、设备日志读写、时间轴排序导出 | `csv.mbt`、`log.mbt`、`timeline.mbt` |
| 线性与筛选 | 居中 OLS、局部漂移 MAD 筛选、覆盖诊断 | `calibration.mbt`、`screening.mbt`、`screening_trend.mbt`、`coverage.mbt` |
| 分段与选型 | 等时窗口中位数节点、模型校验/反演、自动选型、四组留出验证 | `piecewise.mbt`、`model.mbt`、`conversion.mbt`、`automatic.mbt`、`verification.mbt`、`extrapolation.mbt` |
| 跨设备延迟 | 联合约束、最紧上下界、冲突回路与输入校验 | `network.mbt`、`network_graph.mbt`、`network_csv.mbt` |
| 模型验收 | 用新脉冲检查已有模型，定位误差最大的脉冲和超限数量 | `model_check.mbt` |
| 严格验收 | 证据覆盖、重用检查、时基中断和相邻周期错位提示 | `audit.mbt`、`continuity.mbt`、`phase.mbt` |
| 逐事件判定 | 约束传播、最坏误差、精确整数比较 | `event_bounds.mbt`、`exact_clock.mbt` |
| 已保存模型 | 报告重读、逐事件解释和模型差异 | `saved_audit.mbt`、`comparison.mbt` |
| 多时段与小规模搜索 | 按会话校准与穷举配对 | `sessions.mbt`、`pairing_search.mbt` |
| 无编号配对 | 脉冲沿日志解析、区间滑窗配对、迭代细化与有界外推 | `edge_log.mbt`、`edge_matching.mbt`、`edge_bounds.mbt`、`edge_sweep.mbt`、`edge_extrapolation.mbt` |
| 配置与版本 | 校准选项解析/校验、单一版本与源码指纹 | `options.mbt`、`version.mbt` |
| 宿主与示例 | Node.js CLI 入口、纯 MoonBit 库示例 | `cmd/main/`、`examples/library/`、`examples/audit/`、`examples/stream/`、`examples/network/` |

## 快速开始

安装 [MoonBit SDK](https://www.moonbitlang.com/download/)（`moonc >= 0.10.16`，CI 固定版本见 `.moonbit-version`）和 Node.js 22.3 或更高版本。仓库中的示例用模拟数据展示控制器命令和电流传感器响应。

```sh
moon run --target js cmd/main -- align examples/reference.csv examples/device.csv timeline.csv
moon run --target js cmd/main -- verify examples/reference.csv examples/device.csv
moon test --target js
```

`align` 将时间轴写入新文件，默认要求输出位置所在的本地文件系统支持硬链接。命令会在标准输出中打印 JSON 报告，其中包括 `generator` 溯源信息（版本与源码摘要）、校准模型、估算的时钟漂移（ppm）、脉冲计数、剔除的脉冲 ID、异常值阈值和有效校准区间。已有输出文件会受到保护（保证边界见[CLI 安全交付](docs/CLI安全交付.md)）。输入无效或校准失败时，命令以状态码 2 退出，并向标准错误输出报告原因。

打开 `timeline.csv` 查看示例结果。控制器在 `43.0 s` 发出命令，设备在本地时间 `31.07 s` 记录到电流上升。10 对同步脉冲给出的时钟漂移约为 `+50 ppm`，映射后的电流上升时间为 `43.0715535 s`，两条事件相差约 **71.55 ms**。这个时间差包含设备和测量链路的延迟。

> **导入电子表格时请注意**　导出的 CSV 保留事件和编号原文。Excel、LibreOffice 等软件可能把以 `=`、`+`、`-`、`@`、制表符或回车开头的内容解释为公式。处理不可信日志时，请勿双击 CSV。使用文本导入功能，把所有文本列设为“文本”，关闭公式求值。如果无法确认导入设置，请用纯文本编辑器查看。详见[接口契约](docs/接口契约.md)与 [OWASP 的 CSV 说明](https://owasp.org/www-community/attacks/CSV_Injection)。

需要核对文件交付时，可在 `align`、`align-edges`、`align-sessions` 或 `apply` 命令末尾加 `--receipt`。回执包含实际字节数、SHA-256、写入方式和同步状态。下面的命令使用新文件名，第二条只列出可能残留的暂存条目。

```sh
moon run --target js cmd/main -- align examples/reference.csv examples/device.csv checked-timeline.csv --receipt
moon run --target js cmd/main -- inspect-staging .
```

CLI 要求输入为常规文件，拒绝直接传入符号链接。输出目录应由调用方控制。若报告输出遇到断管，退出码为 2，已生成的 CSV 可能仍然存在。

接收方可用带回执的 JSON 报告核对文件是否完整。两项都匹配时退出 0，字节数或 SHA-256 不一致时退出 3，输入无效时退出 2。回执不能证明发送者身份。

```sh
moon run --target js cmd/main -- verify-receipt report.json delivered.csv
```

### 用另一组脉冲验收已保存的模型

`verify` 用同一份录制的不同部分训练和验证。`check-model` 直接评估已保存的模型，既不重新拟合，也不剔除验收脉冲。下面用新文件名运行一次校准，再用未参加训练的 [5 对验收脉冲](examples/check-reference.csv) 和[设备记录](examples/check-device.csv) 设定 1 ms 的逐点误差上限。

```sh
moon run --target js cmd/main -- align examples/reference.csv examples/device.csv training.csv > training.json
moon run --target js cmd/main -- check-model training.json examples/check-reference.csv examples/check-device.csv --max-error-ms 1
```

示例故意给 `v4` 加入偏差。5 对脉冲的绝对误差中位数约为 `0.15 ms`，`v4` 映射后比基准早 `3 ms`。报告中 `worst_pulse.signed_error_ms` 约为 `-3`，`exceeded_pulses` 为 `1`，`passed` 为 `false`，命令返回 **3**。将限值改为 `3` 可通过验收。去掉 `--max-error-ms` 只输出统计结果。

请用同一套连续时钟下、未参与拟合的脉冲做验收。命令至少需要 1 对共有 ID，单侧脉冲会分别计数。未匹配的记录没有误差值，验收时还应检查 `matched_pulses` 是否足够。生成报告请使用 UTF-8，Windows PowerShell 5.1 可把 `> training.json` 换为 `| Out-File -Encoding utf8 training.json`。重定向文件由外壳写入，请避免使用已有文件名。

### 分段校准

`align` 默认使用恒定时钟速率的线性模型。如果日志中的时钟漂移随时间缓慢变化，可以在输出路径后加上 `--piecewise`。

```sh
moon run --target js cmd/main -- align reference.csv device.csv timeline.csv --piecewise
```

分段校准根据有效脉冲数选择等时窗口数。基础上限为 12 至 24 个。仅当残差呈平滑欠拟合、候选窗全部有支撑，且内部留出与完整训练两次比较都将 P95 降低至少 10%、中位数和最大值均不升高时，默认配置才逐步增加到最多 96 窗。显式指定窗数会关闭这一步。详见[复杂漂移验证](docs/漂移验证.md)。每窗默认至少需要 8 个有效脉冲。采样不均匀时，如果合格窗口少于 3 个，工具会逐步减少窗口数并重新分箱，直到获得至少 3 个节点或确认数据不足。每个节点采用窗内设备时间和残差各自的中位数。模型在校正后的节点之间插值，两端默认沿用全局时钟速率。

### 自动选择模型

在输出路径后加上 `--auto`，工具会根据当前录制的留出测试结果选择模型。

```sh
moon run --target js cmd/main -- align reference.csv device.csv timeline.csv --auto
```

自动模式会在以下条件同时满足时选择分段模型。

- 在两组区间内留出测试中，分段模型的中位误差和 P95 误差均不高于剔除异常脉冲后的线性模型。
- 至少有一组区间内测试的 P95 误差降幅达到 10%，且绝对降幅达到 1 微秒。
- 如果有普通设备事件落在有效同步锚点区间之外，对应的首段或末段测试也要满足中位误差和 P95 的比较要求，且外推距离须落在该组测试覆盖的范围内。已剔除或未配对的同步脉冲仍计入覆盖诊断，自动选型使用普通事件的外推距离。

其余情况使用剔除异常脉冲后的线性模型。JSON 报告会给出模型选择、理由，以及可用的留出测试结果。这些结果用于为本次录制选模型。评估模型在新数据上的精度需要独立录制的数据。

每份对齐报告都会列出有效锚点数、最大锚点间隔、锚点间隔中位数，以及位于锚点区间之前或之后的设备记录数和最大外推距离。报告还会统计严格落在长缺口内部的设备记录数。长缺口指相邻锚点间距超过锚点间隔中位数的 5 倍。使用分段模型时，报告也会统计首末修正节点之间的设备记录数。这些指标描述同步采样的覆盖范围，留出测试则单独报告实测误差。`max_event_before_s` 和 `max_event_after_s` 只统计普通事件。

### 误差验证

`verify` 报告绝对误差的中位数、按最近秩法计算的 P95 和最大值，单位为毫秒。工具分别执行四组留出测试：每 5 个脉冲留出 1 个、留出中间 20%、留出开头 20% 和留出末尾 20%。开头和末尾两组用于验证两个方向的外推表现。

在每组测试中，线性模型和分段模型使用同一组经过异常筛选的训练锚点，所有留出的脉冲都计入误差。报告也提供固定时差校正和未经异常筛选的普通线性拟合结果，作为基线。某个基线失败时，该分数省略，并以对应的 `*_unavailable` 字段说明原因，其他分数和留出组继续报告。MoonBit 库中，这两个基线分数在 0.5.0 起为可选值。筛选后拟合失败由 `screened_unavailable` 说明，可用窗口太少等分段计算失败由 `piecewise_unavailable` 说明。用于估计已测试外推距离的脉冲还需通过联合筛选和跨缺口连续性检查，详细阈值见[接口契约](docs/接口契约.md#4-影响自动选型与配对的内部阈值)。

## 在 MoonBit 中使用

核心库不依赖 Node.js，可在 `js`、`wasm-gc`、`wasm` 和 `native` 后端独立使用。运行纯库示例：

```sh
moon run examples/library --target wasm-gc
```

完整调用代码见 [examples/library/main.mbt](examples/library/main.mbt)。核心库提供 `Event::new`、`read_log`、`read_device_log`、`calibrate*`、`verify*`、`check_model`、`timeline_csv`、`EdgeTrace::from_pulse_times`、`match_edges*`、`ClockModel::apply`、`ClockModel::invert`、`version` 与 `provenance_json`，`ClockModel` 与 `CalibrationOptions` 均支持 `@json.FromJson` 和 `ToJson`。

## 自定义校准参数与模型复用

`align`、`verify`、`align-edges` 和 `verify-edges` 支持 `--config 配置.json`。选项可以放在子命令后的任意位置。路径以 `--` 开头时，可在路径前用 `--` 结束选项解析。

| JSON 字段 | 默认值 | 含义 |
| --- | --- | --- |
| `mad_multiplier` | 6 | MAD 异常筛选倍率 |
| `outlier_floor_ms` | 1 | 异常判断的最低阈值（毫秒） |
| `window_count` | 自动 | 等时窗口数上限，显式设置范围为 3–96 |
| `min_window_pulses` | 8 | 每个窗口所需的最少脉冲数 |
| `long_gap_multiplier` | 5 | 长缺口阈值相对于锚点间隔中位数的倍率 |
| `auto_min_p95_ratio` | 0.1 | 自动选择分段模型所需的最小相对 P95 降幅 |
| `auto_min_p95_ms` | 0.001 | 自动选择分段模型所需的最小绝对 P95 降幅（毫秒） |
| `local_end_rates` | false | 首端和末端分别采用各自相邻两节点的速率外推 |

例如，把 `{"outlier_floor_ms":0.2,"min_window_pulses":5}` 保存为 `config.json`，可以执行以下命令。启用局部端点速率后，留出测试也使用该策略。区间外推时，先比较首段和末段的留出结果。

```sh
moon run --target js cmd/main -- align --config config.json reference.csv device.csv timeline.csv --auto > alignment.json
moon run --target js cmd/main -- apply alignment.json another-device.csv converted.csv
moon run --target js cmd/main -- --version
```

`apply` 和 `check-model` 可读取独立模型 JSON 或 `align`、`align-edges` 生成的完整报告（最大 64 MiB）。`apply` 只转换设备记录，沿用原来的时钟模型。如果只转换普通事件，可以只提供 `device_time_s` 和 `event` 列，省略 `pulse_id`。

在不支持硬链接的文件系统上，可以显式加 `--portable-output`。硬链接不可用时，工具会以独占方式复制，已有文件仍受保护。复制过程可能被其他程序看到。

## 开发验证

```sh
node scripts/check-toolchain.mjs
node scripts/version.mjs
moon fmt --check
moon check --deny-warn --target all
moon test --target js
moon test --target wasm-gc -p huahai29/moonclocksync
moon test --target wasm -p huahai29/moonclocksync
moon test --target native -p huahai29/moonclocksync
moon run examples/library --target wasm-gc
moon run examples/audit --target wasm-gc
moon run examples/stream --target native
moon run examples/network --target native
moon run examples/sync --target native
moon run examples/snapshot --target native
moon run --target wasm-gc tests/joint_reference
moon run --target wasm-gc tests/network_reference
moon run --target wasm-gc tests/acceptance
moon run --target wasm-gc tests/reference
python tests/package_smoke.py
node --test tests/coverage-check.test.mjs tests/consistency-check.test.mjs tests/benchmark-check.test.mjs tests/version-check.test.mjs tests/snapshot-benchmark.test.mjs
python tests/test_install_ci_toolchain.py
python tests/test_fetch_ibl.py
python tests/test_fetch_atlas.py
node scripts/benchmark.mjs --quick
node scripts/benchmark-snapshot.mjs --quick
node scripts/coverage.mjs
node tests/readme-check.mjs
node tests/demo-check.mjs
python tests/oracle.py
python scripts/test_cli.py
node tests/consistency.mjs
```

推送和拉取请求会在 GitHub Actions 的 Linux 和 Windows 环境运行上述全部检查，并在独立的 `consistency` 任务中核对双平台规范化摘要一致。详见[验证记录](docs/验证记录.md)。

## CSV 输入格式

| 字段 | 含义 |
| --- | --- |
| `pulse_id` | 两台设备中相同的 ID 代表同一个物理同步事件。同一会话内每侧的非空 ID 必须唯一。 |
| `session_id` | 保留列。多会话文件中每行必填，使用 `align-sessions`。单会话命令拒绝带此列的文件。 |
| `device_time_s` | 设备本地时钟的时间值，单位为秒，必须为有限数值。 |
| `event` | 可选的事件标签。普通事件的 `pulse_id` 留空，且需要填写事件标签。 |

表头字段可以按任意顺序排列，工具会忽略其他字段。支持带引号的字段、UTF-8 BOM、CRLF 和 LF。除 `sync --summary` 的事件表外，每份输入最多支持 100,000 行、256 列。CLI 读取上限为 8 MiB（模型报告为 64 MiB），核心库字符串解析上限为 8,388,608 个 UTF-16 code units。只在一台设备中出现的脉冲也会保留在时间轴中，模型拟合使用两台设备共有的脉冲。输出按校准后的时间排序，并保留每条记录的原始时间戳和来源。两条设备记录因浮点精度映射到同一时刻时，按原始设备时间排序。

`align` 至少需要 3 个时间戳互异的共有脉冲。匹配到至少 6 个脉冲时，工具以分离点对的斜率中位数估算初始速率，并用两台设备各自的时间戳中位数居中。筛选时，优先用邻近脉冲估算局部漂移，再对相对于局部趋势的偏差使用中位数绝对偏差（MAD）阈值。可用的局部估算不足时使用整体残差中位数。阈值最低为 1 ms，筛选后使用有效脉冲重新拟合。匹配到 3 至 5 个脉冲时，直接进行线性拟合。`verify` 至少需要 8 个共有脉冲。

短日志中，连续两个错误脉冲有可能把正常邻居挤出拟合。工具会在 8 至 24 个候选点中检查这种情况。长缺口边缘若仅有两个脉冲，还会根据缺口两侧的局部速率复核平滑漂移。所有原始共有脉冲仍参加连续性检查。

连续几个脉冲一起跳变时，工具会用较远的邻居复查局部趋势。只有过半邻居支持新趋势时才更新偏差，最终阈值保持不变。留出验证遇到时间跳变或连续 3 个无效观测时，已验证的外推距离会在该处停止增长，所有留出脉冲仍参与误差统计。

每份文件应使用同一条连续的时间基准。异常点长期占据局部多数时，筛选可能把它们当成正常趋势。设备重启、时钟重置或速率明显改变时，请按连续时段分别校准。超出共有脉冲区间的时间估计属于外推。

## 独立验证与外部数据

```sh
moon run --target wasm-gc tests/reference
moon run --target js tests/reference -- --case 8
```

[独立 MoonBit 求解器](docs/独立验证.md)把时钟约束化为图上的最短路，核对 18,432 个可重放场景、73,728 个事件的可行区间、误差与判定。第二条命令重放曾暴露大时间戳舍入问题的案例。固定故障矩阵与随机检验各自保留。

新增[手机接收机时钟](docs/手机时钟回放.md)与[飞控时间戳](docs/外部时钟回放.md)回放。手机两份日志的 49 个末段时刻均在 1 ms 以内。飞控末段 119 条有 2 条超过 10 ms，整组未通过。它们分别衡量对接收机时间估计和飞控日志时间的预测，不能推断绝对授时精度。

## 真实数据验收

验收数据来自国际脑实验室（IBL）的 ZM_2240 录制。两支探头各自在 6 号通道记录了 4,774 个上升沿，覆盖约 79.5 分钟。下载脚本使用 IBL 公布的探头到录制时钟映射核对配对关系，再按时间顺序分配脉冲 ID，并导出各探头原始时间戳。使用 Python 3.10 或更高版本和 MoonBit 命令行即可复现这组数据的留出测试。[原始数据](https://ibl.flatironinstitute.org/public/mainenlab/Subjects/ZM_2240/2020-01-21/001/raw_ephys_data/)

```sh
python scripts/fetch_ibl_pulses.py ibl-pulses
moon run --target js cmd/main -- verify ibl-pulses/probe01.csv ibl-pulses/probe00.csv
moon run --target js tests/ibl_replay -- ibl-pulses
```

[MoonBit 回放程序](tests/ibl_replay/main.mbt) 用前 3,819 对脉冲拟合并重新读取分段模型，用末尾 955 对验收，再逐项对照 `verify` 的末段留出结果。此次 P95 约为 **0.27745 ms**，最大绝对误差约为 **0.29626 ms**，出现在脉冲 `4746`。程序还会在隐藏原始 ID 后注入丢失和多余脉冲，逐对检查下文的配对结果。

| 留出数据 | 筛选后的线性模型（中位数 / P95） | 分段模型（中位数 / P95） |
| --- | --- | --- |
| 每 5 个留 1 个（955 个） | 0.033 / 0.179 ms | 0.012 / 0.066 ms |
| 中间 20%（955 个） | 0.027 / 0.052 ms | 0.011 / 0.028 ms |
| 开头 20%（954 个） | 0.076 / 0.132 ms | 0.037 / 0.093 ms |
| 末尾 20%（955 个） | 0.062 / 0.281 ms | 0.065 / 0.277 ms |

在这次录制中，设备事件位于有效校准区间内时，自动模式选择分段模型。加入一条晚于最后一个有效脉冲的设备事件后，自动模式改用线性模型，因为分段模型在末段留出测试中的中位误差有所上升。表中数据仅对应这次真实录制，仓库中的示例 CSV 使用模拟数据。[IBL 同步实现与时间映射说明](https://docs.internationalbrainlab.org/_modules/ibllib/ephys/sync_probes.html)

### 两次录制与故障注入

另一次录制取自同一实验对象[次日的数据](https://ibl.flatironinstitute.org/public/mainenlab/Subjects/ZM_2240/2020-01-22/001/raw_ephys_data/)。回放程序把最后约 20% 的配对留到最后评分。前两列误差来自分段模型，错位列在另一组实验中故意把两个人工锚点错开一个周期。

```sh
python scripts/fetch_ibl_pulses.py ibl-second --session 2020-01-22
moon run --target js tests/ibl_replay -- ibl-second
moon run --target wasm-gc tests/acceptance
```

| 录制 | 脉冲对 | 末段 P95 | 末段最大误差 | 错位后超过 1 ms 的留出点 | 丢失和多余脉冲实验中正确 / 错误配对 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 2020-01-21 | 4,774 | 0.27745 ms | 0.29626 ms | 955 / 955 | 4,654 / 0 |
| 2020-01-22 | 4,648 | 0.02923 ms | 0.04038 ms | 930 / 930 | 4,528 / 0 |

**一个会影响是否放行的反例。** 另将每 5 个脉冲分为 3 个训练点、1 个独立标记、1 个隐藏参考时间的事件。设上限 1 ms、单端标记误差 0.05 ms、相对速率偏差上限 50 ppm。首日仅用标记构建的区间漏掉事件 `4305`。原始训练脉冲 `4307` 至 `4308` 在 1 秒内出现约 0.267 ms 的间隔差，超过假设允许的 0.150 ms。完整验收返回 `insufficient`，次日 929 条隐藏事件通过。改用 300 ppm 做敏感性分析时，两次录制的 954 和 929 条事件都通过。参数应来自硬件规格或独立测量，不能为了通过而调宽。

[可复现的故障测试](tests/acceptance/main.mbt)覆盖 12 种场景、16 个时间原点。64 个正常对照通过，128 个应拦截场景中 32 个超限、96 个证据不足，未发现误放行。这些是固定测试集的结果。两次录制来自同一实验对象，无法推断其他传感器或任意现场的误放行概率。详见[验收标准与复现方法](docs/0.9.0验收.md)。

## 无编号脉冲配对

两台设备只导出脉冲时间时，可以用 `match-edges` 先查看配对诊断，再用 `align-edges` 配对并生成时间轴。

```sh
moon run --target js cmd/main -- match-edges examples/edge-reference.csv examples/edge-device.csv examples/edge-anchors.csv 5
moon run --target js cmd/main -- align-edges examples/edge-reference.csv examples/edge-device.csv examples/edge-anchors.csv 5 edge-timeline.csv
```

设备文件必填 `device_time_s`，单位为秒。省略 `kind` 列时，每条数据都是脉冲。有 `kind` 列时，用 `pulse` 表示脉冲，用 `event` 表示普通事件，并在 `event` 列填写该事件的标签。脉冲时间戳必须按文件顺序严格递增。普通事件可出现在任意行。

锚点文件包含 `reference_pulse` 和 `device_pulse` 两列，填写至少两组已确认来自同一物理事件的脉冲序号。序号从 1 开始，只计脉冲行。两列均须严格递增。上面命令中的 `5` 是基准时钟上的配对容差，单位为毫秒。

指定速率上限后，所有可信锚点必须能同时满足该上限和配对容差。自 0.14.1 起，每轮推断和外推也检查整组约束。与任一锚点冲突的推断不会获配共同 ID。同一轮两项推断互相矛盾时，两项都暂不采用。工具用相邻锚点在各自区间内估算时钟关系，只有参考端和设备端互为唯一候选时才分配共同 ID。锚点范围以外的脉冲、区间内无候选的脉冲和存在候选冲突的脉冲分别计数。这些记录仍保留在时间轴里，使用带设备侧前缀的 ID。配对报告中的最大残差是相对于锚点估算的偏差，可以用来检查匹配容差。校准精度另由校准报告和留出测试衡量。规则脉冲可能因时钟漂移产生周期错位，宜在整个待配对区间布置可靠锚点，并按采集抖动选取容差。

`align-edges` 至少需要三对脉冲，成功后同时输出 `matching` 和 `calibration` 两部分 JSON。可以在输出路径后加 `--piecewise` 或 `--auto`。如果当前配对太少，`match-edges` 仍会输出配对诊断。

配对报告的 `intervals` 列出每组相邻可信锚点的时间跨度和估算 ppm。可用 `--max-rate-ppm` 输入独立测得的最大绝对速率误差，检查锚点并收窄搜索范围。已知速率界限时，可加 `--refine`，迭代细化区间（最多 16 轮，使用通过物理范围校验、双方唯一且残差不超过 0.25 倍容差的配对作为新锚点）。每轮只有在保留上一轮全部配对且不减少总配对数时才会采用。

`--extrapolate-s` 接受最多尝试向锚点外匹配多少秒，要求同时提供 `--max-rate-ppm`。实际搜索距离还受相邻可信锚点区间跨度限制，报告单独列出 `extrapolated_pairs`。速率界限需要来自设备规格或独立测量。周期脉冲仍需靠可信锚点消除整周期错位。

```sh
moon run --target js cmd/main -- verify-edges reference-edges.csv device-edges.csv anchors.csv 5 --max-rate-ppm 50 --refine
```

`verify-edges` 在配对后运行留出验证，至少需要 8 对脉冲。留出误差度量的是这些配对下的时间校准效果。

对上文首日的 IBL 数据做故障注入后，基准端删除了 44 个脉冲，设备端删除了 60 个脉冲，并加入 22 个误触发和 16 个重复触发。首末两个真实脉冲对作为锚点，使用 5 ms 容差，工具保留了 4,654 对正确配对，其中 4,652 对由工具推断。逐对与原始配对核对，错配为 0。结果对应这一次录制和这组注入条件。

CSV 解析状态机改编自 MIT 许可的 [moonplacement](https://github.com/huahai29/moonplacement)，详见[第三方声明](THIRD_PARTY_NOTICES.md)。
