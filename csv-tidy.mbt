///|
/// csv-tidy: safe, traceable cleaning for Chinese business CSV files
/// (e-commerce orders and finance流水). Core principles:
/// - only rows that are identical after normalization are merged;
/// - rows sharing a primary key but conflicting in content are kept as a
///   whole group and flagged, never silently deleted;
/// - invalid dates/amounts go to the rejected list with a reason code;
/// - every change is traceable to the original row, old/new value and rule;
/// - amounts are fixed-point integer cents (Int64), never floats;
/// - primary keys are strings, leading zeros are preserved.

///|
/// One recorded modification of a single cell.
#derive(Eq)
pub(all) struct Change {
  row : Int32 // 1-based data row number (header excluded)
  column : String
  old_value : String
  new_value : String
  rule : String
  reason : String
}

///|
/// A row that was kept out of the clean output (conflict or invalid).
#derive(Eq)
pub(all) struct RejectedRow {
  row : Int32
  fields : Array[String]
  code : String // first error code, kept for compatibility
  codes : Array[String] // every error code that applies to this row
  reason : String
}

///|
/// A clean row plus every source row that merged into it.
#derive(Eq)
pub(all) struct CleanRow {
  row : Int32
  source_rows : Array[Int32]
  fields : Array[String]
}

///|
/// Cleaning statistics and the full change trace.
#derive(Eq)
pub(all) struct Report {
  input_rows : Int32
  clean_rows : Int32
  merged_rows : Int32
  rejected_rows : Int32
  changes : Array[Change]
  notes : Array[String]
}

///|
/// Result of `clean_csv`: header, clean rows, rejected rows and report.
/// Invariant: input_rows == clean_rows + merged_rows + rejected_rows.
#derive(Eq)
pub(all) struct CleanResult {
  header : Array[String]
  clean : Array[CleanRow]
  rejected : Array[RejectedRow]
  report : Report
  error : String // non-empty: cleaning aborted (parse/config error), no output
}

///|
/// Which columns play which role. Column indexes are 0-based.
/// `key_column` is the primary key (string, leading zeros preserved).
#derive(Eq)
pub(all) struct CleanConfig {
  key_column : Int32
  date_columns : Array[Int32]
  amount_columns : Array[Int32]
  // Strict safe mode (recommended, on in examples): if any record of a
  // primary key is invalid, the whole key group goes to manual review
  // instead of auto-merging the valid records.
  strict_safe_mode : Bool
}

///|
fn is_digit(c : Char) -> Bool {
  c >= '0' && c <= '9'
}

///|
fn digit_value(c : Char) -> Int32 {
  c.to_int() - '0'.to_int()
}

///|
/// Trim ASCII whitespace (space, tab, CR, LF) from both ends.
pub fn trim_field(s : String) -> String {
  s.trim().to_owned()
}

///|
/// Strict RFC 4180 CSV parser. Returns Err (with physical line number)
/// instead of guessing when field boundaries are ambiguous:
/// - unterminated quoted field (would otherwise swallow following rows);
/// - a quote inside an unquoted field;
/// - extra characters after a closing quote.
/// Quoted fields, embedded commas/newlines, doubled-quote escapes, CRLF
/// and a leading BOM are supported. Truly blank lines are skipped, but an
/// explicit empty quoted field (`""`) is kept as a real row.
pub fn try_parse_csv(input : String) -> Result[Array[Array[String]], String] {
  let chars = input.to_array()
  let rows : Array[Array[String]] = []
  let mut row : Array[String] = []
  let mut field : Array[Char] = []
  // state: 0 field start, 1 unquoted, 2 in quotes, 3 after closing quote
  let mut state = 0
  let mut row_touched = false
  let mut line = 1
  let mut i = 0
  if chars.length() > 0 && chars[0] == '\u{FEFF}' {
    i = 1
  }
  while i < chars.length() {
    let c = chars[i]
    if state == 2 {
      if c == '"' {
        if i + 1 < chars.length() && chars[i + 1] == '"' {
          field.push('"')
          i += 2
        } else {
          state = 3
          i += 1
        }
      } else {
        if c == '\n' {
          line += 1
        }
        field.push(c)
        i += 1
      }
    } else if c == ',' {
      if state == 3 || state == 1 || state == 0 {
        row.push(String::from_array(field[:]))
        field = []
        state = 0
        row_touched = true
        i += 1
      }
    } else if c == '\r' || c == '\n' {
      if c == '\r' && i + 1 < chars.length() && chars[i + 1] == '\n' {
        i += 1
      }
      if row_touched || state != 0 || row.length() > 0 {
        row.push(String::from_array(field[:]))
        rows.push(row)
      }
      row = []
      field = []
      state = 0
      row_touched = false
      line += 1
      i += 1
    } else if c == '"' {
      if state == 0 {
        state = 2
        row_touched = true
        i += 1
      } else {
        return Err(
          "CSV 解析错误（第 " +
          line.to_string() +
          " 行）: 未加引号的字段中出现引号，无法确定字段边界",
        )
      }
    } else {
      if state == 3 {
        return Err(
          "CSV 解析错误（第 " +
          line.to_string() +
          " 行）: 闭合引号后出现额外字符，无法确定字段边界",
        )
      }
      field.push(c)
      state = 1
      row_touched = true
      i += 1
    }
  }
  if state == 2 {
    return Err(
      "CSV 解析错误（第 " +
      line.to_string() +
      " 行）: 引号未闭合，后续行边界无法确定，已终止清洗",
    )
  }
  if row_touched || state != 0 || row.length() > 0 {
    row.push(String::from_array(field[:]))
    rows.push(row)
  }
  Ok(rows)
}

