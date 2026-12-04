## siphon/cli — the app-binary subcommands.
##
## The app owns the connection and the registries; this module only parses
## argv and prints. No second binary, no compiled runner.

import std/[cmdline, syncio]
import std/result
import siphon/values
import siphon/schema
import siphon/database
import siphon/migrate
import siphon/seed

proc usage() =
  echo "siphon commands:"
  echo "  migrate [--step] [--pretend]"
  echo "  status | migrate:status"
  echo "  rollback"
  echo "  fresh [--seed]"
  echo "  seed"
  echo "  check"

proc fail(msg: string): int =
  echo "siphon: " & msg
  result = 1

proc runCli*(db: Db; migrations: seq[Migration]; seeders: seq[Seeder];
             tables: seq[Table]): int =
  var start = 1
  if paramCount() >= 1 and paramStr(1) == "--":
    start = 2
  let cmd = if paramCount() >= start: paramStr(start) else: ""
  var step = false
  var runSeed = false
  var pretend = false
  var i = start + 1
  while i <= paramCount():
    case paramStr(i)
    of "--step": step = true
    of "--seed": runSeed = true
    of "--pretend": pretend = true
    else: discard
    inc i

  case cmd
  of "":
    usage()
    result = 0
  of "migrate":
    if pretend:
      let sorted = migrations
      var k = 0
      while k < sorted.len:
        var s = 0
        while s < sorted[k].upSql.len:
          echo sorted[k].upSql[s].sql & ";"
          inc s
        inc k
      result = 0
    else:
      case migrate(db, migrations, step)
      of Ok(r):
        echo "applied " & $r.applied & " migration(s)"
        result = 0
      of Err(e): result = fail($e)
  of "status", "migrate:status":
    case status(db, migrations)
    of Ok(st):
      var k = 0
      while k < st.len:
        let mark = if st[k].applied: "applied" else: "pending"
        echo st[k].version & "  " & mark & "  " & st[k].name
        inc k
      result = 0
    of Err(e): result = fail($e)
  of "rollback":
    case rollback(db, migrations)
    of Ok(r):
      echo "rolled back " & $r.rolledBack & " migration(s)"
      result = 0
    of Err(e): result = fail($e)
  of "fresh":
    case fresh(db, migrations, tables)
    of Ok(r):
      echo "fresh: applied " & $r.applied & " migration(s)"
      if runSeed:
        case runSeeders(db, seeders)
        of Ok(n): echo "seeded " & $n & " seeder(s)"
        of Err(e): return fail($e)
      result = 0
    of Err(e): result = fail($e)
  of "seed", "db:seed":
    case runSeeders(db, seeders)
    of Ok(n):
      echo "seeded " & $n & " seeder(s)"
      result = 0
    of Err(e): result = fail($e)
  of "check":
    case check(db, tables)
    of Ok(problems):
      if problems.len == 0:
        echo "schema in sync"
        result = 0
      else:
        var k = 0
        while k < problems.len:
          echo problems[k]
          inc k
        result = 1
    of Err(e): result = fail($e)
  else:
    usage()
    result = 1
