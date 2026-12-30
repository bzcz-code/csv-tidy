///|
/// csv-tidy command line tool.
///
/// No arguments: run the built-in five-row e-commerce order demo.
/// With arguments: clean a CSV file and write clean.csv / rejected.csv /
/// report.json into the output directory.
///
/// Safety: the input file may never be one of the outputs; existing
/// outputs are not overwritten unless --force is given; results are
/// written to a temporary directory first and only published when all
/// three files are complete. Incomplete rollback keeps the backups.
///
/// Usage:
///   moon run cmd/main -- <input.csv> --key <主键列名>
///     [--date <日期列名>]... [--amount <金额列名>]... [--out <输出目录>]
///     [--force] [--no-strict]
fn usage() -> String {
  "用法: csv-tidy <input.csv> --key <主键列名> " +
  "[--date <日期列名>]... [--amount <金额列名>]... [--out <输出目录>] " +
  "[--force] [--no-strict]\n" +
  "无参数运行内置五行订单演示。--date/--amount 可重复指定多列，" +
  "--out 默认当前目录。默认不覆盖已有结果文件，--force 才覆盖；" +
  "输入文件不能与输出文件同路径。--no-strict 关闭严格安全模式" +
  "（默认开启：主键含非法记录时整组进人工复核）。"
}

///|
fn fail_usage(message : String) -> Unit {
  println("错误: " + message)
  println(usage())
  @env.exit(2)
}

///|
fn fail(message : String) -> Unit {
  println("错误: " + message)
  @env.exit(1)
}

///|
fn column_index(header : Array[String], name : String) -> Int32 {
  let mut i = 0
  while i < header.length() {
    if @csv_tidy.trim_field(header[i]) == name {
      return i
    }
    i += 1
  }
  -1
}

///|
/// Lexically normalize a path for comparison: unify separators, resolve
/// `.`/`..` segments, drop trailing slash. Windows drive paths compare
/// case-insensitively.
fn normalize_path(path : String) -> String {
  let mut unified = ""
  for c in path.to_array() {
    unified += if c == '\\' { "/" } else { String::from_array([c][:]) }
  }
  let absolute = unified.has_prefix("/") ||
    (unified.length() >= 3 && unified[1:2] == ":/")
  let parts : Array[String] = []
  for seg in unified.split("/") {
    if seg == "" || seg == "." {
      continue
    } else if seg == ".." {
      if parts.length() > 0 && parts[parts.length() - 1] != ".." {
        parts.pop() |> ignore
      } else if !absolute {
        parts.push(seg.to_owned())
      }
    } else {
      parts.push(seg.to_owned())
    }
  }
  let mut out = if unified.has_prefix("/") { "/" } else { "" }
  let mut i = 0
  while i < parts.length() {
    if i > 0 {
      out += "/"
    }
    out += parts[i]
    i += 1
  }
  if out == "" {
    out = "."
  }
  // Windows paths are case-insensitive.
  if out.length() >= 2 && out[1:2] == ":" {
    out = out.to_lower()
  }
  out
}

///|
/// Canonical form for same-file comparison: realpath when the path
/// exists, otherwise realpath of the parent plus the file name,
/// otherwise lexical normalization against the current directory.
async fn canonical(path : String) -> String {
  let resolved = @fs.realpath(path) catch { _ => "" }
  if resolved != "" {
    return normalize_path(resolved)
  }
  let norm = normalize_path(path)
  let mut slash = -1
  let chars = norm.to_array()
  let mut i = 0
  while i < chars.length() {
    if chars[i] == '/' {
      slash = i
    }
    i += 1
  }
  if slash > 0 {
    let parent = norm[:slash].to_owned()
    let name = norm[slash + 1:].to_owned()
    let parent_real = @fs.realpath(parent) catch { _ => "" }
    if parent_real != "" {
      return normalize_path(parent_real + "/" + name)
    }
  }
  match @env.current_dir() {
    Some(cwd) =>
      if norm.has_prefix("/") || (norm.length() >= 3 && norm[1:2] == ":/") {
        norm
      } else {
        normalize_path(cwd + "/" + norm)
      }
    None => norm
  }
}

