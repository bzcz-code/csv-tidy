#!/usr/bin/env bash
# CLI end-to-end tests: happy path, overwrite protection, same-path
# input/output rejection, parse/config errors writing nothing.
# Usage: BIN=_build/native/debug/build/cmd/main/main.exe bash scripts/cli_e2e.sh
# Without BIN, falls back to `moon run cmd/main --`.
set -u
cd "$(dirname "$0")/.." || exit 1

run_cli() {
  if [ -n "${BIN:-}" ]; then
    "$BIN" "$@"
  else
    moon run cmd/main -- "$@"
  fi
}

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
FAIL=0
check() { # check <description> <condition...>
  local desc="$1"; shift
  if "$@"; then echo "ok: $desc"; else echo "FAIL: $desc"; FAIL=1; fi
}

cp testdata/orders.csv "$WORK/orders.csv"
ARGS="--key 订单号 --date 下单日期 --amount 金额"

# 1. Happy path writes the three files.
run_cli "$WORK/orders.csv" $ARGS --out "$WORK/out" >"$WORK/log1" 2>&1
check "happy path exit 0" test $? -eq 0
check "clean.csv written" test -f "$WORK/out/clean.csv"
check "rejected.csv written" test -f "$WORK/out/rejected.csv"
check "report.json written" test -f "$WORK/out/report.json"
check "no temp dir left" test -z "$(ls -A "$WORK/out" | grep csv-tidy-tmp || true)"
SUM1="$(cat "$WORK/out/clean.csv" "$WORK/out/rejected.csv" "$WORK/out/report.json" | cksum)"

# 2. Rerun without --force fails and leaves outputs untouched.
run_cli "$WORK/orders.csv" $ARGS --out "$WORK/out" >"$WORK/log2" 2>&1
check "overwrite without --force rejected" test $? -ne 0
SUM2="$(cat "$WORK/out/clean.csv" "$WORK/out/rejected.csv" "$WORK/out/report.json" | cksum)"
check "outputs untouched after refused overwrite" test "$SUM1" = "$SUM2"

# 3. --force overwrites successfully.
run_cli "$WORK/orders.csv" $ARGS --out "$WORK/out" --force >"$WORK/log3" 2>&1
check "--force overwrite exit 0" test $? -eq 0

# 4. Input file that is also an output path is refused, input intact.
mkdir -p "$WORK/same"
cp testdata/orders.csv "$WORK/same/clean.csv"
BEFORE="$(cksum < "$WORK/same/clean.csv")"
run_cli "$WORK/same/clean.csv" $ARGS --out "$WORK/same" --force >"$WORK/log4" 2>&1
check "input==output refused even with --force" test $? -ne 0
AFTER="$(cksum < "$WORK/same/clean.csv")"
check "input intact after same-path refusal" test "$BEFORE" = "$AFTER"
check "no rejected.csv from refused run" test ! -f "$WORK/same/rejected.csv"

# 5. Same path via ./ spelling is also refused.
run_cli "$WORK/same/./clean.csv" $ARGS --out "$WORK/same" --force >"$WORK/log5" 2>&1
check "input==output via ./ refused" test $? -ne 0

# 6. Unterminated quote aborts and writes nothing.
printf 'id,date,amount\nA1,2026-12-27,"10\nA2,2026-12-27,20\n' > "$WORK/bad.csv"
run_cli "$WORK/bad.csv" --key id --date date --amount amount --out "$WORK/badout" >"$WORK/log6" 2>&1
check "unterminated quote rejected" test $? -ne 0
check "no clean.csv on parse error" test ! -f "$WORK/badout/clean.csv"

# 7. Role overlap (key also date column) aborts and writes nothing.
run_cli "$WORK/orders.csv" --key 订单号 --date 订单号 --amount 金额 --out "$WORK/overlap" >"$WORK/log7" 2>&1
check "key/date role overlap rejected" test $? -ne 0
check "no clean.csv on config error" test ! -f "$WORK/overlap/clean.csv"

