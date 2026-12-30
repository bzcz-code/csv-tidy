///|
/// Property tests with a fixed-seed LCG: deterministic on every target,
/// no external randomness. Each property runs hundreds of generated
/// cases and asserts an invariant of the cleaning semantics.

///|
struct Rng {
  mut state : Int64
}

///|
fn Rng::next(self : Rng, bound : Int32) -> Int32 {
  self.state = (self.state * 1103515245L + 12345L) % 2147483648L
  // Scale the full state so consecutive mod-4 choices are not coupled.
  (self.state * bound.to_int64() / 2147483648L).to_int()
}

///|
fn prop_cfg() -> @csv_tidy.CleanConfig {
  {
    key_column: 0,
    date_columns: [1],
    amount_columns: [2],
    strict_safe_mode: true,
  }
}

///|
test "property: row conservation and idempotence on generated orders" {
  let rng : Rng = { state: 20261231L, }
  let keys = ["0001", "0002", "0003", "0010"]
  let dates = ["2026-12-27", "2026/12/27", "2026年12月27日", "2026-02-30"]
  let amounts = ["100", "100.00", "\"￥1,299.00\"", "88.5", "abc", ""]
  let mut iter = 0
  while iter < 300 {
    let n = rng.next(12)
    let mut input = "订单号,日期,金额,备注\n"
    let mut i = 0
    while i < n {
      input += keys[rng.next(4)] +
        "," +
        dates[rng.next(4)] +
        "," +
        amounts[rng.next(6)] +
        ",x\n"
      i += 1
    }
    let r = @csv_tidy.clean_csv(input, prop_cfg())
    assert_eq(r.error, "")
    assert_eq(
      r.report.input_rows,
      r.report.clean_rows + r.report.merged_rows + r.report.rejected_rows,
    )
    // Idempotence: cleaning the clean output changes nothing.
    let again = @csv_tidy.clean_csv(@csv_tidy.clean_csv_text(r), prop_cfg())
    assert_eq(again.error, "")
    assert_eq(again.report.changes.length(), 0)
    assert_eq(again.report.clean_rows, r.report.clean_rows)
    assert_eq(again.report.merged_rows, 0)
    assert_eq(again.report.rejected_rows, 0)
    assert_eq(@csv_tidy.clean_csv_text(again), @csv_tidy.clean_csv_text(r))
    iter += 1
  }
}

///|
test "property: A A B conflict group is never pre-merged" {
  let rng : Rng = { state: 424242L, }
  let mut iter = 0
  while iter < 200 {
    let a = rng.next(100000)
    let b = a + 1 + rng.next(1000)
    let input = "订单号,日期,金额\nK1,2026-12-27," +
      a.to_string() +
      "\nK1,2026/12/27," +
      a.to_string() +
      ".00\nK1,2026-12-27," +
      b.to_string() +
      "\n"
    let r = @csv_tidy.clean_csv(input, prop_cfg())
    assert_eq(r.report.clean_rows, 0)
    assert_eq(r.report.merged_rows, 0)
    assert_eq(r.report.rejected_rows, 3)
    iter += 1
  }
}

///|
test "property: strict mode isolates group with any malformed row" {
  let rng : Rng = { state: 777L, }
  let mut iter = 0
  while iter < 200 {
    let key = "K" + rng.next(10000).to_string()
    let amt = rng.next(10000).to_string()
    // Valid duplicates plus one short row.
    let input = "订单号,日期,金额\n" +
      key +
      ",2026-12-27," +
      amt +
      "\n" +
      key +
      ",2026-12-27," +
      amt +
      "\n" +
      key +
      ",2026-12-27\n"
    let r = @csv_tidy.clean_csv(input, prop_cfg())
    assert_eq(r.report.clean_rows, 0)
    assert_eq(r.report.rejected_rows, 3)
    iter += 1
  }
}

///|
test "property: CSV render/parse round trip" {
  let rng : Rng = { state: 31337L, }
  let atoms = [
    "", "a", "x,y", "say \"hi\"", "line1\nline2", "  padded  ", "000123", "中文",
  ]
  let mut iter = 0
  while iter < 300 {
    let rows : Array[Array[String]] = []
    let nrows = 1 + rng.next(5)
    let mut i = 0
    while i < nrows {
      let row : Array[String] = []
      let ncols = 1 + rng.next(4)
      let mut j = 0
      while j < ncols {
        row.push(atoms[rng.next(8)])
        j += 1
      }
      rows.push(row)
      i += 1
    }
    let parsed = @csv_tidy.parse_csv(@csv_tidy.render_csv(rows))
    assert_eq(parsed.length(), rows.length())
    let mut a = 0
    while a < rows.length() {
      assert_eq(parsed[a].length(), rows[a].length())
      let mut b = 0
      while b < rows[a].length() {
        assert_eq(parsed[a][b], rows[a][b])
        b += 1
      }
      a += 1
    }
    iter += 1
  }
}

///|
test "property: amount format/parse round trip" {
  let rng : Rng = { state: 99991L, }
  let mut iter = 0
  while iter < 500 {
    let cents = (rng.next(2000000000).to_int64() - 1000000000L) * 97L +
      rng.next(97).to_int64()
    assert_eq(
      @csv_tidy.parse_amount_cents(@csv_tidy.format_amount_cents(cents)),
      Some(cents),
    )
    iter += 1
  }
}

///|
test "amount formatting at Int64 extremes" {
  assert_eq(
    @csv_tidy.format_amount_cents(-9223372036854775807L - 1L),
    "-92233720368547758.08",
  )
  assert_eq(
    @csv_tidy.format_amount_cents(9223372036854775807L),
    "92233720368547758.07",
  )
  assert_eq(@csv_tidy.format_amount_cents(-5L), "-0.05")
  assert_eq(@csv_tidy.format_amount_cents(0L), "0.00")
}

///|
test "property: arbitrary garbage input never crashes cleaning" {
  let rng : Rng = { state: 5150L, }
  let alphabet = "ab,\"\n\r012-/.￥年月日 "
  let chars = alphabet.to_array()
  let mut iter = 0
  while iter < 500 {
    let mut input = ""
    let n = rng.next(80)
    let mut i = 0
    while i < n {
      input += String::from_array([chars[rng.next(chars.length())]][:])
      i += 1
    }
    let r = @csv_tidy.clean_csv(input, prop_cfg())
    if r.error == "" {
      assert_eq(
        r.report.input_rows,
        r.report.clean_rows + r.report.merged_rows + r.report.rejected_rows,
      )
    } else {
      assert_eq(r.report.clean_rows, 0)
      assert_eq(r.report.rejected_rows, 0)
    }
    iter += 1
  }
}