///|
/// Classify an output path without following symlinks. Only a regular
/// file may ever be backed up and replaced; directories, symlinks and
/// special files are refused outright (even with --force), so a stray
/// `clean.csv/` directory is not recursively discarded with backups.
async fn output_kind(path : String) -> String {
  let kind = @fs.kind(path, follow_symlink=false) catch {
    @os_error.OsError(NotFound, ..) => return "missing"
    _ => return "unknown"
  }
  match kind {
    Regular => "regular"
    Directory => "directory"
    SymLink => "symlink"
    _ => "special"
  }
}

///|
fn demo() -> Unit {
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
    strict_safe_mode: true,
  }
  let result = @csv_tidy.clean_csv(input, config)
  println("== clean.csv ==")
  println(@csv_tidy.clean_csv_text(result))
  println("== rejected.csv ==")
  println(@csv_tidy.rejected_csv_text(result))
  println("== report.json ==")
  println(@csv_tidy.report_json(result))
}

///|
async fn main {
  let args = @env.args()
  let argv = if args.length() > 0 { args[1:] } else { args[:] }
  if argv.length() == 0 {
    demo()
    return
  }
  if argv.length() == 1 && (argv[0] == "--help" || argv[0] == "-h") {
    println(usage())
    return
  }
  let mut input_path = ""
  let mut key_name = ""
  let mut out_dir = "."
  let mut force = false
  let mut strict = true
  let date_names : Array[String] = []
  let amount_names : Array[String] = []
  let mut i = 0
  while i < argv.length() {
    let arg = argv[i]
    if arg == "--key" || arg == "--date" || arg == "--amount" || arg == "--out" {
      if i + 1 >= argv.length() {
        fail_usage(arg + " 缺少参数值")
      }
      let value = argv[i + 1]
      if arg == "--key" {
        key_name = value
      } else if arg == "--date" {
        date_names.push(value)
      } else if arg == "--amount" {
        amount_names.push(value)
      } else {
        out_dir = value
      }
      i += 2
    } else if arg == "--force" {
      force = true
      i += 1
    } else if arg == "--no-strict" {
      strict = false
      i += 1
    } else if arg.has_prefix("--") {
      fail_usage("未知参数: " + arg)
      i += 1
    } else if input_path == "" {
      input_path = arg
      i += 1
    } else {
      fail_usage("多余的位置参数: " + arg)
      i += 1
    }
  }
  if input_path == "" {
    fail_usage("缺少输入 CSV 路径")
  }
  if key_name == "" {
    fail_usage("缺少 --key 主键列名")
  }
  let content = @fs.read_text(input_path) catch {
    _ => {
      fail("无法读取输入文件: " + input_path)
      ""
    }
  }
  let rows = match @csv_tidy.try_parse_csv(content) {
    Ok(rows) => rows
    Err(message) => {
      fail(message + "（文件: " + input_path + "）")
      []
    }
  }
  if rows.length() == 0 {
    fail("输入文件为空或没有表头: " + input_path)
  }
  let header = rows[0]
  // Duplicate header names would make name-based mapping ambiguous.
  let mut a = 0
  while a < header.length() {
    let mut b = a + 1
    while b < header.length() {
      if @csv_tidy.trim_field(header[a]) == @csv_tidy.trim_field(header[b]) {
        fail(
          "表头存在同名列「" + @csv_tidy.trim_field(header[a]) + "」",
        )
      }
      b += 1
    }
    a += 1
  }
  let key_column = column_index(header, key_name)
  if key_column < 0 {
    fail_usage("主键列不存在: " + key_name)
  }
  let date_columns : Array[Int32] = []
  for name in date_names {
    let idx = column_index(header, name)
    if idx < 0 {
      fail_usage("日期列不存在: " + name)
    }
    date_columns.push(idx)
  }
  let amount_columns : Array[Int32] = []
  for name in amount_names {
    let idx = column_index(header, name)
    if idx < 0 {
      fail_usage("金额列不存在: " + name)
    }
    amount_columns.push(idx)
  }
  let config : @csv_tidy.CleanConfig = {
    key_column,
    date_columns,
    amount_columns,
    strict_safe_mode: strict,
  }
  let result = @csv_tidy.clean_csv(content, config)
  if result.error != "" {
    fail(result.error)
  }
  let out_kind = output_kind(out_dir)
  if out_kind != "missing" && out_kind != "directory" {
    fail("无法确认输出路径为目录（" + out_kind + "）: " + out_dir)
  }
  @fs.mkdir(out_dir, recursive=true, allow_existing=true) catch {
    _ => fail("无法创建输出目录: " + out_dir)
  }
  let sep = if out_dir.has_suffix("/") || out_dir.has_suffix("\\") {
    ""
  } else {
    "/"
  }
  let names = ["clean.csv", "rejected.csv", "report.json"]
  let contents = [
    @csv_tidy.clean_csv_text(result),
    @csv_tidy.rejected_csv_text(result),
    @csv_tidy.report_json(result),
  ]
  let outputs = names.map(fn(name) { out_dir + sep + name })
  // The input file must never be overwritten by an output.
  let input_canon = canonical(input_path)
  for output in outputs {
    if canonical(output) == input_canon {
      fail("输入文件与输出文件同路径，拒绝覆盖: " + output)
    }
  }
  // Type-check every output before touching anything: only regular
  // files may be replaced; directories/symlinks/special files are
  // refused even with --force.
  for output in outputs {
    let kind = output_kind(output)
    if kind != "missing" && kind != "regular" {
      fail(
        "无法确认输出路径为普通文件（" +
        kind +
        "），拒绝覆盖: " +
        output,
      )
    }
    if !force && kind == "regular" {
      fail(
        "输出文件已存在，默认不覆盖（加 --force 才覆盖）: " +
        output,
      )
    }
  }
  // Write all three files into a temp dir inside the output dir first;
  // publish only when every file is complete.
  let tmp_dir = out_dir + sep + ".csv-tidy-tmp-" + @env.now().to_string()
  @fs.mkdir(tmp_dir) catch {
    _ => fail("无法创建临时目录: " + tmp_dir)
  }
  let mut write_ok = true
  let mut k = 0
  while k < names.length() {
    @fs.write_text(tmp_dir + "/" + names[k], contents[k]) catch {
      _ => write_ok = false
    }
    k += 1
  }
  if !write_ok {
    @fs.remove(tmp_dir, recursive=true, allow_missing=true)
    fail("写入临时文件失败，原有文件未改动")
  }
  // Publish with rollback: back up existing outputs first (force mode),
  // restore them if any rename fails.
  let backed_up : Array[Bool] = [false, false, false]
  let published : Array[Bool] = [false, false, false]
  let mut publish_ok = true
  k = 0
  while force && k < names.length() && publish_ok {
    let kind = output_kind(outputs[k])
    if kind == "regular" {
      let backup = tmp_dir + "/backup-" + names[k]
      @fs.rename(outputs[k], backup, replace=false) catch {
        _ => publish_ok = false
      }
      if publish_ok {
        backed_up[k] = true
        // Never recursively discard a directory moved during a type change.
        publish_ok = output_kind(backup) == "regular"
      }
    } else if kind != "missing" {
      publish_ok = false
    }
    k += 1
  }
  k = 0
  while k < names.length() && publish_ok {
    @fs.rename(tmp_dir + "/" + names[k], outputs[k], replace=false) catch {
      _ => publish_ok = false
    }
    if publish_ok {
      published[k] = true
    }
    k += 1
  }
  if !publish_ok {
    // Roll back, but never silently drop a backup: if restoring (or
    // removing a half-published file) fails, keep the temp directory
    // and tell the user exactly where the originals are.
    let mut rollback_ok = true
    k = 0
    while k < names.length() {
      if published[k] {
        @fs.remove(outputs[k], allow_missing=true) catch {
          _ => rollback_ok = false
        }
      }
      if backed_up[k] {
        @fs.rename(tmp_dir + "/backup-" + names[k], outputs[k], replace=false) catch {
          _ => rollback_ok = false
        }
      }
      k += 1
    }
    if rollback_ok {
      @fs.remove(tmp_dir, recursive=true, allow_missing=true) catch {
        _ => ()
      }
      fail("发布结果文件失败，已回滚原有文件")
    } else {
      fail(
        "发布结果文件失败且回滚未完全成功，原有文件备份保留在: " +
        tmp_dir +
        "（backup-* 文件），请手动恢复",
      )
    }
  }
  @fs.remove(tmp_dir, recursive=true, allow_missing=true) catch {
    _ =>
      println(
        "警告: 临时目录清理失败，旧文件备份仍在: " + tmp_dir,
      )
  }
  let rep = result.report
  println(
    "完成: 输入 " +
    rep.input_rows.to_string() +
    " 行，干净 " +
    rep.clean_rows.to_string() +
    " 行，合并 " +
    rep.merged_rows.to_string() +
    " 行，异常/冲突 " +
    rep.rejected_rows.to_string() +
    " 行。输出目录: " +
    out_dir,
  )
}
