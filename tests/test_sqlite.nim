import std/[syncio, assertions, strutils]
import siphon

{.feature: "assumeSync".}

schema users:
  model User
  id increments
  email text unique
  name text
  active bool default true
  bio text nullable

schema memberships:
  model Membership
  id increments
  user_id bigint
  role_id bigint
  scope text default ""
  unique(user_id, role_id, scope)

var checks = 0
proc check(cond: bool; what: string) =
  inc checks
  if not cond:
    raiseAssert("FAIL: " & what)

let opened = openDb(":memory:")
case opened
of Err(e):
  raiseAssert("open failed: " & $e)
of Ok(db):
  case db.execAll(createStatements(users.meta))
  of Ok(_): discard
  of Err(e): raiseAssert("ddl failed: " & $e)

  case db.execAll(createStatements(memberships.meta))
  of Ok(_): discard
  of Err(e): raiseAssert("membership ddl failed: " & $e)

  let id = db.insert(users, NewUser(email: "a@b", name: "Ada"))
  case id
  of Ok(n): check(n == 1, "insert id")
  of Err(e): raiseAssert("insert failed: " & $e)

  let one = db.query(users).where(users.email == "a@b").findOne(User, db)
  case one
  of Ok(u):
    check(u.id == 1, "decode id")
    check(u.name == "Ada", "decode name")
    check(u.active == true, "default applied")
    check(u.bio.isNone, "nullable decode")
  of Err(e): raiseAssert("select failed: " & $e)

  let dup = db.insert(users, NewUser(email: "a@b", name: "Dup"))
  case dup
  of Ok(_): check(false, "unique must fail")
  of Err(e): check(e.kind == deUnique, "unique mapped")

  let changed = db.update(users).value(users.name, "Ada L").where(users.id == 1).run()
  case changed
  of Ok(n): check(n == 1, "update rows")
  of Err(e): raiseAssert("update failed: " & $e)

  let afterUpdate = db.query(users).where(users.id == 1).findOne(User, db)
  case afterUpdate
  of Ok(u): check(u.name == "Ada L", "update applied")
  of Err(e): raiseAssert("reread failed: " & $e)

  let rolled = db.transaction(proc (tx: Db): Result[Done, DbError] =
    discard tx.insert(users, NewUser(email: "rollback@x", name: "R"))
    err[Done, DbError](DbError(kind: deAborted, message: "forced")))
  case rolled
  of Ok(_): check(false, "transaction must fail")
  of Err(e): check(e.kind == deAborted, "transaction err")

  let total = db.count(db.query(users))
  case total
  of Ok(n): check(n == 1, "rollback removed row")
  of Err(e): raiseAssert("count failed: " & $e)

  let deleted = db.delete(users).where(users.id == 1).run()
  case deleted
  of Ok(n): check(n == 1, "delete rows")
  of Err(e): raiseAssert("delete failed: " & $e)

  let left = db.count(db.query(users))
  case left
  of Ok(n): check(n == 0, "rows left")
  of Err(e): raiseAssert("count2 failed: " & $e)

  let ret = db.insert(users).value(users.email, "ret@x").value(users.name, "Ret").returning(users.id).one()
  case ret
  of Ok(n): check(n == 2, "returning id")
  of Err(e): raiseAssert("returning: " & $e)
  case openPool(":memory:", 4)
  of Ok(pool):
    check(pool.connCount == 1, "memory pool is one connection")
    check(pool.forLane(3).dialect == sqliteDialect, "lane fallback")
    pool.close()
  of Err(e): raiseAssert("pool: " & $e)

  case db.insert(memberships, NewMembership(userId: 1, roleId: 1))
  of Ok(_): discard
  of Err(e): raiseAssert("membership insert: " & $e)

  let dupMember = db.insert(memberships, NewMembership(userId: 1, roleId: 1))
  case dupMember
  of Ok(_): check(false, "composite unique must fail")
  of Err(e): check(e.kind == deUnique, "composite unique mapped")

  let otherScope = db.insert(memberships,
    NewMembership(userId: 1, roleId: 1, scope: some("org:1")))
  case otherScope
  of Ok(_): check(true, "scope differentiates")
  of Err(e): raiseAssert("scoped insert: " & $e)

  db.close()
echo "ok: " & $checks & " checks"
