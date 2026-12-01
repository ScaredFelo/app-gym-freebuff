# PROGRESS 02.2 — Integridad de identidades y series duplicadas

**Proyecto:** AppGym (iOS · SwiftUI · SwiftData)
**Rama:** `main`
**HEAD de referencia:** `0ee1e3ca52282a86858c2545ba73ee9a835cc259`
**Esquema SwiftData:** V7 (sin cambios)
**Alcance:** auditoría de los cuatro tipos de UUID, corrección de la deduplicación de series en `WorkoutHistoryDetailBuilder` y diagnóstico explícito de conflictos.

> **Aviso de verificación.** Entorno Windows sin macOS, Xcode, Swift, `swiftc` ni `xcodebuild`. **No se ha compilado** el proyecto, **no se han ejecutado** las 716 pruebas XCTest y **no se ha validado visualmente** la interfaz. Todo lo que sigue es análisis estático del código real, salvo donde se indique lo contrario.

---

## 1. FASE A — Auditoría de identidades

### 1.1 Tabla obligatoria

| Identidad | Dónde se genera | Dónde se reutiliza | Riesgo detectado |
|---|---|---|---|
| **`Exercise.id`** | `Exercise.init(id: UUID = UUID(), …)` (`Models/Exercise.swift:171`). Creación manual (`Views/ExerciseEditor*`, `EditExercise`), siembra del catálogo (`MockDataGenerator.makeExercise`, línea 471, **sin** `id` explícito), generación de rutinas (`RoutineService.resolveExercise`, línea 388), e importación de rutinas compartidas (`RoutineImportService.makeExercise`, línea 522). | `RoutineExercise.exercise`, `WorkoutSetLog.exercise`, `WorkoutExerciseRecord.exerciseID`, `ExerciseMuscleProvenance.exerciseID`, DTO `ExerciseBackupDTO.id`. Se **comparte la referencia**, nunca se copia el UUID a un objeto distinto. | **Ninguno demostrado.** La restauración conserva el UUID del archivo (`BackupManager.create(snapshot:id:)`, línea 1789) y lo resuelve con `ExerciseLookup.byID`, de modo que dos snapshots con el mismo UUID apuntan al **mismo** objeto. Dos rutinas que describan el mismo UUID con contenidos distintos se rechazan antes de escribir (`duplicateExerciseIDWithDifferentContent`, línea 999). |
| **`RoutineExercise.id`** | `RoutineExercise.init(id: UUID = UUID(), …)` (`Models/Routine.swift:65`). Apariciones creadas en `EditRoutineView` (línea 167), `ActiveWorkoutViewModel.addExercise` (línea 321), `RoutineService.createGeneratedRoutines` (línea 289), `RoutineImportService` (línea 444), `MockDataGenerator` (línea 416). Copia en `ActiveWorkoutViewModel.copyOfRoutineExercise` (línea 1552) **sin** `id`, es decir, identidad nueva. | `WorkoutSetLog.routineExerciseID`; `WorkoutExerciseRecord.id` (en `buildExerciseRecords` se usa `firstLog.routineExerciseID` como identidad del registro); DTO `RoutineExerciseBackupDTO.id`. | **Ninguno demostrado.** Un `RoutineExercise` restaurado conserva `exerciseDTO.id` y la validación rechaza ids repetidos **en toda la copia** (`duplicateRoutineExerciseID`, `BackupManager:1097`). Duplicar una rutina no reutiliza ids. **Hipótesis no verificable aquí:** un archivo manipulado a mano podría traer ids repetidos, pero la validación lo bloquea antes de insertar. |
| **`WorkoutSetLog.id`** | `WorkoutSetLog.init(id: UUID = UUID(), …)` (`Models/WorkoutSession.swift:164`). Se crea al completar una serie (`ActiveWorkoutViewModel.toggleSetCompletion`, línea 525) y al restaurar series de una sesión activa (`restoreCompletedSets`, línea 1387). Restauración de copia: `id: setDTO.id` (`BackupManager:1852`). | `WorkoutSetRecord.id` en `WorkoutMetricsCalculator.buildExerciseRecords` (línea 382); `SetInputState.existingLog` (estado en memoria, no persistido). | **Ninguno demostrado.** `buildSetStates` (línea 174) vuelve a enlazar los logs persistidos por `routineExerciseID` + `setNumber`, por lo que `restoreCompletedSets` no crea un log nuevo si ya existe. La validación de copia rechaza `duplicateSetID` global (línea 1453). |
| **`WorkoutSetRecord.id`** | `WorkoutMetricsCalculator.buildExerciseRecords` usa **`log.id`**; `BackupManager.insertSession` usa **`setDTO.id`**, el mismo del log restaurado. | Identidad de la serie en `WorkoutHistoryDetailBuilder`; deduplicación y detección de conflictos. | **Reutilizar `WorkoutSetLog.id` es correcto y deliberado:** representa la misma serie real en el mismo dominio de identidad, y permite que el historial deduplique por identidad sin heurísticas. Los UUID duplicados entre registros serializados solo pueden venir de datos corruptos o heredados: la copia actual los rechaza (`duplicateSetID`). |

