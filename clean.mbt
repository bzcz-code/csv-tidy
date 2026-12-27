///|
fn contains_int(arr : Array[Int32], v : Int32) -> Bool {
  for x in arr {
    if x == v {
      return true
    }
  }
  false
}

///|
fn fields_equal(a : Array[String], b : Array[String]) -> Bool {
  if a.length() != b.length() {
    return false
  }
  let mut i = 0
  while i < a.length() {
    if a[i] != b[i] {
      return false
    }
    i += 1
  }
  true
}

///|
fn join_ints(arr : Array[Int32], sep : String) -> String {
  let mut out = ""
  let mut i = 0
  while i < arr.length() {
    if i > 0 {
      out += sep
    }
    out += arr[i].to_string()
    i += 1
  }
  out
}

///|
/// Clean a whole CSV document.
///
/// Pipeline: parse -> trim -> normalize date/amount columns -> group by
/// primary key -> merge identical rows / reject conflicting groups and
/// invalid rows. The first row is the header. Data rows are numbered
/// from 1 in the report. Cleaning the clean output again is idempotent.
pub fn clean_csv(input : String, config : CleanConfig) -> CleanResult {
  let rows = parse_csv(input)
  if rows.length() == 0 {
    return {
      header: [],
      clean: [],
      rejected: [],
      report: {
        input_rows: 0,
        clean_rows: 0,
        merged_rows: 0,
        rejected_rows: 0,
        changes: [],
        notes: [],
      },
    }
  }
  let header = rows[0].map(fn(h) { trim_field(h) })
  let changes : Array[Change] = []
  let rejected : Array[RejectedRow] = []
  // Valid normalized rows awaiting grouping: (row number, fields).
  let valid_rows : Array[Int32] = []
  let valid_fields : Array[Array[String]] = []
  let mut r = 1
  while r < rows.length() {
    let raw = rows[r]
    let row_no = r
    if raw.length() != header.length() {
      rejected.push({
        row: row_no,
        fields: raw,
        code: "column_count",
        reason: "列数 " +
        raw.length().to_string() +
        " 与表头 " +
        header.length().to_string() +
        " 不符",
      })
    } else {
      let fields : Array[String] = []
      let mut invalid : String? = None
      let mut invalid_reason = ""
      let mut c = 0
      while c < raw.length() {
        let original = raw[c]
        let trimmed = trim_field(original)
        let mut value = trimmed
        if contains_int(config.date_columns, c) {
          match normalize_date(trimmed) {
            Some(d) => value = d
            None =>
              if invalid is None {
                invalid = Some("invalid_date")
                invalid_reason = "日期无法识别或不存在: " + original
              }
          }
        } else if contains_int(config.amount_columns, c) {
          match normalize_amount(trimmed) {
            Some(a) => value = a
            None =>
              if invalid is None {
                invalid = Some("invalid_amount")
                invalid_reason = "金额无法识别: " + original
              }
          }
        }
        if value != original {
          let rule = if contains_int(config.date_columns, c) {
            "date_normalize"
          } else if contains_int(config.amount_columns, c) {
            "amount_normalize"
          } else {
            "trim"
          }
          changes.push({
            row: row_no,
            column: header[c],
            old_value: original,
            new_value: value,
            rule,
            reason: "规范化为标准格式",
          })
        }
        fields.push(value)
        c += 1
      }
      // Empty primary key cannot be grouped safely.
      if invalid is None &&
        (
          config.key_column < 0 ||
          config.key_column >= fields.length() ||
          fields[config.key_column] == ""
        ) {
        invalid = Some("empty_key")
        invalid_reason = "主键为空"
      }
      match invalid {
        Some(code) =>
          rejected.push({
            row: row_no,
            fields: raw,
            code,
            reason: invalid_reason,
          })
        None => {
          valid_rows.push(row_no)
          valid_fields.push(fields)
        }
      }
    }
    r += 1
  }
  // Group valid rows by primary key, preserving first-seen order.
  let group_keys : Array[String] = []
  let group_members : Array[Array[Int32]] = [] // indexes into valid_*
  let mut vi = 0
  while vi < valid_rows.length() {
    let key = valid_fields[vi][config.key_column]
    let mut gi = -1
    let mut g = 0
    while g < group_keys.length() {
      if group_keys[g] == key {
        gi = g
      }
      g += 1
    }
    if gi < 0 {
      group_keys.push(key)
      group_members.push([vi])
    } else {
      group_members[gi].push(vi)
    }
    vi += 1
  }
  let clean : Array[CleanRow] = []
  let notes : Array[String] = []
  let mut merged = 0
  let mut g = 0
  while g < group_keys.length() {
    let members = group_members[g]
    let first = valid_fields[members[0]]
    let mut all_same = true
    for m in members {
      if !fields_equal(valid_fields[m], first) {
        all_same = false
      }
    }
    if all_same {
      let source_rows = members.map(fn(m) { valid_rows[m] })
      clean.push({ row: source_rows[0], source_rows, fields: first, })
      if members.length() > 1 {
        merged += members.length() - 1
        notes.push(
          "主键 " +
          group_keys[g] +
          ": 第 " +
          join_ints(source_rows, ",") +
          " 行规范化后一致，安全合并",
        )
      }
    } else {
      // Whole-group conflict protection: even identical rows inside a
      // conflicting group (A, A, B) are kept, never pre-deduplicated.
      let diff_cols : Array[String] = []
      let mut c = 0
      while c < header.length() {
        let mut differs = false
        for m in members {
          if valid_fields[m][c] != first[c] {
            differs = true
          }
        }
        if differs {
          diff_cols.push(header[c])
        }
        c += 1
      }
      let mut diff_text = ""
      let mut di = 0
      while di < diff_cols.length() {
        if di > 0 {
          diff_text += ","
        }
        diff_text += diff_cols[di]
        di += 1
      }
      for m in members {
        rejected.push({
          row: valid_rows[m],
          fields: valid_fields[m],
          code: "key_conflict",
          reason: "主键 " +
          group_keys[g] +
          " 存在冲突字段 [" +
          diff_text +
          "]，整组保留待人工确认",
        })
      }
      notes.push(
        "主键 " +
        group_keys[g] +
        ": 冲突字段 [" +
        diff_text +
        "]，整组保留",
      )
    }
    g += 1
  }
  // Keep rejected rows in original row order.
  let mut i = 0
  while i < rejected.length() {
    let mut j = i + 1
    while j < rejected.length() {
      if rejected[j].row < rejected[i].row {
        let tmp = rejected[i]
        rejected[i] = rejected[j]
        rejected[j] = tmp
      }
      j += 1
    }
    i += 1
  }
  let input_rows = rows.length() - 1
  {
    header,
    clean,
    rejected,
    report: {
      input_rows,
      clean_rows: clean.length(),
      merged_rows: merged,
      rejected_rows: rejected.length(),
      changes,
      notes,
    },
  }
}

