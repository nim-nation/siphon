## siphon/dialect — the only module that branches on the database engine.
##
## The schema metadata and the query AST are neutral. Placeholders, column
## types, auto-increment columns, boolean defaults and identifier quoting are
## the only things that differ, and they all live here. Adding PostgreSQL
## means adding a Dialect value, not editing the builder or the DDL.

import siphon/values
import siphon/schema

type
  DialectKind* = enum
    dkSqlite, dkPostgres

  Dialect* = object
    kind*: DialectKind
    name*: string

const
  sqliteDialect* = Dialect(kind: dkSqlite, name: "sqlite")
  postgresDialect* = Dialect(kind: dkPostgres, name: "postgres")

proc quoteIdent*(s: string): string =
  ## Identifiers come from the macro, which validates them. Quoting is the
  ## second line of defence: an embedded quote is doubled.
  result = "\""
  for c in s:
    if c == '"': result.add "\"\""
    else: result.add c
  result.add "\""

proc placeholder*(d: Dialect; n: int): string =
  ## n is one-based, as SQL placeholders are.
  if d.kind == dkSqlite:
    "?"
  else:
    "$" & $n

proc columnType*(d: Dialect; kind: ColKind): string =
  case kind
  of ckInt: "INTEGER"
  of ckBigInt: (if d.kind == dkSqlite: "INTEGER" else: "BIGINT")
  of ckText: "TEXT"
  of ckBool: (if d.kind == dkSqlite: "INTEGER" else: "BOOLEAN")
  of ckReal: (if d.kind == dkSqlite: "REAL" else: "DOUBLE PRECISION")
  of ckBlob: (if d.kind == dkSqlite: "BLOB" else: "BYTEA")
  of ckTimestamp: (if d.kind == dkSqlite: "TEXT" else: "TIMESTAMPTZ")
  of ckJson: (if d.kind == dkSqlite: "TEXT" else: "JSONB")
  of ckUuid: (if d.kind == dkSqlite: "TEXT" else: "UUID")

proc autoIncrementColumn*(d: Dialect; name: string): string =
  if d.kind == dkSqlite:
    quoteIdent(name) & " INTEGER PRIMARY KEY AUTOINCREMENT"
  else:
    quoteIdent(name) & " BIGSERIAL PRIMARY KEY"

proc textLiteral(s: string): string =
  result = "'"
  for c in s:
    if c == '\'': result.add "''"
    else: result.add c
  result.add "'"

proc valueLiteral(v: DbValue): string =
  case v.kind
  of dvNull: "NULL"
  of dvInt: $v.i
  of dvReal: $v.f
  of dvText: textLiteral(v.s)
  of dvBlob: "NULL"

proc defaultLiteral*(d: Dialect; c: Column): string =
  if c.defaultSql.len > 0:
    result = c.defaultSql
  elif c.kind == ckBool and d.kind == dkPostgres:
    if c.defaultVal.kind == dvInt and c.defaultVal.i != 0: result = "TRUE"
    else: result = "FALSE"
  else:
    result = valueLiteral(c.defaultVal)
