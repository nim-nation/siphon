## siphon/sql_render — neutral AST to SQL, per dialect.
##
## This is the only place that turns a SelectQuery/InsertQuery/UpdateQuery/
## DeleteQuery into SQL. The builder never names a dialect; this module does,
## and every engine-specific detail comes from siphon/dialect.

import std/strutils
import siphon/values
import siphon/schema
import siphon/builder
import siphon/dialect

proc opText(op: CmpOp): string =
  case op
  of opEq: "="
  of opNe: "<>"
  of opLt: "<"
  of opLe: "<="
  of opGt: ">"
  of opGe: ">="
  of opLike: "LIKE"

proc renderCond(c: Cond; params: var seq[DbValue]; d: Dialect): string =
  case c.kind
  of ckCompare:
    result = quoteIdent(c.cmpTable) & "." & quoteIdent(c.cmpName) & " " &
             opText(c.op) & " "
    if c.rightTable.len > 0:
      result.add quoteIdent(c.rightTable) & "." & quoteIdent(c.rightName)
    else:
      params.add c.value
      result.add d.placeholder(params.len)
  of ckIn:
    if c.inValues.len == 0:
      result = "0 = 1"
    else:
      var parts: seq[string] = @[]
      var i = 0
      while i < c.inValues.len:
        params.add c.inValues[i]
        parts.add d.placeholder(params.len)
        inc i
      result = quoteIdent(c.inTable) & "." & quoteIdent(c.inName) &
               " IN (" & parts.join(", ") & ")"
  of ckNotIn:
    if c.notInValues.len == 0:
      result = "1 = 1"
    else:
      var parts: seq[string] = @[]
      var i = 0
      while i < c.notInValues.len:
        params.add c.notInValues[i]
        parts.add d.placeholder(params.len)
        inc i
      result = quoteIdent(c.notInTable) & "." & quoteIdent(c.notInName) &
               " NOT IN (" & parts.join(", ") & ")"
  of ckNull:
    result = quoteIdent(c.nullTable) & "." & quoteIdent(c.nullName) & " IS NULL"
  of ckNotNull:
    result = quoteIdent(c.notNullTable) & "." & quoteIdent(c.notNullName) &
             " IS NOT NULL"
  of ckAnd:
    var parts: seq[string] = @[]
    var i = 0
    while i < c.andParts.len:
      parts.add renderCond(c.andParts[i], params, d)
      inc i
    result = "(" & parts.join(" AND ") & ")"
  of ckOr:
    var parts: seq[string] = @[]
    var i = 0
    while i < c.orParts.len:
      parts.add renderCond(c.orParts[i], params, d)
      inc i
    result = "(" & parts.join(" OR ") & ")"

proc renderConds(conds: seq[Cond]; params: var seq[DbValue]; d: Dialect): string =
  if conds.len == 0:
    return ""
  var parts: seq[string] = @[]
  var i = 0
  while i < conds.len:
    parts.add renderCond(conds[i], params, d)
    inc i
  result = parts.join(" AND ")

proc render*(q: SelectQuery; d: Dialect = sqliteDialect): Statement =
  result = Statement(sql: "", params: @[])
  var params: seq[DbValue] = @[]
  var sql = "SELECT "
  if q.distinctRows:
    sql.add "DISTINCT "
  if q.projection.len == 0:
    sql.add "*"
  else:
    var i = 0
    while i < q.projection.len:
      if i > 0: sql.add ", "
      sql.add quoteIdent(q.projection[i].table) & "." &
              quoteIdent(q.projection[i].name)
      inc i
  sql.add " FROM " & quoteIdent(q.table)
  var j = 0
  while j < q.joins.len:
    if q.joins[j].kind == jLeft:
      sql.add " LEFT JOIN "
    else:
      sql.add " JOIN "
    sql.add quoteIdent(q.joins[j].table) & " ON " &
            renderCond(q.joins[j].on, params, d)
    inc j
  let whereSql = renderConds(q.conds, params, d)
  if whereSql.len > 0:
    sql.add " WHERE " & whereSql
  if q.orderBy.len > 0:
    sql.add " ORDER BY "
    var k = 0
    while k < q.orderBy.len:
      if k > 0: sql.add ", "
      sql.add quoteIdent(q.orderBy[k].table) & "." &
              quoteIdent(q.orderBy[k].name)
      if q.orderBy[k].dir == desc:
        sql.add " DESC"
      else:
        sql.add " ASC"
      inc k
  if q.limit > 0:
    sql.add " LIMIT " & $q.limit
  if q.offset > 0:
    sql.add " OFFSET " & $q.offset
  result.sql = sql
  result.params = params

proc render*(q: InsertQuery; d: Dialect = sqliteDialect): Statement =
  result = Statement(sql: "", params: @[])
  var names: seq[string] = @[]
  var marks: seq[string] = @[]
  var params: seq[DbValue] = @[]
  var i = 0
  while i < q.values.len:
    names.add quoteIdent(q.values[i][0])
    params.add q.values[i][1]
    marks.add d.placeholder(params.len)
    inc i
  var sql = "INSERT INTO " & quoteIdent(q.table) & " (" & names.join(", ") &
            ") VALUES (" & marks.join(", ") & ")"
  if q.returning.len > 0:
    var cols: seq[string] = @[]
    var j = 0
    while j < q.returning.len:
      cols.add quoteIdent(q.returning[j])
      inc j
    sql.add " RETURNING " & cols.join(", ")
  result.sql = sql
  result.params = params

proc render*(q: UpdateQuery; d: Dialect = sqliteDialect): Statement =
  result = Statement(sql: "", params: @[])
  var sets: seq[string] = @[]
  var params: seq[DbValue] = @[]
  var i = 0
  while i < q.values.len:
    params.add q.values[i][1]
    sets.add quoteIdent(q.values[i][0]) & " = " & d.placeholder(params.len)
    inc i
  var sql = "UPDATE " & quoteIdent(q.table) & " SET " & sets.join(", ")
  let whereSql = renderConds(q.conds, params, d)
  if whereSql.len > 0:
    sql.add " WHERE " & whereSql
  if q.returning.len > 0:
    var cols: seq[string] = @[]
    var j = 0
    while j < q.returning.len:
      cols.add quoteIdent(q.returning[j])
      inc j
    sql.add " RETURNING " & cols.join(", ")
  result.sql = sql
  result.params = params

proc render*(q: DeleteQuery; d: Dialect = sqliteDialect): Statement =
  result = Statement(sql: "", params: @[])
  var params: seq[DbValue] = @[]
  var sql = "DELETE FROM " & quoteIdent(q.table)
  let whereSql = renderConds(q.conds, params, d)
  if whereSql.len > 0:
    sql.add " WHERE " & whereSql
  result.sql = sql
  result.params = params
