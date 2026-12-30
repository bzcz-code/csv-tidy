///|
/// Library usage example: clean an in-memory order export and print the
/// three outputs. Run with: moon run examples/library
fn main {
  let input = "订单号,下单日期,金额\n" +
    "000123,2026/12/27,\"￥1,299.00\"\n" +
    "000123,2026-12-27,1299.00\n" +
    "000124,2026-12-27,88.50\n" +
    "000124,2026-12-27,99.50\n"
  let config : @csv_tidy.CleanConfig = {
    key_column: 0,
    date_columns: [1],
    amount_columns: [2],
    strict_safe_mode: true,
  }
  let result = @csv_tidy.clean_csv(input, config)
  if result.error != "" {
    println("清洗中止: " + result.error)
    return
  }
  println("== clean.csv ==")
  println(@csv_tidy.clean_csv_text(result))
  println("== rejected.csv ==")
  println(@csv_tidy.rejected_csv_text(result))
  println("== report.json ==")
  println(@csv_tidy.report_json(result))
}
