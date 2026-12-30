# MoonClockSync

[![CI](https://github.com/huahai29/moonclocksync/actions/workflows/ci.yml/badge.svg)](https://github.com/huahai29/moonclocksync/actions/workflows/ci.yml)

MoonClockSync 用同步脉冲把控制器、传感器和相机的离线日志放到同一条时间轴上。给出设备速率和测量误差上限后，可以逐条判断事件能否满足精度要求，并追溯到影响结果的脉冲。

[命令速查](docs/命令速查.md) · [MoonBit API 指南](docs/API指南.md) · [使用手册](docs/使用手册.md) · [输入与阈值](docs/接口契约.md) · [更新记录](CHANGELOG.md)

## 快速开始

安装 [MoonBit SDK](https://www.moonbitlang.com/download/)（`moonc >= 1.0.0-rc3`，本版验证使用 `1.0.0-rc3+59b6157b9`）和 Node.js 22.3+。在[源码仓库](https://github.com/huahai29/moonclocksync)根目录运行以下命令。示例使用合成数据，无需连接设备。所有输出请使用新文件名。

```sh
moon run --target js cmd/main -- align examples/reference.csv examples/device.csv timeline.csv --receipt --report-out report.json
moon run --target js cmd/main -- verify-receipt report.json timeline.csv
```

1. 在 `timeline.csv` 中找到控制器第 43 秒的命令和设备本地第 31.07 秒的响应。校准后响应发生在约 43.07155 秒，两者相差约 **71.55 ms**。
2. 在 `report.json` 中检查 10 对同步脉冲、约 +50 ppm 的漂移和交付回执。第二条命令返回 `passed: true` 表示收到的 CSV 字节与回执相符。
3. 如果任务有精度要求，还需做[独立验收](docs/使用手册.md#严格验收)。回执校验只检查文件完整性。

## 时间轴与报告一起交付

用 `--bundle-out` 替换输出 CSV 路径，成功后整个新目录一次出现，自动包含时间轴和带回执的报告。若要求精度验收，仍需配置 `--strict` 和独立证据。

```sh
moon run --target js cmd/main -- align examples/reference.csv examples/device.csv --bundle-out capture-01
moon run --target js cmd/main -- verify-receipt capture-01/report.json capture-01/timeline.csv
```

适用于 Windows 和支持 GNU `mv --no-copy` 的 Linux 本地文件系统。目录已存在时拒绝覆盖。验收受阻时只向标准输出写诊断。[严格验收示例、平台要求与中断恢复](docs/CLI安全交付.md#事务式目录交付)

## 我手里有什么数据

| 场景 | 入口 | 操作说明 |
| --- | --- | --- |
| 两份带同步编号的日志 | `align`、`verify` | [拟合、留出和模型选择](docs/使用手册.md#快速开始) |
| 没有共同编号的边沿 | `match-edges`、`verify-edges` | [先检查配对歧义](docs/使用手册.md#无编号脉冲配对) |
| 已有模型和另一份事件表 | `apply`、`audit`、`diff` | [复用前核对精度](docs/使用手册.md#保存模型的验收解释和对比) |
| 多次开机或时钟回退 | `align-sessions` | [按会话隔离](docs/使用手册.md#设备重启与脉冲歧义) |
| 三台以上设备、间接同步 | `sync`、`trace-sync` | [联合校准](docs/联合校准.md)和[多批快照](docs/校准快照.md) |
| 已知触发与响应，想判断延迟 | `network` | [跨设备延迟](docs/跨设备延迟.md) |
| 尚未采集，想确定脉冲间隔 | `plan` | [采集规划](docs/使用手册.md#采集前要打多少个同步标记) |

[CSV 字段、上限与示例](docs/使用手册.md#csv-输入格式) · [自定义校准参数](docs/使用手册.md#自定义校准参数与模型复用)

## 导出受阻时怎么办

```sh
moon run --target js cmd/main -- demo --html --report-out demo.html
moon run --target js cmd/main -- help sync
```

打开 `demo.html`，切换「故障记录」与「对照复验」。第 9 行错写 20 ms 时整批导出受阻。改用已知正确的对照值后，4 条事件均通过。实际采集应先核对原始记录。[查看完整复验步骤](docs/故障复验.md)

| 退出码 | 下一步 |
| ---: | --- |
| 0 | 读取报告，交付 CSV 时核对回执 |
| 2 | 检查参数、文件和标准错误。若 CSV 已发布，先核对现有文件再重试 |
| 3 | 检查超限项、不可行的规划或回执不符 |
| 4 | 检查证据缺口、时钟断点或冲突，必要时补采 |

`--report-out` 将 JSON 或 HTML 写到新文件，省略时输出到标准输出。单独指定两个文件时分别发布，中途失败可能只生成一个。详见[交付与恢复](docs/CLI安全交付.md)和[暂存巡检](docs/暂存巡检.md)。处理不可信 CSV 时，请用纯文本工具打开，或禁用电子表格公式求值。

## 在 MoonBit 项目中使用

已发布的核心库通过 [Mooncakes](https://mooncakes.io/docs/huahai29/moonclocksync) 安装。核心只依赖 MoonBit 标准库，支持 JS、Wasm GC、Wasm 和 Native。

```sh
moon add huahai29/moonclocksync
```

0.16.0 起，`align_logs` 统一处理单设备拟合、可选验收和分块导出。传入验收策略后，只有整批通过时才返回时间轴。未传策略的结果未经精度验收。

```moonbit
let result = @clock.align_logs(reference, device, policy~, evidence=checks)
match result.timeline {
  Some(chunks) => for chunk in chunks { output.write_string(chunk) }
  None => println(Json(result.audit))
}
```

上面是函数内片段。可在本仓库直接运行[完整示例](examples/align/main.mbt)，比较 0.25 ms 和 0.125 ms 两种预算。[导入配置与参数](docs/单设备对齐.md)

```sh
moon run examples/align --target wasm-gc
```

## 从源码检查、构建和测试

在 GitHub 仓库根目录执行以下命令。`moon build` 构建 CLI，`moon test` 运行核心库和 CLI 的 JS 测试。上面的 `examples/align` 示例应将第 5 秒对齐到第 17 秒，收紧预算后阻止导出。

```sh
node scripts/check-toolchain.mjs
moon check --deny-warn --target all
moon build --target js --release cmd/main
moon test --target js
```

[完整验证流程](CONTRIBUTING.md)还包含四后端测试、独立求解对照和发布包消费测试。开发脚本和跨平台测试仅随源码仓库提供。

## 真实数据验收

- [IBL 两次录制](docs/实测记录.md)和[三设备回放](docs/三设备回放.md)展示实测、留出验证和可复现的故障注入。
- [四探头网络授时](docs/网络授时回放.md)的 107 条留出观测均在预测区间内，仍有 1 条最坏误差上界超出预算。观测一致与精度可保证是两项不同的判断。
- [手机接收机](docs/手机时钟回放.md)、[飞控](docs/外部时钟回放.md)、[独立求解验证](docs/独立验证.md)与[性能基准](docs/性能基准.md)列出适用范围和复现步骤。

[工程结构](docs/工程结构.md) · [API 兼容性](docs/API兼容性.md) · [本版验收](docs/0.17.0验收.md) · [验证记录](docs/验证记录.md) · [贡献指南](CONTRIBUTING.md) · [路线图](ROADMAP.md)

本项目使用 [MIT 许可证](LICENSE)。CSV 状态机改编自 MIT 许可的 [moonplacement](https://github.com/huahai29/moonplacement)，详见[第三方声明](THIRD_PARTY_NOTICES.md)。