### 1.2 Riesgos demostrados, hipótesis y no verificables

- **Demostrado por el código (defecto de lectura, no de escritura):**
  1. `mergedSets` no recordaba los UUID serializados ya incorporados; solo comparaba contra los logs. Dos registros vinculados al mismo grupo con la misma serie podían añadirla dos veces (**confirmado**, ver §2.1).
  2. `isRepresented()` devolvía `true` en la **primera** coincidencia temporal y no podía distinguir una coincidencia única de una ambigua (**confirmado**, ver §2.3).
- **Hipótesis descartadas:** creación de dos `Exercise` con el mismo UUID; duplicación de rutinas reutilizando ids; importación/restauración insertando ids repetidos. Las tres rutas generan identidad nueva o pasan por una validación que rechaza duplicados.
- **Riesgo no verificado:** bases de datos ya existentes con datos anteriores a esa validación. No hay evidencia en el código de que existan, y este equipo no puede consultar una base real. La corrección los trata de forma conservadora (conflicto visible, sin descartar series).

No se ha encontrado ninguna ruta que produzca UUID duplicados reales en los flujos actuales de creación, duplicación, importación o restauración. **Por eso no se modifica ninguno de esos flujos (FASE D).**

---

## 2. FASE B — Corrección de `mergedSets()`

### 2.1 Defecto confirmado

```swift
var logIDs: Set<UUID> = Set<UUID>()      // solo logs
...
guard !logIDs.contains(set.id) else { continue }
```

El conjunto `logIDs` solo contenía los UUID de los `WorkoutSetLog` del grupo. Al recorrer **varios** `WorkoutExerciseRecord` vinculados al mismo bloque, el mismo `WorkoutSetRecord.id` se añadía una vez por registro. La comprobación no era global al grupo, tal como señalaba la revisión.

### 2.2 Solución

`mergedSets` mantiene ahora dos índices durante **toda** la fusión del grupo:

```swift
var logEntryIndexByID: [UUID: Int] = [:]            // identidad de los logs
var serializedEntryIndexByID: [UUID: Int] = [:]     // identidad serializada ya incorporada
```

Orden de decisión para cada serie serializada:

1. **UUID ya incorporado desde otro registro serializado**
   - mismo contenido (peso, repeticiones, número de serie e instante) → **una única representación**;
   - contenido distinto → **no se elige una versión**: se conserva la ya mostrada y se le adjunta un `WorkoutHistorySetConflict` de tipo `.sharedIdentity` con **todas** las versiones.
2. **UUID ya presente en un log del grupo** → la identidad manda: no se añade otra representación. Si los valores guardados difieren, se registra `.divergentValues` con ambas versiones (nada se descarta en silencio).
3. **Sin identidad compartida** → correspondencia temporal (ver §2.3). Solo se deduplica con **un candidato único y valores coherentes**.

