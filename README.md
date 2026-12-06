# siphon

SQL tipado para **Nimony 0.6.5**. Una sola fuente de verdad para el schema,
queries como valores, migraciones y seeders como datos.

Siphon es una hoja: no conoce `stratus` ni `vessel`, y no sabe nada de HTTP.

Estado: **v0.1** con SQLite. PostgreSQL está planificado desde el AST; el
driver es la única pieza que falta.

## Quick start

```nim
import std/syncio
import siphon

{.feature: "assumeSync".}

schema users:
  model User
  id         increments
  email      text unique
  name       text
  active     bool default true
  bio        text nullable
  created_at timestamp default now

let opened = openDb("app.db", defaultConfig())
case opened
of Err(e):
  echo "open: ", $e
of Ok(db):
  discard db.execAll(createStatements(users.meta, sqliteDialect))
  discard db.insert(users, NewUser(email: "ada@example.com", name: "Ada"))

  let found = db.query(users).where(users.email == "ada@example.com").findOne(User, db)
  case found
  of Ok(u): echo u.name
  of Err(e): echo $e

  let changed = db.update(users).value(users.name, "Ada L").where(users.id == 1).run()
  case changed
  of Ok(n): echo "updated ", n
  of Err(e): echo $e
  db.close()
```

## El schema es una sola cosa

La macro `schema` genera el modelo de lectura, el modelo de inserción, el
handle tipado de la tabla y la metadata que renderiza el DDL. No hay un segundo
schema que mantener.

Tres formas de declararlo:

```nim
# 1. Bloque
schema users:
  model User
  id    increments
  email text unique

# 2. Archivo con extensión propia
schema "db/schema.siphon"

# 3. Texto (fallback)
schema """
model User -> users
  id    increments
  email text unique
"""
```

Tipos: `increments`, `int`, `bigint`, `text`, `bool`, `real`,
`blob`, `timestamp`, `json`, `uuid`.

La ruta del archivo `.siphon` es relativa al directorio desde donde corre `nimony`.

Modificadores: `nullable`, `unique`, `index`, `default <valor>`,
`references tabla.columna`, `ondelete <accion>`.

`unique(...)` es una línea de tabla reservada; no uses `unique` como nombre
de columna. Un unique compuesto se declara así:

```nim
schema user_roles:
  model UserRole
  id      increments
  user_id bigint references users.id ondelete cascade
  role_id bigint references users.id ondelete cascade
  scope   text default ""
  unique(user_id, role_id, scope)
```

Genera un `CREATE UNIQUE INDEX IF NOT EXISTS` separado (nombre
`uq_<tabla>_<columnas>`), igual en SQLite y PostgreSQL. El macro valida que
las columnas existan, que no se repitan y que el grupo no esté declarado dos
veces. En SQLite un `NULL` no colisiona con otro `NULL`: para un scope
opcional usá `default ""`, no `nullable`.

El nombre se genera de forma determinística. El macro todavía no expone un
nombre explícito; un schema programático puede pasarlo con
`addUnique(users.meta, @["a", "b"], name = "uq_x")`, respetando el límite de
63 bytes de PostgreSQL. Agregar la sintaxis
`unique(...) as nombre` es aditivo y no cambia el DDL.

`migrate.check` es SQLite-only hoy (usa `PRAGMA`), igual que el resto
del chequeo de drift. `migrate`/`check` también detecta un índice compuesto
faltante: si la tabla
se creó antes de declarar el grupo, `check(db, tables)` reporta
`missing unique index: ...`. `createStatements(..., ifNotExists = true)`
recrea solo el índice aunque la tabla ya exista.

Genera, para `model User -> users`:

- `type User`: fila (columnas nullable como `Option[T]`).
- `type NewUser`: inserción (sin auto; defaults como `Option[T]`).
- `type UsersTable`: `meta: Table` + un `Col[T]` por columna.
- `var users` y `proc meta(t: UsersTable): Table`.
- `proc insertValues(row: NewUser)`.

## Queries

```nim
let q = db.query(users)
  .where(users.active == true)
  .where(users.id >= 10)
  .orderBy(users.id, desc)
  .limit(20)

q.findAll(User, db)         # Result[seq[User], DbError]
q.findOne(User, db)         # Result[User, DbError] (deNotFound)
db.count(db.query(users))
```

Condiciones: `==`, `!=`, `<`, `<=`, `>`, `>=`, `like`,
`inList`, `notInList`, `isNull`, `isNotNull`, y `and` / `or`.

Escrituras:

```nim
db.insert(users, NewUser(email: "a@b", name: "Ada"))     # int64
db.insert(users).value(users.name, "Ada").one()          # int64
db.update(users).value(users.name, "Ada").where(users.id == 1).run()
db.delete(users).where(users.id == 1).run()
```

## Transacciones

El cuerpo devuelve `Result`: `Ok` hace commit, `Err` rollback. Las
anidadas usan savepoints.

```nim
let r = db.transaction(proc (tx: Db): Result[User, DbError] =
  let id = tx.insert(users, NewUser(email: "a@b", name: "Ada"))
  case id
  of Ok(_): result = ok[User, DbError](User(email: "a@b", name: "Ada"))
  of Err(e): result = err[User, DbError](e))
```

## Migraciones y seeders

