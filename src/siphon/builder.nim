## siphon/builder — queries are values.
##
## A query renders to a Statement (SQL + bound params). Rendering is pure, so
## the whole builder is testable without a database and every dialect gets a
## golden test before its driver exists.

import std/strutils
import siphon/values
import siphon/schema

type
  Direction* = enum
    asc, desc

  CmpOp* = enum
    opEq, opNe, opLt, opLe, opGt, opGe, opLike

  CondKind* = enum
    ckCompare, ckIn, ckNotIn, ckNull, ckNotNull, ckAnd, ckOr

  Cond* = object
    case kind*: CondKind
    of ckCompare:
      cmpTable*, cmpName*: string
      rightTable*, rightName*: string
      op*: CmpOp
      value*: DbValue
    of ckIn:
      inTable*, inName*: string
      inValues*: seq[DbValue]
    of ckNotIn:
      notInTable*, notInName*: string
      notInValues*: seq[DbValue]
    of ckNull:
      nullTable*, nullName*: string
    of ckNotNull:
      notNullTable*, notNullName*: string
    of ckAnd:
      andParts*: seq[Cond]
    of ckOr:
      orParts*: seq[Cond]

  Projection* = object
    table*, name*: string

  Order* = object
    table*, name*: string
    dir*: Direction

  JoinKind* = enum
    jInner, jLeft

  Join* = object
    kind*: JoinKind
    table*: string
    on*: Cond

  SelectQuery* = object
    table*: string
    projection*: seq[Projection]
    conds*: seq[Cond]
    joins*: seq[Join]
    orderBy*: seq[Order]
    limit*, offset*: int
    distinctRows*: bool

  InsertQuery* = object
    table*: string
    values*: seq[(string, DbValue)]
    returning*: seq[string]

  UpdateQuery* = object
    table*: string
    values*: seq[(string, DbValue)]
    conds*: seq[Cond]
    returning*: seq[string]

  DeleteQuery* = object
    table*: string
    conds*: seq[Cond]

# --------------------------------------------------------------- helpers --

proc dbValueOf*[T](v: T): DbValue =
  when T is int64:
    toDb(int64(v))
  elif T is string:
    toDb(string(v))
  elif T is bool:
    toDb(bool(v))
  elif T is float64:
    toDb(float64(v))
  else:
    nullValue()

proc refOf[T](c: Col[T]): Projection =
  Projection(table: c.table, name: c.name)

proc p*[T](c: Col[T]): Projection =
  refOf(c)

# ------------------------------------------------------------ conditions --

proc cmpCond[T](c: Col[T]; op: CmpOp; v: T): Cond =
  var dv = nullValue()
  when T is int64:
    dv = toDb(int64(v))
  elif T is string:
    dv = toDb(string(v))
  elif T is bool:
    dv = toDb(bool(v))
  elif T is float64:
    dv = toDb(float64(v))
  result = Cond(kind: ckCompare, cmpTable: c.table, cmpName: c.name,
                op: op, value: dv)

proc colCond[T](a, b: Col[T]; op: CmpOp): Cond =
  result = Cond(kind: ckCompare, cmpTable: a.table, cmpName: a.name,
                rightTable: b.table, rightName: b.name, op: op,
                value: nullValue())

proc `==`*[T](c: Col[T]; v: T): Cond = cmpCond(c, opEq, v)
proc `!=`*[T](c: Col[T]; v: T): Cond = cmpCond(c, opNe, v)
proc `<`*[T](c: Col[T]; v: T): Cond = cmpCond(c, opLt, v)
proc `<=`*[T](c: Col[T]; v: T): Cond = cmpCond(c, opLe, v)
proc `>`*[T](c: Col[T]; v: T): Cond = cmpCond(c, opGt, v)
proc `>=`*[T](c: Col[T]; v: T): Cond = cmpCond(c, opGe, v)
# Nimony canonicalises a >= b into b <= a (and a > b into b < a), so the
# reversed forms must exist. They still render as the original comparison.
proc `<`*[T](v: T; c: Col[T]): Cond = cmpCond(c, opGt, v)
proc `<=`*[T](v: T; c: Col[T]): Cond = cmpCond(c, opGe, v)
proc `>`*[T](v: T; c: Col[T]): Cond = cmpCond(c, opLt, v)
proc `>=`*[T](v: T; c: Col[T]): Cond = cmpCond(c, opLe, v)

proc `==`*[T](a, b: Col[T]): Cond = colCond(a, b, opEq)

proc like*[T](c: Col[T]; pattern: string): Cond =
  Cond(kind: ckCompare, cmpTable: c.table, cmpName: c.name,
       op: opLike, value: toDb(pattern))

proc inList*[T](c: Col[T]; vals: seq[T]): Cond =
  var dbv: seq[DbValue] = @[]
  var i = 0
  while i < vals.len:
    when T is int64:
      dbv.add toDb(int64(vals[i]))
    elif T is string:
      dbv.add toDb(string(vals[i]))
    elif T is bool:
      dbv.add toDb(bool(vals[i]))
    elif T is float64:
      dbv.add toDb(float64(vals[i]))
    inc i
  Cond(kind: ckIn, inTable: c.table, inName: c.name, inValues: dbv)

