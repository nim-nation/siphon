## siphon/db — the execution seam.
##
## Db owns a connection (or one per lane in a DbPool). Queries render to a
## Statement first; this module only moves SQL and params to the driver.
## SQLite is the only driver in v0.1; the Driver record is where Postgres
## plugs in without touching the query builder.

import std/result
import siphon/values
import siphon/schema
import siphon/builder
import siphon/sql_render
import siphon/dialect
import siphon/decode

type
  DbConfig* = object
    journalMode*: string
    synchronous*: string
    busyTimeoutMs*: int
    foreignKeys*: bool

  ExecInfo* = object
    changes*: int64
    lastId*: int64

  Driver* = ref object
    handle*: pointer
    close*: proc (h: pointer) {.closure.}
    exec*: proc (h: pointer; sql: string;
                 params: seq[DbValue]): Result[ExecInfo, DbError] {.closure.}
    query*: proc (h: pointer; sql: string;
                  params: seq[DbValue]): Result[seq[Row], DbError] {.closure.}
    beginTx*: proc (h: pointer; depth: int): Result[Done, DbError] {.closure.}
    commitTx*: proc (h: pointer; depth: int): Result[Done, DbError] {.closure.}
    rollbackTx*: proc (h: pointer; depth: int): Result[Done, DbError] {.closure.}

  Db* = ref object
    dialect*: Dialect
    drv: Driver
    depth: int
    closed: bool

  DbPool* = ref object
    path*: string
    conns: seq[Db]

  TableView* = concept
    proc meta(t: Self): Table

  InsertRow* = concept
    proc insertValues(row: Self): seq[(string, DbValue)]

  InsertBuilder* = object
    conn: Db
    q: InsertQuery

  UpdateBuilder* = object
    conn: Db
    q: UpdateQuery

  DeleteBuilder* = object
    conn: Db
    q: DeleteQuery

proc defaultConfig*(): DbConfig =
  DbConfig(journalMode: "WAL", synchronous: "NORMAL",
           busyTimeoutMs: 5000, foreignKeys: true)

proc newDb*(dialect: Dialect; drv: Driver): Db =
  Db(dialect: dialect, drv: drv, depth: 0, closed: false)

proc newPool*(path: string): DbPool =
  DbPool(path: path, conns: @[])

proc addConn*(pool: DbPool; db: Db) =
  pool.conns.add db

proc connCount*(pool: DbPool): int =
  pool.conns.len

proc forLane*(pool: DbPool; lane: int): Db =
  var i = lane
  if i < 0:
    i = 0
  result = pool.conns[i mod pool.conns.len]

proc forCurrentThread*(pool: DbPool): Db =
  ## std/threadpool reports 0 on foreign threads, which is exactly the
  ## root connection. A CLI or test therefore lands on conns[0].
  result = forLane(pool, 0)

proc isClosed*(db: Db): bool =
  db.closed

proc exec*(db: Db; s: Statement): Result[ExecInfo, DbError] =
  if db.closed:
    return err[ExecInfo, DbError](DbError(kind: deClosed, message: "exec"))
  result = db.drv.exec(db.drv.handle, s.sql, s.params)

proc exec*(db: Db; sql: string): Result[ExecInfo, DbError] =
  exec(db, Statement(sql: sql, params: @[]))

proc execAll*(db: Db; stmts: seq[Statement]): Result[Done, DbError] =
  var i = 0
  while i < stmts.len:
    case exec(db, stmts[i])
    of Ok(_): discard
    of Err(e): return err[Done, DbError](e)
    inc i
  result = ok[Done, DbError](Done())

proc queryStatement*(db: Db; s: Statement): Result[seq[Row], DbError] =
  if db.closed:
    return err[seq[Row], DbError](DbError(kind: deClosed, message: "query"))
  result = db.drv.query(db.drv.handle, s.sql, s.params)

proc all*(db: Db; q: SelectQuery): Result[seq[Row], DbError] =
  queryStatement(db, render(q, db.dialect))

proc oneRow*(db: Db; q: SelectQuery): Result[Row, DbError] =
  case all(db, q)
  of Ok(rows):
    if rows.len == 0:
      result = err[Row, DbError](DbError(kind: deNotFound, what: q.table))
    elif rows.len > 1:
      result = err[Row, DbError](DbError(kind: deType, typeColumn: q.table,
        expected: "one row", got: $rows.len & " rows"))
    else:
      result = ok[Row, DbError](rows[0])
  of Err(e):
    result = err[Row, DbError](e)

proc findOne*[T: object](q: SelectQuery; _: typedesc[T];
                         db: Db): Result[T, DbError] =
  ## Decode exactly one row. The query is the subject:
  ## `db.query(users).where(...).findOne(User, db)`.
  ##
  ## Nimony 0.6.4 does not support generic UFCS with explicit brackets, so
  ## the type travels as a typedesc argument instead of `findOne[User](db)`.
  case oneRow(db, q)
  of Ok(r): result = decode[T](r)
  of Err(e): result = err[T, DbError](e)

proc findAll*[T: object](q: SelectQuery; _: typedesc[T];
                         db: Db): Result[seq[T], DbError] =
  ## Decode every matching row. The query is the subject:
  ## `db.query(users).orderBy(...).findAll(User, db)`.
  case all(db, q)
  of Ok(rows): result = decodeAll[T](rows)
  of Err(e): result = err[seq[T], DbError](e)

