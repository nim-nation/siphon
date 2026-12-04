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
  created_at timestamp default now

var checks = 0
proc check(cond: bool; what: string) =
  inc checks
  if not cond:
    raiseAssert("FAIL: " & what)

check(users.meta.name == "users", "table name")
check(users.meta.cols.len == 6, "column count")
check(users.email.name == "email", "typed col name")
check(users.meta.cols[1].unique, "unique")
check(users.meta.cols[4].nullable, "nullable")
check(users.meta.cols[5].defaultSql == "CURRENT_TIMESTAMP", "default now")

let u = User(id: 1, email: "a@b", name: "Ada", active: true,
             bio: none[string](), createdAt: "2026-01-01")
check(u.email == "a@b", "model field")

let n = NewUser(email: "a@b", name: "Ada")
check(n.email == "a@b", "new user required field")
check(n.active.isNone, "new user default is none")

let ddl = createStatements(users.meta, sqliteDialect)
check(ddl.len == 1, "one statement")
check(ddl[0].sql.contains("\"id\" INTEGER PRIMARY KEY AUTOINCREMENT"), "sqlite id")
check(ddl[0].sql.contains("\"email\" TEXT NOT NULL UNIQUE"), "sqlite email")
check(ddl[0].sql.contains("\"active\" INTEGER NOT NULL DEFAULT 1"), "sqlite bool default")
check(ddl[0].sql.contains("\"created_at\" TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP"), "sqlite now")

schema posts:
  model Post
  id increments
  user_id bigint references users.id ondelete cascade
  title text

check(posts.meta.cols[1].refTable == "users", "reference table")
check(posts.meta.cols[1].onDelete == "CASCADE", "ondelete mapped")
let postDdl = createStatements(posts.meta, sqliteDialect)
check(postDdl[0].sql.contains("REFERENCES \"users\"(\"id\") ON DELETE CASCADE"), "fk ddl")
check(quoteIdent("a\"b") == "\"a\"\"b\"", "quote escaping")

schema settings:
  model Setting
  id increments
  label text default "hello world"

check(settings.meta.cols[1].defaultVal.s == "hello world", "string default with spaces")
let settingsDdl = createStatements(settings.meta, sqliteDialect)
check(settingsDdl[0].sql.contains("DEFAULT 'hello world'"), "string default ddl")
let pg = createStatements(users.meta, postgresDialect)
check(pg[0].sql.contains("\"id\" BIGSERIAL PRIMARY KEY"), "pg id")
check(pg[0].sql.contains("\"active\" BOOLEAN NOT NULL DEFAULT TRUE"), "pg bool")
check(pg[0].sql.contains("\"created_at\" TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP"), "pg now")

echo "ok: " & $checks & " checks"
