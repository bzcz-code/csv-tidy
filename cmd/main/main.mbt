///|
/// csv-tidy command line tool.
///
/// No arguments: run the built-in four-row e-commerce order demo.
/// With arguments: clean a CSV file and write clean.csv / rejected.csv /
/// report.json into the output directory.
///
/// Usage:
///   moon run cmd/main -- <input.csv> --key <主键列名>
///     [--date <日期列名>]... [--amount <金额列名>]... [--out <输出目录>]
fn usage() -> String {
  "用法: csv-tidy <input.csv> --key <主键列名> " +
  "[--date <日期列名>]... [--amount <金额列名>]... [--out <输出目录>]\n" +
  "无参数运行内置四行订单演示。--date/--amount 可重复指定多列，" +
  "--out 默认当前目录。"
}

///|
fn fail_usage(message : String) -> Unit {
  println("错误: " + message)
  println(usage())
  @env.exit(2)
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
  // args[0] is the program name when present.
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
      println("错误: 无法读取输入文件: " + input_path)
      @env.exit(1)
    }
  }
  let rows = @csv_tidy.parse_csv(content)
  if rows.length() == 0 {
    println("错误: 输入文件为空或没有表头: " + input_path)
    @env.exit(1)
  }
  let header = rows[0]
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
    strict_safe_mode: true,
  }
  let result = @csv_tidy.clean_csv(content, config)
  @fs.mkdir(out_dir, recursive=true, allow_existing=true) catch {
    _ => {
      println("错误: 无法创建输出目录: " + out_dir)
      @env.exit(1)
    }
  }
  let sep = if out_dir.has_suffix("/") { "" } else { "/" }
  try {
    @fs.write_text(
      out_dir + sep + "clean.csv",
      @csv_tidy.clean_csv_text(result),
    )
    @fs.write_text(
      out_dir + sep + "rejected.csv",
      @csv_tidy.rejected_csv_text(result),
    )
    @fs.write_text(out_dir + sep + "report.json", @csv_tidy.report_json(result))
  } catch {
    _ => {
      println("错误: 无法写入输出目录: " + out_dir)
      @env.exit(1)
    }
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
