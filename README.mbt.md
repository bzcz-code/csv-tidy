# csv-tidy

面向**中文电商订单与财务流水**的安全规范化及主键冲突检测工具库（MoonBit）。

国内电商、财务、办公导出的 CSV 常见问题：日期格式五花八门
（`2026/12/27`、`2026年12月27日`）、金额带货币符号和千分位
（`￥1,299.00`）、订单号带前导零（`000123`）、同一主键出现多行
但金额不一致。直接用表格软件去重，很容易把冲突行误删、把前导零吃掉、
改完还说不清改了什么。

csv-tidy 的原则是**安全清洗**：

- 规范化后完全相同的重复行才合并，来源行号全部保留；
- 主键相同但内容冲突的行**整组保留并标记**（含 A、A、B 同键，
  不提前去重），绝不直接删除；
- 日期/金额非法的行进入异常清单并带原因码，不静默丢弃、不猜测修正；
- 每一次修改可追溯到原始行号、列名、原值、新值、规则和原因；
- 金额用定点整数分（Int64）处理，不用浮点，避免精度错误；
- 主键按字符串处理，前导零不丢失；
- 行数守恒：输入 = 干净 + 合并 + 异常；清洗结果幂等。

## 安装

```bash
moon add bzcz-code/csv-tidy
```

（mooncakes.io 发布准备中；在此之前可直接克隆本仓库使用。）

## 使用

```moonbit nocheck
///|
let config : @csv_tidy.CleanConfig = {
  key_column: 0, // 主键列（0 起）
  date_columns: [1], // 日期列
  amount_columns: [2], // 金额列
}

///|
let result = @csv_tidy.clean_csv(input, config)

///|
let clean = @csv_tidy.clean_csv_text(result) // clean.csv

///|
let rejected = @csv_tidy.rejected_csv_text(result) // rejected.csv（含原因码）

///|
let report = @csv_tidy.report_json(result) // report.json（逐格追踪）
```

单点 API：`parse_csv`、`normalize_date`、`parse_amount_cents`、
`format_amount_cents`、`normalize_amount`、`render_csv`。

## 命令行工具

无参数运行内置四行订单演示；带参数清洗真实文件，输出
`clean.csv` / `rejected.csv` / `report.json` 到指定目录：

```bash
moon run cmd/main -- testdata/orders.csv \
  --key 订单号 --date 下单日期 --amount 金额 --out out/
```

- `--key` 必填，主键列名（按表头匹配）；`--date` / `--amount` 可重复
  指定多列；`--out` 默认当前目录，不存在会自动创建。
- 列名不存在、文件读不了会报错退出（退出码非 0），不会写半成品。
- CLI 仅支持 wasm / native 目标（文件 IO 依赖 async/fs）。

真实场景演示（`testdata/orders.csv`，8 行电商订单，实测输出）：

```text
完成: 输入 8 行，干净 2 行，合并 1 行，异常/冲突 5 行。输出目录: out/
```

`out/clean.csv`：

```csv
订单号,下单日期,金额,买家,状态
000123,2026-12-27,1299.00,小明,已付款
000128,2026-12-28,66.60,小赵,已付款
```

`out/rejected.csv`（节选）：`000124` 两行金额冲突整组保留
（`key_conflict`），`2026-02-30` 非法日期、`27/12/2026` 不支持格式、
空金额分别以 `invalid_date` / `invalid_amount` 标记并带原始行号。

另外两组场景同样可直接跑：财务流水
`--key 流水号 --date 交易日期 --amount 金额`（8 行 → 干净 2、合并 1、
异常 5）；历史迁移 `--key 客户编号 --date 注册日期 --amount 余额`
（8 行 → 干净 3、合并 1、异常 4）。三组均有全流程快照测试覆盖。

## 示例

`moon run cmd/main` 运行四行订单场景：`000123` 两行规范化后一致安全合并；
`000124` 两行金额冲突整组保留；`2026-02-30` 非法日期进异常清单。
测试数据在 `testdata/`（电商订单 / 财务流水 / 历史数据迁移，均为虚构数据）。

## 能力边界（第一版不做）

- 不做 Excel 文件、Web 前端、数据库；
- 不做 AI 猜测清洗、模糊匹配（同键冲突一律保留待人工确认）；
- 日期只接受 `YYYY-MM-DD`、`YYYY/MM/DD`、`YYYY年M月D日`，不猜测其他格式；
- 金额只接受人民币写法（可选 `￥`/`¥`/`CNY`、千分位、至多两位小数），
  科学计数法和三位小数判异常；
- 自带最小 RFC 4180 解析器（引号、字段内逗号/换行、双引号转义、CRLF、BOM），
  无第三方依赖；
- 单主键分组（不支持复合主键）；主键为空、列数与表头不符的行进异常清单；
- 全量读入内存处理，不做超大文件流式；金额整数部分至多 16 位
  （保证定点分不溢出 Int64），超出判异常；
- 只做 UTF-8 文本；GBK 等旧编码导出文件需先转码；
- 日期不带时间部分，`2026-12-27 10:30` 这类带时间的写法判异常。

## 与已有包的区别

| 包 | 做什么 | csv-tidy 的不同 |
| --- | --- | --- |
| moon-csv-lite | CSV 质量审计打分、契约门禁、报告 | 不做审计打分；做中文日期/金额规范化与合并 vs 冲突保留的清洗决策 |
| csv-repair-journal | 去空白、精确去重、修改记录与回滚 | 不止精确去重；先做中文业务格式规范化，再判定合并/冲突，冲突整组保护 |
| csv-reconcile | 两份带主键 CSV 快照对账 | 不是两份文件比差异；是一份文件的安全清洗分流 |
| mooncsv / moonbit-csv | CSV 解析/写入 | 解析层之外提供清洗语义与逐行追踪报告 |

## 开发

```bash
moon check
moon build
moon test
moon run cmd/main
```

## 许可证

Apache-2.0
