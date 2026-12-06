## siphon/schema_ddl — schema metadata to DDL, per dialect.
##
## The macro owns the Table; this module turns it into CREATE/DROP statements.
## Every engine-specific decision is delegated to siphon/dialect.

import std/strutils
import siphon/values
import siphon/schema
import siphon/dialect

proc createStatements*(t: Table; d: Dialect = sqliteDialect;
                       ifNotExists = false): seq[Statement] =
  result = @[]
  var parts: seq[string] = @[]
  var i = 0
  while i < t.cols.len:
    let c = t.cols[i]
    var line = ""
    if c.autoIncrement:
      line = d.autoIncrementColumn(c.name)
    else:
      line = quoteIdent(c.name) & " " & d.columnType(c.kind)
      if c.primaryKey:
        line.add " PRIMARY KEY"
      if not c.nullable and not c.primaryKey:
        line.add " NOT NULL"
    if c.hasDefault and not c.autoIncrement:
      line.add " DEFAULT " & d.defaultLiteral(c)
    if c.unique:
      line.add " UNIQUE"
    if c.refTable.len > 0:
      line.add " REFERENCES " & quoteIdent(c.refTable) &
               "(" & quoteIdent(c.refColumn) & ")"
      if c.onDelete.len > 0:
        line.add " ON DELETE " & c.onDelete
    parts.add line
    inc i
  var sql = "CREATE TABLE "
  if ifNotExists:
    sql.add "IF NOT EXISTS "
  sql.add quoteIdent(t.name) & " (" & parts.join(", ") & ")"
  result.add Statement(sql: sql, params: @[])
  i = 0
  while i < t.cols.len:
    let c = t.cols[i]
    if c.indexed and not c.unique and not c.primaryKey:
      result.add Statement(
        sql: "CREATE INDEX IF NOT EXISTS " &
             quoteIdent("idx_" & t.name & "_" & c.name) &
             " ON " & quoteIdent(t.name) & " (" & quoteIdent(c.name) & ")",
        params: @[])
    inc i
  i = 0
  while i < t.uniques.len:
    let g = t.uniques[i]
    var cols: seq[string] = @[]
    var k = 0
    while k < g.cols.len:
      cols.add quoteIdent(g.cols[k])
      inc k
    result.add Statement(
      sql: "CREATE UNIQUE INDEX IF NOT EXISTS " &
           quoteIdent(uniqueIndexName(t, g)) &
           " ON " & quoteIdent(t.name) & " (" & cols.join(", ") & ")",
      params: @[])
    inc i

proc dropStatements*(t: Table; d: Dialect = sqliteDialect): seq[Statement] =
  result = @[]
  result.add Statement(sql: "DROP TABLE IF EXISTS " & quoteIdent(t.name),
                       params: @[])
