---
name: Siphon Typed SQL
description: Typed SQL and schema macros for Nimony with siphon: schema, read/insert models, query DSL, migrations and seeders on SQLite.
---

# Siphon Typed SQL

Use siphon when a Nimony service needs a database: one `schema` declaration
generates the read model, the insert model, the typed table handle and the DDL
metadata. Siphon is a leaf and knows nothing about HTTP or stratus.

## Schema

```nim
import std/syncio
import siphon

schema users:
  model User
  id    increments
  email text unique
  name  text
  active bool default true
  bio   text nullable
  created_at timestamp default now
```

A schema can also live in a `.siphon` file (`schema "db/schema.siphon"`) or in
a text block. The path is relative to the directory where `nimony` runs.

Types: `increments`, `int`, `bigint`, `text`, `bool`, `real`, `blob`,
`timestamp`, `json`, `uuid`. Modifiers: `nullable`, `unique`, `index`,
`default <value>`, `references table.column`, `ondelete <action>`.

## Open, create, insert

```nim
let opened = openDb("app.db", defaultConfig())
case opened
of Err(e):
  echo "open: ", $e
of Ok(db):
  discard db.execAll(createStatements(users.meta, sqliteDialect))
  discard db.insert(users, NewUser(email: "ada@example.com", name: "Ada"))
  db.close()
```

`createStatements` is the migration primitive; keep migrations as data and
apply them in order. Seeders are ordinary inserts of the generated `New*`
models.

## Query

```nim
let found = db.query(users)
  .where(users.email == "ada@example.com")
  .findOne(User, db)

case found
of Ok(u): echo u.name
of Err(e): echo $e
```

The query builder is typed from the schema: columns are fields, not strings.
`findOne` returns `Result[User, DbError]`; `execAll` is for statements that do
not return rows. For updates:

```nim
let changed = db.update(users)
  .value(users.name, "Ada L")
  .where(users.id == 1)
  .run()
```

## Errors and limits

Every database operation returns a `Result`; handle `Err` explicitly, do not
discard it in request paths. The current driver is SQLite; PostgreSQL is
planned from the same AST, so do not assume a PG-only feature.

## Pitfalls

- A `nullable` column produces an optional field; do not compare it to a
  non-optional value without handling the absence.
- `default now` and other defaults are applied by the database, not by the
  insert model; read the row back when you need the value.
- `findOne` distinguishes "no row" from a query error; inspect the error.
- The schema is the only source of truth: editing generated models by hand
  drifts from the DDL.