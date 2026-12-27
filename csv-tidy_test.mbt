///|
fn orders_config() -> @csv_tidy.CleanConfig {
  {
    key_column: 0,
    date_columns: [1],
    amount_columns: [2],
    strict_safe_mode: true,
  }
}

///|
test "parse plain rows" {
  let rows = @csv_tidy.parse_csv("a,b\n1,2\n3,4\n")
  assert_eq(rows.length(), 3)
  assert_eq(rows[1][0], "1")
  assert_eq(rows[2][1], "4")
}

///|
test "parse quoted comma and escaped quote" {
  let rows = @csv_tidy.parse_csv("a,b\n\"x,y\",\"say \"\"hi\"\"\"\n")
  assert_eq(rows[1][0], "x,y")
  assert_eq(rows[1][1], "say \"hi\"")
}

///|
test "parse embedded newline in quotes" {
  let rows = @csv_tidy.parse_csv("a,b\n\"line1\nline2\",2\n")
  assert_eq(rows.length(), 2)
  assert_eq(rows[1][0], "line1\nline2")
}

///|
test "parse CRLF and BOM and blank lines" {
  let rows = @csv_tidy.parse_csv("\u{FEFF}a,b\r\n\r\n1,2\r\n")
  assert_eq(rows.length(), 2)
  assert_eq(rows[0][0], "a")
  assert_eq(rows[1][1], "2")
}

///|
test "parse no trailing newline" {
  let rows = @csv_tidy.parse_csv("a,b\n1,2")
  assert_eq(rows.length(), 2)
  assert_eq(rows[1][0], "1")
}

///|
test "parse empty input" {
  assert_eq(@csv_tidy.parse_csv("").length(), 0)
}

///|
test "date slash format" {
  assert_eq(@csv_tidy.normalize_date("2026/12/27"), Some("2026-12-27"))
}

///|
test "date chinese format" {
  assert_eq(@csv_tidy.normalize_date("2026年12月27日"), Some("2026-12-27"))
}

///|
test "date iso passthrough and single digits" {
  assert_eq(@csv_tidy.normalize_date("2026-12-27"), Some("2026-12-27"))
  assert_eq(@csv_tidy.normalize_date("2026/1/5"), Some("2026-01-05"))
  assert_eq(@csv_tidy.normalize_date("2026年1月5日"), Some("2026-01-05"))
}

///|
test "date invalid day rejected" {
  assert_eq(@csv_tidy.normalize_date("2026-02-30"), None)
  assert_eq(@csv_tidy.normalize_date("2026-13-01"), None)
  assert_eq(@csv_tidy.normalize_date("2026-04-31"), None)
}

///|
test "date leap year rules" {
  assert_eq(@csv_tidy.normalize_date("2024-02-29"), Some("2024-02-29"))
  assert_eq(@csv_tidy.normalize_date("2021-02-29"), None)
  assert_eq(@csv_tidy.normalize_date("2000-02-29"), Some("2000-02-29"))
  assert_eq(@csv_tidy.normalize_date("1900-02-29"), None)
}

///|
test "date garbage rejected" {
  assert_eq(@csv_tidy.normalize_date("27/12/2026"), None)
  assert_eq(@csv_tidy.normalize_date(""), None)
  assert_eq(@csv_tidy.normalize_date("2026-12"), None)
  assert_eq(@csv_tidy.normalize_date("2026/12-27"), None)
}

///|
test "amount yuan symbol and thousands" {
  assert_eq(@csv_tidy.parse_amount_cents("￥1,299.00"), Some(129900L))
}

///|
test "amount plain integer and decimals" {
  assert_eq(@csv_tidy.parse_amount_cents("1299"), Some(129900L))
  assert_eq(@csv_tidy.parse_amount_cents("88.50"), Some(8850L))
  assert_eq(@csv_tidy.parse_amount_cents("0.10"), Some(10L))
  assert_eq(@csv_tidy.parse_amount_cents("66.6"), Some(6660L))
}

///|
test "amount negative and CNY prefix" {
  assert_eq(@csv_tidy.parse_amount_cents("-250.5"), Some(-25050L))
  assert_eq(@csv_tidy.parse_amount_cents("CNY 88"), Some(8800L))
  assert_eq(@csv_tidy.parse_amount_cents("+12"), Some(1200L))
}

