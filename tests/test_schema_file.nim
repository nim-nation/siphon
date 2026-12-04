import std/[syncio, assertions, strutils]
import siphon

{.feature: "assumeSync".}

schema "tests/fixtures/schema.siphon"

var checks = 0
proc check(cond: bool; what: string) =
  inc checks
  if not cond:
    raiseAssert("FAIL: " & what)

check(accounts.meta.name == "accounts", "file table")
check(accounts.meta.cols.len == 5, "file columns")
check(accounts.email.name == "email", "file typed col")

let a = Account(id: 1, email: "a@b", name: "Ada", active: true,
                createdAt: "2026-01-01")
check(a.email == "a@b", "file model")

let ddl = createStatements(accounts.meta, postgresDialect)
check(ddl[0].sql.contains("\"id\" BIGSERIAL PRIMARY KEY"), "file pg ddl")

echo "ok: " & $checks & " checks"