```nim
let m1 = migration("20261201000000", "create_users",
  createStatements(users.meta, sqliteDialect), dropStatements(users.meta))

let m2 = migration("20261202000000", "seed_admin").withUp(
  proc (tx: Db): Result[Done, DbError] =
    case tx.insert(users).value(users.email, "admin@x").value(users.name, "Admin").run()
    of Ok(_): result = ok[Done, DbError](Done())
    of Err(e): result = err[Done, DbError](e))
```

El historial vive en `_siphon_migrations` (version, name, batch, applied_at).
Cada migración y su fila de historial van en una transacción.

Seeders:

```nim
let demo = seeder("20261203000000", "demo_users",
  proc (db: Db): Result[Done, DbError] =
    case db.insert(users, NewUser(email: "a@b", name: "Ada"))
    of Ok(_): result = ok[Done, DbError](Done())
    of Err(e): result = err[Done, DbError](e))

discard runSeeders(db, @[demo])
```

## CLI: subcomandos del binario de la app

No hay un binario `siphon` separado. El schema ya está compilado en tu app.

```nim
import std/cmdline
import siphon
import siphon/cli

when isMainModule:
  let opened = openDb("app.db", defaultConfig())
  case opened
  of Ok(db):
    if paramCount() > 0:
      quit runCli(db, allMigrations, allSeeders, allTables)
    else:
      serve()
  of Err(e):
    echo $e
```

Comandos: `migrate`, `migrate --step`, `migrate --pretend`,
`status`, `rollback`, `fresh [--seed]`, `seed`, `check`.

`check` compara `PRAGMA table_info` contra la metadata y reporta tablas o
columnas faltantes/sobrantes. Es la red que detecta drift.

## PostgreSQL

Todo salvo el driver es neutral, y la frontera esta en modulos concretos:

- `siphon/builder`: AST puro. No importa `dialect` ni sabe que motor existe.
- `siphon/dialect`: el unico modulo que ramifica (`dkSqlite`/`dkPostgres`):
  placeholders, tipos de columna, autoincremento, defaults y quoting.
- `siphon/sql_render`: AST -> `Statement`, usando el dialecto.
- `siphon/schema_ddl`: `Table` -> DDL, usando el dialecto.
- `siphon/database`: ejecucion; guarda un `Dialect`, no un enum esparcido.
- El driver es un `ref object` con proc fields (`exec`, `query`, `beginTx`,
  `commitTx`, `rollbackTx`). Postgres implementa esos cinco y nada mas cambia.
- Los golden tests corren para `sqliteDialect` y `postgresDialect` desde v0.1.

`ci/check.sh` falla si `dkSqlite`/`dkPostgres` aparecen fuera de
`siphon/dialect.nim` o si el builder menciona `CREATE TABLE`.

## Con stratus

Siphon no conoce stratus. El glue vive en la app:

```nim
import stratus
import siphon

let kDb = g.provide(Singleton, "db", proc (r: Resolver): Result[DbPool, DepError] =
  case openPool("app.db", cfg.lanes)
  of Ok(p): ok[DbPool, DepError](p)
  of Err(e): err[DbPool, DepError](failed($e)))

proc listUsers(x: Exchange) {.passive.} =
  case x.scope.get(kDb)
  of Ok(pool):
    let db = pool.forLane(x.lane)
    case db.query(users).findAll(User, db)
    of Ok(us): x.respond(json($toJson(us)))
    of Err(e): x.fail(internal($e))
  of Err(e):
    x.fail(internal($e))
```

## Instalación

Agrega `siphon/src` a tu `nimony.paths`:

```
siphon/src
stratus/src
```

Cada paquete tiene su propio `nimony.paths` para sus tests; el de tu app
enumera los paquetes que usa.

## Restricciones del compilador documentadas

| ID | Hallazgo | Cómo lo rodea siphon |
|---|---|---|
| H10 | `concept t` con nombre revienta | `concept` sin nombre + `proc meta(t: Self)` |
| H16 | el host de macros no ve procs hermanos/imports | parser y generador locales a la macro |
| H17 | `static[string]` en macro no coacciona | `untyped` + `strVal` |
| H18 | `void` no es campo de `Result` | `Done` |
| H19 | `int` == `int64` | API solo `int64` |
| H20 | `from`, `set`, `out`, `distinct` son keywords | `query`, `value`, nombres propios |
| H22 | `a >= b` se canoniza a `b <= a` | sobrecargas reversas de comparación |
| H23 | `db` como variable choca con el módulo `siphon/db` | el módulo se llama `database` |

## Tests

```sh
cd siphon
NIMONY=$HOME/Scripts/nimony/bin/nimony ./run-tests.sh
```

Cubre: macro (bloque, archivo, texto), DDL SQLite/PostgreSQL, renderer,
CRUD real, decode, transacciones, rollback, unique, pool, migraciones,
seeders y check.

## Reglas

- `siphon` es una hoja: no depende de `stratus`. El glue vive en la app.
- Los queries son valores: `render(q)` produce `Statement(sql, params)`.
- Todo valor va bindeado. Los identificadores salen del schema validado.
- Los errores esperados son `Result`; no hay excepciones para control de flujo.

## Errores de base de datos

`DbError` es el error del driver. `failureOf(DbError)` lo clasifica en
`DbFailure` (`dfNotFound`, `dfConflict`, `dfInvalid`, `dfUnavailable`,
`dfInternal`) sin conocer HTTP. La capa HTTP decide cómo representarlo.

## Diseño y mejoras

- [docs/enhancements](docs/enhancements/README.md): separación de dialectos y roadmap de performance.
