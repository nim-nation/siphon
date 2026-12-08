#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"

# Leaf invariant: siphon never depends on vessel or stratus. Glue lives
# above it.
if grep -RE "vessel|stratus" src >/dev/null 2>&1; then
  echo "FAIL: siphon/src must not mention vessel or stratus"
  exit 1
fi

# Dialect invariant: only siphon/dialect.nim may branch on the engine.
if grep -n 'dkSqlite\|dkPostgres' src/siphon/builder.nim src/siphon/schema.nim \
     src/siphon/sql_render.nim src/siphon/schema_ddl.nim >/dev/null 2>&1; then
  echo "FAIL: dialect branching leaked out of siphon/dialect.nim"
  exit 1
fi

# DDL lives in schema_ddl, never in the builder or the macro.
if grep -n 'CREATE TABLE' src/siphon/builder.nim src/siphon/schema.nim \
     >/dev/null 2>&1; then
  echo "FAIL: DDL leaked into builder/schema"
  exit 1
fi

# Tests live in run-tests.sh, a separate CI job (test stage).