La deduplicación ya no depende de peso, repeticiones, número de serie ni tiempo por separado: la identidad tiene prioridad y esos campos solo confirman coherencia.

### 2.3 `isRepresented()` → `temporalMatch()`

La función booleana se sustituye por un resultado de tres estados:

```swift
private enum TemporalMatch {
    case none                 // 0 candidatos  → se conserva la serie
    case single(Int)          // 1 candidato   → dedupe si peso y reps coinciden
    case ambiguous([Int])     // >1 candidatos → se conserva y se diagnostica
}
```

- **0 candidatos:** la serie serializada se conserva (no hay nada que la represente).
- **1 candidato:** se considera representada **solo** si peso y repeticiones coinciden. Si difieren, la serie se conserva y se marca `.divergentValues` (no se puede demostrar que sea la misma serie).
- **Más de 1 candidato:** no se elige ninguno; la serie se conserva y se marca `.ambiguousTemporalMatch(candidates:)` con los candidatos como variantes.

La tolerancia de 2 segundos sigue siendo auxiliar: solo interviene después de descartar identidad compartida y nunca decide por sí sola cuando hay varios candidatos.

### 2.4 Modelo de conflicto

```swift
struct WorkoutHistorySetVariant { id, weight, reps, setNumber, completedAt, source, label }
struct WorkoutHistorySetConflict { kind, variants }
enum Kind { case sharedIdentity, ambiguousTemporalMatch(candidates: Int), divergentValues(candidates: Int) }
```

- El UUID persistido **no se sustituye** ni se regenera.
- `WorkoutHistorySetDetail.conflict` es un diagnóstico de lectura: no se persiste ni cambia el esquema.
- `WorkoutHistorySessionDetail.conflictingSetCount` permite comprobar el resultado desde los tests y desde cualquier consumidor.
- La vista `WorkoutSessionHistoryView` marca la serie con `!` en la columna de estado y muestra, bajo la fila, el motivo y las versiones (`PESO · reps · kg`). Es un diagnóstico visible, no un descarte silencioso.

### 2.5 Series reales diferentes

No se colapsan dos series por compartir valores:

- Los logs se deduplican únicamente por `id` (en `logGroups`).
- Las series serializadas se deduplican por `id` o por un candidato temporal **único** con valores idénticos.
- Dos logs con el mismo peso, repeticiones, número de serie y hora se conservan ambos (test `testDifferentSetsWithIdenticalValuesAreBothKept`).

---

## 3. FASE C — Agrupación de ejercicios

Se revisó la prioridad de `groupingIdentity` y `buildExerciseRecords` con los casos indicados.

| Caso | Comportamiento actual | ¿Cambio? |
|---|---|---|
| Mismo `Exercise.id` en dos apariciones con `routineExerciseID` distinto | Dos grupos (`appearance:`) y dos `WorkoutExerciseRecord` separados | No |
| Mismo `Exercise.id`, sin `routineExerciseID` | Un único grupo. No hay información para demostrar que son apariciones distintas | No |
| Varias apariciones posibles del mismo ejercicio | Se distinguen por `routineExerciseID`, que el entrenamiento activo escribe siempre al registrar la serie | No |
| Varios `WorkoutExerciseRecord` con el mismo nombre | Se vinculan por `Exercise.id`, por UUID de serie compartido o por franja horaria; el nombre solo se usa si **ninguna** fuente tiene identificador | No |
| Intervalos temporales coincidentes | Empate de puntuación ⇒ **no se vincula**; el registro se conserva como bloque propio | No |
| Información insuficiente | Separación conservadora | No |

**Justificación de no cambiar la prioridad:** el único caso que fusiona dos apariciones es la ausencia de `routineExerciseID`, y en ese escenario el modelo no conserva ninguna evidencia que permita separarlas (mismo ejercicio, mismas series, sin referencia de aparición). Introducir una heurística por huecos temporales podría partir un bloque legítimo y duplicar series, justo lo contrario del objetivo. Se deja documentado como limitación de los datos de origen, no como defecto del constructor. La alternativa —inventar identidades persistentes— está prohibida por la fase.

