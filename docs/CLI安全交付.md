# CLI 时间轴写入与故障处理

`align`、`align-edges`、`align-sessions`、`sync` 和 `apply` 只写入新文件。严格模式先完成验收。退出码 3 或 4 时不交付时间轴，诊断报告仍可保存。多会话须全部通过，严格 `apply` 会检查所有待转换行，包括带脉冲编号的行。

## 事务式目录交付

下游需要同时读到时间轴和报告时，用 `--bundle-out DIR` 替代位置参数中的 CSV 路径。适用于 `align`、`align-edges`、`align-sessions`、`apply` 和 `sync`。以下命令会先验收单设备数据，再核验整套输出中的 CSV。

```sh
moon run --target js cmd/main -- align examples/reference.csv examples/device.csv --strict --evidence examples/audit-reference.csv examples/audit-device.csv --max-error-ms 1 --max-rate-ppm 100 --anchor-error-ms 0.05 --bundle-out run-01
moon run --target js cmd/main -- verify-receipt run-01/report.json run-01/timeline.csv
```

第一条命令成功时标准输出为空。接收端只读最终目录 `run-01`。里面恰有两个文件，`timeline.csv` 和内嵌 CSV 回执的 `report.json`。第二条命令的 `passed` 只表示字节与回执相符。校准是否通过需查看第一条命令的验收结果。未要求精度验收的调用不会自动变成严格模式。

- 先验证命令、参数个数和选项组合，再检查平台和输出目标，最后读取配置、输入数据并计算。Windows 输入、输出和巡检统一拒绝 UNC、设备命名空间、盘符相对路径和备用数据流语法。请用本地绝对路径或普通相对路径。盘符本身并不能证明底层是本地介质。以 `--` 开头的目录名须写为 `./--名称`。路径无效或已存在时退出 2，即使本批数据随后可能因精度问题受阻。预检不创建目录，也不为本次运行锁定目标。正式提交仍拒绝覆盖。
- 目标须为尚不存在的目录名，父目录须已存在且由调用方控制。路径末尾不要加分隔符。拒绝同名文件、空目录、非空目录、符号链接和暂存保留前缀 `.moonclocksync-`。已存在的交付应保留，下一批请换新目录。
- 此模式自动启用回执，允许显式写 `--receipt`。不可再给位置 CSV、`--report-out`、`--portable-output` 或 `--html`。目录中的 `report.json` 包含回执和末尾换行。带缩进的 JSON 超过 64 MiB 时，先尝试紧凑排版。紧凑版仍超限则在目录提交前拒绝交付，保证报告能由 `verify-receipt` 读取。大批量联合校准可用 `sync --summary`。
- Windows 从两个已加载的系统模块核对系统目录，环境变量不一致时拒绝启动，并核对程序实际路径。通过系统 Windows PowerShell 调用 `System.IO.Directory.Move`。目录路径以环境变量传递，不拼进命令代码。Linux 需要 `/proc/self/fd` 及支持 `--no-copy` 的 GNU `/usr/bin/mv`，使用已固定的父目录描述符和禁止覆盖选项。两端都在同一父目录下重命名。移动操作超时为 30 秒，结果不确定时先核对目标目录与暂存目录，禁止盲目重试。缺少支持时拒绝提交，不会退回逐个文件复制。其他平台可继续使用原有单文件输出。
- 该保证适用于支持原子目录重命名的本地文件系统。共享盘、同步盘、外部进程恶意修改文件以及断电后的持久性不在保证范围内。Windows 无法在此接口同步父目录。Linux 上如果文件系统明确不支持同步目录，仍可继续。真实的目录 I/O 错误及文件内容同步失败会报错。

### 中断与恢复

MoonBit 按既有规则完成计算和验收。允许交付时，在同级私有暂存目录中写入并同步两个文件，关闭写入句柄，逐个读回比对摘要，检查身份和目录内容，然后只重命名一次。发布后再次检查目录身份与两个文件，并在支持时同步父目录。回执在重命名前已经封存，因此记录 `directory_sync: "not_recorded"`，不包含 `staging_cleaned`。

