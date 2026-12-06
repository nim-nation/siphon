## siphon/migrate — reviewed, versioned schema changes.
##
## A migration is a value: frozen SQL for the schema, optionally a proc for
## data. The runner records applied versions in _siphon_migrations and never
## applies the same version twice.

import std/result
import std/strutils
import siphon/values
import siphon/schema
import siphon/database
import siphon/schema_ddl
import siphon/dialect
import siphon/decode

const
  HistoryTable = "_siphon_migrations"

type
  Migration* = object
    version*, name*: string
    upSql*, downSql*: seq[Statement]
    upAction*, downAction*: proc (tx: Db): Result[Done, DbError] {.closure.}

  MigrationStatus* = object
    version*, name*: string
    applied*: bool
    batch*: int

  MigrationReport* = object
    applied*: int
    rolledBack*: int

proc emptyAction(tx: Db): Result[Done, DbError] {.closure.} =
  ok[Done, DbError](Done())

proc migration*(version, name: string; upSql, downSql: seq[Statement]): Migration =
  Migration(version: version, name: name, upSql: upSql, downSql: downSql,
            upAction: emptyAction, downAction: emptyAction)

proc migration*(version, name: string): Migration =
  Migration(version: version, name: name, upSql: @[], downSql: @[],
            upAction: emptyAction, downAction: emptyAction)

proc withUp*(m: Migration; f: proc (tx: Db): Result[Done, DbError] {.closure.}): Migration =
  result = m
  result.upAction = f

proc withDown*(m: Migration; f: proc (tx: Db): Result[Done, DbError] {.closure.}): Migration =
  result = m
  result.downAction = f

proc ensureHistory(db: Db): Result[Done, DbError] =
  db.execAll(@[Statement(sql:
    "CREATE TABLE IF NOT EXISTS " & quoteIdent(HistoryTable) & " (" &
    "\"version\" TEXT PRIMARY KEY, " &
    "\"name\" TEXT NOT NULL, " &
    "\"batch\" INTEGER NOT NULL, " &
    "\"applied_at\" TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)",
    params: @[])])

proc appliedBatches*(db: Db): Result[seq[(string, int64)], DbError] =
  case db.queryStatement(Statement(
    sql: "SELECT \"version\", \"batch\" FROM " & quoteIdent(HistoryTable),
    params: @[]))
  of Ok(rows):
    var acc: seq[(string, int64)] = @[]
    var i = 0
    while i < rows.len:
      case asType[string](rows[i].values[0], "version")
      of Ok(v):
        case asType[int64](rows[i].values[1], "batch")
        of Ok(b): acc.add((v, b))
        of Err(e): return err[seq[(string, int64)], DbError](e)
      of Err(e):
        return err[seq[(string, int64)], DbError](e)
      inc i
    result = ok[seq[(string, int64)], DbError](acc)
  of Err(e):
    result = err[seq[(string, int64)], DbError](e)

proc maxBatch(applied: seq[(string, int64)]): int64 =
  result = 0
  var i = 0
  while i < applied.len:
    if applied[i][1] > result:
      result = applied[i][1]
    inc i

proc isApplied(applied: seq[(string, int64)]; version: string): bool =
  var i = 0
  while i < applied.len:
    if applied[i][0] == version:
      return true
    inc i
  result = false

proc batchOf(applied: seq[(string, int64)]; version: string): int64 =
  var i = 0
  while i < applied.len:
    if applied[i][0] == version:
      return applied[i][1]
    inc i
  result = 0

proc sortMigrations(migrations: seq[Migration]): seq[Migration] =
  result = migrations
  var i = 1
  while i < result.len:
    let key = result[i]
    var j = i - 1
    while j >= 0 and result[j].version > key.version:
      result[j + 1] = result[j]
      dec j
    result[j + 1] = key
    inc i

proc runUp(db: Db; m: Migration): Result[Done, DbError] =
  case execAll(db, m.upSql)
  of Ok(_): discard
  of Err(e): return err[Done, DbError](e)
  result = m.upAction(db)

proc runDown(db: Db; m: Migration): Result[Done, DbError] =
  case execAll(db, m.downSql)
  of Ok(_): discard
  of Err(e): return err[Done, DbError](e)
  result = m.downAction(db)

proc migrate*(db: Db; migrations: seq[Migration];
              step = false): Result[MigrationReport, DbError] =
  let sorted = sortMigrations(migrations)
  case ensureHistory(db)
  of Err(e): return err[MigrationReport, DbError](e)
  of Ok(_): discard
  case appliedBatches(db)
  of Err(e): return err[MigrationReport, DbError](e)
  of Ok(applied):
    var batch = maxBatch(applied) + 1
    var report = MigrationReport(applied: 0, rolledBack: 0)
    var i = 0
    while i < sorted.len:
      let m = sorted[i]
      if not isApplied(applied, m.version):
        let body = proc (tx: Db): Result[Done, DbError] {.closure.} =
          case runUp(tx, m)
          of Err(e): return err[Done, DbError](e)
          of Ok(_): discard
          case tx.exec(Statement(sql:
            "INSERT INTO " & quoteIdent(HistoryTable) &
            " (\"version\", \"name\", \"batch\") VALUES (?, ?, ?)",
            params: @[toDb(m.version), toDb(m.name), toDb(batch)]))
          of Ok(_): result = ok[Done, DbError](Done())
          of Err(e): result = err[Done, DbError](e)
        case db.transaction(body)
        of Ok(_):
          inc report.applied
          if step:
            inc batch
        of Err(e):
          return err[MigrationReport, DbError](DbError(
            kind: deMigration, message: m.version & " " & m.name & ": " & $e))
      inc i
    result = ok[MigrationReport, DbError](report)

