# MoonBit API 指南

## 按任务选择入口

| 场景 | 首选入口 | 结果与约束 |
| --- | --- | --- |
| 只要单设备模型 | `calibrate` 或 `calibrate_configured` | 检查训练范围和被筛除脉冲，保留模型用于换算 |
| 一次拟合、验收与导出 | [`align_logs`](单设备对齐.md) | 使用策略时须验收通过才有时间轴 |
| 已有模型、独立标记 | `AuditSource::audit` | 保留训练来源及会话信息 |
| 一次录制分批到达 | [`SyncPolicy::fit`](校准快照.md) | 快照仅在同一连续时钟和策略下复用 |
| 比较两个设备的时间差 | [`bound_delays`](跨设备延迟.md) | 使用约束图直接求上下界 |

公开签名通过[兼容性检查](API兼容性.md)。核心包纯 MoonBit，调用方负责文件系统、编码和结果交付。

## 从已有记录开始

在项目中运行 `moon add huahai29/moonclocksync`，在使用它的 `moon.pkg` 中写入下列导入项。分块和批量接口需要 0.11.0 或更高版本。可先在当前源码根目录运行 `moon run --target native examples/stream`。

```moonbit
import {
  "huahai29/moonclocksync" @clock,
}
```

以下函数接受两份已解析的日志。时间戳单位是秒。模型从设备时钟映射到参考时钟。

```moonbit
fn convert(
  reference : Array[@clock.Event],
  device : Array[@clock.Event],
  times : ArrayView[Double],
) -> Array[Double] raise @clock.ClockError {
  let fit = @clock.calibrate_auto(reference, device)
  fit.model.apply_many(times)
}
```

`apply_many` 和 `invert_many` 每次调用只校验一次模型。函数返回新数组，保留输入顺序和重复值。任一输入或输出不有限时整次调用报错。反向换算受浮点分辨率限制，两个设备时间若映射到了同一参考时间，反向换算无法恢复已丢失的区别。

## 按任务选接口

| 任务 | 入口 | 下一步 |
| --- | --- | --- |
| 日志有共同脉冲编号 | `read_log`、`Event::new` | 以相同 ID 配对，普通事件用空 ID |
| 只有上升沿时间 | `read_edge_log`、`EdgeTrace::from_pulse_times` | 用 `read_pulse_anchors` 读可信锚点，调用 `match_edges`，检查未匹配与歧义 |
| 设备中途重启 | `read_session_log` | 按 `session_id` 隔离，用 `align_sessions` 或 `align_session_chunks` |
| 选模型 | `calibrate`、`calibrate_auto`、`verify` | 检查异常脉冲、覆盖区间和四组留出误差 |
| 有独立验收标记 | `Calibration::audit`、`AuditSource::audit` | 先验收再导出，见[严格验收示例](../examples/audit/main.mbt) |
| 导出时间轴 | `timeline_csv`、`timeline_chunks` | 传入参考日志、设备日志和已选模型。单独调用导出函数不会替你执行独立验收 |

### 复核周期错位

对等间隔无编号脉冲，传入与 `match_edges_configured` 相同的五个参数，调用 `match_edges_with_phase_checks(reference, device, anchors, tolerance_ms, options)`。返回的第一项为原来的 `EdgeMatch`，第二项为 `Array[PhaseAlternative]`。只有提供 `options.max_rate_ppm` 时，第二项才可能包含首末直线超速、考虑每点测量误差后仍可能成立的相邻周期。原有匹配函数的结果类型和判据不变。两份列表都为空也无法证明唯一，短序列可用 `probe_edges` 另行核对。

## 分块读写

`read_log_chunks`、`read_edge_log_chunks`、`read_pulse_anchors_chunks` 和 `read_session_log_chunks` 接收返回 `String?` 的回调。可抛出 `ClockError`。调用方按 Unicode 字符边界提供解码后的文本，`Some("")` 表示空块，`None` 表示文件结束。允许在引号、转义引号和 CRLF 中间分块。多个块共享同一组行数、列数和总长度限制。

`timeline_chunks` 在返回前完成校验并确定输出顺序。单会话有序或严格倒序时直接归并，其他输入先排索引，多会话保留完整排序。排序、输入快照和投影仍占用与事件数相关的内存。之后逐次取出包含完整记录的字符串，直接拼接即可，不要再加换行。迭代器只能消费一次。`align_session_chunks` 返回报告与可选迭代器，严格验收未通过时结果为 `None`。详见[可运行的分块与批量示例](../examples/stream/main.mbt)。

## 判断跨设备响应时间

使用 `ClockMark` 描述各设备看到的同步脉冲。每个 `DelayQuery` 给出起止读数和允许区间。调用 `bound_delays(marks[:], queries[:], 50, anchor_error_ms=0.05)`，或将两份 CSV 传给 `bound_delays_csv`。先看 `NetworkReport.status` 与 `reason`。存在矛盾时检查 `conflict_cycle`，其他情况可逐项读取 `delays`。`lower_path`、`upper_path` 均索引同一份 `nodes`。