| 现象 | 处理方式 |
| --- | --- |
| 退出 0 | 确认报告与 CSV 均已交付，接收端可再核验回执 |
| 退出 3 或 4 | 只向标准输出写诊断，适用的精度或证据检查未通过，不生成新目录 |
| 退出 2，提交前失败 | 检查标准错误。已有目标不被覆盖，未提交的暂存目录会尝试清理 |
| 退出 2，提示 `Bundle already published` 或 `Bundle may already be published` | 发布后核验或同步失败，或无法确认重命名结果。先检查实际目标、回执和报告，勿直接重试或删除 |
| 进程被强制终止 | 检查最终目录。若已存在，核验文件并确认归属。残留的 `.moonclocksync-*` 只用于[暂存巡检](暂存巡检.md)，不能当作交付结果 |

接收端不要扫描暂存目录取数据。进程可能在删除暂存标记后、正式发布前退出，巡检结果中的 `missing` 也不能说明可以删除。两份文件的原子可见性与校准精度、发布后的设备持久性分别判断。

## 分开写入报告和时间轴

0.16.0 起，19 个业务命令都接受 `--report-out FILE`。默认输出到标准输出。指定新文件后，标准输出为空，报告使用 UTF-8、无 BOM、以换行结尾。内容与直接输出一致。支持 JSON 及命令自身提供的 HTML，文件扩展名不会改变格式。以 `--` 开头的报告文件名请加 `./` 前缀。

```sh
moon run --target js cmd/main -- demo --html --report-out demo.html
moon run --target js cmd/main -- verify examples/reference.csv examples/device.csv --report-out validation.json
```

程序在生成报告前检查目标是否可用。CSV 路径出错时，诊断会指明 CSV 路径。如果文件系统不提供可用的身份标识（例如 inode 为零），无法确认身份的写入会被拒绝。

报告使用与 CSV 相同的目录检查、短写循环、文件同步和独占发布。报告还会在暂存后读回核对摘要。默认要求硬链接，显式传入 `--portable-output` 后才允许独占复制。同一命令写两份文件时该选项同时作用于两份文件。

### 两份输出的失败边界

| 发生阶段 | 可能已生成的文件 | 如何处理 |
| --- | --- | --- |
| 报告已存在、无法开启报告暂存或两个目标重名 | 不创建 CSV，不修改原报告 | 选择不同的新路径，先检查父目录 |
| 参数或数据无效 | 无新报告或 CSV | 阅读标准错误，修复输入 |
| 验收超限或证据不足 | 新诊断报告，无新 CSV，也没有 CSV 回执 | 退出码 3 或 4，按报告复核或补采 |
| CSV 已发布，报告目标被抢占或写入失败 | CSV 仍在，可能存在其他进程的同名报告 | 退出码 2。检查标准错误、实际文件和可信回执。不要将两份同名结果自动配对 |
| 发布后目录同步或关闭失败 | 对应文件可能已经可见 | 退出码 2，先检查文件和暂存状态，再决定如何恢复 |

两份文件分别提交。先检查报告目标并打开私有暂存文件，再由验收结果决定是否交付 CSV，最后写入包含实际交付信息的报告。预检不能消除并发竞争。已经发布的文件不会被自动撤回，报告写入失败也不会将可能敏感的正文回退到标准输出。父目录须存在。请确认两份路径在目标文件系统上互不指向同一位置。

## 保存并核对交付回执

```sh
moon run --target js cmd/main -- align examples/reference.csv examples/device.csv timeline.csv --receipt
moon run --target js cmd/main -- inspect-staging .
```

成功后，`--receipt` 会在原 JSON 根对象中增加 `receipt`。省略时原有报告结构不变。用 `--report-out` 保存完整报告和回执。Shell 的重定向会在程序开始前打开文件，可能覆盖同名数据。