proc status*(db: Db; migrations: seq[Migration]): Result[seq[MigrationStatus], DbError] =
  let sorted = sortMigrations(migrations)
  case ensureHistory(db)
  of Err(e): return err[seq[MigrationStatus], DbError](e)
  of Ok(_): discard
  case appliedBatches(db)
  of Err(e):
    result = err[seq[MigrationStatus], DbError](e)
  of Ok(applied):
    var acc: seq[MigrationStatus] = @[]
    var i = 0
    while i < sorted.len:
      let m = sorted[i]
      acc.add MigrationStatus(version: m.version, name: m.name,
        applied: isApplied(applied, m.version),
        batch: int(batchOf(applied, m.version)))
      inc i
    result = ok[seq[MigrationStatus], DbError](acc)

proc rollback*(db: Db; migrations: seq[Migration]): Result[MigrationReport, DbError] =
  let sorted = sortMigrations(migrations)
  case ensureHistory(db)
  of Err(e): return err[MigrationReport, DbError](e)
  of Ok(_): discard
  case appliedBatches(db)
  of Err(e):
    result = err[MigrationReport, DbError](e)
  of Ok(applied):
    let last = maxBatch(applied)
    if last == 0:
      return ok[MigrationReport, DbError](MigrationReport(applied: 0, rolledBack: 0))
    var report = MigrationReport(applied: 0, rolledBack: 0)
    var i = sorted.len - 1
    while i >= 0:
      let m = sorted[i]
      if isApplied(applied, m.version) and batchOf(applied, m.version) == last:
        let body = proc (tx: Db): Result[Done, DbError] {.closure.} =
          case runDown(tx, m)
          of Err(e): return err[Done, DbError](e)
          of Ok(_): discard
          case tx.exec(Statement(sql:
            "DELETE FROM " & quoteIdent(HistoryTable) &
            " WHERE \"version\" = ?", params: @[toDb(m.version)]))
          of Ok(_): result = ok[Done, DbError](Done())
          of Err(e): result = err[Done, DbError](e)
        case db.transaction(body)
        of Ok(_): inc report.rolledBack
        of Err(e):
          return err[MigrationReport, DbError](DbError(
            kind: deMigration, message: m.version & " " & m.name & ": " & $e))
      dec i
    result = ok[MigrationReport, DbError](report)

proc fresh*(db: Db; migrations: seq[Migration];
            tables: seq[Table]): Result[MigrationReport, DbError] =
  discard db.exec("PRAGMA foreign_keys=OFF")
  var i = tables.len - 1
  while i >= 0:
    case db.exec(dropStatements(tables[i], db.dialect)[0])
    of Ok(_): discard
    of Err(e):
      discard db.exec("PRAGMA foreign_keys=ON")
      return err[MigrationReport, DbError](e)
    dec i
  discard db.exec("DROP TABLE IF EXISTS " & quoteIdent(HistoryTable))
  discard db.exec("PRAGMA foreign_keys=ON")
  result = migrate(db, migrations)

proc check*(db: Db; tables: seq[Table]): Result[seq[string], DbError] =
  var problems: seq[string] = @[]
  var t = 0
  while t < tables.len:
    let table = tables[t]
    case db.queryStatement(Statement(
      sql: "PRAGMA table_info(" & quoteIdent(table.name) & ")", params: @[]))
    of Ok(rows):
      if rows.len == 0:
        problems.add "missing table: " & table.name
      else:
        var i = 0
        while i < table.cols.len:
          var found = false
          var r = 0
          while r < rows.len:
            case asType[string](rows[r].values[1], "name")
            of Ok(name):
              if normName(name) == normName(table.cols[i].name):
                found = true
            of Err(_): discard
            inc r
          if not found:
            problems.add "missing column: " & table.name & "." & table.cols[i].name
          inc i
        var r = 0
        while r < rows.len:
          case asType[string](rows[r].values[1], "name")
          of Ok(name):
            if columnIndex(table, name) < 0:
              problems.add "extra column: " & table.name & "." & name
          of Err(_): discard
          inc r
        # Composite uniques live in separate CREATE UNIQUE INDEX statements.
        # A table created before the group was declared would otherwise look
        # in sync while missing the constraint.
        if table.uniques.len > 0:
          case db.queryStatement(Statement(
            sql: "PRAGMA index_list(" & quoteIdent(table.name) & ")",
            params: @[]))
          of Err(e):
            return err[seq[string], DbError](e)
          of Ok(indexRows):
            var names: seq[string] = @[]
            var x = 0
            while x < indexRows.len:
              var name = ""
              var isUnique = 0'i64
              case asType[string](indexRows[x].values[1], "name")
              of Ok(v): name = v
              of Err(_): discard
              case asType[int64](indexRows[x].values[2], "unique")
              of Ok(v): isUnique = v
              of Err(_): discard
              if isUnique != 0 and name.len > 0:
                names.add name
              inc x
            var gi = 0
            while gi < table.uniques.len:
              let want = uniqueIndexName(table, table.uniques[gi])
              var found = false
              var ni = 0
              while ni < names.len:
                if names[ni] == want: found = true
                inc ni
              if not found:
                problems.add "missing unique index: " & want
              inc gi
    of Err(e):
      return err[seq[string], DbError](e)
    inc t
  result = ok[seq[string], DbError](problems)
