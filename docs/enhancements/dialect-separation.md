# Separación de dialectos

**Estado:** implementado
**Motivación:** PostgreSQL mañana sin tocar el query builder ni el schema.

## El problema

La v0.1 tenía el AST neutral, pero el render y el DDL estaban mezclados con
el builder y con el schema:

- `Dialect` (enum `dSqlite`/`dPostgres`) vivía en `schema.nim`.
- `createStatements` y los `if d == dSqlite` vivían en `schema.nim`.
- `render`, `placeholder` y los `if d == dSqlite` vivían en `query.nim`.
- Agregar PostgreSQL implicaba editar el builder, el schema y el driver.

El síntoma era el correcto: no había una frontera, había un enum esparcido.

## La frontera actual

| Módulo | Responsabilidad | ¿Ramifica por motor? |
|---|---|---|
| `siphon/builder` | AST y constructores (`newQuery`, `where`, `value`, operadores) | no |
| `siphon/dialect` | placeholders, tipos, autoincremento, defaults, quoting | **sí, solo aquí** |
| `siphon/sql_render` | AST -> `Statement` usando un `Dialect` | no |
| `siphon/schema_ddl` | `Table` -> DDL usando un `Dialect` | no |
| `siphon/schema` | metadata + macro `schema` | no |
| `siphon/database` | ejecución; guarda un `Dialect` | solo lo pasa |
| `siphon/sqlite` | driver | PRAGMAs y transacciones |

`Dialect` es un valor:

```nim
type
  DialectKind* = enum
    dkSqlite, dkPostgres

  Dialect* = object
    kind*: DialectKind
    name*: string

const
  sqliteDialect* = Dialect(kind: dkSqlite, name: "sqlite")
  postgresDialect* = Dialect(kind: dkPostgres, name: "postgres")
```

Funciones que dependen del motor:

- `placeholder(d, n)`: `?` o `$1`.
- `columnType(d, kind)`: `INTEGER/BIGSERIAL`, `INTEGER/BOOLEAN`, `TEXT/TIMESTAMPTZ`, `BLOB/BYTEA`.
- `autoIncrementColumn(d, name)`: `INTEGER PRIMARY KEY AUTOINCREMENT` o `BIGSERIAL PRIMARY KEY`.
- `defaultLiteral(d, c)`: booleanos como `1/0` o `TRUE/FALSE`.
- `quoteIdent(s)`: comillas dobles con escape interno.

Todo lo demás es neutral: el AST, los `DbValue`, los `Statement`, las
condiciones, los joins, el `decode` y la metadata del schema.

## Nombres de módulos

Los módulos públicos se llaman `builder`, `sql_render` y `schema_ddl`,
no `query`, `render` y `ddl`. En Nimony un módulo importado ocupa
el namespace: un `let ddl = ...` o un `let db = ...` choca con el nombre del
módulo y el compilador lo trata como módulo, no como variable. Los nombres
actuales son menos probables como variable local.

## Invariantes y verificación

`ci/check.sh` falla si:

1. `dkSqlite` o `dkPostgres` aparecen fuera de `dialect.nim`.
2. `CREATE TABLE` aparece en `builder.nim` o `schema.nim`.

Además, el `.nimble` y `ci/check.sh` mantienen la regla de hoja: `siphon`
no menciona `stratus` en `src/`.

## Migración desde la v0.1

- `dSqlite` -> `sqliteDialect`
- `dPostgres` -> `postgresDialect`
- `render(q, postgresDialect)`
- `createStatements(t.meta, sqliteDialect)`

El driver SQLite sigue siendo el único que existe; `postgresDialect` ya
produce SQL y DDL correctos y está cubierto por los golden tests.

## Resultado

67 checks verdes. El builder no importa `dialect` y no menciona ningún
motor. El único lugar donde se decide "SQLite o PostgreSQL" es
`src/siphon/dialect.nim`.
