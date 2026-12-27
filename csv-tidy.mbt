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
  code : String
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
}

///|
/// Which columns play which role. Column indexes are 0-based.
/// `key_column` is the primary key (string, leading zeros preserved).
#derive(Eq)
pub(all) struct CleanConfig {
  key_column : Int32
  date_columns : Array[Int32]
  amount_columns : Array[Int32]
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
/// Minimal RFC 4180 CSV parser: quoted fields, embedded commas/newlines,
/// doubled-quote escapes, CRLF and a leading BOM. Blank lines are skipped.
/// No third-party dependency (license safety).
pub fn parse_csv(input : String) -> Array[Array[String]] {
  let chars = input.to_array()
  let rows : Array[Array[String]] = []
  let mut row : Array[String] = []
  let mut field : Array[Char] = []
  let mut in_quotes = false
  let mut field_started = false
  let mut i = 0
  if chars.length() > 0 && chars[0] == '\u{FEFF}' {
    i = 1
  }
  while i < chars.length() {
    let c = chars[i]
    if in_quotes {
      if c == '"' {
        if i + 1 < chars.length() && chars[i + 1] == '"' {
          field.push('"')
          i += 2
        } else {
          in_quotes = false
          i += 1
        }
      } else {
        field.push(c)
        i += 1
      }
    } else if c == '"' && !field_started {
      in_quotes = true
      field_started = true
      i += 1
    } else if c == ',' {
      row.push(String::from_array(field[:]))
      field = []
      field_started = false
      i += 1
    } else if c == '\r' || c == '\n' {
      if c == '\r' && i + 1 < chars.length() && chars[i + 1] == '\n' {
        i += 1
      }
      row.push(String::from_array(field[:]))
      field = []
      field_started = false
      if !(row.length() == 1 && row[0] == "") {
        rows.push(row)
      }
      row = []
      i += 1
    } else {
      field.push(c)
      field_started = true
      i += 1
    }
  }
  if field_started || field.length() > 0 || row.length() > 0 {
    row.push(String::from_array(field[:]))
    if !(row.length() == 1 && row[0] == "") {
      rows.push(row)
    }
  }
  rows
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
  if start >= end {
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
        Some(v) => parts.push(v)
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
  let mut i = 0
  while i < chars.length() {
    let c = chars[i]
    if is_digit(c) {
      if seen_dot {
        frac_digits.push(c)
      } else {
        int_digits.push(c)
      }
    } else if c == ',' && !seen_dot {
      if int_digits.length() == 0 ||
        i + 1 >= chars.length() ||
        !is_digit(chars[i + 1]) {
        return None
      }
    } else if c == '.' && !seen_dot {
      seen_dot = true
    } else {
      return None
    }
    i += 1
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
  let neg = cents < 0L
  let abs = if neg { -cents } else { cents }
  let yuan = abs / 100L
  let fen = (abs % 100L).to_int()
  (if neg { "-" } else { "" }) + yuan.to_string() + "." + pad2(fen)
}

///|
/// Normalize an amount string to standard two-decimal form, or None.
pub fn normalize_amount(raw : String) -> String? {
  match parse_amount_cents(raw) {
    Some(c) => Some(format_amount_cents(c))
    None => None
  }
}
