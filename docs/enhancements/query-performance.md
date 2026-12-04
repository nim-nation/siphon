# Performance del query path

**Estado:** propuesto
**Medición:** `bench/overhead.nim`
**Objetivo:** reducir el coste por query sin cambiar la API ni la semántica.

## Resumen

La v0.1 mide, en el mismo proceso y la misma conexión SQLite en memoria:

```
reads:            5000
render only:      180 ns/op
raw sqlite:       1277 ns/op
raw + decode:     1402 ns/op
siphon full:      1688 ns/op
builder overhead: 20% de raw+decode
```

El delta absoluto es **286 ns por query**. No es "la API es 20% más lenta":
es el 20% de una query local que dura 1.4 µs. En una request real, con HTTP,
JSON y red, es ruido.

La conclusión de ingeniería es que **el builder no es el cuello**. El cuello
es `prepare/finalize` por llamada, las allocaciones por fila y el decode
por nombre. Este documento prioriza eso.

## Metodología

`bench/overhead.nim` mide cuatro caminos sobre la misma conexión y la misma
base:

1. `render(q)`: builder + SQL, sin base de datos.
2. `queryStatement(raw)`: `prepare` + `bind` + `step` + `finalize` con SQL escrito a mano.
3. (2) + `decode[User]`: el mismo read con el decoder.
4. `q.findAll(User, db)`: render + (2) + decode.

Se hace warm-up, luego 5000 reads y 50000 renders. `reads` y `Rows` se
pueden subir por variable de entorno o editando las constantes; los números
de este documento son de una corrida con `Rows = 1000` y `Reads = 5000`.

El número que importa es (4) - (3): lo que siphon agrega sobre SQL a mano en
el mismo runtime. El delta (3) - (2) es el coste de `decode`.

## Qué significa 286 ns

| Escenario | Coste del builder | Lectura |
|---|---|---|
| 1 query por request HTTP (~5 ms) | ~0.006% | ruido |
| 100 queries por request (N+1) | ~28 µs | ruido comparado con el N+1 |
| 10k QPS | ~2.9 ms de CPU/s | ~0.3% de un core |
| 100k QPS | ~29 ms de CPU/s | ~3% de un core |
| SQLite en memoria (1.4 µs) | 20% | denominador diminuto |
| Postgres local (~1 ms) | ~0.03% | irrelevante |

Fórmula: `ns_por_query * qps / 1e9` segundos de CPU por segundo.

El builder importa cuando hay un loop local con queries triviales: ETL,
reportes, seeders, tests de carga o N+1 patológicos. En un endpoint normal,
la serialización JSON y la base de datos se llevan órdenes de magnitud más.

## Dónde está el coste

1. **`prepare/finalize` en cada llamada.** El path crudo es 1277 ns y la
   mayor parte es SQLite. No hay cache de statements.
2. **Allocaciones por fila.** Cada `Row` guarda su propio `seq[string]` de
   columnas y su `seq[DbValue]` de valores. Para 100 filas son 100 copias
   de los mismos nombres.
3. **Decode por nombre.** `decode[T]` recorre `fieldPairs` y busca cada
   campo por nombre normalizado en cada fila.
4. **`SELECT *`.** Materializa y decodifica columnas que el endpoint no usa.
5. **JSON.** Está fuera de siphon, pero en un endpoint real suele costar más
   que el builder y el decode juntos.

## Backlog

### E1. Cache de prepared statements

**Problema:** cada `findAll` hace `sqlite3_prepare_v2` y `sqlite3_finalize`.

**Diseño:**

- Cache por conexión, keyed por SQL.
- Entrada: `stmt: pointer` opaco, `sql: string`, `lastUsed: int`.
- Hit: `sqlite3_reset` + `sqlite3_clear_bindings` + bind + step.
- Miss: prepare + insertar; si el cache está lleno, evict LRU (por ejemplo 64).
- Invalidar todo después de DDL/migraciones (`clearStatementCache`).
- Un error de prepare/step finaliza y evicta la entrada.
- Cache por conexión, así el pool por lane sigue siendo seguro.

**Impacto esperado:** quitar `prepare`/`finalize` del camino repetido. En SQL
simple suele ser una fracción grande de los 1277 ns. Hay que medirlo.

**Riesgo:** medio. Invalidación, memoria, errores y ciclo de vida del statement.

**Aceptación:**

- El path de read repetido baja ≥25% en `bench/overhead.nim`.
- No cambia el comportamiento observable.
- El cache está acotado y se limpia tras `migrate`/`fresh`.
- `ci/check.sh` verde.