proc notInList*[T](c: Col[T]; vals: seq[T]): Cond =
  var dbv: seq[DbValue] = @[]
  var i = 0
  while i < vals.len:
    when T is int64:
      dbv.add toDb(int64(vals[i]))
    elif T is string:
      dbv.add toDb(string(vals[i]))
    elif T is bool:
      dbv.add toDb(bool(vals[i]))
    elif T is float64:
      dbv.add toDb(float64(vals[i]))
    inc i
  Cond(kind: ckNotIn, notInTable: c.table, notInName: c.name,
       notInValues: dbv)

proc isNull*[T](c: Col[T]): Cond =
  Cond(kind: ckNull, nullTable: c.table, nullName: c.name)

proc isNotNull*[T](c: Col[T]): Cond =
  Cond(kind: ckNotNull, notNullTable: c.table, notNullName: c.name)

proc `and`*(a, b: Cond): Cond =
  Cond(kind: ckAnd, andParts: @[a, b])

proc `or`*(a, b: Cond): Cond =
  Cond(kind: ckOr, orParts: @[a, b])

# --------------------------------------------------------------- render --

# -------------------------------------------------------------- builder --

proc newQuery*(t: Table): SelectQuery =
  SelectQuery(table: t.name, projection: @[], conds: @[], joins: @[],
              orderBy: @[], limit: 0, offset: 0, distinctRows: false)

proc select*(q: SelectQuery; cols: varargs[Projection]): SelectQuery =
  result = q
  for c in cols:
    result.projection.add c

proc select*[T](q: SelectQuery; c: Col[T]): SelectQuery =
  result = q
  result.projection.add refOf(c)

proc selectCol*[T](c: Col[T]): Projection =
  refOf(c)

proc where*(q: SelectQuery; c: Cond): SelectQuery =
  result = q
  result.conds.add c

proc orWhere*(q: SelectQuery; c: Cond): SelectQuery =
  result = q
  if result.conds.len == 0:
    result.conds.add c
  else:
    let last = result.conds[result.conds.len - 1]
    result.conds[result.conds.len - 1] = (last or c)

proc join*(q: SelectQuery; t: Table; on: Cond; kind = jInner): SelectQuery =
  result = q
  result.joins.add Join(kind: kind, table: t.name, on: on)

proc leftJoin*(q: SelectQuery; t: Table; on: Cond): SelectQuery =
  join(q, t, on, jLeft)

proc orderBy*(q: SelectQuery; c: Projection; dir = asc): SelectQuery =
  result = q
  result.orderBy.add Order(table: c.table, name: c.name, dir: dir)

proc orderBy*[T](q: SelectQuery; c: Col[T]; dir = asc): SelectQuery =
  orderBy(q, refOf(c), dir)

proc limit*(q: SelectQuery; n: int): SelectQuery =
  result = q
  result.limit = n

proc offset*(q: SelectQuery; n: int): SelectQuery =
  result = q
  result.offset = n

proc distinctOn*(q: SelectQuery): SelectQuery =
  result = q
  result.distinctRows = true

# --------------------------------------------------------------- render --

proc newInsert*(t: Table): InsertQuery =
  InsertQuery(table: t.name, values: @[], returning: @[])

proc value*(q: InsertQuery; c: Projection; v: DbValue): InsertQuery =
  result = q
  result.values.add((c.name, v))

proc value*[T](q: InsertQuery; c: Col[T]; v: T): InsertQuery =
  result = q
  var dv = nullValue()
  when T is int64:
    dv = toDb(int64(v))
  elif T is string:
    dv = toDb(string(v))
  elif T is bool:
    dv = toDb(bool(v))
  elif T is float64:
    dv = toDb(float64(v))
  result.values.add((c.name, dv))

proc setNull*[T](q: InsertQuery; c: Col[T]): InsertQuery =
  result = q
  result.values.add((c.name, nullValue()))

proc returning*(q: InsertQuery; cols: varargs[Projection]): InsertQuery =
  result = q
  for c in cols:
    result.returning.add c.name

proc returning*[T](q: InsertQuery; c: Col[T]): InsertQuery =
  returning(q, refOf(c))

proc newUpdate*(t: Table): UpdateQuery =
  UpdateQuery(table: t.name, values: @[], conds: @[], returning: @[])

proc value*[T](q: UpdateQuery; c: Col[T]; v: T): UpdateQuery =
  result = q
  var dv = nullValue()
  when T is int64:
    dv = toDb(int64(v))
  elif T is string:
    dv = toDb(string(v))
  elif T is bool:
    dv = toDb(bool(v))
  elif T is float64:
    dv = toDb(float64(v))
  result.values.add((c.name, dv))

proc setNull*[T](q: UpdateQuery; c: Col[T]): UpdateQuery =
  result = q
  result.values.add((c.name, nullValue()))

proc where*(q: UpdateQuery; c: Cond): UpdateQuery =
  result = q
  result.conds.add c

proc returning*(q: UpdateQuery; cols: varargs[Projection]): UpdateQuery =
  result = q
  for c in cols:
    result.returning.add c.name

proc returning*[T](q: UpdateQuery; c: Col[T]): UpdateQuery =
  returning(q, refOf(c))

proc newDelete*(t: Table): DeleteQuery =
  DeleteQuery(table: t.name, conds: @[])

proc where*(q: DeleteQuery; c: Cond): DeleteQuery =
  result = q
  result.conds.add c

