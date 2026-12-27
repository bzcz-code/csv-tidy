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

# 8. Demo mode runs.
run_cli >"$WORK/log8" 2>&1
check "demo exit 0" test $? -eq 0
check "demo prints clean.csv" grep -q "clean.csv" "$WORK/log8"

if [ "$FAIL" -ne 0 ]; then
  echo "CLI e2e FAILED"
  for f in "$WORK"/log*; do echo "--- $f"; cat "$f"; done
  exit 1
fi
echo "CLI e2e all passed"