**单批事件或多次不同的采集**可用带名称和单位的参数创建策略。对多次采集可复用同一策略，每次调用重新拟合本批标记。

```moonbit
let policy = @clock.SyncPolicy::new(
  "PLC", max_rate_ppm=50, max_error_ms=1, anchor_error_ms=0.05,
)
let result = policy.align(marks, events)
```

这里的 `marks` 和 `events` 分别为 `ClockMark` 和 `ClockEvent` 数组。在能抛出 `ClockError` 的函数内调用。若数据来自 CSV，可将最后一行换成 `policy.align_chunks(marks_csv, next)`。回调 `next` 每次返回 `Some(一块文本)`，结束时返回 `None`，读取失败时抛出 `ClockError`。导出前检查 `status`，仅成功时消费 `result.timeline_chunks()`。详见[大批量校准](联合校准.md#大批量校准)。

**同一录制的多批事件**在 0.15.0 可复用以下快照。每批独立检查，换录制、换策略或重启时需重新拟合。

```moonbit
let snapshot = policy.fit(marks)
let first = snapshot.align(batch_a)
let second = snapshot.align(batch_b)
let evidence = snapshot.explain(frame)
```

`frame` 是要复查的 `ClockEvent`。使用 CSV 时可选 `policy.fit_csv(marks_csv)` 和 `snapshot.align_chunks(next)`。参见[运行示例](../examples/snapshot/main.mbt)及[边界和生命周期](校准快照.md)。

从 0.13.0 起，使用 `sync_clocks(marks, events, reference, max_rate_ppm, max_error_ms, anchor_error_ms=...)` 将 `ClockMark` 与 `ClockEvent` 直接送入[联合校准](联合校准.md)。CSV 字符串入口为 `sync_clocks_csv`。`JointReport.events` 是只读视图。先检查整批 `status`，仅 `Passed` 时可消费 `report.timeline_chunks()`。参见[可运行示例](../examples/sync/main.mbt)。

[内存构造示例](../examples/network/main.mbt)演示两组脉冲如何连接三台设备。接口需要 0.12.0 或更新版本。详细输入上限、单位和可行性假设见[跨设备延迟](跨设备延迟.md)。

## 计算路径

1. `csv.mbt` 保持跨块状态，按表头选列。`log.mbt`、`edge_log.mbt` 和 `sessions.mbt` 校验各自的记录。
2. `edge_bounds.mbt` 定义候选区间，`edge_sweep.mbt` 统计互选，`edge_extrapolation.mbt` 处理锚点之外的有限范围。带编号日志跳过此步。
3. `screening.mbt` 与 `screening_trend.mbt` 处理异常点。`calibration.mbt` 拟合直线，`piecewise.mbt` 构造分段节点。`verification.mbt` 计算留出误差，`extrapolation.mbt` 检查已验证的外推距离。
4. `conversion.mbt` 负责换算，`event_bounds.mbt` 和 `exact_clock.mbt` 计算验收界限。`timeline.mbt` 生成输出块。文件、管道和回执由 `cmd/main` 处理。
5. `joint_snapshot.mbt` 保存联合校准结果，`joint_bounds.mbt` 计算精确边界，`joint_batch.mbt` 只保留当前批次的数据。`joint_evidence.mbt` 根据单条事件请求还原支持路径。

完整签名见 [pkg.generated.mbti](../pkg.generated.mbti)。输入约束与阈值见[接口契约](接口契约.md)。

## 0.17.0 的重读与导出

- 匿名模型使用 `read_audit_source(value)`。具名的单段报告使用 `read_session_source(value, id)`，读取时校验各层名称。多会话使用 `read_session_sources` 和 `audit_sessions`。单段入口返回原有的 `AuditSource`，调用者须将同一会话的证据和编号一起传入，不能把返回值转用于其他会话。
- `read_clock_marks_at(csv, source="设备表.csv")` 指定错误来源，保留物理行号。原有 `read_clock_marks_with_lines` 仍使用默认来源。
- 无编号结果用 `matched.align(policy=policy, evidence=(r,d))`。配对器的编号只在本次配对内有效。CLI 的配对报告标注 `pulse_id_source = "generated"`。任一侧脉冲时刻相同仍会判为复用。普通 `align_logs` 同时核查脉冲编号与时刻。
- `near_training_pulse(train, check, resolution_s=0.00001)` 在同一时钟、同一连续段内按闭区间查找近邻。忽略普通事件。结果只用于提醒复核采集来源，不改变自动放行规则。
- `NetworkNode` 支持 `node.to_json()` 和 `Json(node)`。常用值类型增加 Eq、Debug。浮点相等仍是精确相等，数值验收应使用指定预算。
- 电子表格展示时可对副本执行 `rows.map(e => e.for_spreadsheet())`。该方法给去除前导空白后以等号、加号、减号或 @ 起始的编号和标签加单引号。只处理 Event 的文本列，请同时将其他外来文本按文本类型导入。保留原始 CSV 用于校准和回执核对。
