## A complete siphon app: schema, migration, CRUD and the app-binary CLI.
##
##   nimony c -r examples/notes/main.nim -- migrate
##   nimony c -r examples/notes/main.nim
##   nimony c -r examples/notes/main.nim -- status

import std/[syncio, cmdline]
import siphon
import siphon/cli

{.feature: "assumeSync".}

schema notes:
  model Note
  id         increments
  title      text
  body       text
  created_at timestamp default now

let allMigrations = @[
  migration("20261203000000", "create_notes",
            createStatements(notes.meta), dropStatements(notes.meta))
]

let allSeeders: seq[Seeder] = @[]
let allTables = @[notes.meta]

proc demo(db: Db) =
  discard db.insert(notes, NewNote(title: "Hola", body: "mundo"))
  case db.query(notes).orderBy(notes.id, desc).findAll(Note, db)
  of Ok(rows):
    var i = 0
    while i < rows.len:
      echo rows[i].id, " ", rows[i].title
      inc i
  of Err(e):
    echo "select: ", $e

let opened = openDb("notes.db", defaultConfig())
case opened
of Err(e):
  echo "open: ", $e
of Ok(db):
  if paramCount() > 0:
    quit runCli(db, allMigrations, allSeeders, allTables)
  else:
    discard migrate(db, allMigrations)
    demo(db)
  db.close()
