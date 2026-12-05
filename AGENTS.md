# siphon — agent notes

- siphon is the SQL layer. It is a leaf: no `vessel`, `stratus`, `breeze` or HTTP.
- The schema macro is the single source of truth for rows, inserts, columns and DDL.
- Queries are values. Execution is value-first:
  ```nim
  db.query(users).where(users.id == id).findOne(User, db)
  db.query(users).orderBy(users.id).findAll(User, db)
  ```
- Nimony 0.6.5 does not support generic UFCS with brackets. Use
  `findOne(User, db)` / `findAll(User, db)`, not
  `findOne[User](db)`.
- Expected errors are `Result`; no exceptions for control flow.
- `DbError` is the driver error. `failureOf` classifies it into `DbFailure`;
  HTTP mapping lives in Breeze.
- Writes: `insert`, `update`, `delete`, `transaction`. Keep values bound.
