## siphon/schema — one string, one macro, one source of truth.
##
## schema users:
##   model User
##   id         increments
##   email      text unique
##   name       text
##   active     bool default true
##   created_at timestamp default now
##
## The macro emits the row type, the insert type, the typed table handle and
## the metadata the DDL renderer needs. Runtime code never parses the spec.

import std/[macros, syncio]
import std/strutils
import std/options
import siphon/values

type
  ColKind* = enum
    ckInt, ckBigInt, ckText, ckBool, ckReal, ckBlob, ckTimestamp, ckJson, ckUuid

  Column* = object
    name*: string
    kind*: ColKind
    nullable*: bool
    unique*: bool
    indexed*: bool
    primaryKey*: bool
    autoIncrement*: bool
    hasDefault*: bool
    defaultVal*: DbValue
    defaultSql*: string
    refTable*, refColumn*, onDelete*: string

  UniqueGroup* = object
    name*: string
    cols*: seq[string]

  Table* = ref object
    name*: string
    cols*: seq[Column]
    uniques*: seq[UniqueGroup]

  Col*[T] = object
    meta*: Table
    idx*: int
    table*, name*: string
    nullable*: bool

# --------------------------------------------------------------- builders --

proc defineTable*(name: string): Table =
  Table(name: name, cols: @[])

proc addCol[T](t: Table; name: string; kind: ColKind; nullable: bool): Col[T] =
  t.cols.add Column(name: name, kind: kind, nullable: nullable)
  result = Col[T](meta: t, idx: t.cols.len - 1, table: t.name,
                  name: name, nullable: nullable)

proc increments*(t: Table; name: string): Col[int64] =
  result = addCol[int64](t, name, ckInt, false)
  t.cols[result.idx].primaryKey = true
  t.cols[result.idx].autoIncrement = true

proc integer*(t: Table; name: string; nullable = false): Col[int64] =
  addCol[int64](t, name, ckInt, nullable)

proc bigint*(t: Table; name: string; nullable = false): Col[int64] =
  addCol[int64](t, name, ckBigInt, nullable)

proc text*(t: Table; name: string; nullable = false): Col[string] =
  addCol[string](t, name, ckText, nullable)

proc boolean*(t: Table; name: string; nullable = false): Col[bool] =
  addCol[bool](t, name, ckBool, nullable)

proc realCol*(t: Table; name: string; nullable = false): Col[float64] =
  addCol[float64](t, name, ckReal, nullable)

proc blobCol*(t: Table; name: string; nullable = false): Col[seq[byte]] =
  addCol[seq[byte]](t, name, ckBlob, nullable)

proc timestamp*(t: Table; name: string; nullable = false): Col[string] =
  addCol[string](t, name, ckTimestamp, nullable)

proc jsonCol*(t: Table; name: string; nullable = false): Col[string] =
  addCol[string](t, name, ckJson, nullable)

proc uuidCol*(t: Table; name: string; nullable = false): Col[string] =
  addCol[string](t, name, ckUuid, nullable)

# -------------------------------------------------------------- modifiers --

proc setUnique*[T](c: Col[T]): Col[T] =
  c.meta.cols[c.idx].unique = true
  result = c

proc setIndex*[T](c: Col[T]): Col[T] =
  c.meta.cols[c.idx].indexed = true
  result = c

proc setDefault*(c: Col[int64]; v: int64): Col[int64] =
  c.meta.cols[c.idx].hasDefault = true
  c.meta.cols[c.idx].defaultVal = toDb(v)
  result = c

proc setDefault*(c: Col[string]; v: string): Col[string] =
  c.meta.cols[c.idx].hasDefault = true
  c.meta.cols[c.idx].defaultVal = toDb(v)
  result = c

proc setDefault*(c: Col[bool]; v: bool): Col[bool] =
  c.meta.cols[c.idx].hasDefault = true
  c.meta.cols[c.idx].defaultVal = toDb(v)
  result = c

