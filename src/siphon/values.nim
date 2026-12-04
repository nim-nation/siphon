## siphon/values — the dialect-neutral data the kernel moves.
##
## No SQL here: a DbValue is a value, a Row is a value, an error is a value.
## The SQLite driver and the Postgres driver agree on this vocabulary.

import std/result
import std/options

type
  DbValueKind* = enum
    dvNull, dvInt, dvReal, dvText, dvBlob

  DbValue* = object
    case kind*: DbValueKind
    of dvNull: discard
    of dvInt:  i*: int64
    of dvReal: f*: float64
    of dvText: s*: string
    of dvBlob: b*: seq[byte]

  Done* = object
    ## Result[void, E] is not expressible in 0.6.4 (void is not a field).

  Statement* = object
    sql*: string
    params*: seq[DbValue]

  Row* = object
    columns*: seq[string]
    values*: seq[DbValue]

  DbErrorKind* = enum
    deOpen, dePrepare, deBind, deStep, deClosed, deAborted, deMigration,
    deNotFound, deUnique, deForeignKey, deNotNull, deBusy, deType

  DbError* = object
    case kind*: DbErrorKind
    of deOpen, dePrepare, deBind, deStep, deClosed, deAborted, deMigration:
      message*: string
    of deNotFound:
      what*: string
    of deUnique, deForeignKey, deNotNull:
      tableName*, columnName*, detail*: string
    of deBusy:
      waitedMs*: int
    of deType:
      typeColumn*, expected*, got*: string

proc `$`*(e: DbError): string =
  case e.kind
  of deOpen: "cannot open database: " & e.message
  of dePrepare: "cannot prepare statement: " & e.message
  of deBind: "cannot bind parameter: " & e.message
  of deStep: "cannot execute statement: " & e.message
  of deClosed: "database is closed: " & e.message
  of deAborted: "transaction aborted: " & e.message
  of deMigration: "migration failed: " & e.message
  of deNotFound: "not found: " & e.what
  of deUnique: "unique constraint on " & e.tableName & "." & e.columnName & ": " & e.detail
  of deForeignKey: "foreign key on " & e.tableName & "." & e.columnName & ": " & e.detail
  of deNotNull: "not null on " & e.tableName & "." & e.columnName & ": " & e.detail
  of deBusy: "database is busy after " & $e.waitedMs & "ms"
  of deType: "type mismatch on " & e.typeColumn & ": expected " & e.expected & ", got " & e.got

# ------------------------------------------------------------ conversion --

proc toDb*(v: int64): DbValue =
  DbValue(kind: dvInt, i: v)

proc toDb*(v: string): DbValue =
  DbValue(kind: dvText, s: v)

proc toDb*(v: bool): DbValue =
  DbValue(kind: dvInt, i: (if v: 1'i64 else: 0'i64))

proc toDb*(v: float64): DbValue =
  DbValue(kind: dvReal, f: v)

proc toDb*(v: seq[byte]): DbValue =
  DbValue(kind: dvBlob, b: v)

proc nullValue*(): DbValue =
  DbValue(kind: dvNull)

proc isNullValue*(v: DbValue): bool =
  v.kind == dvNull

# --------------------------------------------------------------- typed get --

proc asType*[T](v: DbValue; colName: string): Result[T, DbError] =
  ## Total, type-directed read. The when chain is the only generic
  ## dispatch 0.6.4 handles reliably inside a generic.
  when T is int64:
    if v.kind == dvInt:
      result = ok[T, DbError](v.i)
    else:
      result = err[T, DbError](DbError(kind: deType, typeColumn: colName,
        expected: "int64", got: $v.kind))
  elif T is string:
    if v.kind == dvText:
      result = ok[T, DbError](v.s)
    elif v.kind == dvInt:
      # SQLite is dynamically typed; a TEXT column can hold an integer.
      result = ok[T, DbError]($v.i)
    else:
      result = err[T, DbError](DbError(kind: deType, typeColumn: colName,
        expected: "string", got: $v.kind))
  elif T is bool:
    if v.kind == dvInt:
      result = ok[T, DbError](v.i != 0)
    else:
      result = err[T, DbError](DbError(kind: deType, typeColumn: colName,
        expected: "bool", got: $v.kind))
  elif T is float64:
    if v.kind == dvReal:
      result = ok[T, DbError](v.f)
    elif v.kind == dvInt:
      result = ok[T, DbError](float64(v.i))
    else:
      result = err[T, DbError](DbError(kind: deType, typeColumn: colName,
        expected: "float64", got: $v.kind))
  elif T is seq[byte]:
    if v.kind == dvBlob:
      result = ok[T, DbError](v.b)
    else:
      result = err[T, DbError](DbError(kind: deType, typeColumn: colName,
        expected: "blob", got: $v.kind))
  else:
    result = err[T, DbError](DbError(kind: deType, typeColumn: colName,
      expected: "unsupported", got: $v.kind))

# ---------------------------------------------------------- name matching --

proc normName*(s: string): string =
  ## camelCase and snake_case name the same field. ASCII only: this runs on
  ## rows, not on the query parser.
  result = ""
  for c in s:
    if c != '_' and c != ' ':
      let lower = if c >= 'A' and c <= 'Z': char(ord(c) + 32) else: c
      result.add lower