///|
/// Convenience wrapper over `try_parse_csv`: returns an empty array on a
/// parse error. Prefer `try_parse_csv` (or `clean_csv`, which reports the
/// error in `CleanResult.error`) when silent data loss would matter.
pub fn parse_csv(input : String) -> Array[Array[String]] {
  match try_parse_csv(input) {
    Ok(rows) => rows
    Err(_) => []
  }
}

///|
fn is_leap_year(y : Int32) -> Bool {
  y % 4 == 0 && (y % 100 != 0 || y % 400 == 0)
}

///|
fn days_in_month(y : Int32, m : Int32) -> Int32 {
  match m {
    1 | 3 | 5 | 7 | 8 | 10 | 12 => 31
    4 | 6 | 9 | 11 => 30
    2 => if is_leap_year(y) { 29 } else { 28 }
    _ => 0
  }
}

///|
fn parse_uint(chars : Array[Char], start : Int32, end : Int32) -> Int32? {
  // At most 4 digits (a year): longer segments are rejected before any
  // accumulation, so absurd inputs cannot overflow Int32.
  if start >= end || end - start > 4 {
    return None
  }
  let mut v = 0
  let mut i = start
  while i < end {
    if !is_digit(chars[i]) {
      return None
    }
    v = v * 10 + digit_value(chars[i])
    i += 1
  }
  Some(v)
}

///|
fn pad2(n : Int32) -> String {
  if n < 10 {
    "0" + n.to_string()
  } else {
    n.to_string()
  }
}

///|
/// Normalize a Chinese business date to `YYYY-MM-DD`.
/// Accepted: `2026-12-27`, `2026/12/27`, `2026年12月27日`
/// (month/day may be single digit). Returns None for anything else,
/// including impossible dates such as 2026-02-30 — never guesses.
pub fn normalize_date(raw : String) -> String? {
  let s = trim_field(raw)
  let chars = s.to_array()
  let parts : Array[Int32] = []
  let part_lens : Array[Int32] = []
  let mut start = 0
  let mut i = 0
  let seps : Array[Char] = []
  while i <= chars.length() {
    if i == chars.length() ||
      chars[i] == '-' ||
      chars[i] == '/' ||
      chars[i] == '年' ||
      chars[i] == '月' ||
      chars[i] == '日' {
      match parse_uint(chars, start, i) {
        Some(v) => {
          parts.push(v)
          part_lens.push(i - start)
        }
        None =>
          if !(i == chars.length() &&
            start == i &&
            seps.length() > 0 &&
            seps[seps.length() - 1] == '日') {
            return None
          }
      }
      if i < chars.length() {
        seps.push(chars[i])
      }
      start = i + 1
    }
    i += 1
  }
  if parts.length() != 3 {
    return None
  }
  // Year must be exactly 4 digits; month/day 1-2 digits.
  if part_lens[0] != 4 || part_lens[1] > 2 || part_lens[2] > 2 {
    return None
  }
  let style_ok = (
      seps.length() == 2 &&
      seps[0] == seps[1] &&
      (seps[0] == '-' || seps[0] == '/')
    ) ||
    (
      seps.length() == 3 &&
      seps[0] == '年' &&
      seps[1] == '月' &&
      seps[2] == '日'
    )
  if !style_ok {
    return None
  }
  let y = parts[0]
  let m = parts[1]
  let d = parts[2]
  if y < 1000 || y > 9999 || m < 1 || m > 12 || d < 1 || d > days_in_month(y, m) {
    return None
  }
  Some(y.to_string() + "-" + pad2(m) + "-" + pad2(d))
}