| 字段 | 含义 |
| --- | --- |
| `method` | `hard_link` 表示独占硬链接，`exclusive_copy` 表示显式允许的独占复制，`directory_rename` 表示整目录交付 |
| `bytes` | 时间轴的实际 UTF-8 字节数，含行尾 |
| `sha256` | 完整 CSV 字节的 SHA-256，小写十六进制。写入时计算，并从已打开的暂存文件读回核对。复制模式还会读回目标核对 |
| `file_synced` | 文件描述符的 `fsync` 已成功返回。复制模式对暂存和目标文件都执行 |
| `directory_sync` | `synced` 表示父目录同步调用成功，`unsupported` 表示当前平台或文件系统不支持。Windows 单文件交付返回 `unsupported`。整目录交付时为 `not_recorded` |
| `staging_cleaned` | 单文件模式下暂存文件和目录是否已移除。值为 `false` 时查看标准错误并巡检 |

建议在接收端使用 PowerShell 的 `Get-FileHash -Algorithm SHA256 -LiteralPath timeline.csv` 或 Linux 的 `sha256sum timeline.csv`，对照回执中的校验值。对照时忽略十六进制字母大小写，保留原始文件的字节和换行。校验值不提供签名或来源认证。

### 在接收端验证

先将带 `--receipt` 的完整 JSON 报告保存为 `report.json`。以下示例假设目标名都还未使用。

```sh
moon run --target js cmd/main -- align examples/reference.csv examples/device.csv delivered.csv --receipt --report-out report.json
moon run --target js cmd/main -- verify-receipt report.json delivered.csv
```

`verify-receipt` 只读检查原始字节。它逐块读取时间轴并重新计算 SHA-256，包含 BOM、换行和任何损坏的字节。每块最多 64 KiB，无须将时间轴读入内存，也无需将它解码为 CSV。校验时不采用普通 CSV 解析的 8 MiB 限制。报告本身仍限 64 MiB。

独立输出时，`align`、`align-edges`、`align-sessions` 即使没有启用 `--receipt`，也会在提交 CSV 前检查校准报告的 UTF-8 字节数，计入生成器信息和末尾换行。所有使用 `--receipt` 的独立输出还会预留最长回执的空间。若缩进版可能超过 64 MiB，改用保留全部字段的紧凑 JSON。若仍无法放下，退出 2，不提交 CSV。此规则适用于标准输出和 `--report-out`，目录提交时单独检查含回执的报告和末尾换行。目录模式的门禁失败诊断也先尝试缩进版，再尝试无缩进版，均超过 64 MiB 则退出 2。

| 退出码 | 结果 | 处理方式 |
| --- | --- | --- |
| `0` | `passed` 为真，长度和摘要都相符 | 继续按原报告检查模型与验收状态 |
| `3` | 长度或摘要不符 | 检查 `bytes_match`、`sha256_match` 和 `expected`、`actual`，确认文件配对及传输是否完整 |
| `2` | 回执无效、文件读失败或读时发生了可检测的变化 | 检查标准错误，确保使用带回执的报告及稳定的常规文件 |

只校验报告中 `receipt.bytes` 和 `receipt.sha256`。字节数须为由十进制数字组成的正整数，最大为 9,007,199,254,740,991。摘要须有 64 位十六进制数字，大小写均可。核对成功只能证明当前文件与给定摘要相符，无法据此确认签发人、历史写入方式、文件同步状态、时钟精度或 CSV 格式。请从可信渠道取得报告。

## 输入与输出

- 输入须为常规文件，拒绝文件自身是符号链接的路径。打开前、打开后和读完时核对文件身份、长度及修改时间。若文件系统或驱动报告的文件号为零，CLI 报 `unreliable input file identity` 并停止。请将输入复制到能提供稳定文件号的本地卷后重试。平台支持时还使用 `O_NOFOLLOW` 和 `O_NONBLOCK`。`sync --summary` 的事件表上限为 128 MiB，其他 CSV 与配置文件上限为 8 MiB，保存的模型或报告上限为 64 MiB。
- 读取时每次最多 64 KiB，使用严格的 UTF-8 流式解码。CSV 分块交给 MoonBit 状态机。最后一个字符不完整时会报错。JSON 输入仍需要完整解析。
- MoonBit 在通过验收后按时间顺序分块生成时间轴。已排序的单会话数据直接归并，拟合、时间轴快照和报告仍依赖内存中的记录，分块读写不解除输入上限。
- 标准输出每批最多 16,384 个 UTF-16 码元，避免拆开代理对。管道积压时等待 `drain`，发生断管等写入错误时返回 2。即使写入最后一块时缓冲区还有空间，也会跟踪写入完成回调。流在写入完成前提前关闭会返回 2。若独立 CSV 已发布，错误会明确说明。JSON 内容在发送前已生成。

