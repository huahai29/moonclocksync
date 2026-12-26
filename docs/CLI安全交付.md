# CLI 时间轴写入与故障处理

`align`、`align-edges`、`align-sessions`、`sync` 和 `apply` 只写入新文件。严格模式先完成验收。退出码 3 或 4 时仅输出 JSON，不创建时间轴或暂存目录。多会话须全部通过，严格 `apply` 会检查所有待转换行，包括带脉冲编号的行。

## 保存并核对交付回执

```sh
moon run --target js cmd/main -- align examples/reference.csv examples/device.csv timeline.csv --receipt
moon run --target js cmd/main -- inspect-staging .
```

成功后，`--receipt` 会在原 JSON 根对象中增加 `receipt`。不传此选项时原有报告结构不变。回执随标准输出提供，程序不另写回执文件。若要留存，请将报告保存到单独的新文件。Shell 的重定向操作不受 CSV 防覆盖机制保护，切勿将标准输出重定向到输入文件或目标 CSV。

| 字段 | 含义 |
| --- | --- |
| `method` | `hard_link` 表示独占硬链接，`exclusive_copy` 表示显式允许的独占复制 |
| `bytes` | 时间轴的实际 UTF-8 字节数，含行尾 |
| `sha256` | 完整 CSV 字节的 SHA-256，小写十六进制。写入时计算，并从已打开的暂存文件读回核对。复制模式还会读回目标核对 |
| `file_synced` | 文件描述符的 `fsync` 已成功返回。复制模式对暂存和目标文件都执行 |
| `directory_sync` | `synced` 表示父目录同步调用成功，`unsupported` 表示当前平台或文件系统不支持。Windows 返回 `unsupported` |
| `staging_cleaned` | 本次暂存文件和目录是否已移除。值为 `false` 时查看标准错误并巡检 |

建议在接收端使用 PowerShell 的 `Get-FileHash -Algorithm SHA256 -LiteralPath timeline.csv` 或 Linux 的 `sha256sum timeline.csv`，对照回执中的校验值。对照时忽略十六进制字母大小写，保留原始文件的字节和换行。校验值不提供签名或来源认证。

### 在接收端验证

先将带 `--receipt` 的完整 JSON 报告保存为 `report.json`。以下示例假设目标名都还未使用，Shell 重定向生成 UTF-8 文本。

```sh
moon run --target js cmd/main -- align examples/reference.csv examples/device.csv delivered.csv --receipt > report.json
moon run --target js cmd/main -- verify-receipt report.json delivered.csv
```

`verify-receipt` 只读检查原始字节。它逐块读取时间轴并重新计算 SHA-256，包含 BOM、换行和任何损坏的字节。每块最多 64 KiB，无须将时间轴读入内存，也无需将它解码为 CSV。校验时不采用普通 CSV 解析的 8 MiB 限制。报告本身仍限 64 MiB。

| 退出码 | 结果 | 处理方式 |
| --- | --- | --- |
| `0` | `passed` 为真，长度和摘要都相符 | 继续按原报告检查模型与验收状态 |
| `3` | 长度或摘要不符 | 检查 `bytes_match`、`sha256_match` 和 `expected`、`actual`，确认文件配对及传输是否完整 |
| `2` | 回执无效、文件读失败或读时发生了可检测的变化 | 检查标准错误，确保使用带回执的报告及稳定的常规文件 |

只校验报告中 `receipt.bytes` 和 `receipt.sha256`。字节数须为由十进制数字组成的正整数，最大为 9,007,199,254,740,991。摘要须有 64 位十六进制数字，大小写均可。核对成功只能证明当前文件与给定摘要相符，无法据此确认签发人、历史写入方式、文件同步状态、时钟精度或 CSV 格式。请从可信渠道取得报告。

## 输入与输出