`buildExerciseRecords` agrupa por `routineExerciseID` → `Exercise.id` → `log.id`, coherente con el constructor. No se modifica en esta fase.

---

## 4. FASE D — Creación e importación

No se ha modificado ningún flujo de creación, duplicación, importación o restauración, porque la auditoría **no ha demostrado** ningún defecto en ellos:

- Los inicializadores generan identidad nueva por defecto.
- Las copias de rutina y de apariciones no reutilizan ids.
- La restauración conserva los UUID del archivo y valida colisiones globales de carpeta, ejercicio, rutina, aparición, sesión, registro de ejercicio y serie (`BackupManager.validate`, líneas 912–1470).
- La fusión de duplicados mueve referencias y elimina duplicados; no crea ejercicios nuevos.

No se regenera ningún UUID histórico ni se altera ninguna relación.

---

## 5. FASE E — Pruebas añadidas

`AppGymTests/ProgressIdentityIntegrityTests.swift` (nuevo, **10 pruebas**):

| # | Prueba | Comprueba |
|---|---|---|
| E.1 | `testSharedSerializedUUIDWithSameContentAppearsOnce` | Dos registros con la misma serie y contenido idéntico → una sola representación, sin conflicto |
| E.2 | `testSharedSerializedUUIDWithConflictingContentKeepsBothVariants` | Mismo UUID con 60 kg × 8 y 70 kg × 6 → conflicto `.sharedIdentity`, dos variantes, UUID intacto |
| E.3 | `testUniqueTemporalMatchIsRepresentedOnce` | Un único log a 1,5 s con valores coherentes → no se añade una segunda serie |
| E.4 | `testAmbiguousTemporalMatchKeepsSerializedSet` | Dos logs candidatos → la serie serializada se conserva y se marca `.ambiguousTemporalMatch(candidates: 2)` |
| E.5 | `testDifferentSetsWithIdenticalValuesAreBothKept` | Mismo peso, reps, número de serie y tiempo con UUID distintos → dos series |
| E.6 | `testTwoAppearancesKeepTheirSetsSeparate` | Dos `routineExerciseID` del mismo `Exercise.id` → dos bloques con sus series |
| E.7 | `testExercisesWithEqualNamesAreNotMerged` | Dos ejercicios con el mismo nombre y UUID distinto → dos bloques |
| E.8 | `testSerializedRecordIdentifiersAreUniquePerSession` | La serialización real produce ids de registro únicos y 5 UUID de serie únicos, iguales a los de sus logs |
| E.8 | `testCopyingRoutineAppearanceGetsFreshIdentity` | `copyOfRoutineExercise` genera identidad nueva y conserva el ejercicio del catálogo y su configuración |
| — | `testStaleSerializedValuesDoNotDuplicateTheLog` | Un respaldo con la identidad de un log y otros valores no duplica la serie y deja constancia del desvío |

Las pruebas de PROGRESS 02 y 02.1 **no se han modificado, eliminado ni debilitado**. No se usa `XCTSkip` ni se reduce ninguna aserción.

**Recuento real:** `grep -rn "func test" --include=*.swift AppGymTests | wc -l` → **716**. `EXPECTED_TESTS` actualizado a `"716"` en sus dos puntos (líneas 4072 y 4180) y `AGENTS.md` con el nuevo objetivo y la descripción de las 10 pruebas.

---

## 6. Archivos modificados

| Archivo | Cambio |
|---|---|
| `Services/WorkoutHistoryDetailBuilder.swift` | Modelo de conflicto (`WorkoutHistorySetVariant`, `WorkoutHistorySetConflict`), deduplicación global por grupo, `temporalMatch` de tres estados, `conflictingSetCount`; `isRepresented` eliminado |
| `Views/Components/WorkoutSessionHistoryView.swift` | Marca `!` y diagnóstico visible con las versiones en conflicto |
| `AppGymTests/ProgressIdentityIntegrityTests.swift` | **Nuevo**: 10 pruebas |
| `.github/workflows/build.yml` | `EXPECTED_TESTS` 706 → 716 (2 puntos) |
| `AGENTS.md` | Objetivo de 716 tests y descripción de PROGRESS 02.2 |

