## siphon/decode — Row to plain object.
##
## fieldPairs gives the field names; normName matches camelCase to snake_case.
## The generated model types are ordinary objects, so this is the whole ORM.

import std/result
import std/options
import siphon/values
import siphon/schema

proc columnAt*(r: Row; name: string): int =
  var i = 0
  while i < r.columns.len:
    if normName(r.columns[i]) == normName(name):
      return i
    inc i
  result = -1

proc valueOf*(r: Row; name: string): Result[DbValue, DbError] =
  let i = columnAt(r, name)
  if i < 0:
    result = err[DbValue, DbError](DbError(kind: deNotFound, what: name))
  else:
    result = ok[DbValue, DbError](r.values[i])

proc get*[T](r: Row; c: Col[T]): Result[T, DbError] =
  case valueOf(r, c.name)
  of Ok(v):
    if v.kind == dvNull:
      result = err[T, DbError](DbError(kind: deType, typeColumn: c.name,
        expected: "non-null", got: "NULL"))
    else:
      result = asType[T](v, c.name)
  of Err(e):
    result = err[T, DbError](e)

proc getOpt*[T: HasDefault](r: Row; c: Col[T]): Result[Option[T], DbError] =
  case valueOf(r, c.name)
  of Ok(v):
    if v.kind == dvNull:
      result = ok[Option[T], DbError](none[T]())
    else:
      case asType[T](v, c.name)
      of Ok(x): result = ok[Option[T], DbError](some(x))
      of Err(e): result = err[Option[T], DbError](e)
  of Err(e):
    result = err[Option[T], DbError](e)

proc assign[T](dst: var T; v: DbValue): bool =
  result = false
  when T is int64:
    if v.kind == dvInt:
      dst = T(v.i)
      result = true
  elif T is string:
    if v.kind == dvText:
      dst = T(v.s)
      result = true
    elif v.kind == dvInt:
      dst = T($v.i)
      result = true
  elif T is bool:
    if v.kind == dvInt:
      dst = T(v.i != 0)
      result = true
  elif T is float64:
    if v.kind == dvReal:
      dst = T(v.f)
      result = true
    elif v.kind == dvInt:
      dst = T(float64(v.i))
      result = true
  elif T is seq[byte]:
    if v.kind == dvBlob:
      dst = T(v.b)
      result = true

proc assign[T: HasDefault](dst: var Option[T]; v: DbValue): bool =
  result = false
  if v.kind == dvNull:
    dst = none[T]()
    result = true
  else:
    var inner: T = default(T)
    if assign(inner, v):
      dst = some(inner)
      result = true

proc decode*[T: object](r: Row): Result[T, DbError] =
  result = err[T, DbError](DbError(kind: deType, typeColumn: "decode",
    expected: "object", got: "uninitialized"))
  var obj {.noinit.}: T
  for fname, field in fieldPairs(obj):
    let i = columnAt(r, fname)
    if i < 0:
      return err[T, DbError](DbError(kind: deType, typeColumn: fname,
        expected: "column", got: "missing"))
    if not assign(field, r.values[i]):
      return err[T, DbError](DbError(kind: deType, typeColumn: fname,
        expected: "compatible", got: $r.values[i].kind))
  result = ok[T, DbError](obj)

proc decodeAll*[T: object](rows: seq[Row]): Result[seq[T], DbError] =
  result = err[seq[T], DbError](DbError(kind: deType, typeColumn: "decodeAll",
    expected: "rows", got: "uninitialized"))
  var acc: seq[T] = @[]
  var i = 0
  while i < rows.len:
    case decode[T](rows[i])
    of Ok(v): acc.add v
    of Err(e): return err[seq[T], DbError](e)
    inc i
  result = ok[seq[T], DbError](acc)
