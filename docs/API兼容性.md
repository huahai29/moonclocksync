# 公共 API 兼容性检查

准备升级时，先确认依赖 0.15.0 或 0.16.0 的调用方仍能使用原有声明。0.16.0 根包新增 `align_logs` 和 `LogAlignment`，0.16.2 另增 `match_edges_with_phase_checks`，将测量误差下可行的额外移相单独返回，保留 `EdgeMatchReport` 的字段和原有调用签名。原有校准、验收、分块与多设备接口继续可用。调用示例见[单设备对齐](单设备对齐.md)。

## 从源码检查

在仓库根目录执行。检查器只读取文件，无须联网或检出旧版源码。请先生成当前接口，避免核对过期文件。

```sh
moon check --deny-warn --target all
moon info
node scripts/check-api.mjs
node --test tests/api-check.test.mjs
```

[检查器](https://github.com/huahai29/moonclocksync/blob/main/scripts/check-api.mjs)把根包的 [pkg.generated.mbti](../pkg.generated.mbti) 与[已发布基线](https://github.com/huahai29/moonclocksync/blob/main/tests/api/0.15.0.mbti.txt)逐项对照。基线来自 [v0.15.0 的根包接口](https://github.com/huahai29/moonclocksync/blob/v0.15.0/pkg.generated.mbti)，提交为 `983e3d8f2fca2c1b55acd60ac6d2d44dc3499c4e`。将 CRLF 换成 LF 后，UTF-8 文本的 SHA-256 应为 `f4b0d60566b986f25d42dd659c6cb42e56f9543c51857fbddd0e885fb2033db0`。缺失文件、摘要不符、重复声明或无法识别的语法都会使检查失败。

| 基线内容 | 0.15.0 数量 | 核对项目 |
| --- | ---: | --- |
| 顶层函数 | 39 | 名称、参数顺序、命名参数、可选与必填、返回值及抛错类型 |
| 关联函数和方法 | 71 | 所属类型及同样的签名约束 |
| 结构体 | 56 | 公开范围、字段名称及类型、可变性、派生列表和 `// private fields` 标记 |
| 枚举与错误 | 3 | 可见性、分支、顺序、载荷及派生列表 |
| 显式实现 | 3 | 特征名与实现类型 |

0.15.0 合计 172 条声明。[0.16.0 基线](https://github.com/huahai29/moonclocksync/blob/v0.16.0/pkg.generated.mbti)取自提交 `a493f4d3d0991648270faf1fff246a479aac4a67`，规范化后的 SHA-256 为 `11cd6136b3e2ff2a7733f3fc857e99fcda75a1ca5795de7962615321763db73b`。它多出一个顶层函数和一个结构体，共 174 条声明。每次检查都要同时通过两份基线。

此外检查包名和原导入路径。允许新增独立声明，输出逐条列出新增项。已有类型增删成员或修改既有派生均需要审核，单纯增加 Eq、Debug 除外。空白、换行、普通行注释（不含 `// private fields`）、声明次序、结构体字段次序和派生次序不影响签名比较。

## 出现差异时

- 例如 `changed fn SyncPolicy::new` 会同时列出两份签名。优先保留旧入口，给新功能增加单独的函数或类型。
- 例如 `removed type ClockModel.rate` 指向缺失字段。请先检查源文件与工具链版本，再重新运行 `moon info`。不要手工编辑生成文件或以当前分支覆盖已发布基线。
- 新的编译器格式或新语法需要先扩展解析器并补充[检查器测试](https://github.com/huahai29/moonclocksync/blob/main/tests/api-check.test.mjs)。仅当项目决定更换兼容基准时，才从对应的已发布提交复制原始接口，单独审核摘要、声明数量和迁移说明。

## 能证明什么

检查器仅支持当前固定工具链在本项目根包使用的声明形式。它不解析实现，也无法判断默认值、运行时行为、误差界限、JSON 编码、第三方扩展方法的冲突或 CLI 交付语义。公开签名相同的代码仍需跑独立数值验证、四后端测试和发布包消费测试。具体步骤见[贡献指南](../CONTRIBUTING.md)。

## 0.17.0 的增量规则

允许新增 Eq、Debug，不允许删除已有派生能力、修改已有字段或更换原函数签名。新方法和带来源参数的解析入口独立增加。读取矛盾的历史记录、缺少归属的会话、未知验收原因和超预算输入会收到明确错误。对旧模型迁移时请保留训练原件，重新核对来源后再校准。
