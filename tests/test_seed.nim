import std/[syncio, assertions]
import siphon

{.feature: "assumeSync".}

schema users:
  model User
  id increments
  email text unique
  name text

var checks = 0
proc check(cond: bool; what: string) =
  inc checks
  if not cond:
    raiseAssert("FAIL: " & what)

let demo = seeder("20261203000000", "demo_users",
  proc (db: Db): Result[Done, DbError] =
    case db.insert(users).value(users.email, "a@b").value(users.name, "Ada").run()
    of Ok(_): result = ok[Done, DbError](Done())
    of Err(e): result = err[Done, DbError](e))

let opened = openDb(":memory:", defaultConfig())
case opened
of Err(e): raiseAssert("open: " & $e)
of Ok(db):
  case db.execAll(createStatements(users.meta))
  of Ok(_): discard
  of Err(e): raiseAssert("ddl: " & $e)
  case runSeeders(db, @[demo])
  of Ok(n): check(n == 1, "one seeder")
  of Err(e): raiseAssert("seed: " & $e)
  case db.count(db.query(users))
  of Ok(n): check(n == 1, "seeded row")
  of Err(e): raiseAssert("count: " & $e)
  db.close()
echo "ok: " & $checks & " checks"
