# MoonClockSync

[![CI](https://github.com/huahai29/moonclocksync/actions/workflows/ci.yml/badge.svg)](https://github.com/huahai29/moonclocksync/actions/workflows/ci.yml)

MoonClockSync 用于在测试结束后离线对齐两台设备的日志。以控制器日志为基准，把另一台设备的时间戳映射到同一条时间轴，就能对照查看控制命令和实测响应。

时钟校准、同步脉冲匹配、CSV 处理和误差验证均由 MoonBit 实现。命令行工具使用 JavaScript 编译目标，并通过 Node.js 读写文件。工具可离线运行，无需安装第三方依赖包。

文档导航：[接口契约与阈值](docs/接口契约.md) · [CLI 安全交付](docs/CLI安全交付.md) · [验证记录](docs/验证记录.md) · [更新记录](CHANGELOG.md) · [贡献指南](CONTRIBUTING.md)

## 语言分工与模块

| 语言 | 在项目中做什么 |
| --- | --- |
| MoonBit | 全部时钟校准、异常筛选、分段插值/反演、留出验证、无编号脉冲配对与 CSV 状态机 |
| JavaScript | 命令行文件读写与独占发布（`cmd/main`），以及工具链、覆盖率与跨平台一致性校验脚本 |
| Python | 仅用于 CLI 集成测试、独立高精数值对照与可选 IBL 公开数据下载，不参与运行时计算 |

| 模块 | 职责 | 关键文件 |
| --- | --- | --- |
| 解析与导出 | CSV 状态机、设备日志读写、时间轴排序导出 | `csv.mbt`、`log.mbt` |
| 线性与筛选 | 居中 OLS、局部漂移 MAD 筛选、覆盖诊断 | `calibration.mbt`、`coverage.mbt` |
| 分段与选型 | 等时窗口中位数节点、模型校验/反演、自动选型、四组留出验证 | `piecewise.mbt`、`model.mbt`、`automatic.mbt`、`verification.mbt` |
| 无编号配对 | 脉冲沿日志解析、区间滑窗配对、迭代细化与有界外推 | `edge_log.mbt`、`edge_matching.mbt` |
| 配置与版本 | 校准选项解析/校验、单一版本与源码指纹 | `options.mbt`、`version.mbt` |
| 宿主与示例 | Node.js CLI 入口、纯 MoonBit 库示例 | `cmd/main/`、`examples/library/` |

## 快速开始

安装 [MoonBit SDK](https://www.moonbitlang.com/download/)（`moonc >= 0.10.16`，CI 固定版本见 `.moonbit-version`）和 Node.js 22.3 或更高版本。仓库中的示例用模拟数据展示控制器命令和电流传感器响应。

```sh
moon run --target js cmd/main -- align examples/reference.csv examples/device.csv timeline.csv
moon run --target js cmd/main -- verify examples/reference.csv examples/device.csv
moon test --target js
```

`align` 将时间轴写入新文件，默认要求输出位置所在的本地文件系统支持硬链接。命令会在标准输出中打印 JSON 报告，其中包括 `generator` 溯源信息（版本与源码摘要）、校准模型、估算的时钟漂移（ppm）、脉冲计数、剔除的脉冲 ID、异常值阈值和有效校准区间。已有输出文件会受到保护（保证边界见[CLI 安全交付](docs/CLI安全交付.md)）。输入无效或校准失败时，命令以状态码 2 退出，并向标准错误输出报告原因。

### 分段校准

`align` 默认使用恒定时钟速率的线性模型。如果日志中的时钟漂移随时间缓慢变化，可以在输出路径后加上 `--piecewise`。

```sh
moon run --target js cmd/main -- align reference.csv device.csv timeline.csv --piecewise
```

分段校准根据有效脉冲数选择等时窗口数。常规上限为 12 个，短日志减少窗口，长日志最多可用 24 个。每个窗口至少需要 8 个可用脉冲，再以窗口残差中位数建立修正节点。至少需要 3 个符合条件的窗口。报告会列出用于修正的节点。模型在节点间插值，并在两端沿用全局时钟速率。日志较短或主要关注外推精度时，可以使用线性模型。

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

完整调用代码见 [examples/library/main.mbt](examples/library/main.mbt)。核心库提供 `Event::new`、`read_log`、`read_device_log`、`calibrate*`、`verify*`、`timeline_csv`、`EdgeTrace::from_pulse_times`、`match_edges*`、`ClockModel::apply`、`ClockModel::invert`、`version` 与 `provenance_json`，`ClockModel` 与 `CalibrationOptions` 均支持 `@json.FromJson` 和 `ToJson`。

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

`apply` 可读取独立模型 JSON 或 `align`、`align-edges` 生成的完整报告（最大 64 MiB）。输入设备文件使用同一设备时钟和标准 CSV 格式；如果只转换普通事件，也可以只提供 `device_time_s` 和 `event` 列而省略 `pulse_id`。输出只包含转换后的设备记录，不重新拟合。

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
node scripts/coverage.mjs
node tests/readme-check.mjs
python tests/oracle.py
python scripts/test_cli.py
node tests/consistency.mjs
```

推送和拉取请求会在 GitHub Actions 的 Linux 和 Windows 环境运行上述全部检查，并在独立的 `consistency` 任务中核对双平台规范化摘要一致。详见[验证记录](docs/验证记录.md)。

## CSV 输入格式

| 字段 | 含义 |
| --- | --- |
| `pulse_id` | 两台设备中相同的 ID 代表同一个物理同步事件。每份日志中的非空 ID 必须唯一。 |
| `device_time_s` | 设备本地时钟的时间值，单位为秒，必须为有限数值。 |
| `event` | 可选的事件标签。普通事件的 `pulse_id` 留空，且需要填写事件标签。 |

表头字段可以按任意顺序排列，工具会忽略其他字段。支持带引号的字段、UTF-8 BOM、CRLF 和 LF。每份输入最多支持 100,000 行、256 列；CLI 读取上限为 8 MiB 字节（`apply` 报告为 64 MiB），核心库字符串解析上限为 8,388,608 个 UTF-16 code units。只在一台设备中出现的脉冲也会保留在时间轴中，模型拟合使用两台设备共有的脉冲。输出按校准后的时间排序，并保留每条记录的原始时间戳和来源。

`align` 至少需要 3 个时间戳互异的共有脉冲。匹配到至少 6 个脉冲时，工具以分离点对的斜率中位数估算初始速率，并用两台设备各自的时间戳中位数居中。筛选时，优先用邻近脉冲估算局部漂移，再对相对于局部趋势的偏差使用中位数绝对偏差（MAD）阈值。可用的局部估算不足时使用整体残差中位数。阈值最低为 1 ms，筛选后使用有效脉冲重新拟合。匹配到 3 至 5 个脉冲时，直接进行线性拟合。`verify` 至少需要 8 个共有脉冲。

每份文件应使用同一条连续的时间基准。发生时钟重置或时钟速率明显变化时，可能需要分区间处理。超出共有脉冲区间的时间估计属于外推。校准可以衡量记录中同步脉冲的对齐程度。设备或测量通道自身的采集延迟需要另行测量。

## 真实数据验收

验收数据来自国际脑实验室（IBL）的 ZM_2240 录制。两支探头各自在 6 号通道记录了 4,774 个上升沿，覆盖约 79.5 分钟。下载脚本使用 IBL 公布的探头到录制时钟映射核对配对关系，再按时间顺序分配脉冲 ID，并导出各探头原始时间戳。使用 Python 3.10 或更高版本和 MoonBit 命令行即可复现这组数据的留出测试。[原始数据](https://ibl.flatironinstitute.org/public/mainenlab/Subjects/ZM_2240/2020-01-21/001/raw_ephys_data/)

```sh
python scripts/fetch_ibl_pulses.py ibl-pulses
moon run --target js cmd/main -- verify ibl-pulses/probe01.csv ibl-pulses/probe00.csv
```

| 留出数据 | 筛选后的线性模型（中位数 / P95） | 分段模型（中位数 / P95） |
| --- | --- | --- |
| 每 5 个留 1 个（955 个） | 0.033 / 0.179 ms | 0.012 / 0.066 ms |
| 中间 20%（955 个） | 0.027 / 0.052 ms | 0.011 / 0.028 ms |
| 开头 20%（954 个） | 0.076 / 0.132 ms | 0.037 / 0.093 ms |
| 末尾 20%（955 个） | 0.062 / 0.281 ms | 0.065 / 0.277 ms |

在这次录制中，设备事件位于有效校准区间内时，自动模式选择分段模型。加入一条晚于最后一个有效脉冲的设备事件后，自动模式改用线性模型，因为分段模型在末段留出测试中的中位误差有所上升。表中数据仅对应这次真实录制，仓库中的示例 CSV 使用模拟数据。[IBL 同步实现与时间映射说明](https://docs.internationalbrainlab.org/_modules/ibllib/ephys/sync_probes.html)

## 无编号脉冲配对

两台设备只导出脉冲时间时，可以用 `match-edges` 先查看配对诊断，再用 `align-edges` 配对并生成时间轴。

```sh
moon run --target js cmd/main -- match-edges examples/edge-reference.csv examples/edge-device.csv examples/edge-anchors.csv 5
moon run --target js cmd/main -- align-edges examples/edge-reference.csv examples/edge-device.csv examples/edge-anchors.csv 5 edge-timeline.csv
```

设备文件必填 `device_time_s`，单位为秒。省略 `kind` 列时，每条数据都是脉冲。有 `kind` 列时，用 `pulse` 表示脉冲，用 `event` 表示普通事件，并在 `event` 列填写该事件的标签。脉冲时间戳必须按文件顺序严格递增。普通事件可出现在任意行。

锚点文件包含 `reference_pulse` 和 `device_pulse` 两列，填写至少两组已确认来自同一物理事件的脉冲序号。序号从 1 开始，只计脉冲行。两列均须严格递增。上面命令中的 `5` 是基准时钟上的配对容差，单位为毫秒。

工具用相邻锚点在各自区间内估算时钟关系，只有参考端和设备端互为唯一候选时才分配共同 ID。锚点范围以外的脉冲、区间内无候选的脉冲和存在候选冲突的脉冲分别计数。这些记录仍保留在时间轴里，使用带设备侧前缀的 ID。配对报告中的最大残差是相对于锚点估算的偏差，可以用来检查匹配容差。校准精度另由校准报告和留出测试衡量。规则脉冲可能因时钟漂移产生周期错位，宜在整个待配对区间布置可靠锚点，并按采集抖动选取容差。

`align-edges` 至少需要三对脉冲，成功后同时输出 `matching` 和 `calibration` 两部分 JSON。可以在输出路径后加 `--piecewise` 或 `--auto`。如果当前配对太少，`match-edges` 仍会输出配对诊断。

配对报告的 `intervals` 列出每组相邻可信锚点的时间跨度和估算 ppm。可用 `--max-rate-ppm` 输入独立测得的最大绝对速率误差，检查锚点并收窄搜索范围。已知速率界限时，可加 `--refine`，迭代细化区间（最多 16 轮，使用通过物理范围校验、双方唯一且残差不超过 0.25 倍容差的配对作为新锚点）。每轮只有在保留上一轮全部配对且不减少总配对数时才会采用。

`--extrapolate-s` 接受最多尝试向锚点外匹配多少秒，要求同时提供 `--max-rate-ppm`。实际搜索距离还受相邻可信锚点区间跨度限制，报告单独列出 `extrapolated_pairs`。速率界限需要来自设备规格或独立测量。周期脉冲仍需靠可信锚点消除整周期错位。

```sh
moon run --target js cmd/main -- verify-edges reference-edges.csv device-edges.csv anchors.csv 5 --max-rate-ppm 50 --refine
```

`verify-edges` 在配对后运行留出验证，至少需要 8 对脉冲。留出误差度量的是这些配对下的时间校准效果。

对上文的 IBL 数据做故障注入后，基准端删除了 44 个脉冲，设备端删除了 60 个脉冲，并加入 22 个误触发和 16 个重复触发。首末两个真实脉冲对作为锚点，使用 5 ms 容差，工具保留了 4,654 对正确配对，其中 4,652 对由工具推断。逐对与原始配对核对，错配为 0。结果对应这一次录制和这组注入条件。

CSV 解析的状态机改编自采用 MIT 许可证的 moonplacement 项目。[moonplacement](https://github.com/huahai29/moonplacement)