Sin cambios en modelos, esquema, migraciones, ventana de actividad, fallback de cardio, mapa muscular, cálculos de volumen ni rutinas protegidas. El parche contra HEAD incluye también los archivos de PROGRESS 02/02.1 que siguen sin commit, como en la entrega anterior.

---

## 7. Verificación realizada

### 7.1 Estática (ejecutada)

- `git diff --check` → exit 0.
- `git apply --stat FULL_DIFF.patch` → 16 archivos, 4028 inserciones, 27 eliminaciones.
- `git apply --check --reverse FULL_DIFF.patch` → exit 0.
- 26 bloques `@@`, sin archivos duplicados ni artefactos dentro del parche.
- `grep -c "6F0E1A10-" FULL_DIFF.patch` → 0 (ninguna rutina protegida tocada).
- Referencias a esquema en el parche: solo `AppSchemaV7` (tests y documentación).
- Contador de tests 716; `EXPECTED_TESTS` 716 en ambas ubicaciones.
- Delimitadores `()[]{}` equilibrados en los tres archivos Swift modificados/nuevos.
- Revisión manual del flujo completo de `mergedSets`, `temporalMatch`, `link` y de la vista.

### 7.2 NO realizada

- Compilación real en Xcode.
- Ejecución de XCTest (0/716 ejecutados realmente).
- GitHub Actions (no ejecutado ni simulado).
- Validación visual del historial en simulador.
- Consulta a una base de datos real con historial para comprobar si existen datos heredados con UUID duplicados.

---

## 8. Riesgos y limitaciones conocidos

1. **Alcance de la deduplicación:** es global dentro del grupo de ejercicio, no entre grupos distintos. Dos registros vinculados a ejercicios diferentes con el mismo UUID de serie no se deduplican entre sí (no hay ruta demostrada que lo produzca y fusionarlos ocultaría un error de datos).
2. **Conflicto visible, no resolución automática:** una serie con UUID compartido y contenidos distintos se muestra una vez con todas sus versiones. La app no elige ni reescribe el dato.
3. **Tolerancia de 2 s:** sigue siendo auxiliar. En datos heredados con marcas de tiempo separadas por más de 2 s y sin UUID compartido, una serie podría aparecer dos veces; se prefiere conservar antes que descartar.
4. **Series serializadas sin identificador estable** (copias antiguas) siguen dependiendo de número de serie + instante único.
5. **Sin validación en ejecución:** cualquier error de compilación o de aserción solo se detectará en macOS/GitHub Actions.

---

## 9. Criterios de aceptación

| # | Criterio | Estado |
|---|---|---|
| 1 | Investigados los cuatro tipos de UUID | Cumplido (§1) |
| 2 | Determinado si hay defecto real de creación/restauración | Cumplido: no demostrado; validación existente documentada |
| 3 | Las series serializadas no se añaden dos veces por compartir UUID | Cumplido (§2.2) |
| 4 | Conflictos con contenido distinto sin pérdida silenciosa | Cumplido (§2.4) |
| 5 | Coincidencias temporales ambiguas no eliminan series | Cumplido (§2.3) |
| 6 | Series reales distintas con valores idénticos se conservan | Cumplido |
| 7 | Apariciones distintas no se mezclan cuando hay información | Cumplido (E.6) |
| 8 | Pruebas nuevas y anteriores preservadas | Cumplido: 716, sin eliminaciones |
| 9 | Esquema V7 y datos históricos intactos | Cumplido: sin cambios de modelo |
| 10 | Entregables generados | Cumplido |

**Sin commit, sin push, sin reset, sin clean y sin borrado de datos.**
