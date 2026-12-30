///|
/// Regression tests for the GPT review findings (P0/P1).
fn cfg() -> @csv_tidy.CleanConfig {
  {
    key_column: 0,
    date_columns: [1],
    amount_columns: [2],
    strict_safe_mode: true,
  }
}

///|
test "invalid thousands grouping rejected" {
  assert_eq(@csv_tidy.parse_amount_cents("1,23"), None)
  assert_eq(@csv_tidy.parse_amount_cents("1,2,3.45"), None)
  assert_eq(@csv_tidy.parse_amount_cents("12,34,567"), None)
  assert_eq(@csv_tidy.parse_amount_cents("1234,567"), None)
  assert_eq(@csv_tidy.parse_amount_cents("1,234,567.89"), Some(123456789L))
  assert_eq(@csv_tidy.parse_amount_cents("12,345"), Some(1234500L))
}

///|
test "single column explicit empty quoted field kept" {
  let rows = @csv_tidy.parse_csv("a\n\"\"\n")
  assert_eq(rows.length(), 2)
  assert_eq(rows[1][0], "")
  // Round trip: rendered "" parses back to the same row.
  let text = @csv_tidy.render_csv(rows)
  assert_eq(@csv_tidy.parse_csv(text).length(), 2)
}

///|
test "date year digit limit and overflow guard" {
  assert_eq(@csv_tidy.normalize_date("02026-12-27"), None)
  assert_eq(@csv_tidy.normalize_date("9999999999-12-27"), None)
  assert_eq(@csv_tidy.normalize_date("2026-123-27"), None)
  assert_eq(@csv_tidy.normalize_date("2026-12-27"), Some("2026-12-27"))
}

///|
test "unterminated quote aborts instead of swallowing rows" {
  let input = "id,date,amount\nA1,2026-12-27,\"10\nA2,2026-12-27,20\n"
  match @csv_tidy.try_parse_csv(input) {
    Ok(_) => assert_true(false)
    Err(msg) => assert_true(msg.contains("未闭合"))
  }
  let r = @csv_tidy.clean_csv(input, cfg())
  assert_true(r.error != "")
  assert_eq(r.report.clean_rows, 0)
}

///|
test "illegal quote and trailing chars after closing quote abort" {
  match @csv_tidy.try_parse_csv("a,b\nx\"y,2\n") {
    Ok(_) => assert_true(false)
    Err(_) => ()
  }
  match @csv_tidy.try_parse_csv("a,b\n\"x\"y,2\n") {
    Ok(_) => assert_true(false)
    Err(_) => ()
  }
  match @csv_tidy.try_parse_csv("a,b\n\"x\" ,2\n") {
    Ok(_) => assert_true(false)
    Err(_) => ()
  }
}

///|
test "config role overlap and out of range abort" {
  let input = "id,date,amount\nA1,2026-12-27,10\n"
  let key_is_date : @csv_tidy.CleanConfig = {
    key_column: 0,
    date_columns: [0],
    amount_columns: [2],
    strict_safe_mode: true,
  }
  assert_true(@csv_tidy.clean_csv(input, key_is_date).error.contains("主键"))
  let date_is_amount : @csv_tidy.CleanConfig = {
    key_column: 0,
    date_columns: [1],
    amount_columns: [1],
    strict_safe_mode: true,
  }
  assert_true(@csv_tidy.clean_csv(input, date_is_amount).error != "")
  let oob : @csv_tidy.CleanConfig = {
    key_column: 0,
    date_columns: [1],
    amount_columns: [9],
    strict_safe_mode: true,
  }
  assert_true(@csv_tidy.clean_csv(input, oob).error.contains("越界"))
  let neg : @csv_tidy.CleanConfig = {
    key_column: -1,
    date_columns: [],
    amount_columns: [],
    strict_safe_mode: true,
  }
  assert_true(@csv_tidy.clean_csv(input, neg).error != "")
}

///|
test "duplicate header names abort" {
  let r = @csv_tidy.clean_csv("id,id,amount\nA1,x,10\n", cfg())
  assert_true(r.error.contains("同名列"))
}

///|
test "one row carries multiple error codes" {
  let input = "id,date,amount\nA1,2026-02-30,abc\n"
  let r = @csv_tidy.clean_csv(input, cfg())
  assert_eq(r.rejected.length(), 1)
  assert_eq(r.rejected[0].codes, ["invalid_date", "invalid_amount"])
  assert_true(
    @csv_tidy.rejected_csv_text(r).contains("invalid_date+invalid_amount"),
  )
  assert_true(@csv_tidy.report_json(r).contains("invalid_date+invalid_amount"))
}

