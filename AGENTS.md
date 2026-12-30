# csv-tidy 开发说明

MoonBit 项目（moonc ≥ 1.0.0-rc3）。核心库在根目录
（`csv-tidy.mbt` 解析/规范化，`clean.mbt` 清洗决策与三件套输出），
CLI 在 `cmd/main`，库调用示例在 `examples/library`。

## 常用命令

```bash
moon check --target all --deny-warn
moon build --target all
moon test --target all          # 含属性测试与三组场景快照
moon test --target all --release
moon run examples/library       # 库示例
moon run cmd/main               # CLI 五行订单演示
bash scripts/cli_e2e.sh         # CLI 端到端（需先 build native 或设 BIN）
moon fmt                        # 提交前格式化，CI 检查 fmt diff
moon info                       # 公开 API 变更后更新 .mbti
```

## 约定

- 安全语义优先：不猜测修正、不静默丢行、冲突整组保留、
  严格模式下异常传播到整个主键组。改动这些语义必须加回归测试。
- 金额全程 Int64 定点分，不用浮点；主键按字符串保真。
- 代码块以 `///|` 分隔；测试文件 `_test.mbt`，属性测试用固定种子。
- 设计取舍见 `docs/design.md`；能力边界同步更新 README。