///|
/// Parse a CNY amount into fixed-point integer cents (Int64, no floats).
/// Accepted: optional leading `-`/`+`, optional `￥`/`¥`/`CNY` prefix,
/// thousands separators `,`, at most two decimal digits.
/// Examples: `￥1,299.00` -> 129900, `1299` -> 129900, `-250.5` -> -25050.
/// Returns None for empty/non-numeric/scientific notation/3+ decimals.
pub fn parse_amount_cents(raw : String) -> Int64? {
  let mut s = trim_field(raw)
  if s == "" {
    return None
  }
  let mut neg = false
  if s.has_prefix("-") {
    neg = true
    s = s[1:].to_owned()
  } else if s.has_prefix("+") {
    s = s[1:].to_owned()
  }
  s = trim_field(s)
  if s.has_prefix("￥") || s.has_prefix("¥") {
    s = trim_field(s[1:].to_owned())
  } else if s.has_prefix("CNY") || s.has_prefix("cny") {
    s = trim_field(s[3:].to_owned())
  }
  if s == "" {
    return None
  }
  let chars = s.to_array()
  let int_digits : Array[Char] = []
  let frac_digits : Array[Char] = []
  let mut seen_dot = false
  // Thousands grouping: first group 1-3 digits, every later group
  // exactly 3. `1,23`, `1,2,3.45`, `12,34,567` are invalid amounts,
  // not numbers with commas silently removed.
  let mut seen_comma = false
  let mut group_len = 0
  let mut i = 0
  while i < chars.length() {
    let c = chars[i]
    if is_digit(c) {
      if seen_dot {
        frac_digits.push(c)
      } else {
        int_digits.push(c)
        group_len += 1
      }
    } else if c == ',' && !seen_dot {
      if group_len == 0 || i + 1 >= chars.length() || !is_digit(chars[i + 1]) {
        return None
      }
      if seen_comma {
        if group_len != 3 {
          return None
        }
      } else if group_len > 3 {
        return None
      }
      seen_comma = true
      group_len = 0
    } else if c == '.' && !seen_dot {
      if seen_comma && group_len != 3 {
        return None
      }
      seen_dot = true
    } else {
      return None
    }
    i += 1
  }
  if seen_comma && !seen_dot && group_len != 3 {
    return None
  }
  if int_digits.length() == 0 || frac_digits.length() > 2 {
    return None
  }
  // Cap at 16 yuan digits so cents always fits Int64 without overflow.
  if int_digits.length() > 16 {
    return None
  }
  if seen_dot && frac_digits.length() == 0 {
    return None
  }
  let mut cents : Int64 = 0
  for c in int_digits {
    cents = cents * 10L + digit_value(c).to_int64()
  }
  cents = cents * 100L
  if frac_digits.length() >= 1 {
    cents += digit_value(frac_digits[0]).to_int64() * 10L
  }
  if frac_digits.length() == 2 {
    cents += digit_value(frac_digits[1]).to_int64()
  }
  Some(if neg { -cents } else { cents })
}

///|
/// Format integer cents as a standard two-decimal amount: 129900 -> "1299.00".
pub fn format_amount_cents(cents : Int64) -> String {
  // Split before taking absolute values: -Int64::MIN is not
  // representable, but MIN / 100 and MIN % 100 both are, so the full
  // Int64 range formats correctly.
  let neg = cents < 0L
  let yuan = cents / 100L
  let fen = (cents % 100L).to_int()
  let yuan_abs = if yuan < 0L { -yuan } else { yuan }
  let fen_abs = if fen < 0 { -fen } else { fen }
  (if neg { "-" } else { "" }) + yuan_abs.to_string() + "." + pad2(fen_abs)
}

///|
/// Normalize an amount string to standard two-decimal form, or None.
pub fn normalize_amount(raw : String) -> String? {
  match parse_amount_cents(raw) {
    Some(c) => Some(format_amount_cents(c))
    None => None
  }
}
