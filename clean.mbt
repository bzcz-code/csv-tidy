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
fn join_strings(arr : Array[String], sep : String) -> String {
  let mut out = ""
  let mut i = 0
  while i < arr.length() {
    if i > 0 {
      out += sep
    }
    out += arr[i]
    i += 1
  }
  out
}

///|
fn join_ints(arr : Array[Int32], sep : String) -> String {
  join_strings(arr.map(fn(v) { v.to_string() }), sep)
}

///|
fn empty_report() -> Report {
  {
    input_rows: 0,
    clean_rows: 0,
    merged_rows: 0,
    rejected_rows: 0,
    changes: [],
    notes: [],
  }
}

///|
fn error_result(header : Array[String], message : String) -> CleanResult {
  { header, clean: [], rejected: [], report: empty_report(), error: message, }
}

///|
/// Validate header + column roles. Returns "" when valid, else a message.
/// Roles are mutually exclusive, indexes must be in range, header names
/// must be unique — a misconfiguration aborts cleaning instead of
/// silently skipping columns.
fn validate_config(header : Array[String], config : CleanConfig) -> String {
  let seen : @hashmap.HashMap[String, Int32] = @hashmap.HashMap([])
  let mut i = 0
  while i < header.length() {
    if seen.contains(header[i]) {
      return "配置错误: 表头存在同名列「" +
        header[i] +
        "」，无法按列名区分角色"
    }
    seen.set(header[i], i)
    i += 1
  }
  let n = header.length()
  if config.key_column < 0 || config.key_column >= n {
    return "配置错误: 主键列索引 " +
      config.key_column.to_string() +
      " 越界（表头共 " +
      n.to_string() +
      " 列）"
  }
  for c in config.date_columns {
    if c < 0 || c >= n {
      return "配置错误: 日期列索引 " + c.to_string() + " 越界"
    }
    if c == config.key_column {
      return "配置错误: 主键列不能同时是日期列"
    }
  }
  for c in config.amount_columns {
    if c < 0 || c >= n {
      return "配置错误: 金额列索引 " + c.to_string() + " 越界"
    }
    if c == config.key_column {
      return "配置错误: 主键列不能同时是金额列"
    }
    if contains_int(config.date_columns, c) {
      return "配置错误: 第 " +
        (c + 1).to_string() +
        " 列不能同时是日期列和金额列"
    }
  }
  let mut a = 0
  while a < config.date_columns.length() {
    let mut b = a + 1
    while b < config.date_columns.length() {
      if config.date_columns[a] == config.date_columns[b] {
        return "配置错误: 日期列重复指定索引 " +
          config.date_columns[a].to_string()
      }
      b += 1
    }
    a += 1
  }
  a = 0
  while a < config.amount_columns.length() {
    let mut b = a + 1
    while b < config.amount_columns.length() {
      if config.amount_columns[a] == config.amount_columns[b] {
        return "配置错误: 金额列重复指定索引 " +
          config.amount_columns[a].to_string()
      }
      b += 1
    }
    a += 1
  }
  ""
}