- 输入须为常规文件，拒绝文件自身是符号链接的路径。打开前、打开后和读完时核对文件身份、长度及修改时间。平台支持时还使用 `O_NOFOLLOW` 和 `O_NONBLOCK`。`sync --summary` 的事件表上限为 128 MiB，其他 CSV 与配置文件上限为 8 MiB，保存的模型或报告上限为 64 MiB。
- 读取时每次最多 64 KiB，使用严格的 UTF-8 流式解码。CSV 分块交给 MoonBit 状态机。最后一个字符不完整时会报错。JSON 输入仍需要完整解析。
- MoonBit 在通过验收后按时间顺序分块生成时间轴。已排序的单会话数据直接归并，拟合、时间轴快照和报告仍依赖内存中的记录，分块读写不解除输入上限。
- 标准输出每批最多 16,384 个 UTF-16 码元，避免拆开代理对。管道积压时等待 `drain`，发生断管等写入错误时返回 2。JSON 内容在发送前已生成。

## 新文件如何出现

1. 逐层检查输出目录，拒绝符号链接和目录连接点。路径包含 `..` 时，回到上一级前经过的目录也须满足这一要求。Windows 的 `RUNNER~1` 等 8.3 短路径须保留相同的根和目录层数，并逐个核对展开位置和目录身份。拒绝已存在的目标，包括悬空符号链接。后续创建仍以文件系统的独占语义为准。
2. 在同级新建 `.moonclocksync-*` 暂存目录，以独占方式打开其中的 `timeline.csv`。循环处理短写，完成后同步文件并核对暂存目录、文件身份、长度与链接数。启用回执时读回校验失败会在发布前中止。
3. 默认使用硬链接独占发布。其他进程抢先创建同名目标时，本次写入失败，已有目标保留。发布后复查目标身份。Linux 可用 `/proc/self/fd` 时经已打开的父目录描述符访问目标。
4. 清理前重新核对暂存身份。检测到路径替换时跳过有风险的删除。最后在受支持的平台同步父目录。

Windows 上，程序在创建暂存目录前检查文件名和路径中的普通目录名。拒绝末尾的点或空格、控制字符、非法字符、保留设备名及其带扩展名形式，例如 `NUL.csv`、`COM¹`、`LPT9.log`、`CONIN$` 和 `CONOUT$`。这能避免接收方使用常规工具时读到不同的文件或设备。可参考微软的[文件和路径命名规则](https://learn.microsoft.com/en-us/windows/win32/fileio/naming-a-file)和[控制台设备说明](https://learn.microsoft.com/en-us/windows/win32/api/fileapi/nf-fileapi-createfilew#consoles)。

`--portable-output` 同样执行上述检查，仅在硬链接失败并返回 `EPERM`、`ENOSYS`、`ENOTSUP`、`EOPNOTSUPP`、`EXDEV` 或 `EINVAL` 时允许降级。从原始描述符复制到独占创建的目标，并对目标执行同步。复制过程可见，故障可能留下不完整的目标。程序不会自动删除已创建的目标。

## 退出码 2 时如何处理

- 文件拒绝、输入校验或暂存写入失败时，检查错误原因和输出路径。
- 出现 `CSV already published`、`CSV published but`、`output created but` 或 `output may be incomplete` 时，目标可能已经存在。先核对文件再决定是否换用新路径重跑。标准输出断开不会撤销已完成的文件交付。
- `inspect-staging DIRECTORY` 沿用写入时的目录检查。在打开目录前后和枚举结束后复核目录及祖先身份，发现替换时返回退出码 2，丢弃本次结果。在可用的 Linux 系统上，巡检和写入都通过已核对身份的目录描述符（`/proc/self/fd`）定位目录。巡检只报告名称以 `.moonclocksync-` 开头的条目的 `name` 和 `kind`（`directory`、`symlink` 或 `other`）。最多返回 1,000 项，超过时 `truncated` 为 `true`。不打开子目录，不递归，不清理。条目可能属于仍在运行的任务或其他程序。名称本身不能证明条目可删除。

同步结果描述操作系统调用返回的状态。底层设备缓存、网络文件系统和电源故障仍会影响持久性。文件身份检查只能发现检查时可见的变化，无法提供外部恶意并发下的事务隔离。建议使用独占、受信任的输出目录。
