# 更新记录

## 0.12.0

- 新增 `bound_delays`、`bound_delays_csv` 与 `network` 命令。在部分设备没有共同脉冲时通过中间设备推导最紧延迟区间，输出两条约束路径，冲突时给出负权回路。加 `--html` 可导出离线中文报告。
- 修复有序时钟序列在大原点相消、二阶矩溢出或下溢时的线性拟合，以及等时窗口临界分箱和次正规数中位数舍入。
- 优化有序、倒序和乱序单会话时间轴的生成，保留相同时间戳的先后次序和调用时快照。多会话维持全局排序。
- 新增 `verify-receipt` 核对交付后的字节数和 SHA-256。允许 Windows 合法短路径，检查原始目录分量中的符号链接与连接点。
- 增加独立 MoonBit 网络求解器对照、双探头留出回放、第五组性能基准和四后端发布包示例。

## 0.11.0

- 修复 `verify` 固定偏移基线在大时间原点下丢失小残差的问题。排序区分舍入后相同的偏移量，偶数样本中位数只在输出时舍入。
- 新增四类 CSV 分块读取、单会话与多会话分块输出和 `ClockModel::apply_many`、`invert_many`。原有库接口保留。多处错误的 CSV 会在最先发现错误的记录处停止。
- CLI 按块解码输入，拒绝直接指向符号链接的输入，检查文件替换，等待输出管道恢复可写。新增 `--receipt` 和只读的 `inspect-staging`。断管等写入错误返回 2，已交付的文件可能存在。
- 拆分局部筛选、配对区间、外推、换算与时间轴代码。新增四组带计算断言的 MoonBit 基准、跨版本回归检查和四后端发布包示例。

## 0.10.1

- 首次在 Mooncakes 发布 `huahai29/moonclocksync`，提供四个后端可用的核心库和最小调用示例。

- 修复大时间原点下拟合偏移丢失、正反变换相消、跨零插值和极小数中位数下溢。
- 严格验收精确比较脉冲误差和连续性跳变。普通 `check-model` 保留旧的舍入余量。重复加载报告时保留训练中断和重新核查要求。
- 修正短日志成组异常和长缺口两侧平滑漂移的筛选，连续性检查仍覆盖全部原始共有脉冲。
- 修正无编号边沿配对的候选遗漏、相邻相位与区间漂移计算。提供速率上限时检查所有可信锚点的共同可行性。
- CLI 拒绝下溢为零的非零时间戳与模型参数、舍入后才变为整数的计数和含有多个模型来源的报告。

## 0.10.0

- 新增 MoonBit `plan_sync` 和 CLI `plan`。给定录制时长、速率偏差、误差预算和允许连续丢失数，计算保护端点时的最少等距标记数，支持核验已有方案。
- 事件界限新增 `minimax_error_ms`。通过 `AuditedEvents::guidance` 和 `explain` 获取补采范围或核查步骤。原有严格放行条件保持不变。
- 默认分段候选在平滑欠拟合时用训练集内部留出验证增加窗数。显式窗数、外层留出、重启和外推检查继续生效。
- 修正大时间原点下误差界限可能额外向外舍入一个浮点间距的问题。CLI 拒绝下溢成零的非零参数。
- 新增独立 MoonBit 差分约束图验证、随机故障复算、Android GNSS 与 PX4 回放和局限说明。详见[验收记录](docs/0.10.0验收.md)。

## 0.9.0

- 统一首次严格导出和报告复核，核查训练与验收合并后的时间顺序。保留验收目标，修正临界时间差的舍入与证据不足时的超限优先级。禁止按会话过滤时忽略未知段，拒绝混合会话锚点。
- 新增 `audit`、`explain`、`diff`，支持复查原始训练数据、按会话解释单条事件和比较两模型。
- `apply --strict` 在写入前验证全部待转换行。读取报告保留训练时基中断警告。
- 原始训练标记和验收标记按相同物理误差预算检查，额外检测合并后才出现的冲突。训练点不会缩小独立证据的误差区间。
- 加入第二次 IBL 录制、错周期和隐藏事件实验、192 个可复现验收场景，以及真实 ZIP 的外部消费测试。详见[验收标准](docs/0.9.0验收.md)。

## 0.8.0

- 支持按独立标记、速率限制和测量误差计算每条事件的可行时间范围和最坏误差。边界比较采用精确整数运算。
- 新增 `align-sessions`，每段独立校准，整份时间轴统一验收。`session_id` 成为保留列。
- 新增 `probe-edges`，在小规模日志上枚举满足物理约束的配对并保留冲突样例。

## 0.7.0

- 新增严格验收、独立标记覆盖检查、训练样本重用检查和先验收后写入的对齐流程。
- 所有原始共有脉冲参与时基连续性诊断，保留异常两端的时间和编号。
- 无编号匹配报告提供相邻周期错位候选，保留人工确定的锚点。
- 源码指纹涵盖命令行包的全部生产 MoonBit 文件。

## 0.6.1 之后的工程改进

### 工程与验证
- 固定 CI 工具链版本（`.moonbit-version`）并加入 `scripts/check-toolchain.mjs` 校验。
- 新增单一版本与源码指纹生成脚本 `scripts/version.mjs` 与 `version.mbt`（公开 `version()` 与 `provenance_json()`）；CLI 报告 JSON 附带 `generator` 字段，消除 `cmd/main` 硬编码版本号。
- 修复 `edge_log.mbt` 中已弃用的 `@string.parse_int(..., base=10)` 参数为 `radix=10`，全项目零警告通过 `moon check --deny-warn --target all`。
- 新增纯 MoonBit 库示例 `examples/library`，在 CI 中通过 `wasm-gc` 后端运行验证。
- 新增四后端测试（`js`、`wasm-gc`、`wasm`、`native`）、固定种子随机属性测试（`property_wbtest.mbt`）、16k–20k 脉冲规模守卫测试（`performance_wbtest.mbt`）、核心库行覆盖率门禁（96.52%，上限 30 未覆盖行）、文档契约检查（`tests/readme-check.mjs`）、独立高精 Python 数值对照（`tests/oracle.py`）和 Windows/Linux 跨平台一致性清单比对（`tests/consistency.mjs` + `tests/consistency.check.mjs`）。
- 强化 CLI 空输出路径校验（不创建临时目录即报错），补充 `--` 选项终止符、重复 JSON 键拒绝与 `--help` 测试。
- 新增 `.gitattributes`、`.moonignore`、`CONTRIBUTING.md` 以及 `docs/` 契约、安全交付与验证文档。

### 核心库契约与安全加固
- `pair_logs` 与 `timeline_csv` 显式校验 `Event.time_s.is_finite()`，避免直接构造公开结构体时向排序或导出传入 `NaN`/`Infinity`。
- 提取 `validate_model` 并在 `ClockModel::invert` 与 `timeline_csv` 中强制校验，同时校验 `ClockModel::invert` 的入参有限性。
- `read_clock_model` 严格拒绝模型对象及 `correction_knots` 元素中的未知字段（仍兼容外层完整对齐报告），防止模型 JSON 拼写错误被静默忽略。
- 为 `CalibrationOptions` 补充 `ToJson` 与 `@json.FromJson` 实现，与 `ClockModel` 保持对称。

## 0.6.1

- 修正缺口频率切线估算、带引号的空 CSV 行处理、超大 `align-edges` 报告的 `apply` 复用（64 MiB 上限）与外推保护带溢出边界。
- 强化边界脉冲筛选、无编号脉冲配对与 Linux/Windows CI 测试。
