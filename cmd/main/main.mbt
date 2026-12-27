///|
/// Runnable demo: the four-row e-commerce order scenario.
/// Rows 1-2 merge after normalization; rows 3-4 conflict on amount and
/// are kept as a whole group for manual review.
fn main {
  let input = "订单号,下单日期,金额,买家,状态\n" +
    "000123,2026年12月27日,\"￥1,299.00\",小明,已付款\n" +
    "000123,2026/12/27,1299.00,小明,已付款\n" +
    "000124,2026-12-27,88.50,小红,已发货\n" +
    "000124,2026-12-27,99.50,小红,已发货\n" +
    "000125,2026-02-30,abc,小刚,待付款\n"
  let config : @csv_tidy.CleanConfig = {
    key_column: 0,
    date_columns: [1],
    amount_columns: [2],
  }
  let result = @csv_tidy.clean_csv(input, config)
  println("== clean.csv ==")
  println(@csv_tidy.clean_csv_text(result))
  println("== rejected.csv ==")
  println(@csv_tidy.rejected_csv_text(result))
  println("== report.json ==")
  println(@csv_tidy.report_json(result))
}
