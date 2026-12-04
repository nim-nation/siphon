## siphon/failure — database errors as semantic outcomes.
##
## This is the layer between "the engine failed" and "the HTTP response".
## It knows nothing about HTTP: a DbFailure says what happened, not which
## status code to send. The HTTP layer maps it to its own fault type.

import std/result
import siphon/values

type
  DbFailureKind* = enum
    dfNotFound, dfConflict, dfInvalid, dfUnavailable, dfInternal

  DbFailure* = object
    kind*: DbFailureKind
    detail*: string
    field*: string
    retryAfterMs*: int

proc failureOf*(e: DbError): DbFailure =
  case e.kind
  of deNotFound:
    DbFailure(kind: dfNotFound, detail: e.what)
  of deUnique:
    DbFailure(kind: dfConflict, detail: $e)
  of deForeignKey, deNotNull:
    DbFailure(kind: dfInvalid, field: e.columnName, detail: $e)
  of deBusy:
    DbFailure(kind: dfUnavailable,
              retryAfterMs: (if e.waitedMs > 0: e.waitedMs else: 1000),
              detail: $e)
  of deOpen, dePrepare, deBind, deStep, deClosed, deAborted, deMigration, deType:
    DbFailure(kind: dfInternal, detail: $e)

proc toFailure*[T](r: Result[T, DbError]): Result[T, DbFailure] =
  case r
  of Ok(v): ok[T, DbFailure](v)
  of Err(e): err[T, DbFailure](failureOf(e))