///|
test "strict safe mode tainted key whole group manual review" {
  let input = "id,date,amount\n" +
    "A1,2026-12-27,10\n" +
    "A1,2026/12/27,10.00\n" +
    "A1,bad-date,10\n" +
    "B2,2026-12-27,20\n"
  let r = @csv_tidy.clean_csv(input, cfg())
  assert_eq(r.report.clean_rows, 1)
  assert_eq(r.clean[0].fields[0], "B2")
  assert_eq(r.report.merged_rows, 0)
  assert_eq(r.report.rejected_rows, 3)
  assert_eq(r.rejected[0].code, "key_has_invalid")
  assert_eq(r.rejected[2].code, "invalid_date")
  assert_eq(
    r.report.input_rows,
    r.report.clean_rows + r.report.merged_rows + r.report.rejected_rows,
  )
}

///|
test "strict safe mode off merges valid records" {
  let input = "id,date,amount\nA1,2026-12-27,10\nA1,bad,10\n"
  let loose : @csv_tidy.CleanConfig = {
    key_column: 0,
    date_columns: [1],
    amount_columns: [2],
    strict_safe_mode: false,
  }
  let r = @csv_tidy.clean_csv(input, loose)
  assert_eq(r.report.clean_rows, 1)
  assert_eq(r.report.rejected_rows, 1)
}

///|
test "rejected csv fixed width pads and joins overflow" {
  let input = "id,date,amount\nA1,2026-12-27\nA2,2026-12-27,10,extra1,extra2\n"
  let r = @csv_tidy.clean_csv(input, cfg())
  let rows = @csv_tidy.parse_csv(@csv_tidy.rejected_csv_text(r))
  assert_eq(rows.length(), 3)
  for row in rows {
    assert_eq(row.length(), 6)
  }
  assert_true(rows[2][2].contains("extra1|extra2"))
}

///|
test "json escapes control characters" {
  let input = "id,date,amount,note\nA1,2026/12/27,10,\"x\u{01}\u{1F}y\"\n"
  let r = @csv_tidy.clean_csv(input, cfg())
  let json = @csv_tidy.report_json(r)
  assert_true(!json.contains("\u{01}"))
  assert_true(!json.contains("\u{1F}"))
}

///|
test "json escape via rejected reason control char" {
  // Invalid amount containing a control char lands in reason -> report.json.
  let input = "id,date,amount\nA1,2026-12-27,\"1\u{02}2\"\n"
  let r = @csv_tidy.clean_csv(input, cfg())
  let json = @csv_tidy.report_json(r)
  assert_true(json.contains("\\u0002"))
  assert_true(!json.contains("\u{02}"))
}

///|
test "strict mode: short row taints its key group" {
  let input = "订单号,日期,金额\n000123,2026-12-27,100\n000123,2026-12-27,100\n000123,2026-12-27\n"
  let r = @csv_tidy.clean_csv(input, cfg())
  assert_eq(r.report.clean_rows, 0)
  assert_eq(r.report.merged_rows, 0)
  assert_eq(r.report.rejected_rows, 3)
}

///|
test "strict mode: long row taints its key group" {
  let input = "订单号,日期,金额\n000123,2026-12-27,100\n000123,2026-12-27,100,extra\n"
  let r = @csv_tidy.clean_csv(input, cfg())
  assert_eq(r.report.clean_rows, 0)
  assert_eq(r.report.rejected_rows, 2)
}

///|
test "strict mode: row too short to contain key does not taint others" {
  // Key column is index 2 here; the malformed row has only 2 fields, so
  // its key is unidentifiable and must not block unrelated groups.
  let config : @csv_tidy.CleanConfig = {
    key_column: 2,
    date_columns: [0],
    amount_columns: [1],
    strict_safe_mode: true,
  }
  let input = "日期,金额,订单号\n2026-12-27,100,000123\n2026-12-27,100\n"
  let r = @csv_tidy.clean_csv(input, config)
  assert_eq(r.report.clean_rows, 1)
  assert_eq(r.report.rejected_rows, 1)
  assert_eq(r.rejected[0].code, "column_count")
}

///|
test "non-strict mode: malformed row does not block valid group" {
  let loose : @csv_tidy.CleanConfig = {
    key_column: 0,
    date_columns: [1],
    amount_columns: [2],
    strict_safe_mode: false,
  }
  let input = "订单号,日期,金额\n000123,2026-12-27,100\n000123,2026-12-27,100\n000123,2026-12-27\n"
  let r = @csv_tidy.clean_csv(input, loose)
  assert_eq(r.report.clean_rows, 1)
  assert_eq(r.report.merged_rows, 1)
  assert_eq(r.report.rejected_rows, 1)
}