///|
test "amount large value exact cents" {
  assert_eq(
    @csv_tidy.parse_amount_cents("999999999999.99"),
    Some(99999999999999L),
  )
}

///|
test "amount invalid rejected" {
  assert_eq(@csv_tidy.parse_amount_cents("abc"), None)
  assert_eq(@csv_tidy.parse_amount_cents(""), None)
  assert_eq(@csv_tidy.parse_amount_cents("1e3"), None)
  assert_eq(@csv_tidy.parse_amount_cents("12.345"), None)
  assert_eq(@csv_tidy.parse_amount_cents("12."), None)
  assert_eq(@csv_tidy.parse_amount_cents(".5"), None)
}

///|
test "format cents" {
  assert_eq(@csv_tidy.format_amount_cents(129900L), "1299.00")
  assert_eq(@csv_tidy.format_amount_cents(-25050L), "-250.50")
  assert_eq(@csv_tidy.format_amount_cents(5L), "0.05")
  assert_eq(@csv_tidy.format_amount_cents(0L), "0.00")
}

///|
test "four row order scenario merge and conflict" {
  let input = "订单号,下单日期,金额,买家\n" +
    "000123,2026年12月27日,\"￥1,299.00\",小明\n" +
    "000123,2026/12/27,1299.00,小明\n" +
    "000124,2026-12-27,88.50,小红\n" +
    "000124,2026-12-27,99.50,小红\n"
  let r = @csv_tidy.clean_csv(input, orders_config())
  assert_eq(r.report.input_rows, 4)
  assert_eq(r.report.clean_rows, 1)
  assert_eq(r.report.merged_rows, 1)
  assert_eq(r.report.rejected_rows, 2)
  assert_eq(r.clean[0].fields[0], "000123")
  assert_eq(r.clean[0].fields[1], "2026-12-27")
  assert_eq(r.clean[0].fields[2], "1299.00")
  assert_eq(r.clean[0].source_rows.length(), 2)
  assert_eq(r.rejected[0].code, "key_conflict")
  assert_eq(r.rejected[1].row, 4)
}

///|
test "A A B same key whole group conflict no pre-dedup" {
  let input = "id,date,amount\n" +
    "A1,2026-12-27,10\n" +
    "A1,2026/12/27,10.00\n" +
    "A1,2026-12-27,11\n"
  let r = @csv_tidy.clean_csv(input, orders_config())
  assert_eq(r.report.clean_rows, 0)
  assert_eq(r.report.merged_rows, 0)
  assert_eq(r.report.rejected_rows, 3)
}

///|
test "invalid date and amount rows rejected with codes" {
  let input = "id,date,amount\n" +
    "000125,2026-02-30,abc\n" +
    "000126,2026-12-27,\n" +
    "000127,2026-12-27,10\n"
  let r = @csv_tidy.clean_csv(input, orders_config())
  assert_eq(r.report.clean_rows, 1)
  assert_eq(r.report.rejected_rows, 2)
  assert_eq(r.rejected[0].code, "invalid_date")
  assert_eq(r.rejected[1].code, "invalid_amount")
}

///|
test "leading zero key preserved and trim recorded" {
  let input = "id,date,amount\n 000128 ,2026-12-28, 66.6 \n"
  let r = @csv_tidy.clean_csv(input, orders_config())
  assert_eq(r.clean[0].fields[0], "000128")
  assert_eq(r.clean[0].fields[2], "66.60")
  assert_true(r.report.changes.length() >= 2)
}

///|
test "change trace has row column old new rule" {
  let input = "订单号,下单日期,金额\n000123,2026/12/27,\"￥1,299.00\"\n"
  let r = @csv_tidy.clean_csv(input, orders_config())
  assert_eq(r.report.changes.length(), 2)
  assert_eq(r.report.changes[0].row, 1)
  assert_eq(r.report.changes[0].column, "下单日期")
  assert_eq(r.report.changes[0].old_value, "2026/12/27")
  assert_eq(r.report.changes[0].new_value, "2026-12-27")
  assert_eq(r.report.changes[1].rule, "amount_normalize")
}

