## siphon/seed — deliberate demo/reference data.
##
## Seeders never run as part of migrate. Each one runs in its own transaction.

import std/result
import siphon/values
import siphon/database

type
  Seeder* = object
    version*, name*: string
    run*: proc (db: Db): Result[Done, DbError] {.closure.}

proc seeder*(version, name: string;
             run: proc (db: Db): Result[Done, DbError] {.closure.}): Seeder =
  Seeder(version: version, name: name, run: run)

proc runSeeders*(db: Db; seeders: seq[Seeder]): Result[int, DbError] =
  var applied = 0
  var i = 0
  while i < seeders.len:
    let s = seeders[i]
    let body = proc (tx: Db): Result[Done, DbError] {.closure.} = s.run(tx)
    case db.transaction(body)
    of Ok(_): inc applied
    of Err(e):
      return err[int, DbError](DbError(
        kind: deMigration, message: s.version & " " & s.name & ": " & $e))
    inc i
  result = ok[int, DbError](applied)
