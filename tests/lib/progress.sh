# Sourced by the tests that need a progress file, after isolation.sh. Every row is written by the real
# log.sh (tests/fixtures/pstack-0.15.51/README.md), so a test never holds a format of its own.
LOG_SH="$TESTS_DIR/fixtures/pstack-0.15.51/log.sh"
# plog <file> <phase> <result> [<decision> <why> <evidence>]: appends one row
plog() { bash "$LOG_SH" "$1" "$2" "${4:-a step}" "${5:-a reason}" "${6:-tests/run}" "$3"; }
# prog <file> [<phase>=<result>...]: a new file with a `start` row, then these rows in order
prog() {
  local f="$1" r
  shift
  rm -f "$f"
  plog "$f" start started
  for r in "$@"; do plog "$f" "${r%%=*}" "${r#*=}"; done
}