///|
test "column count mismatch rejected" {
  let input = "id,date,amount\nA1,2026-12-27\n"
  let r = @csv_tidy.clean_csv(input, orders_config())
  assert_eq(r.report.rejected_rows, 1)
  assert_eq(r.rejected[0].code, "column_count")
}

///|
test "empty key rejected" {
  let input = "id,date,amount\n,2026-12-27,10\n"
  let r = @csv_tidy.clean_csv(input, orders_config())
  assert_eq(r.rejected[0].code, "empty_key")
}

///|
test "row conservation invariant" {
  let input = "id,date,amount,name\n" +
    "A1,2026/12/27,10,x\n" +
    "A1,2026-12-27,10.00,x\n" +
    "A2,2026-12-27,20,y\n" +
    "A2,2026-12-27,21,y\n" +
    "A3,bad,30,z\n"
  let r = @csv_tidy.clean_csv(input, orders_config())
  assert_eq(
    r.report.input_rows,
    r.report.clean_rows + r.report.merged_rows + r.report.rejected_rows,
  )
}

///|
test "idempotent cleaning clean output" {
  let input = "id,date,amount\nA1,2026/12/27,\"￥1,299.00\"\n"
  let r1 = @csv_tidy.clean_csv(input, orders_config())
  let text = @csv_tidy.clean_csv_text(r1)
  let r2 = @csv_tidy.clean_csv(text, orders_config())
  assert_eq(r2.report.changes.length(), 0)
  assert_eq(@csv_tidy.clean_csv_text(r2), text)
}

///|
test "render csv escapes commas and quotes" {
  let text = @csv_tidy.render_csv([["a", "b"], ["x,y", "say \"hi\""]])
  assert_eq(text, "a,b\n\"x,y\",\"say \"\"hi\"\"\"\n")
}

///|
test "rejected csv text carries code and source row" {
  let input = "id,date,amount\nA1,bad,10\n"
  let r = @csv_tidy.clean_csv(input, orders_config())
  let text = @csv_tidy.rejected_csv_text(r)
  assert_true(text.contains("_code"))
  assert_true(text.contains("invalid_date"))
}

///|
test "report json has stats and changes" {
  let input = "id,date,amount\nA1,2026/12/27,10\n"
  let r = @csv_tidy.clean_csv(input, orders_config())
  let json = @csv_tidy.report_json(r)
  assert_true(json.contains("\"input_rows\": 1"))
  assert_true(json.contains("\"rule\": \"date_normalize\""))
}

///|
test "finance negative amount merge" {
  let input = "流水号,交易日期,金额,摘要\n" +
    "TX0002,2026年12月2日,-250.5,退款\n" +
    "TX0002,2026/12/02,-250.50,退款\n"
  let r = @csv_tidy.clean_csv(input, orders_config())
  assert_eq(r.report.clean_rows, 1)
  assert_eq(r.report.merged_rows, 1)
  assert_eq(r.clean[0].fields[2], "-250.50")
}

///|
test "conflict on non-amount field flagged" {
  let input = "id,date,amount,note\n" +
    "TX0004,2026-12-03,88,运费\n" +
    "TX0004,2026-12-03,88.00,运费调整\n"
  let r = @csv_tidy.clean_csv(input, orders_config())
  assert_eq(r.report.rejected_rows, 2)
  assert_true(r.rejected[0].reason.contains("note"))
}

///|
test "empty document and header only" {
  let r1 = @csv_tidy.clean_csv("", orders_config())
  assert_eq(r1.report.input_rows, 0)
  let r2 = @csv_tidy.clean_csv("id,date,amount\n", orders_config())
  assert_eq(r2.report.input_rows, 0)
  assert_eq(r2.header.length(), 3)
}

///|
test "distinct keys all clean in order" {
  let input = "id,date,amount\nB2,2026-12-27,2\nA1,2026-12-27,1\n"
  let r = @csv_tidy.clean_csv(input, orders_config())
  assert_eq(r.report.clean_rows, 2)
  assert_eq(r.clean[0].fields[0], "B2")
  assert_eq(r.clean[1].fields[0], "A1")
}

///|
test "amount overflow guard" {
  assert_eq(
    @csv_tidy.parse_amount_cents("9999999999999999.99"),
    Some(999999999999999999L),
  )
  assert_eq(@csv_tidy.parse_amount_cents("99999999999999999.99"), None)
}