///|
/// Clean a whole CSV document.
///
/// Pipeline: strict parse -> validate config -> trim -> normalize
/// date/amount columns -> group by primary key (HashMap) -> merge
/// identical rows / reject conflicting groups and invalid rows.
/// Parse or config errors abort cleaning and are reported in
/// `CleanResult.error` with no partial output. The first row is the
/// header; data rows are numbered from 1. Cleaning the clean output
/// again is idempotent. In strict safe mode, a key group containing any
/// invalid record goes entirely to manual review.
pub fn clean_csv(input : String, config : CleanConfig) -> CleanResult {
  let rows = match try_parse_csv(input) {
    Ok(rows) => rows
    Err(message) => return error_result([], message)
  }
  if rows.length() == 0 {
    return {
      header: [],
      clean: [],
      rejected: [],
      report: empty_report(),
      error: "",
    }
  }
  let header = rows[0].map(fn(h) { trim_field(h) })
  let config_error = validate_config(header, config)
  if config_error != "" {
    return error_result(header, config_error)
  }
  let changes : Array[Change] = []
  let rejected : Array[RejectedRow] = []
  let valid_rows : Array[Int32] = []
  let valid_fields : Array[Array[String]] = []
  // Keys that have at least one invalid record (strict safe mode).
  let tainted : @hashmap.HashMap[String, Bool] = @hashmap.HashMap([])
  let mut r = 1
  while r < rows.length() {
    let raw = rows[r]
    let row_no = r
    if raw.length() != header.length() {
      // A malformed row still taints its key group in strict safe mode
      // when the key column is present and identifiable; otherwise the
      // valid records of that key would auto-merge around the bad row.
      if config.key_column < raw.length() {
        let key = trim_field(raw[config.key_column])
        if key != "" {
          tainted.set(key, true)
        }
      }
      rejected.push({
        row: row_no,
        fields: raw,
        code: "column_count",
        codes: ["column_count"],
        reason: "列数 " +
        raw.length().to_string() +
        " 与表头 " +
        header.length().to_string() +
        " 不符",
      })
    } else {
      let fields : Array[String] = []
      let codes : Array[String] = []
      let reasons : Array[String] = []
      let mut c = 0
      while c < raw.length() {
        let original = raw[c]
        let trimmed = trim_field(original)
        let mut value = trimmed
        if contains_int(config.date_columns, c) {
          match normalize_date(trimmed) {
            Some(d) => value = d
            None => {
              if !codes.contains("invalid_date") {
                codes.push("invalid_date")
              }
              reasons.push("日期无法识别或不存在: " + original)
            }
          }
        } else if contains_int(config.amount_columns, c) {
          match normalize_amount(trimmed) {
            Some(a) => value = a
            None => {
              if !codes.contains("invalid_amount") {
                codes.push("invalid_amount")
              }
              reasons.push("金额无法识别: " + original)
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
      if fields[config.key_column] == "" {
        codes.push("empty_key")
        reasons.push("主键为空")
      }
      if codes.length() > 0 {
        let key = fields[config.key_column]
        if key != "" {
          tainted.set(key, true)
        }
        rejected.push({
          row: row_no,
          fields: raw,
          code: codes[0],
          codes,
          reason: join_strings(reasons, "；"),
        })
      } else {
        valid_rows.push(row_no)
        valid_fields.push(fields)
      }
    }
    r += 1
  }
  // Group valid rows by primary key via HashMap (O(n)), first-seen order.
  let group_keys : Array[String] = []
  let group_members : Array[Array[Int32]] = []
  let group_index : @hashmap.HashMap[String, Int32] = @hashmap.HashMap([])
  let mut vi = 0
  while vi < valid_rows.length() {
    let key = valid_fields[vi][config.key_column]
    match group_index.get(key) {
      Some(gi) => group_members[gi].push(vi)
      None => {
        group_index.set(key, group_keys.length())
        group_keys.push(key)
        group_members.push([vi])
      }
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
    if config.strict_safe_mode && tainted.contains(group_keys[g]) {
      // Strict safe mode: a key with any invalid record is never
      // auto-merged; valid records join manual review as a whole group.
      for m in members {
        rejected.push({
          row: valid_rows[m],
          fields: valid_fields[m],
          code: "key_has_invalid",
          codes: ["key_has_invalid"],
          reason: "主键 " +
          group_keys[g] +
          " 存在非法记录，严格安全模式下整组进人工复核，不自动合并",
        })
      }
      notes.push(
        "主键 " + group_keys[g] + ": 含非法记录，整组人工复核",
      )
      g += 1
      continue
    }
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
      let diff_text = join_strings(diff_cols, ",")
      for m in members {
        rejected.push({
          row: valid_rows[m],
          fields: valid_fields[m],
          code: "key_conflict",
          codes: ["key_conflict"],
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
  rejected.sort_by(fn(a, b) { a.row - b.row })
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
    error: "",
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
/// A single empty field is rendered as `""` so it survives a round trip
/// instead of looking like a blank line.
pub fn render_csv(rows : Array[Array[String]]) -> String {
  let mut out = ""
  for row in rows {
    if row.length() == 1 && row[0] == "" {
      out += "\"\"\n"
      continue
    }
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
/// The rejected.csv content: original columns plus code/reason/source
/// row. Every row is padded/truncated to the fixed header width so the
/// file stays rectangular; overflow fields are joined with `|` into the
/// last original column instead of being dropped.
pub fn rejected_csv_text(result : CleanResult) -> String {
  let width = result.header.length()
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
    let mut i = 0
    while i < width {
      if i < row.fields.length() {
        if i == width - 1 && row.fields.length() > width {
          let extra : Array[String] = []
          let mut j = i
          while j < row.fields.length() {
            extra.push(row.fields[j])
            j += 1
          }
          fields.push(join_strings(extra, "|"))
        } else {
          fields.push(row.fields[i])
        }
      } else {
        fields.push("")
      }
      i += 1
    }
    fields.push(join_strings(row.codes, "+"))
    fields.push(row.reason)
    fields.push(row.row.to_string())
    rows.push(fields)
  }
  render_csv(rows)
}

///|
fn hex_digit(n : Int32) -> String {
  "0123456789abcdef"[n:n + 1].to_owned()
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
    } else if c == '\u{08}' {
      out += "\\b"
    } else if c == '\u{0C}' {
      out += "\\f"
    } else if c.to_int() < 0x20 {
      // Remaining control characters must be \u00XX in valid JSON.
      out += "\\u00" + hex_digit(c.to_int() / 16) + hex_digit(c.to_int() % 16)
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
      json_escape(join_strings(rj.codes, "+")) +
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