# 8. Real fixtures: business output of all three testdata scenarios.
run_cli testdata/orders.csv $ARGS --out "$WORK/fx-orders" >"$WORK/logfx1" 2>&1
check "orders exit 0" test $? -eq 0
check "orders counts 8/2/1/5" grep -q "输入 8 行，干净 2 行，合并 1 行，异常/冲突 5 行" "$WORK/logfx1"
check "orders clean row 000123" grep -Fxq "000123,2026-12-27,1299.00,小明,已付款" "$WORK/fx-orders/clean.csv"
check "orders clean row 000128" grep -Fxq "000128,2026-12-28,66.60,小赵,已付款" "$WORK/fx-orders/clean.csv"
run_cli testdata/finance.csv --key 流水号 --date 交易日期 --amount 金额 --out "$WORK/fx-finance" >"$WORK/logfx2" 2>&1
check "finance exit 0" test $? -eq 0
check "finance counts 8/2/1/5" grep -q "输入 8 行，干净 2 行，合并 1 行，异常/冲突 5 行" "$WORK/logfx2"
check "finance clean TX0001" grep -Fxq "TX0001,2026-12-01,1000.00,货款,62220001" "$WORK/fx-finance/clean.csv"
check "finance clean TX0002 negative" grep -Fxq "TX0002,2026-12-02,-250.50,退款,62220002" "$WORK/fx-finance/clean.csv"
run_cli testdata/migration.csv --key 客户编号 --date 注册日期 --amount 余额 --out "$WORK/fx-migration" >"$WORK/logfx3" 2>&1
check "migration exit 0" test $? -eq 0
check "migration counts 8/3/1/4" grep -q "输入 8 行，干净 3 行，合并 1 行，异常/冲突 4 行" "$WORK/logfx3"
check "migration clean C001" grep -Fxq 'C001,2020-01-05,100.00,珠海,"老客户,已迁移"' "$WORK/fx-migration/clean.csv"
check "migration rejected rows" test "$(wc -l < "$WORK/fx-migration/rejected.csv")" -eq 5

report_counts() {
  grep -Fxq '  "input_rows": 8,' "$1" &&
    grep -Fxq "  \"clean_rows\": $2," "$1" &&
    grep -Fxq '  "merged_rows": 1,' "$1" &&
    grep -Fxq "  \"rejected_rows\": $3," "$1"
}
check "orders report counts" report_counts "$WORK/fx-orders/report.json" 2 5
check "finance report counts" report_counts "$WORK/fx-finance/report.json" 2 5
check "migration report counts" report_counts "$WORK/fx-migration/report.json" 3 4

# 9. A directory named like an output is never moved/deleted, even --force.
mkdir -p "$WORK/dirout/clean.csv"
echo "precious" > "$WORK/dirout/clean.csv/keep.txt"
run_cli "$WORK/orders.csv" $ARGS --out "$WORK/dirout" >"$WORK/log9a" 2>&1
check "directory refused without --force" test $? -eq 1
run_cli "$WORK/orders.csv" $ARGS --out "$WORK/dirout" --force >"$WORK/log9" 2>&1
check "directory output refused with --force" test $? -ne 0
check "directory output intact" test -f "$WORK/dirout/clean.csv/keep.txt"
check "no rejected.csv beside refused directory" test ! -f "$WORK/dirout/rejected.csv"

# 10. A symlink named like an output is refused; target untouched.
mkdir -p "$WORK/linkout"
echo "target-data" > "$WORK/link-target.txt"
ln -s "$WORK/link-target.txt" "$WORK/linkout/report.json" 2>/dev/null || true
if [ -L "$WORK/linkout/report.json" ]; then
  run_cli "$WORK/orders.csv" $ARGS --out "$WORK/linkout" --force >"$WORK/log10" 2>&1
  check "symlink output refused with --force" test $? -ne 0
  check "symlink target intact" grep -q "target-data" "$WORK/link-target.txt"
  check "symlink itself intact" test -L "$WORK/linkout/report.json"
else
  echo "skip: cannot create symlink on this platform"
fi

# Two default writers may not both claim the same destination.
run_cli "$WORK/orders.csv" $ARGS --out "$WORK/shared" >"$WORK/logA" 2>&1 &
pid=$!
run_cli testdata/finance.csv --key 流水号 --out "$WORK/shared" >"$WORK/logB" 2>&1
b=$?
wait "$pid"
a=$?
check "one writer succeeds" test "$((a + b))" -eq 1
if [ "$a" -eq 0 ]; then winner=订单号; else winner=流水号; fi
check "winner owns clean.csv" grep -q "^$winner," "$WORK/shared/clean.csv"

# 11. Demo mode runs.
run_cli >"$WORK/log8" 2>&1
check "demo exit 0" test $? -eq 0
check "demo prints clean.csv" grep -q "clean.csv" "$WORK/log8"

if [ "$FAIL" -ne 0 ]; then
  echo "CLI e2e FAILED"
  for f in "$WORK"/log*; do echo "--- $f"; cat "$f"; done
  exit 1
fi
echo "CLI e2e all passed"