proc setDefault*(c: Col[float64]; v: float64): Col[float64] =
  c.meta.cols[c.idx].hasDefault = true
  c.meta.cols[c.idx].defaultVal = toDb(v)
  result = c

proc setDefault*(c: Col[seq[byte]]; v: seq[byte]): Col[seq[byte]] =
  c.meta.cols[c.idx].hasDefault = true
  c.meta.cols[c.idx].defaultVal = toDb(v)
  result = c

proc setDefaultNow*[T](c: Col[T]): Col[T] =
  c.meta.cols[c.idx].hasDefault = true
  c.meta.cols[c.idx].defaultSql = "CURRENT_TIMESTAMP"
  result = c

proc setReferences*[T](c: Col[T]; table, column: string; onDelete = ""): Col[T] =
  c.meta.cols[c.idx].refTable = table
  c.meta.cols[c.idx].refColumn = column
  c.meta.cols[c.idx].onDelete = onDelete
  result = c

proc columnIndex*(t: Table; name: string): int =
  var i = 0
  while i < t.cols.len:
    if normName(t.cols[i].name) == normName(name):
      return i
    inc i
  result = -1

proc addUnique*(t: Table; cols: seq[string]; name = ""): Table =
  ## Declare a composite unique constraint as a separate unique index.
  ## The macro validates the columns and the duplicate groups; this builder
  ## is the runtime representation the DDL renderer reads.
  t.uniques.add UniqueGroup(name: name, cols: cols)
  result = t

proc uniqueIndexName*(t: Table; g: UniqueGroup): string =
  ## Deterministic name for a composite unique index. Postgres truncates
  ## identifiers at 63 bytes, so an auto-generated name is shortened with a
  ## stable suffix instead of colliding after truncation.
  if g.name.len > 0:
    return g.name
  var s = "uq_" & t.name
  var i = 0
  while i < g.cols.len:
    s.add "_" & g.cols[i]
    inc i
  if s.len > 60:
    var h: uint32 = 2166136261'u32
    for ch in s:
      h = (h xor uint32(ord(ch))) * 16777619'u32
    s = s[0 ..< 51] & "_" & toHex(int64(h), 8).toLowerAscii
  result = s

# ---------------------------------------------------------------- the macro --

