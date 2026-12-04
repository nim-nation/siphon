import std/[syncio, assertions, strutils]
import siphon

{.feature: "assumeSync".}

var checks = 0
proc check(cond: bool; what: string) =
  inc checks
  if not cond:
    raiseAssert("FAIL: " & what)

let nf = failureOf(DbError(kind: deNotFound, what: "user 42"))
check(nf.kind == dfNotFound, "not found kind")
check(nf.detail == "user 42", "not found detail")

let uq = failureOf(DbError(kind: deUnique, tableName: "users",
                           columnName: "email", detail: "duplicate"))
check(uq.kind == dfConflict, "unique is conflict")
check(uq.detail.contains("duplicate"), "unique detail")

let fk = failureOf(DbError(kind: deForeignKey, tableName: "posts",
                           columnName: "user_id", detail: "missing"))
check(fk.kind == dfInvalid, "fk is invalid")
check(fk.field == "user_id", "fk field")

let busy = failureOf(DbError(kind: deBusy, waitedMs: 0))
check(busy.kind == dfUnavailable, "busy is unavailable")
check(busy.retryAfterMs == 1000, "busy retry default")

let internal = failureOf(DbError(kind: deType, typeColumn: "id",
                                 expected: "int64", got: "text"))
check(internal.kind == dfInternal, "type is internal")

let mapped = toFailure(ok[int, DbError](7))
check(mapped.get(0) == 7, "toFailure ok")

let mappedErr = toFailure(err[int, DbError](DbError(kind: deNotFound, what: "x")))
check(mappedErr.isErr, "toFailure err")
case mappedErr
of Err(f): check(f.kind == dfNotFound, "toFailure maps")
of Ok(_): check(false, "toFailure should be err")

echo "ok: " & $checks & " checks"
