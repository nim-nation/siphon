## siphon/sqlite — the SQLite driver.
##
## The FFI boundary is the only place that knows sqlite3. Everything above
## it speaks Statement / DbValue / Row.

import std/result
import std/strutils
import siphon/values
import siphon/schema
import siphon/database
import siphon/dialect

when defined(macosx):
  const SqliteLib = "libsqlite3.dylib"
else:
  const SqliteLib = "libsqlite3.so"

const
  SQLITE_OK = 0.cint
  SQLITE_ROW = 100.cint
  SQLITE_DONE = 101.cint
  SQLITE_OPEN_READWRITE = 0x00000002.cint
  SQLITE_OPEN_CREATE = 0x00000004.cint

proc sqlite3_open_v2(filename: cstring; db: ptr nil pointer; flags: cint;
                     vfs: nil cstring): cint {.importc: "sqlite3_open_v2", dynlib: SqliteLib.}
proc sqlite3_close_v2(db: nil pointer): cint {.importc: "sqlite3_close_v2", dynlib: SqliteLib.}
proc sqlite3_errmsg(db: nil pointer): cstring {.importc: "sqlite3_errmsg", dynlib: SqliteLib.}
proc sqlite3_extended_errcode(db: nil pointer): cint {.importc: "sqlite3_extended_errcode", dynlib: SqliteLib.}
proc sqlite3_extended_result_codes(db: nil pointer; onoff: cint): cint {.importc: "sqlite3_extended_result_codes", dynlib: SqliteLib.}
proc sqlite3_busy_timeout(db: nil pointer; ms: cint): cint {.importc: "sqlite3_busy_timeout", dynlib: SqliteLib.}
proc sqlite3_prepare_v2(db: nil pointer; sql: cstring; n: cint;
                        stmt: ptr nil pointer; tail: nil pointer): cint {.importc: "sqlite3_prepare_v2", dynlib: SqliteLib.}
proc sqlite3_bind_int64(st: nil pointer; i: cint; v: int64): cint {.importc: "sqlite3_bind_int64", dynlib: SqliteLib.}
proc sqlite3_bind_double(st: nil pointer; i: cint; v: float64): cint {.importc: "sqlite3_bind_double", dynlib: SqliteLib.}
proc sqlite3_bind_text(st: nil pointer; i: cint; v: cstring; n: cint;
                       d: nil pointer): cint {.importc: "sqlite3_bind_text", dynlib: SqliteLib.}
proc sqlite3_bind_blob(st: nil pointer; i: cint; v: nil pointer; n: cint;
                       d: nil pointer): cint {.importc: "sqlite3_bind_blob", dynlib: SqliteLib.}
proc sqlite3_bind_null(st: nil pointer; i: cint): cint {.importc: "sqlite3_bind_null", dynlib: SqliteLib.}
proc sqlite3_step(st: nil pointer): cint {.importc: "sqlite3_step", dynlib: SqliteLib.}
proc sqlite3_finalize(st: nil pointer): cint {.importc: "sqlite3_finalize", dynlib: SqliteLib.}
proc sqlite3_changes(db: nil pointer): cint {.importc: "sqlite3_changes", dynlib: SqliteLib.}
proc sqlite3_last_insert_rowid(db: nil pointer): int64 {.importc: "sqlite3_last_insert_rowid", dynlib: SqliteLib.}
proc sqlite3_column_count(st: nil pointer): cint {.importc: "sqlite3_column_count", dynlib: SqliteLib.}
proc sqlite3_column_name(st: nil pointer; i: cint): cstring {.importc: "sqlite3_column_name", dynlib: SqliteLib.}
proc sqlite3_column_type(st: nil pointer; i: cint): cint {.importc: "sqlite3_column_type", dynlib: SqliteLib.}
proc sqlite3_column_int64(st: nil pointer; i: cint): int64 {.importc: "sqlite3_column_int64", dynlib: SqliteLib.}
proc sqlite3_column_double(st: nil pointer; i: cint): float64 {.importc: "sqlite3_column_double", dynlib: SqliteLib.}
proc sqlite3_column_text(st: nil pointer; i: cint): nil cstring {.importc: "sqlite3_column_text", dynlib: SqliteLib.}
proc sqlite3_column_blob(st: nil pointer; i: cint): nil pointer {.importc: "sqlite3_column_blob", dynlib: SqliteLib.}
proc sqlite3_column_bytes(st: nil pointer; i: cint): cint {.importc: "sqlite3_column_bytes", dynlib: SqliteLib.}

# ---------------------------------------------------------------- errors --

