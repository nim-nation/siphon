## Overhead benchmark: siphon vs. the same SQL hand-written in the same
## process and the same SQLite connection.
##
## This is the measurement that answers an engineering question: how much do
## the builder and decode cost over raw prepare/bind/step? It deliberately
## does not compare against another language, runtime or HTTP stack.
##
##   nimony c -r bench/overhead.nim

import std/[syncio, monotimes, times]
import siphon

{.feature: "assumeSync".}

schema users:
  model User
  id    increments
  email text unique
  name  text

const
  Rows = 1000
  Reads = 5000
  Renders = 50000

proc nsPerOp(start, stop: MonoTime; n: int): int64 =
  inNanoseconds(stop - start) div n

proc main() =
  let opened = openDb(":memory:", defaultConfig())
  case opened
  of Err(e):
    echo "open: ", $e
  of Ok(db):
    case db.execAll(createStatements(users.meta, sqliteDialect))
    of Ok(_): discard
    of Err(e):
      echo "ddl: ", $e
      return

    var i = 0
    while i < Rows:
      let email = "u" & $i & "@x"
      discard db.insert(users, NewUser(email: email, name: "U"))
      inc i

    let q = db.query(users).where(users.id == 1)
    let rawSql = "SELECT * FROM \"users\" WHERE \"id\" = ?"
    let raw = Statement(sql: rawSql, params: @[toDb(1'i64)])

    # Warm up all paths once.
    var w = 0
    while w < 100:
      discard q.findAll(User, db)
      case db.queryStatement(raw)
      of Ok(rows): discard decode[User](rows[0])
      of Err(_): discard
      discard render(q, sqliteDialect)
      inc w

    var t0 = getMonoTime()
    var j = 0
    while j < Reads:
      discard q.findAll(User, db)
      inc j
    let full = nsPerOp(t0, getMonoTime(), Reads)

    t0 = getMonoTime()
    j = 0
    while j < Reads:
      case db.queryStatement(raw)
      of Ok(rows): discard decode[User](rows[0])
      of Err(_): discard
      inc j
    let rawDecode = nsPerOp(t0, getMonoTime(), Reads)

    t0 = getMonoTime()
    j = 0
    while j < Reads:
      case db.queryStatement(raw)
      of Ok(_): discard
      of Err(_): discard
      inc j
    let rawOnly = nsPerOp(t0, getMonoTime(), Reads)

    t0 = getMonoTime()
    j = 0
    while j < Renders:
      discard render(q, sqliteDialect)
      inc j
    let renderNs = nsPerOp(t0, getMonoTime(), Renders)

    echo "reads:            ", Reads
    echo "render only:      ", renderNs, " ns/op"
    echo "raw sqlite:       ", rawOnly, " ns/op"
    echo "raw + decode:     ", rawDecode, " ns/op"
    echo "siphon full:      ", full, " ns/op"
    echo "builder overhead: ", ((full - rawDecode) * 100) div (if rawDecode == 0: 1 else: rawDecode), "% of raw+decode"
    db.close()

main()
