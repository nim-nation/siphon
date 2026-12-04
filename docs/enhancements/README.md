# Enhancements

Cambios de siphon que van más allá de la v0.1. Cada documento describe el
problema, el diseño, las invariantes y cómo se verifica.

| Documento | Estado | Tema |
|---|---|---|
| [dialect-separation.md](dialect-separation.md) | implementado | AST neutral, dialecto aislado |
| [query-performance.md](query-performance.md) | propuesto | cache de statements, ResultSet, decoder |

Regla: un enhancement implementado actualiza su documento y `ci/check.sh`
codifica la invariante que introdujo. Un enhancement propuesto no se considera
terminado hasta que su criterio de aceptación se mide con el benchmark.