proc mapError(h: nil pointer; fallback: DbErrorKind): DbError =
  let code = int(sqlite3_extended_errcode(h))
  let msg = $sqlite3_errmsg(h)
  case fallback
  of dePrepare: result = DbError(kind: dePrepare, message: msg)
  of deBind: result = DbError(kind: deBind, message: msg)
  else: result = DbError(kind: deStep, message: msg)
  case code
  of 2067, 1555:
    result = DbError(kind: deUnique, tableName: "", columnName: "", detail: msg)
  of 787:
    result = DbError(kind: deForeignKey, tableName: "", columnName: "", detail: msg)
  of 1299:
    result = DbError(kind: deNotNull, tableName: "", columnName: "", detail: msg)
  of 5, 6:
    result = DbError(kind: deBusy, waitedMs: 0)
  else:
    discard

# ---------------------------------------------------------------- binding --

proc bindAll(st: nil pointer; params: seq[DbValue]): bool =
  var i = 0
  while i < params.len:
    let idx = (i + 1).cint
    let v = params[i]
    var rc = SQLITE_OK
    case v.kind
    of dvNull:
      rc = sqlite3_bind_null(st, idx)
    of dvInt:
      rc = sqlite3_bind_int64(st, idx, v.i)
    of dvReal:
      rc = sqlite3_bind_double(st, idx, v.f)
    of dvText:
      var s = v.s
      rc = sqlite3_bind_text(st, idx, toCString(s), s.len.cint,
                             cast[nil pointer](-1))
    of dvBlob:
      var b = v.b
      if b.len == 0:
        rc = sqlite3_bind_blob(st, idx, nil, 0, cast[nil pointer](-1))
      else:
        rc = sqlite3_bind_blob(st, idx, cast[nil pointer](addr b[0]),
                               b.len.cint, cast[nil pointer](-1))
    if rc != SQLITE_OK:
      return false
    inc i
  result = true

proc readValue(st: nil pointer; i: cint): DbValue =
  case sqlite3_column_type(st, i)
  of 1:
    DbValue(kind: dvInt, i: sqlite3_column_int64(st, i))
  of 2:
    DbValue(kind: dvReal, f: sqlite3_column_double(st, i))
  of 3:
    let p = sqlite3_column_text(st, i)
    if p == nil:
      DbValue(kind: dvText, s: "")
    else:
      DbValue(kind: dvText, s: $p)
  of 4:
    let n = sqlite3_column_bytes(st, i)
    var b: seq[byte] = @[]
    if n > 0:
      let p = sqlite3_column_blob(st, i)
      var k: cint = 0
      while k < n:
        b.add cast[ptr UncheckedArray[byte]](p)[k]
        inc k
    DbValue(kind: dvBlob, b: b)
  else:
    DbValue(kind: dvNull)

# ---------------------------------------------------------------- driver --

proc sqliteClose(h: pointer) =
  discard sqlite3_close_v2(h)

proc sqliteExec(h: pointer; sql: string; params: seq[DbValue]): Result[ExecInfo, DbError] =
  var st: nil pointer = nil
  var s = sql
  if sqlite3_prepare_v2(h, toCString(s), -1, addr st, nil) != SQLITE_OK:
    return err[ExecInfo, DbError](mapError(h, dePrepare))
  if not bindAll(st, params):
    let e = mapError(h, deBind)
    discard sqlite3_finalize(st)
    return err[ExecInfo, DbError](e)
  var rc = sqlite3_step(st)
  while rc == SQLITE_ROW:
    rc = sqlite3_step(st)
  if rc != SQLITE_DONE:
    let e = mapError(h, deStep)
    discard sqlite3_finalize(st)
    return err[ExecInfo, DbError](e)
  discard sqlite3_finalize(st)
  result = ok[ExecInfo, DbError](ExecInfo(
    changes: int64(sqlite3_changes(h)),
    lastId: sqlite3_last_insert_rowid(h)))

proc sqliteQuery(h: pointer; sql: string;
                 params: seq[DbValue]): Result[seq[Row], DbError] =
  var st: nil pointer = nil
  var s = sql
  if sqlite3_prepare_v2(h, toCString(s), -1, addr st, nil) != SQLITE_OK:
    return err[seq[Row], DbError](mapError(h, dePrepare))
  if not bindAll(st, params):
    let e = mapError(h, deBind)
    discard sqlite3_finalize(st)
    return err[seq[Row], DbError](e)
  var rows: seq[Row] = @[]
  var rc = sqlite3_step(st)
  while rc == SQLITE_ROW:
    var row = Row(columns: @[], values: @[])
    let n = sqlite3_column_count(st)
    var i: cint = 0
    while i < n:
      row.columns.add $sqlite3_column_name(st, i)
      row.values.add readValue(st, i)
      inc i
    rows.add row
    rc = sqlite3_step(st)
  if rc != SQLITE_DONE:
    let e = mapError(h, deStep)
    discard sqlite3_finalize(st)
    return err[seq[Row], DbError](e)
  discard sqlite3_finalize(st)
  result = ok[seq[Row], DbError](rows)

