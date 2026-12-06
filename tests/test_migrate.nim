import std/[syncio, assertions, strutils]
import siphon

{.feature: "assumeSync".}

schema users:
  model User
  id increments
  email text unique
  name text

schema members:
  model Member
  id increments
  user_id bigint
  role_id bigint
  unique(user_id, role_id)

var checks = 0
proc check(cond: bool; what: string) =
  inc checks
  if not cond:
    raiseAssert("FAIL: " & what)

let m1 = migration("20261201000000", "create_users",
  createStatements(users.meta), dropStatements(users.meta))

let m2 = migration("20261202000000", "seed_admin").withUp(
  proc (tx: Db): Result[Done, DbError] =
    case tx.insert(users).value(users.email, "admin@x").value(users.name, "Admin").run()
    of Ok(_): result = ok[Done, DbError](Done())
    of Err(e): result = err[Done, DbError](e)).withDown(
  proc (tx: Db): Result[Done, DbError] =
    case tx.delete(users).where(users.email == "admin@x").run()
    of Ok(_): result = ok[Done, DbError](Done())
    of Err(e): result = err[Done, DbError](e))

let all = @[m1, m2]

let opened = openDb(":memory:", defaultConfig())
case opened
of Err(e): raiseAssert("open: " & $e)
of Ok(db):
  case status(db, all)
  of Ok(st):
    check(st.len == 2, "status len")
    check(not st[0].applied and not st[1].applied, "pending")
  of Err(e): raiseAssert("status: " & $e)

  case migrate(db, all)
  of Ok(r): check(r.applied == 2, "migrated")
  of Err(e): raiseAssert("migrate: " & $e)

  case db.count(db.query(users))
  of Ok(n): check(n == 1, "data migration ran")
  of Err(e): raiseAssert("count: " & $e)

  case migrate(db, all)
  of Ok(r): check(r.applied == 0, "idempotent")
  of Err(e): raiseAssert("migrate2: " & $e)

  case status(db, all)
  of Ok(st): check(st[0].applied and st[1].applied, "applied")
  of Err(e): raiseAssert("status2: " & $e)

  case check(db, @[users.meta])
  of Ok(problems): check(problems.len == 0, "schema in sync")
  of Err(e): raiseAssert("check: " & $e)

  # Composite unique drift is detected by name.
  case db.execAll(createStatements(members.meta))
  of Ok(_): discard
  of Err(e): raiseAssert("members ddl: " & $e)
  case check(db, @[members.meta])
  of Ok(problems): check(problems.len == 0, "composite unique in sync")
  of Err(e): raiseAssert("members check: " & $e)
  let idxName = uniqueIndexName(members.meta, members.meta.uniques[0])
  case db.exec("DROP INDEX " & quoteIdent(idxName))
  of Ok(_): discard
  of Err(e): raiseAssert("drop index: " & $e)
  case check(db, @[members.meta])
  of Ok(problems):
    check(problems.len == 1, "missing index reported")
    check(problems[0].contains("missing unique index"), "index problem text")
  of Err(e): raiseAssert("members check2: " & $e)
  case db.execAll(createStatements(members.meta, sqliteDialect,
                                   ifNotExists = true))
  of Ok(_): discard
  of Err(e): raiseAssert("members ddl2: " & $e)

  case rollback(db, all)
  of Ok(r): check(r.rolledBack == 2, "rolled back batch")
  of Err(e): raiseAssert("rollback: " & $e)

  case status(db, all)
  of Ok(st): check(not st[0].applied and not st[1].applied, "pending after rollback")
  of Err(e): raiseAssert("status3: " & $e)

  case migrate(db, all)
  of Ok(r): check(r.applied == 2, "reapplied")
  of Err(e): raiseAssert("migrate3: " & $e)

  case fresh(db, all, @[users.meta])
  of Ok(r): check(r.applied == 2, "fresh reapplied")
  of Err(e): raiseAssert("fresh: " & $e)

  case db.count(db.query(users))
  of Ok(n): check(n == 1, "fresh data")
  of Err(e): raiseAssert("count3: " & $e)

  db.close()
echo "ok: " & $checks & " checks"