proc count*(db: Db; q: SelectQuery): Result[int64, DbError] =
  var inner = q
  inner.projection = @[]
  inner.orderBy = @[]
  let s = render(inner, db.dialect)
  let wrapped = Statement(
    sql: "SELECT COUNT(*) AS \"count\" FROM (" & s.sql & ") AS \"_siphon_count\"",
    params: s.params)
  case queryStatement(db, wrapped)
  of Ok(rows):
    if rows.len == 0:
      result = ok[int64, DbError](0)
    else:
      case asType[int64](rows[0].values[0], "count")
      of Ok(n): result = ok[int64, DbError](n)
      of Err(e): result = err[int64, DbError](e)
  of Err(e):
    result = err[int64, DbError](e)

# ------------------------------------------------------------ write paths --

proc insertQuery*(db: Db; q: InsertQuery): Result[int64, DbError] =
  let s = render(q, db.dialect)
  if q.returning.len > 0:
    case queryStatement(db, s)
    of Ok(rows):
      if rows.len == 0:
        result = err[int64, DbError](DbError(kind: deNotFound, what: q.table))
      else:
        case asType[int64](rows[0].values[0], "returning")
        of Ok(n): result = ok[int64, DbError](n)
        of Err(e): result = err[int64, DbError](e)
    of Err(e):
      result = err[int64, DbError](e)
  else:
    case exec(db, s)
    of Ok(info): result = ok[int64, DbError](info.lastId)
    of Err(e): result = err[int64, DbError](e)

proc run*(db: Db; q: UpdateQuery): Result[int64, DbError] =
  case exec(db, render(q, db.dialect))
  of Ok(info): result = ok[int64, DbError](info.changes)
  of Err(e): result = err[int64, DbError](e)

proc run*(db: Db; q: DeleteQuery): Result[int64, DbError] =
  case exec(db, render(q, db.dialect))
  of Ok(info): result = ok[int64, DbError](info.changes)
  of Err(e): result = err[int64, DbError](e)

# --------------------------------------------------------- table-bound API --

proc query*[T: TableView](db: Db; t: T): SelectQuery =
  newQuery(meta(t))

proc insert*[T: TableView](db: Db; t: T): InsertBuilder =
  InsertBuilder(conn: db, q: newInsert(meta(t)))

proc update*[T: TableView](db: Db; t: T): UpdateBuilder =
  UpdateBuilder(conn: db, q: newUpdate(meta(t)))

proc delete*[T: TableView](db: Db; t: T): DeleteBuilder =
  DeleteBuilder(conn: db, q: newDelete(meta(t)))

proc value*[T](b: InsertBuilder; c: Col[T]; v: T): InsertBuilder =
  result = b
  result.q = b.q.value(c, v)

proc value*[T](b: UpdateBuilder; c: Col[T]; v: T): UpdateBuilder =
  result = b
  result.q = b.q.value(c, v)

proc setNull*[T](b: InsertBuilder; c: Col[T]): InsertBuilder =
  result = b
  result.q = b.q.setNull(c)

proc setNull*[T](b: UpdateBuilder; c: Col[T]): UpdateBuilder =
  result = b
  result.q = b.q.setNull(c)

proc returning*[T](b: InsertBuilder; c: Col[T]): InsertBuilder =
  result = b
  result.q = b.q.returning(c)

proc returning*[T](b: UpdateBuilder; c: Col[T]): UpdateBuilder =
  result = b
  result.q = b.q.returning(c)

proc where*(b: UpdateBuilder; c: Cond): UpdateBuilder =
  result = b
  result.q = b.q.where(c)

proc where*(b: DeleteBuilder; c: Cond): DeleteBuilder =
  result = b
  result.q = b.q.where(c)

proc run*(b: UpdateBuilder): Result[int64, DbError] =
  b.conn.run(b.q)

proc run*(b: DeleteBuilder): Result[int64, DbError] =
  b.conn.run(b.q)

proc one*(b: InsertBuilder): Result[int64, DbError] =
  b.conn.insertQuery(b.q)

proc run*(b: InsertBuilder): Result[int64, DbError] =
  b.conn.insertQuery(b.q)

proc insert*[T: InsertRow, U: TableView](db: Db; t: U;
                                        row: T): Result[int64, DbError] =
  var q = newInsert(meta(t))
  q.values = insertValues(row)
  insertQuery(db, q)

# ----------------------------------------------------------- transactions --

proc transaction*[T](db: Db; body: proc (tx: Db): Result[T, DbError] {.closure.}): Result[T, DbError] =
  if db.closed:
    return err[T, DbError](DbError(kind: deClosed, message: "transaction"))
  let depth = db.depth
  case db.drv.beginTx(db.drv.handle, depth)
  of Ok(_): discard
  of Err(e): return err[T, DbError](e)
  db.depth = depth + 1
  let r = body(db)
  db.depth = depth
  case r
  of Ok(v):
    case db.drv.commitTx(db.drv.handle, depth)
    of Ok(_): result = ok[T, DbError](v)
    of Err(e): result = err[T, DbError](e)
  of Err(e):
    discard db.drv.rollbackTx(db.drv.handle, depth)
    result = err[T, DbError](e)

proc close*(db: Db) =
  if not db.closed:
    db.closed = true
    db.drv.close(db.drv.handle)

proc close*(pool: DbPool) =
  var i = 0
  while i < pool.conns.len:
    pool.conns[i].close()
    inc i
