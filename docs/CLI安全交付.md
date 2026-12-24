# CLI 安全交付与保证边界

本文档说明 `align`、`align-edges`、`align-sessions` 和 `apply` 在写出时间轴 CSV 时的文件发布机制与保证范围。

严格模式在创建暂存文件前完成验收。退出码 3 或 4 时仅输出 JSON，不写时间轴。多会话必须全部通过。严格 `apply` 对每个待转换行核查，包含带脉冲编号的行。Shell 重定向的标准输出文件由调用者管理，不受 CSV 防覆盖机制保护。

## 写入流程（`cmd/main/main.mbt::write_new`）

1. 在目标文件同级目录创建临时暂存目录 `.moonclocksync-*`；
2. 以独占创建方式（`flag: 'wx'`，UTF-8）将完整 CSV 写入暂存文件 `timeline.csv`；
3. 默认通过硬链接（`fs.linkSync`）将暂存文件发布到目标路径：
   - 若目标路径已存在（包括常规文件、目录或符号链接），操作系统直接返回 `EEXIST` 并拒绝覆盖；
   - 成功时目标路径一次性出现完整内容，避免其他读取方看到半截文件。
4. 无论成功或失败，`finally` 均清理暂存文件与暂存目录。

## `--portable-output` 降级模式

在不支持硬链接的文件系统（返回 `EPERM`、`ENOSYS`、`ENOTSUP`、`EOPNOTSUPP`、`EXDEV`、`EINVAL`）上：

- 未显式传入 `--portable-output` 时，命令直接失败并提示更换输出路径或显式启用 `--portable-output`；
- 显式传入 `--portable-output` 后，改用 `fs.copyFileSync(staging, path, COPYFILE_EXCL)` 独占复制，已有文件仍受保护。

## 明确不宣称的边界

- **非断电持久性保证**：暂存写入与发布未执行目录级 `fsync`，不宣称系统断电或内核崩溃下的持久化原子性；
- **`--portable-output` 可见性**：独占复制过程不是原子替换，复制期间其他进程可能读取到尚未写完的文件；若复制中途因磁盘满等 I/O 错误中断，可能残留不完整的目标文件；
- **非外部并发锁**：不针对同一输出目录存在恶意或外部并发篡改/竞争提供通用事务隔离。
