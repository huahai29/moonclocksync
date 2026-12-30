# 贡献指南

感谢关注 MoonClockSync。提交变更前，请先在本地运行完整检查。

## 环境要求

- MoonBit SDK（`moonc >= 1.0.0-rc3`，CI 固定版本见 `.moonbit-version`）
- Node.js 22.3+
- Python 3.10+（Linux 安装脚本需要含 tarfile.data_filter 的补丁版本，CI 使用 3.12）（仅用于 CI 工具链安装、CLI 测试、发布包验证、独立数值对照和可选 IBL、RIPE Atlas 数据下载，无第三方依赖）
- [事务交付测试](docs/CLI安全交付.md#事务式目录交付)需要 Windows PowerShell 或 Linux 的 `/proc/self/fd` 与支持 `--no-copy` 的 GNU `/usr/bin/mv`。目录测试需要可写的本地临时目录。

## 提交前检查

修改核心库或 CLI 代码后，请按顺序执行：

```sh
node scripts/check-toolchain.mjs --exact
moon fmt
node scripts/version.mjs --write
moon fmt --check
node scripts/version.mjs
moon info
node scripts/check-api.mjs
moon check --deny-warn --target all
moon build --target js --release cmd/main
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
moon run examples/align --target native
moon run --target wasm-gc tests/joint_reference
moon run --target wasm-gc tests/network_reference
moon run --target wasm-gc tests/acceptance
moon run --target wasm-gc tests/reference
python tests/package_smoke.py
node --test tests/coverage-check.test.mjs tests/consistency-check.test.mjs tests/benchmark-check.test.mjs tests/version-check.test.mjs tests/snapshot-benchmark.test.mjs tests/api-check.test.mjs tests/toolchain-check.test.mjs
python tests/test_install_ci_toolchain.py
python tests/test_fetch_ibl.py
python tests/test_fetch_atlas.py
node scripts/benchmark.mjs --quick
node scripts/benchmark-snapshot.mjs --quick
node scripts/coverage.mjs
node tests/readme-check.mjs
node tests/demo-check.mjs
node tests/help-check.mjs
node tests/report-output.mjs
node tests/large-receipt.mjs
node tests/bundle-output.mjs
node tests/staging-check.mjs
python tests/oracle.py
python scripts/test_cli.py
node tests/consistency.mjs
node tests/consistency.check.mjs artifacts/consistency
```

## 接口与文档

公开签名由 [API 兼容性检查](docs/API兼容性.md)核对。变更命令、参数或示例时同时更新 MoonBit 帮助目录，执行 `node tests/help-check.mjs --write`，再用 `node tests/help-check.mjs` 核对生成文档。维护入口见[工程结构](docs/工程结构.md)。

## 检查发布内容

从干净检出运行 `python tests/package_smoke.py`。该脚本执行 `moon package --frozen`，核对归档的完整路径集合、内容与文档链接，再由新项目使用归档中的库。新增示例数据或示例包时，在仓库根目录的 `.moonignore` 中逐个列出要发布的文件，复查打包清单。根包和 CLI 的 MoonBit 源文件、`docs/` 下的 Markdown 会按扩展名收录，请把临时源码、采集记录、笔记和交付目录放在工作区外。

## CI 依赖更新

工作流以完整提交固定 GitHub Actions。升级时在各 Action 官方仓库核对对应标签和提交。CI 只为 Linux 与 Windows x86_64 安装固定工具链，使用 `curl` 下载、Linux 使用 Python tarfile 的 data 过滤器解包。更新 `.moonbit-version` 时，须核对 MoonBit 官方发行的两套 SDK 和两份核心库压缩包，复核 SHA-256 后同步修改 [CI 安装脚本](https://github.com/huahai29/moonclocksync/blob/main/scripts/install_ci_toolchain.py) 中的版本与摘要。两个压缩包都验证成功后才解包。请分别在两种系统验证安装和 `node scripts/check-toolchain.mjs --exact`。

## 规范说明

- 不要手工编辑 `version.mbt` 或 `*.mbti`；请使用 `node scripts/version.mjs --write` 和 `moon info` 生成。
- 涉及算法行为、边界阈值或 JSON 字段变更时，请同步更新 `docs/接口契约.md`、`tests/oracle.py` 和对应单元测试。
- 核心库代码不得引入平台相关或第三方运行时依赖，确保在 `js`、`wasm-gc`、`wasm`、`native` 四个后端均可独立测试。

本轮复测见[0.17.0 验收](docs/0.17.0验收.md)。历史规模与跨版本性能对照见[0.15.0 验收](docs/0.15.0验收.md)。[网络授时回放](docs/网络授时回放.md)使用固定摘要的公开历史数据。[三设备回放](docs/三设备回放.md)需要额外下载原始读数，常规离线测试不访问网络。

## 升级与打包

当前锁定的编译器为 `1.0.0-rc3+59b6157b9`。不要开启 Python 的 `-O` 或 `PYTHONOPTIMIZE`。生产文件先格式化，再生成版本摘要，最后核对格式和摘要。分发包附带工具链版本和所有示例，单元与白盒测试留在源码仓库。运行 `python tests/package_smoke.py` 会检查清单、包内相对链接和 Markdown 标题，并在独立消费包中运行七个示例。

在 0.x 阶段，项目将新增公开接口和功能放到下一个次版本，补丁版本用于修复。