macro schemaImpl*(a: untyped; b: untyped): untyped =
  ## One entry point, three shapes:
  ##   schema users: ...            (block, one table)
  ##   schema "db/schema.siphon"    (file, many tables)
  ##   schema """..."""             (inline text)
  ## The macro host is isolated from the module's imports and sibling procs,
  ## so every helper is local to this body.
  type
    ColSpec = object
      name, kind: string
      nullable, unique, indexed: bool
      hasDefault, defaultNow: bool
      defaultVal: string
      refTable, refCol, onDelete: string
    UniqueGroupSpec = object
      name: string
      cols: seq[string]
    TableSpec = object
      model, table: string
      cols: seq[ColSpec]
      uniques: seq[UniqueGroupSpec]

  proc err(msg: string): NimNode =
    newTree(nnkError, [newEmptyNode(), newStrLitNode("siphon: " & msg)])

  proc isIdent(s: string): bool =
    if s.len == 0: return false
    let c = s[0]
    if not ((c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or c == '_'):
      return false
    for ch in s:
      if not ((ch >= 'a' and ch <= 'z') or (ch >= 'A' and ch <= 'Z') or
              (ch >= '0' and ch <= '9') or ch == '_'):
        return false
    result = true

  proc mapOnDelete(s: string): string =
    case s
    of "cascade": "CASCADE"
    of "restrict": "RESTRICT"
    of "setnull": "SET NULL"
    of "setdefault": "SET DEFAULT"
    of "noaction": "NO ACTION"
    else: ""

  proc trim(s: string): string =
    var a = 0
    var b = s.len
    while a < b and (s[a] == ' ' or s[a] == '\t' or s[a] == '\r'):
      inc a
    while b > a and (s[b-1] == ' ' or s[b-1] == '\t' or s[b-1] == '\r'):
      dec b
    result = s[a ..< b]

  proc splitLines(s: string): seq[string] =
    result = @[]
    var start = 0
    var i = 0
    while i < s.len:
      if s[i] == '\n':
        result.add s[start ..< i]
        start = i + 1
      inc i
    if start <= s.len:
      result.add s[start ..< s.len]

  proc splitWs(s: string): seq[string] =
    result = @[]
    var i = 0
    while i < s.len:
      while i < s.len and (s[i] == ' ' or s[i] == '\t' or s[i] == '\r'):
        inc i
      let start = i
      while i < s.len and s[i] != ' ' and s[i] != '\t' and s[i] != '\r':
        inc i
      if i > start:
        result.add s[start ..< i]

  proc startsWith(s, prefix: string): bool =
    if s.len < prefix.len: return false
    var i = 0
    while i < prefix.len:
      if s[i] != prefix[i]: return false
      inc i
    result = true

  proc pascal(s: string): string =
    result = ""
    var upper = true
    for c in s:
      if c == '_':
        upper = true
      elif upper:
        result.add (if c >= 'a' and c <= 'z': char(ord(c) - 32) else: c)
        upper = false
      else:
        result.add c

  proc camel(s: string): string =
    result = ""
    var upper = false
    for c in s:
      if c == '_':
        upper = true
      elif upper:
        result.add (if c >= 'a' and c <= 'z': char(ord(c) - 32) else: c)
        upper = false
      else:
        result.add c

  proc escapeStr(s: string): string =
    result = ""
    for c in s:
      case c
      of '"': result.add "\\\""
      of '\\': result.add "\\\\"
      of '\n': result.add "\\n"
      of '\r': result.add "\\r"
      of '\t': result.add "\\t"
      else: result.add c

  proc atom(n: NimNode): string =
    case n.kind
    of nnkIdent, nnkSym:
      result = n.strVal
    of nnkIntLit, nnkInt8Lit, nnkInt16Lit, nnkInt32Lit, nnkInt64Lit,
       nnkUIntLit, nnkUInt8Lit, nnkUInt16Lit, nnkUInt32Lit, nnkUInt64Lit:
      result = $n.intVal
    of nnkFloatLit, nnkFloat32Lit, nnkFloat64Lit:
      result = $n.floatVal
    of nnkStrLit, nnkRStrLit, nnkTripleStrLit:
      result = "\"" & escapeStr(n.strVal) & "\""
    of nnkDotExpr:
      result = atom(n[0]) & "." & atom(n[1])
    of nnkExprEqExpr:
      result = atom(n[0]) & "=" & atom(n[1])
    of nnkExprColonExpr:
      result = atom(n[0]) & " " & atom(n[1])
    of nnkCommand, nnkCall, nnkPar:
      result = ""
      var i = 0
      if n.len > 0 and n[0].kind in {nnkIdent, nnkSym} and
         n[0].strVal == "unique" and n.kind != nnkPar:
        result = "unique("
        i = 1
        while i < n.len:
          if i > 1: result.add ", "
          result.add atom(n[i])
          inc i
        result.add ")"
      else:
        while i < n.len:
          if i > 0: result.add " "
          result.add atom(n[i])
          inc i
    else:
      result = ""

  proc collect(n: NimNode; lines: var seq[string]) =
    if n.kind == nnkStmtList:
      for c in n:
        collect(c, lines)
    else:
      let line = atom(n)
      if line.len > 0:
        lines.add line

  proc gatherValue(tokens: seq[string]; start: var int): string =
    result = tokens[start]
    if result.len > 0 and (result[0] == '"' or ord(result[0]) == 39):
      let q = result[0]
      while (result.len == 0 or result[result.len-1] != q) and
            start + 1 < tokens.len:
        inc start
        result.add " " & tokens[start]

  proc addError(errs: var seq[string]; msg: string) =
    errs.add msg

  proc parseCol(line: string; errs: var seq[string]): ColSpec =
    result = ColSpec()
    let tokens = splitWs(line)
    if tokens.len < 2:
      addError(errs, "column needs a name and a type: " & line)
      return
    result.name = tokens[0]
    result.kind = tokens[1]
    if not isIdent(result.name):
      addError(errs, "invalid column name: " & result.name)
    var i = 2
    while i < tokens.len:
      let tok = tokens[i]
      if tok == "nullable":
        result.nullable = true
      elif tok == "unique":
        result.unique = true
      elif tok == "index":
        result.indexed = true
      elif tok == "default":
        inc i
        if i >= tokens.len:
          addError(errs, "default needs a value on " & result.name)
        else:
          result.hasDefault = true
          result.defaultVal = gatherValue(tokens, i)
          if result.defaultVal == "now":
            result.defaultNow = true
      elif startsWith(tok, "default="):
        result.hasDefault = true
        result.defaultVal = tok[8 ..< tok.len]
        if result.defaultVal == "now":
          result.defaultNow = true
      elif tok == "references":
        inc i
        if i >= tokens.len:
          addError(errs, "references needs table.column on " & result.name)
        else:
          let refs = tokens[i]
          var dot = -1
          var k = 0
          while k < refs.len:
            if refs[k] == '.':
              dot = k
              break
            inc k
          if dot < 0:
            addError(errs, "references expects table.column on " & result.name)
          else:
            result.refTable = refs[0 ..< dot]
            result.refCol = refs[dot+1 ..< refs.len]
            if not isIdent(result.refTable) or not isIdent(result.refCol):
              addError(errs, "invalid references target on " & result.name)
      elif startsWith(tok, "references="):
        let refs = tok[11 ..< tok.len]
        var dot = -1
        var k = 0
        while k < refs.len:
          if refs[k] == '.':
            dot = k
            break
          inc k
        if dot < 0:
          addError(errs, "references expects table.column on " & result.name)
        else:
          result.refTable = refs[0 ..< dot]
          result.refCol = refs[dot+1 ..< refs.len]
          if not isIdent(result.refTable) or not isIdent(result.refCol):
            addError(errs, "invalid references target on " & result.name)
      elif tok == "ondelete":
        inc i
        if i < tokens.len:
          result.onDelete = mapOnDelete(tokens[i])
          if result.onDelete.len == 0:
            addError(errs, "invalid ondelete action on " & result.name)
      elif startsWith(tok, "ondelete="):
        result.onDelete = mapOnDelete(tok[9 ..< tok.len])
        if result.onDelete.len == 0:
          addError(errs, "invalid ondelete action on " & result.name)
      else:
        addError(errs, "unknown modifier '" & tok & "' on " & result.name)
      inc i

  proc parseText(text, forcedTable: string; specs: var seq[TableSpec];
                 errs: var seq[string]) =
    let lines = splitLines(text)
    var current = -1
    for raw in lines:
      let line = trim(raw)
      if line.len == 0 or line[0] == '#':
        continue
      if startsWith(line, "model "):
        let rest = trim(line[6 ..< line.len])
        var arrow = -1
        var i = 0
        while i + 1 < rest.len:
          if rest[i] == '-' and rest[i+1] == '>':
            arrow = i
            break
          inc i
        var spec = TableSpec()
        if arrow >= 0:
          spec.model = trim(rest[0 ..< arrow])
          spec.table = trim(rest[arrow+2 ..< rest.len])
        else:
          spec.model = rest
          spec.table = forcedTable
        if spec.table.len == 0:
          addError(errs, "table name missing for model " & spec.model)
        if spec.model.len == 0 or not isIdent(spec.model):
          addError(errs, "invalid model name: " & spec.model)
        if not isIdent(spec.table):
          addError(errs, "invalid table name: " & spec.table)
        specs.add spec
        current = specs.len - 1
      else:
        if current < 0:
          addError(errs, "column outside a model: " & line)
        elif startsWith(line, "unique("):
          if line[line.len - 1] != ')':
            addError(errs, "unique(...) needs a closing parenthesis: " & line)
          else:
            let inner = trim(line[7 ..< line.len - 1])
            var g = UniqueGroupSpec()
            var start = 0
            var k = 0
            while k <= inner.len:
              if k == inner.len or inner[k] == ',':
                let part = trim(inner[start ..< k])
                if part.len > 0:
                  g.cols.add part
                start = k + 1
              inc k
            if g.cols.len == 0:
              addError(errs, "unique(...) needs at least one column")
            else:
              specs[current].uniques.add g
        else:
          let c = parseCol(line, errs)
          specs[current].cols.add c

  proc baseType(kind: string): string =
    case kind
    of "increments", "int", "integer": "int64"
    of "bigint": "int64"
    of "text", "string": "string"
    of "bool", "boolean": "bool"
    of "real", "float", "double": "float64"
    of "blob", "bytes": "seq[byte]"
    of "timestamp", "datetime": "string"
    of "json": "string"
    of "uuid": "string"
    else: ""

  proc builderOf(kind: string): string =
    case kind
    of "increments": "increments"
    of "int", "integer": "integer"
    of "bigint": "bigint"
    of "text", "string": "text"
    of "bool", "boolean": "boolean"
    of "real", "float", "double": "realCol"
    of "blob", "bytes": "blobCol"
    of "timestamp", "datetime": "timestamp"
    of "json": "jsonCol"
    of "uuid": "uuidCol"
    else: ""

  proc isAuto(kind: string): bool = kind == "increments"

  proc rowType(c: ColSpec): string =
    let base = baseType(c.kind)
    if c.nullable: "Option[" & base & "]" else: base

  proc newType(c: ColSpec): string =
    let base = baseType(c.kind)
    if c.nullable or c.hasDefault: "Option[" & base & "]" else: base

  proc defaultCode(c: ColSpec): string =
    if c.defaultNow:
      result = "\"CURRENT_TIMESTAMP\""
    elif c.defaultVal == "true" or c.defaultVal == "false":
      result = c.defaultVal
    elif c.defaultVal.len > 0 and c.defaultVal[0] == '"':
      result = c.defaultVal
    elif c.defaultVal.len > 0 and c.defaultVal[0] == '\'':
      result = "\"" & escapeStr(c.defaultVal[1 ..< c.defaultVal.len-1]) & "\""
    else:
      result = c.defaultVal

  proc genTable(s: TableSpec; errs: var seq[string]): string =
    let tableType = pascal(s.table) & "Table"
    let newName = "New" & s.model
    result = ""

    # Composite unique groups: every column must exist, appear once, and the
    # same group must not be declared twice.
    var gi = 0
    while gi < s.uniques.len:
      let g = s.uniques[gi]
      var seen: seq[string] = @[]
      for cname in g.cols:
        if not isIdent(cname):
          addError(errs, "invalid unique column: " & cname)
          continue
        var found = false
        for c in s.cols:
          if c.name == cname: found = true
        if not found:
          addError(errs, "unique references unknown column " & cname &
                   " on " & s.table)
        var dup = false
        for prev in seen:
          if prev == cname: dup = true
        if dup:
          addError(errs, "duplicate column " & cname & " in unique on " & s.table)
        seen.add cname
      if g.cols.len == 0:
        addError(errs, "unique() needs columns on " & s.table)
      var prev = 0
      while prev < gi:
        if s.uniques[prev].cols == g.cols:
          addError(errs, "duplicate unique group on " & s.table)
        inc prev
      inc gi
    result.add "type\n"
    result.add "  " & s.model & "* = object\n"
    for c in s.cols:
      result.add "    " & camel(c.name) & "*: " & rowType(c) & "\n"
    result.add "  " & newName & "* = object\n"
    for c in s.cols:
      if not isAuto(c.kind):
        result.add "    " & camel(c.name) & "*: " & newType(c) & "\n"
    result.add "  " & tableType & "* = object\n"
    result.add "    meta*: Table\n"
    for c in s.cols:
      result.add "    " & camel(c.name) & "*: Col[" & baseType(c.kind) & "]\n"
    result.add "var " & s.table & "* = " & tableType &
               "(meta: defineTable(\"" & s.table & "\"))\n"
    for c in s.cols:
      let field = camel(c.name)
      result.add s.table & "." & field & " = " & builderOf(c.kind) &
                 "(" & s.table & ".meta, \"" & c.name & "\""
      if c.nullable:
        result.add ", nullable = true"
      result.add ")\n"
      if c.unique:
        result.add "discard setUnique(" & s.table & "." & field & ")\n"
      if c.indexed:
        result.add "discard setIndex(" & s.table & "." & field & ")\n"
      if c.hasDefault:
        if c.defaultNow:
          result.add "discard setDefaultNow(" & s.table & "." & field & ")\n"
        else:
          result.add "discard setDefault(" & s.table & "." & field & ", " &
                     defaultCode(c) & ")\n"
      if c.refTable.len > 0:
        result.add "discard setReferences(" & s.table & "." & field & ", \"" &
                   c.refTable & "\", \"" & c.refCol & "\""
        if c.onDelete.len > 0:
          result.add ", \"" & c.onDelete & "\""
        result.add ")\n"
    for g in s.uniques:
      var names = ""
      var ci = 0
      while ci < g.cols.len:
        if ci > 0: names.add ", "
        names.add "\"" & g.cols[ci] & "\""
        inc ci
      result.add "discard addUnique(" & s.table & ".meta, @[" & names & "]"
      if g.name.len > 0:
        result.add ", \"" & g.name & "\""
      result.add ")\n"
    result.add "proc meta*(t: " & tableType & "): Table = t.meta\n"
    result.add "proc insertValues*(row: " & newName &
               "): seq[(string, DbValue)] =\n"
    result.add "  result = @[]\n"
    for c in s.cols:
      if isAuto(c.kind):
        continue
      let field = camel(c.name)
      if c.nullable or c.hasDefault:
        result.add "  if row." & field & ".isSome: result.add((\"" & c.name &
                   "\", toDb(row." & field & ".get)))\n"
      else:
        result.add "  result.add((\"" & c.name & "\", toDb(row." & field &
                   ")))\n"

  # ------------------------------------------------------------- dispatch --
  var specs: seq[TableSpec] = @[]
  var errs: seq[string] = @[]
  if b.kind == nnkNilLit:
    if a.kind notin {nnkStrLit, nnkRStrLit, nnkTripleStrLit}:
      return err("schema expects a string or a block")
    var text = a.strVal
    if text.len >= 7 and text[text.len-7 ..< text.len] == ".siphon":
      try:
        text = slurp(text)
      except:
        return err("cannot read schema file: " & a.strVal)
    parseText(text, "", specs, errs)
  else:
    if a.kind notin {nnkIdent, nnkStrLit}:
      return err("schema expects a table name")
    let tableName = a.strVal
    var lines: seq[string] = @[]
    collect(b, lines)
    var text = ""
    for line in lines:
      text.add line & "\n"
    parseText(text, tableName, specs, errs)
  if errs.len > 0:
    return err(errs[0])
  if specs.len == 0:
    return err("schema declared no tables")
  var code = ""
  for s in specs:
    code.add genTable(s, errs)
  result = parseStmt(code)

template schema*(a: untyped): untyped = schemaImpl(a, nil)
template schema*(a: untyped; b: untyped): untyped = schemaImpl(a, b)