## 新文件如何出现

1. 逐层检查输出目录，拒绝符号链接和目录连接点。路径包含 `..` 时，回到上一级前经过的目录也须满足这一要求。Windows 的 `RUNNER~1` 等 8.3 短路径须保留相同的根和目录层数，并逐个核对展开位置和目录身份。拒绝已存在的目标，包括悬空符号链接。后续创建仍以文件系统的独占语义为准。
2. 在同级新建 `.moonclocksync-*` 暂存目录，以独占方式打开其中的 `timeline.csv`。循环处理短写，完成后同步文件并核对暂存目录、文件身份、长度与链接数。启用回执时读回校验失败会在发布前中止。
3. 默认使用硬链接独占发布。其他进程抢先创建同名目标时，本次写入失败，已有目标保留。发布后复查目标身份、长度和链接数，启用摘要时从原打开句柄再次读回并核对内容。发布后复查失败可能已有文件可见。Linux 在 `/proc/self/fd` 可用时同时固定父目录和暂存目录句柄。同目录的 CSV 与独立报告按 NFC 和大写形式保守判重。
4. 清理前重新核对暂存身份。检测到路径替换时跳过有风险的删除。最后在受支持的平台同步父目录。

Windows 上，程序在创建暂存目录前检查文件名和路径中的普通目录名。拒绝末尾的点或空格、控制字符、非法字符、保留设备名及其带扩展名形式，例如 `NUL.csv`、`COM¹`、`LPT9.log`、`CONIN$` 和 `CONOUT$`。这能避免接收方使用常规工具时读到不同的文件或设备。可参考微软的[文件和路径命名规则](https://learn.microsoft.com/en-us/windows/win32/fileio/naming-a-file)和[控制台设备说明](https://learn.microsoft.com/en-us/windows/win32/api/fileapi/nf-fileapi-createfilew#consoles)。

`--portable-output` 同样执行上述检查，仅在硬链接失败并返回 `EPERM`、`ENOSYS`、`ENOTSUP`、`EOPNOTSUPP`、`EXDEV` 或 `EINVAL` 时允许降级。从原始描述符复制到独占创建的目标，并对目标执行同步。复制过程可见，故障可能留下不完整的目标。程序不会自动删除已创建的目标。

## 退出码 2 时如何处理

- 文件拒绝、输入校验或暂存写入失败时，检查错误原因和输出路径。
- 出现 `CSV already published`、`CSV published but`、`output created but` 或 `output may be incomplete` 时，目标可能已经存在。先核对文件再决定是否换用新路径重跑。标准输出断开不会撤销已完成的文件交付。
- `inspect-staging DIRECTORY` 沿用写入时的目录检查。在打开目录前后和枚举结束后复核目录及祖先身份，发现替换时返回退出码 2，丢弃本次结果。在可用的 Linux 系统上，巡检和写入都通过已核对身份的目录描述符（`/proc/self/fd`）定位目录。巡检只报告名称以 `.moonclocksync-` 开头的条目的 `name` 和 `kind`（`directory`、`symlink` 或 `other`）。最多返回 1,000 项，超过时 `truncated` 为 `true`。默认不打开子目录，不递归，不清理。加 `--details` 可检查暂存记录、PID 和目标关系，详见[暂存巡检](暂存巡检.md)。条目可能属于仍在运行的任务或其他程序。名称本身不能证明条目可删除。

同步结果描述操作系统调用返回的状态。底层设备缓存、网络文件系统和电源故障仍会影响持久性。文件身份检查只能发现检查时可见的变化，无法提供外部恶意并发下的事务隔离。建议使用独占、受信任的输出目录。
