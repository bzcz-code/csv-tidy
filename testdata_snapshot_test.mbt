///|
/// Full-pipeline snapshot tests over the three testdata scenarios
/// (e-commerce orders / finance流水 / legacy migration). Inputs mirror
/// testdata/*.csv exactly; keep them in sync when fixtures change.
fn assert_conservation(result : @csv_tidy.CleanResult) -> Unit raise {
  let rep = result.report
  assert_eq(
    rep.input_rows,
    rep.clean_rows + rep.merged_rows + rep.rejected_rows,
  )
}

///|
fn rejected_codes(result : @csv_tidy.CleanResult) -> Array[String] {
  result.rejected.map(fn(r) { r.code })
}

///|
test "snapshot orders testdata full pipeline" {
  let input = "订单号,下单日期,金额,买家,状态\n" +
    "000123,2026/12/27,\"￥1,299.00\",小明,已付款\n" +
    "000123,2026-12-27,1299,小明,已付款\n" +
    "000124,2026年12月27日,88.50,小红,已发货\n" +
    "000124,2026-12-27,99.50,小红,已发货\n" +
    "000125,2026-02-30,abc,小刚,待付款\n" +
    "000126,27/12/2026,￥0.10,小李,已付款\n" +
    "000127,2026-12-28,,小王,已取消\n" +
    " 000128 ,2026-12-28, 66.6 ,小赵,已付款\n"
  let result = @csv_tidy.clean_csv(input, orders_config())
  assert_conservation(result)
  assert_eq(result.report.input_rows, 8)
  assert_eq(result.report.clean_rows, 2)
  assert_eq(result.report.merged_rows, 1)
  assert_eq(result.report.rejected_rows, 5)
  assert_eq(
    @csv_tidy.clean_csv_text(result),
    "订单号,下单日期,金额,买家,状态\n" +
    "000123,2026-12-27,1299.00,小明,已付款\n" +
    "000128,2026-12-28,66.60,小赵,已付款\n",
  )
  assert_eq(rejected_codes(result), [
    "key_conflict", "key_conflict", "invalid_date", "invalid_date", "invalid_amount",
  ])
  // Merged row keeps both source rows; leading zeros survive.
  assert_eq(result.clean[0].source_rows, [1, 2])
  assert_eq(result.clean[0].fields[0], "000123")
}

///|
test "snapshot finance testdata full pipeline" {
  let input = "流水号,交易日期,金额,摘要,对方账户\n" +
    "TX0001,2026-12-01,\"1,000.00\",货款,62220001\n" +
    "TX0001,2026/12/01,1000,货款,62220001\n" +
    "TX0002,2026年12月2日,-250.5,退款,62220002\n" +
    "TX0003,2026-13-01,300,货款,62220003\n" +
    "TX0004,2026-12-03,￥88,运费,62220004\n" +
    "TX0004,2026-12-03,88.00,运费调整,62220004\n" +
    "TX0005,2026-12-04,1e3,货款,62220005\n" +
    "TX0006,,50,无日期流水,62220006\n"
  let result = @csv_tidy.clean_csv(input, orders_config())
  assert_conservation(result)
  assert_eq(result.report.input_rows, 8)
  assert_eq(result.report.clean_rows, 2)
  assert_eq(result.report.merged_rows, 1)
  assert_eq(result.report.rejected_rows, 5)
  assert_eq(
    @csv_tidy.clean_csv_text(result),
    "流水号,交易日期,金额,摘要,对方账户\n" +
    "TX0001,2026-12-01,1000.00,货款,62220001\n" +
    "TX0002,2026-12-02,-250.50,退款,62220002\n",
  )
  assert_eq(rejected_codes(result), [
    "invalid_date", "key_conflict", "key_conflict", "invalid_amount", "invalid_date",
  ])
}

///|
test "snapshot migration testdata full pipeline" {
  let input = "客户编号,注册日期,余额,城市,备注\n" +
    "C001,2020/1/5,100.00,珠海,\"老客户,已迁移\"\n" +
    "C001,2020-01-05,100,珠海,\"老客户,已迁移\"\n" +
    "C002,2019年6月30日,0,深圳,\n" +
    "C003,2021-02-29,55.5,广州,闰年错误日期\n" +
    "C004,2022-03-15,-20,佛山,负余额待核\n" +
    "C005,2023-04-01,999999999999.99,东莞,大额余额\n" +
    "C006,2023-04-02,12.345,中山,三位小数\n" +
    "C002,2019-06-30,10,深圳,余额冲突\n"
  let result = @csv_tidy.clean_csv(input, orders_config())
  assert_conservation(result)
  assert_eq(result.report.input_rows, 8)
  assert_eq(result.report.clean_rows, 3)
  assert_eq(result.report.merged_rows, 1)
  assert_eq(result.report.rejected_rows, 4)
  assert_eq(
    @csv_tidy.clean_csv_text(result),
    "客户编号,注册日期,余额,城市,备注\n" +
    "C001,2020-01-05,100.00,珠海,\"老客户,已迁移\"\n" +
    "C004,2022-03-15,-20.00,佛山,负余额待核\n" +
    "C005,2023-04-01,999999999999.99,东莞,大额余额\n",
  )
  assert_eq(rejected_codes(result), [
    "key_conflict", "invalid_date", "invalid_amount", "key_conflict",
  ])
  // Conflict group keeps both C002 rows with original row numbers.
  assert_eq(result.rejected[0].row, 3)
  assert_eq(result.rejected[3].row, 8)
}