### E2. ResultSet con columnas compartidas

**Problema:** `Row` repite los nombres de columna en cada fila.

**Diseño:**

```nim
type
  ResultSet* = object
    columns*: seq[string]      # una vez por resultado
    rows*: seq[seq[DbValue]]   # o un flat seq + ancho
```

- `all` devuelve `ResultSet` en v0.2; se puede mantener `Row` como vista.
- `decode` prepara un mapeo campo -> índice una vez por result set.
- Las columnas se materializan una sola vez aunque haya 1000 filas.

**Impacto esperado:** menos allocaciones y menos presión de ARC en listados.
Para single-row, poco.

**Riesgo:** bajo/medio; toca `Row`, `decode`, `all`, `one`.

**Aceptación:** menos allocaciones por fila; benchmark de 1000 filas.

### E3. Decoder preparado

**Problema:** el nombre se normaliza y compara por campo y por fila.

**Diseño:**

```nim
type
  Decoder[T] = object
    indices: seq[int]

proc prepareDecoder[T: object](cols: seq[string]): Decoder[T]
proc decodeRow[T](d: Decoder[T]; values: seq[DbValue]): Result[T, DbError]
```

`fieldPairs` se ejecuta una vez al preparar; el loop por fila solo indexa
`values[d.indices[i]]`.

**Impacto esperado:** bajar los 125 ns de decode y, sobre todo, el coste por
fila en listados.

**Riesgo:** bajo. Ortogonal a E1.

**Aceptación:** decode por fila más barato; mismos errores de tipo/NULL.

### E4. Proyecciones ergonómicas

**Problema:** `SELECT *` es el default y `select(p(col))` es incómodo.

**Diseño:** overloads de 2–4 columnas y documentación:

```nim
db.query(users).select(users.id, users.email)
```

**Impacto:** depende del ancho de la tabla; en tablas anchas es más que
micro-optimización.

**Riesgo:** bajo.

### E5. Batch inserts

**Problema:** los seeders hacen un `prepare/step` por fila.

**Diseño:** `insertMany` o `INSERT` multi-fila dentro de una transacción.

**Impacto:** seeders, migraciones y cargas masivas.

**Riesgo:** bajo.

### E6. Buffer de render

**Problema:** `render` construye strings y seqs sin capacidad reservada.

**Diseño:** `newStringOfCap` y reservar `params`.

**Impacto:** decenas de ns; no es prioridad frente a E1–E3.

### E7. (Opcional) `fromRow` generado por el macro

Generar un decoder específico por modelo, con índices fijos para `SELECT *`.
Es lo más rápido, pero menos flexible con joins y proyecciones. Se decide
después de E3.

## Orden recomendado

1. **E1** — el mayor coste evitable es `prepare` repetido.
2. **E2 + E3** — juntos, porque el decoder preparado necesita el result set.
3. **E4** — menos datos materializados.
4. **E5** — seeders y cargas.
5. **E6** — micro.

No empezaría por optimizar los 180 ns de `render`: es la parte más pequeña
del delta y la más fácil de romper.

## No objetivos

- **Benchmark cross-language como señal de ingeniería.** Comparar siphon con
  Drizzle/Prisma/Knex mide Nimony vs. Node, el driver vs. better-sqlite3, el
  pool vs. el suyo y el stack HTTP. Si se publica, debe ser un case study de
  stack completo con schema, SQL, DB, pool, payloads y flags fijos, etiquetado
  como comparación de stacks.
- **Micro-optimizar antes de medir.** Cada cambio de este documento se valida
  con `bench/overhead.nim`.
- **Cache global de statements.** El cache es por conexión; compartirlo entre
  lanes requiere locks y no es el modelo de siphon.

## Preguntas abiertas

- Tamaño y política del cache: 64, 128, LRU o clock.
- ¿Invalidar por DDL detectado o solo por `clearStatementCache` explícito?
- ¿`ResultSet` reemplaza a `Row` o convive?
- ¿Decoder genérico (sin codegen) alcanza, o hace falta `fromRow` por modelo?
- ¿Cuál es el presupuesto de memoria por request/result set?

## Reproducir

```sh
cd siphon
NIMONY=$HOME/Scripts/nimony/bin/nimony ./ci/check.sh
$HOME/Scripts/nimony/bin/nimony c -r bench/overhead.nim
```

Los números varían por máquina y carga. La comparación válida es antes/después
en la misma máquina, no un número absoluto contra otro lenguaje.