///|
fn csv_escape(field : String) -> String {
  if field.contains(",") ||
    field.contains("\"") ||
    field.contains("\n") ||
    field.contains("\r") {
    let mut out = "\""
    for c in field.to_array() {
      if c == '"' {
        out += "\"\""
      } else {
        out += String::from_array([c][:])
      }
    }
    out + "\""
  } else {
    field
  }
}

///|
/// Render rows (including header) back to CSV text with LF endings.
pub fn render_csv(rows : Array[Array[String]]) -> String {
  let mut out = ""
  for row in rows {
    let mut i = 0
    while i < row.length() {
      if i > 0 {
        out += ","
      }
      out += csv_escape(row[i])
      i += 1
    }
    out += "\n"
  }
  out
}

///|
/// The clean.csv content for a result.
pub fn clean_csv_text(result : CleanResult) -> String {
  let rows : Array[Array[String]] = [result.header]
  for row in result.clean {
    rows.push(row.fields)
  }
  render_csv(rows)
}

///|
/// The rejected.csv content: original columns plus code/reason/source row.
pub fn rejected_csv_text(result : CleanResult) -> String {
  let header : Array[String] = []
  for h in result.header {
    header.push(h)
  }
  header.push("_code")
  header.push("_reason")
  header.push("_source_row")
  let rows : Array[Array[String]] = [header]
  for row in result.rejected {
    let fields : Array[String] = []
    for f in row.fields {
      fields.push(f)
    }
    fields.push(row.code)
    fields.push(row.reason)
    fields.push(row.row.to_string())
    rows.push(fields)
  }
  render_csv(rows)
}

///|
fn json_escape(s : String) -> String {
  let mut out = ""
  for c in s.to_array() {
    if c == '"' {
      out += "\\\""
    } else if c == '\\' {
      out += "\\\\"
    } else if c == '\n' {
      out += "\\n"
    } else if c == '\r' {
      out += "\\r"
    } else if c == '\t' {
      out += "\\t"
    } else {
      out += String::from_array([c][:])
    }
  }
  out
}

///|
/// The report.json content: statistics, per-cell changes, rejected rows.
pub fn report_json(result : CleanResult) -> String {
  let rep = result.report
  let mut out = "{\n"
  out += "  \"input_rows\": " + rep.input_rows.to_string() + ",\n"
  out += "  \"clean_rows\": " + rep.clean_rows.to_string() + ",\n"
  out += "  \"merged_rows\": " + rep.merged_rows.to_string() + ",\n"
  out += "  \"rejected_rows\": " + rep.rejected_rows.to_string() + ",\n"
  out += "  \"changes\": ["
  let mut i = 0
  while i < rep.changes.length() {
    let ch = rep.changes[i]
    if i > 0 {
      out += ","
    }
    out += "\n    {\"row\": " +
      ch.row.to_string() +
      ", \"column\": \"" +
      json_escape(ch.column) +
      "\", \"old\": \"" +
      json_escape(ch.old_value) +
      "\", \"new\": \"" +
      json_escape(ch.new_value) +
      "\", \"rule\": \"" +
      json_escape(ch.rule) +
      "\", \"reason\": \"" +
      json_escape(ch.reason) +
      "\"}"
    i += 1
  }
  out += if rep.changes.length() > 0 { "\n  ],\n" } else { "],\n" }
  out += "  \"rejected\": ["
  i = 0
  while i < result.rejected.length() {
    let rj = result.rejected[i]
    if i > 0 {
      out += ","
    }
    out += "\n    {\"row\": " +
      rj.row.to_string() +
      ", \"code\": \"" +
      json_escape(rj.code) +
      "\", \"reason\": \"" +
      json_escape(rj.reason) +
      "\"}"
    i += 1
  }
  out += if result.rejected.length() > 0 { "\n  ],\n" } else { "],\n" }
  out += "  \"notes\": ["
  i = 0
  while i < rep.notes.length() {
    if i > 0 {
      out += ","
    }
    out += "\n    \"" + json_escape(rep.notes[i]) + "\""
    i += 1
  }
  out += if rep.notes.length() > 0 { "\n  ]\n" } else { "]\n" }
  out + "}\n"
}
