import std/[syncio, assertions, strutils]
import siphon

{.feature: "assumeSync".}

schema users:
  model User
  id increments
  email text unique
  name text
  active bool default true

schema posts:
  model Post
  id increments
  user_id bigint references users.id ondelete cascade
  title text

var checks = 0
proc check(cond: bool; what: string) =
  inc checks
  if not cond:
    raiseAssert("FAIL: " & what)

let q = newQuery(users.meta)
  .where(users.active == true)
  .where(users.id >= 10)
  .orderBy(users.id, desc)
  .limit(10)

let s = render(q, sqliteDialect)
check(s.sql == "SELECT * FROM \"users\" WHERE \"users\".\"active\" = ? AND \"users\".\"id\" >= ? ORDER BY \"users\".\"id\" DESC LIMIT 10", "select sql")
check(s.params.len == 2, "select params")

let sPg = render(q, postgresDialect)
check(sPg.sql.contains("$1") and sPg.sql.contains("$2"), "pg placeholders")

let ins = newInsert(users.meta).value(users.email, "a@b").value(users.name, "Ada").returning(users.id)
let si = render(ins, sqliteDialect)
check(si.sql == "INSERT INTO \"users\" (\"email\", \"name\") VALUES (?, ?) RETURNING \"id\"", "insert sql")
check(si.params.len == 2, "insert params")

let up = newUpdate(users.meta).value(users.name, "Ada L").where(users.id == 1)
let su = render(up, sqliteDialect)
check(su.sql == "UPDATE \"users\" SET \"name\" = ? WHERE \"users\".\"id\" = ?", "update sql")

let del = newDelete(users.meta).where(users.id == 1)
let sd = render(del, sqliteDialect)
check(sd.sql == "DELETE FROM \"users\" WHERE \"users\".\"id\" = ?", "delete sql")

let j = newQuery(posts.meta).join(users.meta, posts.userId == users.id)
let sj = render(j, sqliteDialect)
check(sj.sql.contains("JOIN \"users\" ON \"posts\".\"user_id\" = \"users\".\"id\""), "join sql")

let empty = inList(users.id, newSeq[int64]())
let se = render(newQuery(users.meta).where(empty), sqliteDialect)
check(se.sql.contains("0 = 1"), "empty in")

let both = (users.active == true) or (users.id == 1)
let sb = render(newQuery(users.meta).where(both), sqliteDialect)
check(sb.sql.contains(" OR "), "or cond")

echo "ok: " & $checks & " checks"
