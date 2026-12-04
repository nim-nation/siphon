# Benchmarks

## What this measures

`bench/overhead.nim` compares four paths on the **same process, same
connection and same SQLite database**:

1. `render(q)` only: builder + SQL string, no database.
2. Raw `Statement` through `queryStatement`: prepare/bind/step.
3. Raw `Statement` + `decode[User]`: the same read with the decoder.
4. `findAll(User, db)`: builder render + prepare/bind/step + decode.

The meaningful number is the delta between (4) and (3): what siphon adds over
hand-written SQL in the same runtime. The delta between (3) and (2) is decode.

## What it does not measure

A siphon vs. Drizzle/Prisma/Knex benchmark would be a **full-stack** benchmark,
not a query-builder benchmark: it would measure Nimony vs. Node, this SQLite
driver vs. better-sqlite3, this pool vs. that pool, and the HTTP stack. Those
variables dominate, and the result would say nothing about the builder.

If an external comparison is ever published, it must fix: schema, SQL,
database file, connection pool, endpoint payloads and runtime flags, and it
must be labeled as a stack comparison, not a builder comparison.

## Running

```sh
cd siphon
NIMONY=$HOME/Scripts/nimony/bin/nimony ./ci/check.sh
$HOME/Scripts/nimony/bin/nimony c -r bench/overhead.nim
```