proc rawExec(h: pointer; sql: string): Result[Done, DbError] =
  case sqliteExec(h, sql, @[])
  of Ok(_): result = ok[Done, DbError](Done())
  of Err(e): result = err[Done, DbError](e)

proc beginTx(h: pointer; depth: int): Result[Done, DbError] =
  if depth == 0:
    result = rawExec(h, "BEGIN IMMEDIATE")
  else:
    result = rawExec(h, "SAVEPOINT siphon_sp_" & $depth)

proc commitTx(h: pointer; depth: int): Result[Done, DbError] =
  if depth == 0:
    result = rawExec(h, "COMMIT")
  else:
    result = rawExec(h, "RELEASE SAVEPOINT siphon_sp_" & $depth)

proc rollbackTx(h: pointer; depth: int): Result[Done, DbError] =
  if depth == 0:
    result = rawExec(h, "ROLLBACK")
  else:
    case rawExec(h, "ROLLBACK TO SAVEPOINT siphon_sp_" & $depth)
    of Ok(_): result = rawExec(h, "RELEASE SAVEPOINT siphon_sp_" & $depth)
    of Err(e): result = err[Done, DbError](e)

proc makeDriver(h: pointer): Driver =
  Driver(
    handle: h,
    close: proc (hh: pointer) = sqliteClose(hh),
    exec: proc (hh: pointer; sql: string;
                params: seq[DbValue]): Result[ExecInfo, DbError] =
      sqliteExec(hh, sql, params),
    query: proc (hh: pointer; sql: string;
                 params: seq[DbValue]): Result[seq[Row], DbError] =
      sqliteQuery(hh, sql, params),
    beginTx: proc (hh: pointer; depth: int): Result[Done, DbError] =
      beginTx(hh, depth),
    commitTx: proc (hh: pointer; depth: int): Result[Done, DbError] =
      commitTx(hh, depth),
    rollbackTx: proc (hh: pointer; depth: int): Result[Done, DbError] =
      rollbackTx(hh, depth))

# ------------------------------------------------------------------ open --

proc setup(db: Db; cfg: DbConfig): Result[Done, DbError] =
  case db.exec("PRAGMA foreign_keys=" & (if cfg.foreignKeys: "ON" else: "OFF"))
  of Err(e): return err[Done, DbError](e)
  of Ok(_): discard
  case db.exec("PRAGMA journal_mode=" & cfg.journalMode)
  of Err(e): return err[Done, DbError](e)
  of Ok(_): discard
  case db.exec("PRAGMA synchronous=" & cfg.synchronous)
  of Err(e): return err[Done, DbError](e)
  of Ok(_): discard
  result = ok[Done, DbError](Done())

proc openDb*(path: string; cfg = defaultConfig()): Result[Db, DbError] =
  var p = path
  var h: nil pointer = nil
  let flags = 0x6.cint
  if sqlite3_open_v2(toCString(p), addr h, flags, nil) != SQLITE_OK:
    return err[Db, DbError](DbError(kind: deOpen, message: $sqlite3_errmsg(h)))
  if h == nil:
    return err[Db, DbError](DbError(kind: deOpen, message: "null handle"))
  discard sqlite3_extended_result_codes(h, 1)
  discard sqlite3_busy_timeout(h, cint(cfg.busyTimeoutMs))
  let db = newDb(sqliteDialect, makeDriver(cast[pointer](h)))
  case setup(db, cfg)
  of Ok(_):
    result = ok[Db, DbError](db)
  of Err(e):
    db.close()
    result = err[Db, DbError](e)

proc openPool*(path: string; lanes: int;
               cfg = defaultConfig()): Result[DbPool, DbError] =
  var n = lanes
  if n < 1:
    n = 1
  if path == ":memory:" and n > 1:
    n = 1
  var pool = newPool(path)
  var i = 0
  while i < n:
    case openDb(path, cfg)
    of Ok(db):
      pool.addConn(db)
    of Err(e):
      pool.close()
      return err[DbPool, DbError](e)
    inc i
  result = ok[DbPool, DbError](pool)
