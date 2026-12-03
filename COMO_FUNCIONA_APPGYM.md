# AppGym — Cómo funciona la app (documento de contexto)

Este documento explica la arquitectura, los datos, los flujos y las reglas de **AppGym**, una app iOS de entrenamiento de fuerza escrita en **SwiftUI + SwiftData** con arquitectura **MVVM**.

Está pensado para pegarse como contexto en otra herramienta (por ejemplo ChatGPT) antes de pedir una implementación, de modo que la propuesta respete la estructura real del proyecto.

> Documento descriptivo del estado actual del código. No sustituye a `AGENTS.md`, que contiene las reglas obligatorias del proyecto.

---

## 1. Qué es la app

AppGym permite:

- Elegir una **organización de entrenamiento** (plan automático W/L/U, constructor de semana asistido, rutinas propias) mediante un onboarding.
- Tener un **catálogo de ejercicios** con perfil biomecánico (músculos principales/secundarios, compuesto o aislamiento, straps, descanso, rangos de repeticiones).
- **Editar rutinas** (crear, renombrar, sustituir/añadir/quitar ejercicios, series, repeticiones, peso, descanso, notas), agruparlas en **carpetas**, archivarlas y compartirlas por archivo.
- Ejecutar un **entrenamiento activo** con registro de series, temporizador de descanso (por tiempo o por caída de pulsaciones), cronómetro para isométricos, referencias “ghost” del historial, Live Activity, Dynamic Island y modo Big Picture.
- Registrar **cardio** por tiempo (cinta, bici, elíptica, remo, escaleras, comba).
- Leer **pulsaciones** de AirPods/Apple Watch vía HealthKit o de una banda BLE estándar.
- Ver **Progreso**: volumen semanal por músculo (ventana móvil de 7 días), calendario mensual de sesiones, mapa anatómico, récords personales e historial detallado.
- **Exportar/restaurar copias de seguridad** JSON y recibir rutinas/splits compartidos.

La interfaz está **en español**, con rótulos técnicos en mayúsculas y códigos tipo `PR.01`, `LOG.02`, `RT.03`.

---

## 2. Stack, targets y estructura

- **Lenguaje/UI:** Swift 5 (modo de lenguaje), SwiftUI, SwiftData, Combine (`ObservableObject` + `@Published`), Charts, ActivityKit, WidgetKit, HealthKit, CoreBluetooth, AVFoundation, UserNotifications.
- **Deployment target:** iOS 17.0. Hay código con `#available(iOS 26.0, *)` y `#if compiler(>=6.2)` para APIs nuevas.
- **Proyecto generado con XcodeGen** a partir de `project.yml` (`xcodegen generate`). El `.xcodeproj` es un artefacto; la fuente de verdad es `project.yml` + el esquema declarado en él.
- **Targets:**
  - `AppGym` (app, `com.jordiferres.appgym`), frameworks HealthKit, CoreBluetooth, ActivityKit.
  - `AppGymTests` (`bundle.unit-test`, hosted por la app), XCTest.
  - `AppGymWidgets` (extensión WidgetKit + Live Activity, `com.jordiferres.appgym.widgets`), que comparte `Widgets/`, `Attributes/WorkoutActivityAttributes.swift`, `Theme/` y `Services/WidgetStreakStore.swift`.
- **Entitlements:** HealthKit (+ background delivery) y App Group `group.appgym.shared` (la app escribe el snapshot de racha y el widget lo lee).
- **Background modes:** `audio` (campana de descanso con pantalla bloqueada) y `bluetooth-central` (banda de pulso). `workout-processing` está declarado con una nota de revisión pendiente.
- **Document types:** `.appgymroutine` (`com.jordiferres.appgym.routine`) y `.appgymsplit` (`com.jordiferres.appgym.split`), ambos `public.json`, con `LSSupportsOpeningDocumentsInPlace`.

### Carpetas

```
App.swift                     punto de entrada, esquema versionado y arranque
Attributes/                   WorkoutActivityAttributes (contrato de la Live Activity)
Models/                       entidades SwiftData y enums del dominio
Services/                     lógica de negocio, persistencia, importación, análisis
ViewModels/                   estado de pantalla (MVVM)
Views/                        pantallas SwiftUI
Views/Components/             componentes reutilizables (mapa muscular, timer, charts…)
Views/Onboarding/             flujo de configuración de rutinas
Views/Modifiers/              modificadores (big picture, teclado)
Theme/                        paleta, tipografía y componentes del HUD "Endfield"
Widgets/                      Live Activity y widget de racha
Resources/                    ExerciseCatalog.json (catálogo empaquetado)
AppGymTests/                  XCTest (834 pruebas esperadas)
project.yml                   definición XcodeGen
.github/workflows/build.yml   build Release + IPA + XCTest + puerta de calidad
```

Archivos de datos en la raíz: `Catálogo de Rutinas y Ejercicios Gym - Modificado.xlsx` y `logica_rutines_gym_complet.xlsx` (origen del catálogo y de la matriz de splits; la app consume los JSON ya generados en `Resources/`).

---

## 3. Arranque (`App.swift`)

### 3.1 Contenedor tolerante a fallos

`StoreBootstrap.makeContainer(storeURL:)` abre un `ModelContainer` con:

- `Schema(versionedSchema: AppSchemaV8.self)`
- `migrationPlan: AppMigrationPlan.self`
- configuración por defecto en producción (disco), en memoria si es el **host de XCTest** y no se pasa `storeURL`, o en la URL indicada (tests de migración con store temporal).

Si falla la apertura/migración **no se crea una base vacía ni se abre en memoria**: se devuelve `Outcome(container: nil, failure:)`, se guarda el detalle en `UserDefaults` (`AppGym.StoreBootstrap.lastOpenError`) y la app muestra `StoreRecoveryView`, que solo explica el problema, muestra cuántos archivos de store siguen en disco (`default.store`, `-shm`, `-wal`) y permite reintentar. Los archivos originales no se mueven ni se borran nunca.

`TestEnvironment.isTestHost` detecta el host de XCTest (`NSClassFromString("XCTestCase") != nil` o variables `XCTestConfigurationFilePath` / `XCTestBundlePath` / `XCTestSessionIdentifier` presentes) y exige `#if DEBUG`. En ese caso no se ejecutan tareas de arranque ni se publica el widget.

### 3.2 Esquema versionado y migraciones

Definidos en `App.swift`:

| Versión | Qué introduce | ¿Etapa de migración? |
|---|---|---|
| `AppSchemaV1` | Ejercicios, rutinas, apariciones, sesiones, series | ancla |
| `AppSchemaV2` | `Routine.isArchived` | no (misma forma de modelos que V1) |
| `AppSchemaV3` | texto muscular original del catálogo | no |
| `AppSchemaV4` | `Routine.sourceRaw` | no |
| `AppSchemaV5` | entidad `AssistedWeekPlan` | sí (V1 → V5) |
| `AppSchemaV6` | entidad `RoutineFolder` | sí (V5 → V6) |
| `AppSchemaV7` | entidad `ExerciseMuscleProvenance` | sí (V6 → V7) |
| `AppSchemaV8` | entidad `WorkoutSessionRoutineLink` | sí (V7 → V8) |

`schema` = V8. `AppMigrationPlan.schemas` = `[V1, V5, V6, V7, V8]` y `stages` = las cuatro etapas ligeras encadenadas.

**Regla crítica del proyecto:** todas las versiones de esquema comparten las **clases vivas** de los modelos. Si se añade una propiedad a un modelo existente, cambia a la vez el checksum de V1…V8 y SwiftData aborta con `Duplicate version checksums across stages detected`. Por eso, desde V5 en adelante, **cada evolución del esquema añade una entidad nueva** (tabla nueva) en lugar de columnas nuevas:

- `RoutineFolder` guarda la pertenencia como UUID serializados (no relación).
- `ExerciseMuscleProvenance` guarda marcas por `Exercise.id` (no columnas en `Exercise`).
- `WorkoutSessionRoutineLink` guarda `sessionID` + `routineID` (no relaciones).

**Para añadir una versión futura:**
1. Si cambia la forma del esquema, crear `AppSchemaVN` con `AppSchemaV(N-1).models + [NuevaEntidad.self]`, añadirla a `schemas` y su `.lightweight(fromVersion:toVersion:)` a `stages`.
2. Si no cambia la forma, **no** añadir etapa (un checksum repetido impide abrir el contenedor).
3. Añadir pruebas de migración reales sobre un store temporal en disco.

### 3.3 Tareas de arranque (una vez por proceso)

`AppGymApp.runLaunchTasksOnce(container:)`, en orden:

1. `MockDataGenerator.seedIfNeeded` — siembra catálogo + 5 rutinas personales.
2. Persistir lo pendiente del sembrado (si no se puede guardar, no se migra).
3. `ExerciseKnowledgeService.runCatalogMigrationsIfNeeded` — migración de procedencia → v1 (grupos/rangos) → v2 (solo si v1 quedó persistida).
4. `ExerciseKnowledgeService.alignStrapsWithKnowledgeIfNeeded`.
5. `MockDataGenerator.seedMissingCatalogExercisesIfNeeded`.
6. `MockDataGenerator.seedCardioAndIsometricExercisesIfNeeded`.
7. `unifyDuplicateExercises` — `ExerciseDuplicateService.mergeIfNeeded` (con contexto propio; antes se persiste lo pendiente del contexto compartido).
8. `MockDataGenerator.applyRoutineTableUpdateIfNeeded`.
9. `MockDataGenerator.classifyLegacyRoutineSourcesIfNeeded`.
10. `MockDataGenerator.alignCatalogEquipmentIfNeeded`.
11. `WorkoutSessionCleanup.closeStaleSessions(context:keeping:)` con el `activeWorkoutID` guardado.
12. `WidgetStreakStore.refresh(modelContext:)`.

Además: `.onOpenURL` entrega archivos a `RoutineImportCoordinator`; al volver a `.active` se refresca el snapshot del widget si tiene más de 30 s.

---

## 4. Modelo de datos

### 4.1 `Exercise` (catálogo)

Campos relevantes: `id`, `name`, `muscleGroupRaw` (grupo objetivo, derivado del primer músculo principal), `equipmentTypeRaw`, `requiresStraps`, `trackingModeRaw` (`reps` / `seconds` / `minutes`), `targetRepsMin/Max`, `defaultRestConditionData` (JSON de `RestCondition`), `isCompound`, `primaryMusclesRaw` / `secondaryMusclesRaw` (listas serializadas con `|`), `catalogPrimaryMusclesText` / `catalogSecondaryMusclesText` (texto original del catálogo), textos de ayuda (`whyGoodExercise`, `whyBadExercise`, `whenRecommended`, `whenNotRecommended`), `notes`, y marcas de personalización `hasCustomRequiresStraps`, `hasCustomEquipment`, `hasCustomRestCondition`.

Relación: `logs: [WorkoutSetLog]` con **`deleteRule: .cascade`** e inversa `WorkoutSetLog.exercise`.

Propiedades `@Transient` derivadas: `muscleGroup`, `equipmentType`, `trackingMode`, `targetRangeLabel`, `defaultRestCondition`, `primaryMuscles`, `secondaryMuscles`, `hasDefaultTargetReps`.

Rangos objetivo por defecto: compuesto `6–8`, aislamiento `8–10` (el antiguo `8–12` se reconoce como valor por defecto).

### 4.2 `Routine` y `RoutineExercise`

`Routine`: `id`, `name`, `isTemplate` (semántica: `true` = rutina del plan activo visible; `false` = rutina temporal del entreno libre), `sourceRaw` (`automatic` / `assisted` / `manual`), `sortOrder`, `isArchived`, `exercises: [RoutineExercise]` con `.cascade`.

`RoutineExercise`: `id`, `exercise: Exercise?`, `defaultSets`, `targetRepsMin/Max`, `sortOrder`, `defaultWeight`, `restSeconds`, `notes`, `hasCustomRest`. Sustituir el ejercicio se hace con `replaceExercise(with:)`, que conserva identidad y configuración.

Las rutinas nunca se borran para “aplicar un plan nuevo”: se **archivan** (`isArchived`).

### 4.3 `WorkoutSession` y `WorkoutSetLog`

`WorkoutSession`: `id`, `startDate`, `endDate?` (una sesión en curso tiene `endDate == nil`), `totalVolumeKg`, `routineName` (**descriptivo**, no identidad), `bpmSamplesData?`, `exerciseRecordsData?`, `setsCompleted: [WorkoutSetLog]` (`.cascade`).

Estructuras serializadas en JSON dentro de `Data`:

- `BPMSample` (`id`, `timestamp`, `bpm`).
- `WorkoutExerciseRecord` (`id`, `exerciseID?`, `exerciseName`, `exerciseStartTime`, `exerciseEndTime`, `sets: [WorkoutSetRecord]`).
- `WorkoutSetRecord` (`id`, `setNumber`, `weight`, `reps`, `setCompletedTime`, `restDuration`).

La lectura de datos ilegibles devuelve lista vacía (no rompe la UI) y la **escritura es no destructiva**: si falla la codificación se conserva el valor anterior.

`WorkoutSetLog`: `id`, `date`, `workoutStartDate`, `weight`, `reps`, `targetRepsMin/Max`, `isCompleted`, `routineExerciseID?`, `setNumber?`, `exercise?`, `session?`. Es el registro individual y persistido que alimenta volumen, récords y mapas musculares.

Utilidades: `WorkoutSession.isFinishedWorkout` (`endDate != nil`), `WorkoutDayCalendar` (gregoriano, `es_ES`, semana empieza en lunes, zona horaria actual, recién construido en cada acceso), `WorkoutDayCatalog` (días marcados y sesiones del día, siempre ordenadas).

### 4.4 Entidades auxiliares

- **`ExerciseMuscleProvenance`** — `exerciseID`, `hasCustomPrimaryMuscles`, `hasCustomSecondaryMuscles`. Decide si una lista muscular puede ser rellenada por una migración. Se lee con `MuscleProvenanceStore` (`snapshot(in:)`, `flagsByExerciseID(in:)`), que **lanza `MuscleProvenanceError`**; un fallo nunca equivale a “sin personalización”.
- **`WorkoutSessionRoutineLink`** — `sessionID`, `routineID`. Sin `@Attribute(.unique)` a propósito: la unicidad la valida `WorkoutSessionRoutineLinkStore.record`, que rechaza una segunda rutina distinta o filas contradictorias. Borrar una rutina no borra la relación (es historial).
- **`RoutineFolder`** — `id`, `name`, `sortOrder`, `routineIDsData` (UUID serializados, orden de incorporación). Una rutina está en cero o una carpeta; nunca hay `deleteRule` entre carpetas y rutinas.
- **`AssistedWeekPlan`** — semana del constructor asistido con los siete días serializados.
- **`CardioSessionSnapshot`** — estado recuperable de una sesión de cardio (en `CardioViewModel`/persistencia de cardio).

### 4.5 Enums del dominio (`Models/Enums.swift`, `MuscleGroup.swift`, `CardioType.swift`)

- `EquipmentType`: poleas, mancuernas, barra fija, discos para máquina, máquina selectorizada, multipower, barra olímpica, barra estándar, barra EZ, peso corporal, máquina de cardio y `pendingClassification`. `usesPlates` decide si se calculan discos; `baseWeight` usa el peso de barra configurado.
- `RoutineSource`: `automatic` / `assisted` / `manual`.
- `RestCondition`: `.timer(seconds:)` o `.bpmDrop(targetBpm:)`.
- `HeartRateDeviceType`: `airPods` (HealthKit) o `heartRateBand` (BLE).
- `ExerciseTrackingMode`: `reps` / `seconds` / `minutes` con etiquetas `REPS`, `SEG`, `MIN`.
- `MuscleGroup`: pecho, espalda alta/trapecio, dorsal, lumbar, **hombro** + tres porciones del deltoides (anterior, lateral, posterior), bíceps, tríceps, antebrazos, core, cuádriceps, isquios, glúteos, aductores, gemelos, cardio.
  - Las tres porciones comparten `anatomicalGroup == .shoulder`; el hombro es **un solo músculo** con tres porciones.
  - `normalizedPrimaryList`: como máximo una porción del deltoides por ejercicio.
  - `normalizedSecondaryList`: el hombro secundario siempre se guarda como `.shoulder` y se excluye lo que ya es principal.
  - `analysisIdentityRawValue(for:)`: recuperación y fatiga agrupan las porciones bajo “Hombro”.
  - `progressRows`: una sola fila de hombro en Progreso.
  - `mappedValue(for:)` traduce valores antiguos (`"Espalda"`, `"Hombros"`, `"Deltoides anterior / lateral"`…).
- `CatalogRoutine`: Arms, Chest+Back, Full body, Hamstrings, Legs, Lower, Pull, Push, Quads, Upper (coinciden con la columna «Rutina» del Excel).

---

## 5. Reglas de persistencia e integridad

### 5.1 Guardado

`PersistenceService` es el **único punto de guardado**:

- `save(_:operation:) -> Bool` — guarda y registra el error con la operación.
- `saveOrRollback(_:operation:) -> Bool` — si falla, hace `rollback()`.

No se usa `try? modelContext.save()` en vistas nuevas.

### 5.2 Borrado de ejercicios

`ExerciseDeletionService.delete` bloquea el borrado si:

- el ejercicio pertenece a alguna rutina (`blockedByRoutines(nombres)`),
- tiene series registradas (`blockedByHistory(n)`),
- no se pudo comprobar el uso (`blockedUnknown`),
- no se pudo leer su marca de procedencia (`provenanceUnavailable`),
- falla el guardado (`saveFailed`).

Ninguna comprobación modifica datos. Mensajes de alerta ya redactados en el propio enum.

### 5.3 Borrado de sesiones

`WorkoutSessionDeletionService.delete`:

1. limpia primero las relaciones `WorkoutSessionRoutineLink` (si falla → `linksUnavailable`, no se borra nada),
2. borra las series y la sesión,
3. guarda con `saveOrRollback` (`saveFailed` si falla).

Lo usan `ActiveWorkoutViewModel` (descartar entrenamiento) y `AnalyticsView` (borrar desde historial).

### 5.4 Limpieza de sesiones sin cerrar

`WorkoutSessionCleanup.closeStaleSessions(context:keeping:)` en el arranque:

- La consulta propaga el error (`readFailed`, no se toca nada).
- Antes de limpiar persiste cambios pendientes de otras tareas (`pendingChangesUnpersisted` si no puede).
- Sesión sin series: limpia sus relaciones y solo entonces la borra (`preservedSessionIDs` si la limpieza falla).
- Sesión con series: se cierra en la última marca real (`endDate = max(última serie, inicio)`) y se reconstruyen `exerciseRecords`.
- Un único guardado con rollback; si falla, `saveFailed` + `revertedSessionIDs` y **no** se anuncia nada como eliminado ni cerrado.
- Nunca toca la sesión que se va a reanudar (`keeping: activeWorkoutID`).

### 5.5 Rutinas iniciales y plantillas originales

Rutinas sembradas con UUID estables:

| Rutina | UUID |
|---|---|
| PUSH | `6F0E1A10-0001-4000-8000-000000000001` |
| PULL | `6F0E1A10-0002-4000-8000-000000000002` |
| LEGS | `6F0E1A10-0003-4000-8000-000000000003` |
| UPPER | `6F0E1A10-0004-4000-8000-000000000004` |
| LOWER | `6F0E1A10-0005-4000-8000-000000000005` |

Son **plantillas originales de AppGym**. `seededRoutineIdentifiers` solo sirve para reconocerlas al sembrar y en migraciones: **no** les da trato especial en la interfaz ni en la restauración. Su descubrimiento e incorporación mediante un easter egg se implementará en una fase futura; no forman parte de esta fase.

La restauración normal restaura **exactamente las rutinas contenidas en el backup**. No inserta automáticamente estas cinco si no aparecen en el archivo, no las conserva por encima de lo que declara la copia y no añade excepciones especiales en `BackupManager`. Las rutinas del usuario se restauran conforme al contenido del backup; las definiciones originales permanecen en el catálogo interno.

### 5.6 Reglas transversales

- Las lecturas que alimentan decisiones **propagan el error**; nunca se interpretan como “vacío”.
- Las migraciones abren su **propio `ModelContext`**; nunca escriben en el contexto de la UI.
- Las banderas de migración viven en `UserDefaults` y solo se marcan cuando el guardado se ha confirmado.
- Todo cambio de datos debe ser atómico: guardar o `rollback`.
- Los `@Query` no exponen errores de lectura; cuando el fallo importa se usa `ModelContext.fetch` (por ejemplo `MuscleProvenanceStore.snapshot`).

### 5.7 Coordinación de fotografías, copias y restauración

`PhysicalProgressOperationCoordinator.shared` es un acceso exclusivo **global del proceso** (un lease opaco, no un `isBusy` de pantalla). Protege el intervalo completo de las operaciones que pueden leer o modificar conjuntamente metadatos y archivos:

- `PhysicalProgressService`: crear registros con o sin fotos, añadir, sustituir o borrar fotos, borrar un registro y cambiar nota o medidas.
- `PhysicalProgressPhotoStorageService`: escritura, eliminación y sus variantes asíncronas directas.
- `BackupManager`: exportación normal y con Evolución Física, copia automática (`saveSafetyCopy`), preparación de archivos y restauración completa.

Las operaciones síncronas usan `tryAcquire` y fallan de inmediato con `operationInProgress` si el acceso está ocupado o hay solicitudes esperando; las asíncronas usan `acquire`, que devuelve el lease directamente si está libre y, si no, suspende la tarea en una cola FIFO de continuaciones hasta que el propietario lo libere o la tarea se cancele. No hay sondeo con `Task.yield`. La entrega y la cancelación se deciden bajo el mismo lock, y la continuación se reanuda fuera de él. `defer` libera el lease en éxito, error y cancelación. No se anida la adquisición: las funciones internas que ya tienen el lease usan `saveUncoordinated`/`removeIfPresentUncoordinated` y los métodos privados de backup. Esas variantes internas no deben llamarse desde una ruta nueva sin coordinación.

La copia automática mantiene el lease mientras obtiene los registros, lee todos los bytes, valida, serializa, escribe y vuelve a verificar el JSON v3. La restauración lo mantiene desde la copia automática hasta la preparación, el guardado y la limpieza posterior. El coordinador no transporta `ModelContext` ni entidades entre actores.

La suite declarada de 02.4.3 es 1.014 pruebas (180 de Evolución Física); el workflow conserva `EXPECTED_TESTS = 834` hasta autorización expresa.

Las pruebas de concurrencia esperan señales internas de encolado o concesión. No usan `sleep` ni `Task.yield` como sincronización; esos observadores son instrumentación interna y no forman parte de la API de producción.

---

## 6. Navegación y pantallas

`MainTabView` define `AppTab` y cuatro pestañas, cada una dentro de su `NavigationStack`:

1. **Rutinas** (`RoutineListView`) — `RoutineCollectionScreen(scope:)` con dos ámbitos: `.mainList` y `.folder(UUID)`.
2. **Ejercicios** (`ExerciseListView`).
3. **Progreso** (`AnalyticsView`).
4. **Configuración** (`SettingsView`).

`MainTabView` también:

- restaura un entrenamiento activo (ver §7.6) en un `fullScreenCover` con `interactiveDismissDisabled`,
- pide autorización de HealthKit al aparecer si el dispositivo configurado es AirPods,
- escucha `importCoordinator.revealRoutines` para saltar a la pestaña Rutinas tras importar.

### 6.1 Rutinas

- Lista ordenada por `sortOrder` y nombre; muestra rutinas activas (`isTemplate && !isArchived`).
- **Carpetas**: crear, renombrar, mover rutina; hojas gestionadas con un único `.sheet(item:)` (`RoutineListSheet`).
- **Previsualización** (`RoutinePreviewSheetView` + `RoutinePreviewViewModel`): hoja de ruta con posición, series, repeticiones, descanso, carga y notas cuando existen, más la estimación de duración media del historial. La selección usa una identidad nueva en cada apertura. Abrirla **no crea sesiones ni modifica la rutina**.
- **Iniciar entrenamiento**: `RoutineWorkoutStarter.start` (único punto de creación de sesión), con bloqueos si ya hay entrenamiento activo.
- **Editar rutina** (`EditRoutineView`), sustituir/añadir quitar ejercicios, compartir (`RoutineSharePickerView`), archivar/eliminar según `RoutineService.DeletionPolicy`.

### 6.2 Ejercicios

- `ExerciseListView` con chips de filtro (`ExerciseFilterState`, compartido con el selector de sustitución), lista, detalle (`ExerciseDetailSheetView`) y edición (`ExerciseSettingsView`).
- Alta de ejercicio y fusión de duplicados (ver §12).
- El editor trabaja con **borrador local** y guarda de forma transaccional (`ExerciseSettingsSaveService`); mientras la procedencia no está disponible (`.idle`, `.loading`, `.failed`) el formulario queda en solo lectura.

### 6.3 Progreso

`AnalyticsView` (dentro de `ScrollView` sobre `TechnicalGridBackground`) muestra:

1. **Volumen semanal por músculo** (`WeeklyMuscleVolumeBarChart`, `WeeklyMuscleVolumeService`) en la ventana de 7 días.
2. **Calendario mensual** (`MonthlyCalendarPagerView`), con días marcados según `WorkoutDayCatalog` y hoja por día (`WorkoutDaySelection`).
3. **Mapa anatómico** de los últimos 7 días (`ProgressMuscleMapSection`, `AnatomicalMuscleMapView`), solo músculo principal.
4. **Récords personales** (`EndfieldDisclosure` `PR.01`).
5. **Historial de sesiones** (`LOG.02`, `WorkoutSessionHistoryView`) con detalle por sesión, borrado protegido y reapertura.

La `referenceDate` de la ventana es estado compartido entre gráfica y mapa y se refresca sola.

### 6.4 Configuración

`SettingsView` con acordeón (`SettingsAccordionState`, solo una sección abierta). Secciones y códigos derivados de la posición (`RT.01`…):

| Sección | Contenido |
|---|---|
| `equipment` | Equipamiento (pesos de barra multipower/EZ/estándar) |
| `plates` | Discos disponibles |
| `visualMode` | Modo Big Picture |
| `heartRate` | Pulsómetro, FC máx/reposo, dispositivo |
| `organization` | Cambiar organización (abre `OnboardingFlowView(context: .changeRoutine)`) |
| `weeklyGoal` | Objetivo semanal (racha del widget) |
| `backup` | Exportar/importar copia de seguridad |
| `safetyCopies` | Copias automáticas previas a importar |
| `shareRoutine` | Compartir rutina por archivo |

### 6.5 Onboarding

`OnboardingFlowView(context:onFinished:)` con `RoutineFlowContext` `.initialSetup` (desde el arranque) o `.changeRoutine` (desde Ajustes). Pasos: `welcome`, `backupImport`, `personalize`, `equipment`, `heartRate`, `organization`, `ownRoutines`, `templateBuilder`, `automaticConfiguration`, `summary`.

- Estado en `OnboardingViewModel` (preferencias en memoria, importación de backup preparada y confirmada) y `RoutineConfigurationViewModel` (modo de organización, matriz de splits, guardado del plan y secciones del resumen).
- `OnboardingService` centraliza el estado de finalización y la importación (validar → confirmar).
- La app pasa de onboarding a `MainTabView` solo cuando el guardado final ha terminado correctamente (`OnboardingService.completeOnboarding()`).

---

## 7. Entrenamiento activo

Archivos: `Views/ActiveWorkoutView.swift`, `Views/BigPictureWorkoutView.swift`, `ViewModels/ActiveWorkoutViewModel.swift`, `Views/Components/MinimizedTimerView.swift`, `Services/ActiveWorkoutStateStore.swift`, `Services/RoutineWorkoutStarter.swift`, `Services/GhostHistoryService.swift`, `Services/LiveActivityManager.swift`, `Services/NotificationManager.swift`, `Services/AudioAlertService.swift`.

### 7.1 Inicio

`RoutineWorkoutStarter.start` crea **una** `WorkoutSession` vacía (`routineName` de la rutina) y su `WorkoutSessionRoutineLink`, y guarda ambas de forma atómica. Devuelve `.started(session)`, `.blockedByActiveWorkout`, `.statusUnavailable` o `.saveFailed`. No duplica ejercicios ni series: las series se construyen en el ViewModel a partir de `RoutineExercise.id`.

### 7.2 Estado del ViewModel

`ActiveWorkoutViewModel` (`@MainActor`, `ObservableObject`) mantiene:

- `session`, `routine`, `activeSets: [UUID: [SetInputState]]` (por `RoutineExercise.id`), `structureVersion`.
- Descanso: `isResting`, `isRestPaused`, `restTimeRemaining`, `totalRestSeconds`, `restTimerEndDate`, `isRestTimerActive`, `restTargetBpm`, `currentRestModeTitle`, `currentExerciseName`, `isTimerMinimized`, `isRestFinishing`.
- Cronómetro por serie: `stopwatchRoutineExerciseID`, `stopwatchSetIndex`, `stopwatchStartDate` (solo uno a la vez).
- Resumen: `isShowingSummary`, `saveErrorMessage`.
- Estructura original y cambios: `originalRoutineExercises`, `addedRoutineExerciseIDs`, `removedRoutineExercises` (para poder descartar o guardar la rutina al terminar).
- Ghost: `ghostReferencesByExercise[Exercise.id][setNumber]`, cargado **una vez** por entrenamiento; `ghostReferenceLoadFailure` y `retryGhostReferences` distinguen fallo de lectura de “sin historial”.

`SetInputState`: `setNumber`, `weight`, `reps`, `isCompleted`, `ghostWeight`, `ghostReps`, `existingLog`.

### 7.3 Completar una serie

`toggleSetCompletion`:

1. Si se completa: crea `WorkoutSetLog` (con `routineExerciseID`, `setNumber`, ejercicio, sesión), lo inserta en el contexto y en `session.setsCompleted`, guarda `existingLog`, suma `weight * reps` a `totalVolumeKg`, persiste y arranca el descanso.
2. Descanso: usa `routineExercise.restSeconds` si la condición es `.timer`; si es `.bpmDrop` y no hay pulsómetro activo, cae a tiempo. `startRest(with:exerciseName:routineExerciseID:)`.
3. Si se desmarca: borra el log, resta el volumen (nunca por debajo de 0) y persiste.
4. Siempre: `refreshLiveActivity()` y `persistState()`.

`updateSetValues` sanea (`max(0, …)`), actualiza el log si la serie ya estaba completa, recalcula volumen, persiste y refresca la Live Activity.

### 7.4 Cronómetro de series de tiempo

`toggleSetStopwatch` para ejercicios `seconds` / `minutes`: mide contra `Date`, al detener registra `recordedValue(elapsed:mode:)` y completa la serie; una pulsación de menos de medio segundo no registra nada. Cambiar de serie guarda lo medido (`finalizeRunningStopwatch`) sin completar.

### 7.5 Descanso, notificaciones, audio y Live Activity

- `RestCondition.timer` cuenta con `restTimerEndDate` (fecha absoluta), así que sobrevive a la suspensión; se puede pausar/reanudar y minimizar.
- `RestCondition.bpmDrop` cierra el descanso cuando el pulso baja del objetivo.
- `NotificationManager` programa el aviso local de fin de descanso con un **token de generación**: una solicitud antigua de permiso nunca programa un aviso de un descanso ya cancelado o sustituido.
- `AudioAlertService` configura `AVAudioSession` en `.playback` con `.mixWithOthers` y reproduce la campana; también mantiene audio en segundo plano si hace falta.
- `LiveActivityManager` publica en `Activity<WorkoutActivityAttributes>`: ejercicio actual, series completadas, inicio/fin de descanso y BPM. Limita la frecuencia de actualización (BPM cada 1,5 s) y reconstruye la actividad si quedó obsoleta.
- `MinimizedTimerView` es un overlay flotante dentro de un `ZStack(alignment: .bottom)`. **Nunca** debe empujar ni cambiar los paddings/márgenes de la lista (regla de `AGENTS.md`).

### 7.6 Persistencia y restauración de la sesión

`ActiveWorkoutStateStore` guarda en disco (`PersistedWorkoutState`): `activeWorkoutID`, `routineID`, `workoutStartDate`, `completedSets`, `restTimerEndDate`, `bpmHistory`, `bpmTotal`, `bpmCount`, `timerStartDate`, `totalRestSeconds`, `restTimeRemaining`, `isResting`, `isRestPaused`, `isRestTimerActive`, `isTimerMinimized`, `restCondition`.

Al arrancar, `MainTabView.loadRestoredWorkout()` valida que la sesión exista y no esté cerrada y que la rutina exista; si algo falla limpia el estado y no presenta nada (evita una pantalla negra).

### 7.7 Terminar el entrenamiento

`finishWorkout(modelContext:)`:

1. Para descanso, cronómetro, BPM y `HKWorkoutSession`.
2. Fija `endDate` **una sola vez** (confirmar el resumen no alarga la duración).
3. `persistSessionDetails()` vuelca `exerciseRecords` y `bpmSamples`.
4. Guarda; si falla: `rollback`, `isShowingSummary = false`, mensaje de error y la sesión **sigue activa**.
5. Si guarda: limpia ghost, cierra la Live Activity, refresca `WidgetStreakStore` (solo la primera vez) y muestra el resumen.

Variantes: `finishWorkoutReplacingRoutine` (aplica los cambios de estructura), `finishWorkoutHistoryOnly` (restaura la estructura original), `finishWorkoutSavingAsNewRoutine(named:)` (copia las apariciones, conserva `hasCustomRest`). `confirmWorkoutSummary` no cierra el resumen si el guardado falló. `discardWorkout` usa `WorkoutSessionDeletionService` y devuelve `false` si no se pudo guardar.

### 7.8 Modo Big Picture

`isBigPictureModeEnabled` (`@AppStorage`) alterna `BigPictureWorkoutView`: interfaz a pantalla completa, puede finalizar automáticamente al completar la última serie (`onWorkoutFinished`). Comparte ViewModel y estado de descanso con la vista normal.

---

## 8. Cardio

`CardioView` + `CardioViewModel` + `CardioType`.

- Cuenta atrás anclada a `Date` (correcta en segundo plano y con pantalla bloqueada); `Phase` = `running` / `paused` / `finished`.
- `elapsed(at:)`, `remaining(at:)`, `progress(at:)`, `start`, `pause`, `resume`, `adjustTarget(byMinutes:)`, `finishEarly`, `cancelSession`, `terminate(reachedTarget:)`.
- Muestreo de BPM cada ~2 s durante toda la sesión (también en pausa) para la gráfica de 3 minutos y el informe.
- Avisos: campana al alcanzar el objetivo, mitad y último minuto (una vez cada uno si están activados) y salida de la zona de pulso configurada.
- Snapshot recuperable (`CardioSessionSnapshot`) para reconstruir la sesión tras suspensión/cierre; al terminar se guarda una `WorkoutSession` sin series (el volumen semanal la trata como actividad por duración).

Ajustes relacionados en `UserSettingsManager`: `cardioAlertZone`, `cardioMilestoneAlerts`, `cardioLastType`, `cardioLastMinutes`, rango 5–180 min.

---

## 9. Pulsómetro

Dos fuentes, seleccionadas en Ajustes con `HeartRateDeviceType`:

- **AirPods Pro / Apple Watch → `HealthKitManager`**: autorización de lectura de FC y escritura de entrenamientos, `HKAnchoredObjectQuery` para lecturas y `HKWorkoutSession` (iOS 26) con reintentos limitados.
- **Banda/sensor BLE → `BPMManager`**: `CBCentralManager` con identificador de restauración (`AppGymHeartRateCentral`, mantiene la conexión en segundo plano), servicio `0x180D` y característica `0x2A37`, reconexión al último periférico, escaneo ampliado a los 8 s si el filtro no encuentra nada.

Ambos publican `currentBPM` y se inyectan en el ViewModel del entrenamiento y en `CardioViewModel`. Sin seguimiento de pulso, un descanso `.bpmDrop` cae a temporizador.

---

## 10. Widget y Live Activity

- `Widgets/WorkoutLiveActivity.swift` dibuja la Live Activity/Dynamic Island con `WorkoutActivityAttributes` (en `Attributes/`, compartido por app y extensión).
- `Widgets/WorkoutStreakWidget.swift` lee `WorkoutStreakSnapshot` del App Group: `weekStreak`, `currentWeekWorkouts`, `weeklyGoal`, `trainedWeekdays` (7 posiciones L–D), `lastUpdated`. Timeline con dos entradas (ahora y el próximo lunes 00:00); la app pide recargas al terminar un entrenamiento y al arrancar.
- `WidgetStreakStore.refresh(modelContext:)` recalcula la racha; `isSharedStorageAvailable` distingue “sin App Group” de “ceros reales”.
- Requisitos de la extensión: `NSSupportsLiveActivities`, App Group y los mismos archivos de tema que la app.

---

## 11. Copias de seguridad, compartir e importar

### 11.1 Copia de seguridad completa (`BackupManager`)

- Un único JSON con `version` (**actual: 3**), `exportDate`, `routines`, `sessions`, `settings`, `assistedWeeks`, `folders` y `physicalProgress` (los tres últimos opcionales).
- `AppBackupData.isStructurallyValid` rechaza volúmenes absurdos y fechas invertidas.
- La exportación devuelve un informe de incidencias (`BackupValidationReport`, códigos estables como `duplicateRoutineID`, `duplicateSessionID`, `duplicateSetID`, `missingRoutineName`, `invalidRest`…). Solo los avisos (`warning`) permiten continuar; `incompatible`, `corrupt` y `conflict` bloquean.
- **Antes de importar** se escribe una copia automática **completa** de los datos actuales (`PreImportBackup`, sección «Copias automáticas» de Ajustes): incluye siempre Evolución Física y todas sus fotografías, se escribe de forma atómica, se vuelve a leer y se valida, y solo entonces se permite la restauración. Si falla, la importación se cancela sin tocar los datos.
- La restauración es atómica: valida, sustituye y hace rollback si algo falla.
- La versión 3 añade la sección opcional `physicalProgress` con bytes, tamaño y SHA-256 de cada fotografía. Las copias v1/v2 se siguen leyendo; una copia sin sección física no toca los registros físicos actuales. La versión 2 permite que la sesión declare su rutina (`WorkoutSessionBackupDTO.routineID`); los archivos v1 conservan la atribución estructural.
- Las copias previas a fusiones de ejercicios son **otro** formato, versionado por su cuenta (ver `ExerciseDuplicateService` y `AppGymTests/RoutineExerciseReferenceMergeTests.swift`).

### 11.2 Compartir rutina (`.appgymroutine`)

`RoutineShareService`: payload con `format: "appgym.routine"`, `version: 1`, rutina (id, nombre, `source`) y por ejercicio nombre, músculo, equipamiento, straps, modo de seguimiento, rangos, descanso por defecto (tiempo o BPM), series, repeticiones, descanso, peso objetivo, notas y orden. **No incluye historial**. `RoutineImportService` valida (tipo, tamaño, JSON, versión, nombres, series, repeticiones, descanso, peso, orden, duplicados) y crea la rutina con ejercicios del catálogo existentes.

### 11.3 Compartir split (`.appgymsplit`)

`RoutineSplitShareService` + `SplitImportService` + `SplitImportFlowView`: importar como carpeta nueva o sustituir la organización. La sustitución usa las reglas de archivo de `RoutineService` (nunca borra).

### 11.4 Recepción de archivos

`RoutineImportCoordinator` (singleton `ObservableObject`): `receive(url)` → clasifica por extensión → carga → `pendingRequest` / `pendingSplit` → hoja de confirmación → `confirm` / `importSplit` / `replaceOrganizationWithSplit`. Deslizar para cerrar equivale a cancelar. Publica `RoutineImportNotice` para éxito/fallo y `revealRoutines` para cambiar de pestaña.

---

## 12. Catálogo, conocimiento biomecánico y generación de rutinas

### 12.1 Catálogo empaquetado

`ExerciseCatalogStore` carga `ExerciseCatalog.json` de `Resources/` (generado desde el Excel). Indexa variantes por nivel (`single`, `double` con sufijos A/B, `triple` con A/B/C).

### 12.2 Conocimiento biomecánico

`ExerciseKnowledgeService` es la fuente de verdad del perfil de cada ejercicio:

- Perfil por palabras clave del nombre (músculos, compuesto/aislamiento, straps, textos didácticos) o perfil genérico por equipamiento/grupo.
- `migrationFlagKey`, migraciones de catálogo v1/v2 y alineación de straps y equipamiento.
- **`reconciledMuscleList(stored:storedRaw:inferred:catalog:isCustom:)` es el único punto** donde se decide si una lista muscular se respeta o se rellena: una lista vacía marcada como personalizada **no se vuelve a rellenar**, y el catálogo nunca pisa una elección manual.
- Las migraciones abren su propio contexto, respetan `MuscleProvenanceStore` y se detienen si la lectura de procedencia falla.

### 12.3 Reglas de selección

`ExerciseRules`: ordena complejos primero y luego alfabético, elimina duplicados por nombre normalizado y aplica las reglas de selección por grupo. Ni las vistas ni el generador duplican estas decisiones.

### 12.4 Matriz de splits y generación

Cadena:

1. `SplitExpressionParser` interpreta expresiones de organización (p. ej. frecuencia W/L/U).
2. `SplitMatrixStore` lee la matriz del catálogo.
3. `SplitGenerator.generate(w:l:u:)` devuelve propuestas o una advertencia (7 días de entrenamiento siempre se rechaza con `weeklyRestMessage`).
4. `RoutineGenerator` convierte la propuesta en sesiones con ejercicios reales (variantes del catálogo) y lanza `RoutineGenerationError` si falta una variante o un músculo no se puede mapear.
5. `FatigueAnalysisService` y `MuscleOverlapAnalyzer` generan avisos **informativos** (sin umbrales de fatiga, sin bloquear la confirmación).
6. `RoutineService.apply(...)` persiste el plan: archiva rutinas activas (`isArchived`), **nunca borra**, no toca historial, y guarda todo en una transacción con rollback.

Modos de organización (`RoutineOrganizationMode`) y constructor asistido de 7 días (`AssistedWeekPlan`) se gestionan en `RoutineConfigurationViewModel`.

---

## 13. Progreso, métricas e historial

- **`ProgressActivityWindow`** — ventana única de `7 * 86400` s, semiabierta `(referenceDate − 7 días, referenceDate]`, independiente del inicio de semana y de la zona horaria. Solo decide qué **se cuenta**; nunca borra nada.
- **`WeeklyMuscleVolumeService`** — series completadas por grupo muscular, separando principales y secundarias; cada serie caduca por su cuenta; el hombro se reparte en sus cuatro categorías (anterior, lateral, posterior, secundario). Sin ponderación 0,5. Si una sesión de cardio no tiene logs, aporta por duración; si tiene logs, solo cuentan los logs válidos (nunca se duplica).
- **`FatigueAnalysisService` / `MuscleOverlapAnalyzer`** — descriptivos: apariciones por grupo, grupos repetidos, solapamiento entre sesiones consecutivas.
- **`WorkoutMetricsCalculator`** — volumen, duración, tiempo medio entre series, BPM medio/máx/mín, carga de Edwards, TRIMP, densidad cardiovascular, filas de FC por ejercicio y `buildExerciseRecords(for:)`.
- **`WorkoutHistoryDetailBuilder`** — une dos fuentes de series (`WorkoutSetLog` y `WorkoutSetRecord` serializado) conservando su origen, con diagnósticos de identidad (UUID repetido con contenido distinto, coincidencia ambigua) en lugar de elegir arbitrariamente.
- **`GhostHistoryService`** — referencias históricas por `Exercise.id` + número de serie para el entrenamiento en curso; nunca usa la sesión actual; un fallo de lectura no equivale a “sin historial”.
- **`RoutinePreviewBuilder`** — hoja de ruta de la rutina y media de duración de sesiones cerradas atribuidas de forma inequívoca (relación explícita primero, `routineExerciseID` solo si es inequívoco, conflicto declarado si se contradicen).
- **`PlateCalculatorService`** — reparto voraz de discos por lado con tolerancia 0,001; `usesPlates == false` en poleas, mancuernas, peso corporal y selectorizadas.

---

## 14. Sistema de diseño «Endfield»

`Theme/EndfieldTheme.swift` y `Views/Components/EndfieldHUDComponents.swift`:

- **Paleta** (`EndfieldPalette`): `bgPrimary` (negro mate), `bgPanel`, `bgElevated`, `accentYellow` (acción principal / dato activo), `accentRed` (alerta), `accentCyan` (telemetría), `textPrimary`, `textSecondary`, `borderSubtle` (blanco 14 %), `borderActive`, `gridLine`.
- **Métricas** (`EndfieldMetrics`): esquinas cortadas, retícula de 28 pt, borde de 1 pt, padding 14 pt.
- **Tipografía** (`EndfieldFont`): monoespaciada del sistema. Números con `.monospacedDigit()` para que no “bailen”.
- **Componentes**: `TechnicalGridBackground`, `EndfieldDisclosure`, `EndfieldPanel`, esquinas recortadas, chips, etiquetas en mayúsculas con tracking, códigos de sección (`PR.01`, `LOG.02`, `RT.03`).
- **Estética**: minimalista, oscura, técnica. Sin degradados llamativos ni bordes innecesarios. Un solo color de acento para acciones y datos activos.
- **Feedback**: háptica sutil al completar serie o iniciar descanso.
- **Estabilidad de layout**: los overlays (temporizador minimizado) van en `ZStack(alignment: .bottom)` y no alteran márgenes ni paddings de la lista.

---

## 15. Duplicados y procedencia muscular

- **`ExerciseDuplicateService`** fusiona solo cuando los nombres están en la tabla canónica del catálogo o coinciden al normalizar (mayúsculas, acentos, espacios). Conserva el que tiene historial y el nombre en castellano.
- Antes de fusionar escribe una copia de seguridad en disco con el detalle (series, rutinas, procedencia, registros de sesión).
- Reasigna `WorkoutSetLog.routineExerciseID` **antes** de borrar apariciones duplicadas y conserva `RoutineExercise` en una sola fila sin crear nuevas.
- Si hay conflicto de clasificación muscular, de configuración de rutina (series, reps, peso, descanso, notas, `hasCustomRest`) o de listas personalizadas, **detiene la fusión sin borrar nada** y muestra `DuplicateMergeNotice` (título + conflicto + botón «COMPROBAR DE NUEVO»).
- La bandera de la fusión solo se marca si todo termina bien.

- **Procedencia muscular** (`ExerciseMuscleProvenance` + `MuscleProvenanceStore`): cada lista (principal y secundaria) tiene su propia marca. Una lista vacía marcada como personalizada sigue vacía. Las lecturas propagan `MuscleProvenanceError`; exportación, restauración, migraciones y fusiones se detienen ante un fallo.

---

## 16. Pruebas y CI

### 16.1 XCTest

- Target `AppGymTests` (**834 pruebas esperadas**, 0 fallos, 0 omitidos). `EXPECTED_TESTS` en `.github/workflows/build.yml` debe permanecer en 834 salvo autorización expresa.
- Es un `bundle.unit-test` hosted por la app: Xcode inyecta el bundle en el proceso de `AppGym`. Por eso `TestEnvironment.isTestHost` desactiva tareas de arranque y el contenedor de la app se abre en memoria.
- Cada prueba crea su propio contenedor (`makeContainer(storeURL:)` en memoria o en un directorio temporal) y llama explícitamente al sembrado que necesita.
- Archivos por área: `MigrationProtectionTests`, `MuscleProvenanceRobustnessTests`, `ExerciseDuplicateMergeSafetyTests`, `ExerciseDuplicateProvenanceTests`, `ExerciseSettingsIsolationTests`, `ExerciseEditorProvenanceTests`, `RoutineExerciseReferenceMergeTests`, `RoutinePreviewTests`, `RoutineSessionLinkTests`, `RoutineLinkCleanupTests`, `ProgressWorkoutHistoryTests`, `ProgressMuscleMapTests`, `ProgressHistoryFallbackTests`, `ProgressIdentityIntegrityTests`, `WeeklyMuscleVolumeTests`, `GhostHistoryTests`, `RoutineFolderTests`, `RoutineImportTests`, `RoutinePersistenceTests`, `RoutineShareTests`, `SplitExpressionParserTests`, `SplitMatrixTests`, `SplitShareImportTests`, `SplitShareSelectionTests`, `VariantAndExerciseTests`, `AnalysisTests`.
- **Reglas:** no borrar ni debilitar pruebas, no usar `XCTSkip`, no cambiar los valores esperados para que pase una implementación incorrecta. Al corregir un bug, añadir prueba de regresión.

### 16.2 Diagnóstico

Cuando falla XCTest: leer el resultado completo de GitHub Actions, `test.log` y los `.xcresult`; revisar CoreSimulator, testmanagerd, xcodebuild y el test runner; distinguir fallo de código de fallo de infraestructura. Si no se ejecutó ningún test, informar `0/N`.

### 16.3 GitHub Actions (`build.yml`)

Un solo job en `macos-15`: XcodeGen → build Release sin firma → IPA → artefacto → preparar simulador → XCTest con diagnóstico → `.xcresult` + `test.log` → verificación del recuento (`EXPECTED_TESTS: "834"`) → estado. Timeout 60 min.

**Guardarraíl:** no ejecutar `git push`, `gh workflow run` ni ningún comando que dispare CI/CD sin petición explícita del usuario en el mensaje actual. Editar, compilar y testear en local sí está permitido (y en este entorno Windows no hay Xcode: hay que declararlo).

---

## 17. Convenciones y checklist para implementar algo nuevo

### 17.1 Capas

| Capa | Dónde | Responsabilidad |
|---|---|---|
| Modelo | `Models/` | Entidades SwiftData y enums. Sin lógica de UI. |
| Servicio | `Services/` | Reglas de negocio, persistencia, validación, importación, análisis. Sin estado de pantalla. |
| ViewModel | `ViewModels/` | Estado de pantalla, temporizadores, coordinación servicio ↔ vista. |
| Vista | `Views/` | Presentación. Sin lógica de negocio ni cálculos de volumen. |

### 17.2 Antes de escribir código

1. Identificar los archivos implicados y leer la implementación existente.
2. Comprobar tests relacionados y reglas de borrado/migración.
3. Decidir si hace falta tocar el esquema: si sí, **entidad nueva + `AppSchemaVN` + etapa**, nunca propiedades en modelos existentes.
4. Respetar el alcance pedido: nada de ajustes, menús o animaciones no solicitados.

### 17.3 Durante la implementación

- Guardar siempre con `PersistenceService.save` / `saveOrRollback`; nunca `try? context.save()`.
- Propagar errores de lectura; no convertirlos en vacío.
- Reutilizar servicios existentes antes de duplicar lógica (volumen, duración, ghost, procedencia, discos, notificaciones…).
- Mantener el layout: overlays en `ZStack`, sin mover márgenes.
- Español en la UI; monoespaciado y dígitos tabulares para números.
- Accesibilidad: textos de VoiceOver ya existentes en los builders (`accessibilityDescription`).

### 17.4 Después

- Añadir/actualizar pruebas y ajustar el recuento **solo** si se han añadido pruebas justificadamente.
- Revisar `git status` y el diff completo; no incluir archivos ajenos.
- Informar: objetivo, archivos, cambios, verificaciones, tests, pendientes, limitaciones, riesgos y estado de Git.

### 17.5 Plantilla de prompt para pedir una implementación

```
Contexto: AppGym, app iOS SwiftUI + SwiftData (MVVM), iOS 17+, proyecto XcodeGen.
Lee COMO_FUNCIONA_APPGYM.md y AGENTS.md antes de responder.

Tarea: <qué quieres exactamente, en una frase>

Restricciones:
- No cambies el esquema salvo que sea imprescindible; si lo es, entidad nueva
  + AppSchemaVN + etapa ligera (nunca propiedades en modelos existentes).
- Usa PersistenceService.save/saveOrRollback y propaga los errores de lectura.
- No borres historial. La restauración normal restaura exactamente las rutinas del backup; las cinco plantillas originales (UUID 6F0E1A10-...) no se insertan automáticamente si no están en el archivo.
- No refactorices fuera del alcance ni añadas ajustes/menús no pedidos.
- Indica archivo exacto y entrega código completo y compilable.
- Si hay que añadir tests, dilo con el recuento resultante.
- No hagas push ni lances CI.

Archivos implicados: <lista>
Comportamiento esperado: <pasos concretos>
Qué NO debe pasar: <invariantes>
```

### 17.6 Errores frecuentes que hay que evitar

- Añadir una propiedad a `Exercise`, `Routine`, `WorkoutSession`… → cambia checksums de V1…V8 y el contenedor no abre.
- Usar `routineName` como identidad de rutina → usa `WorkoutSessionRoutineLink`; el nombre es descriptivo.
- Rellenar una lista muscular vacía “porque parece sin clasificar” → mira `ExerciseMuscleProvenance`.
- Borrar una rutina para “limpiar” → archiva (`isArchived`).
- Interpretar un fallo de `fetch` como “no hay datos”.
- Guardar con `try?` y mostrar éxito aunque no se haya escrito.
- Meter el temporizador dentro del `VStack` de la lista → desplaza el contenido.
- Programar una notificación de descanso sin comprobar el token de generación.
- Fusionar ejercicios por parecido de nombres fuera de la tabla canónica.

---

## 18. Mapa rápido de servicios

| Archivo | Responsabilidad |
|---|---|
| `PersistenceService` | Guardado con error visible, borrado seguro de ejercicios y sesiones, limpieza de sesiones sin cerrar |
| `MockDataGenerator` | Sembrado del catálogo, 5 rutinas personales, migraciones de datos del catálogo |
| `ExerciseKnowledgeService` | Perfil biomecánico, migraciones de catálogo, reconciliación de listas musculares |
| `ExerciseCatalogStore` | Carga del JSON del catálogo y variantes |
| `ExerciseRules` | Orden y selección de ejercicios |
| `ExerciseDuplicateService` | Detección y fusión segura de duplicados + copia previa |
| `ExerciseSettingsSaveService` | Guardado transaccional de la ficha del ejercicio, en un contexto propio (clasificación + procedencia juntas) |
| `SplitExpressionParser` / `SplitMatrixStore` / `SplitGenerator` | Matriz W/L/U y propuestas de split |
| `RoutineGenerator` | Propuesta → sesiones con ejercicios reales |
| `RoutineService` | Aplicar organización, archivar rutinas, política de borrado |
| `RoutineFolderService` | Carpetas y pertenencia por UUID |
| `RoutineWorkoutStarter` | Crear sesión + relación al iniciar |
| `ActiveWorkoutStateStore` | Snapshot recuperable del entrenamiento |
| `GhostHistoryService` | Referencias históricas por ejercicio y serie |
| `RoutinePreviewBuilder` | Hoja de ruta y estimación de duración |
| `RoutineDurationEstimateService` | Medias de duración del historial |
| `WorkoutSessionRoutineLinkStore` | Relación sesión ↔ rutina con validación de unicidad |
| `WorkoutHistoryDetailBuilder` | Historial detallado uniendo logs y registros serializados |
| `WorkoutMetricsCalculator` | Volumen, tiempos, BPM, Edwards, TRIMP |
| `WeeklyMuscleVolumeService` / `ProgressActivityWindow` | Volumen de 7 días y ventana temporal |
| `ProgressMuscleMapSection` (`Views/Components`) | Mapa anatómico y gráfica de los últimos 7 días |
| `FatigueAnalysisService` / `RecoveryAnalysisService` | Avisos descriptivos de fatiga y solapamiento |
| `PlateCalculatorService` | Discos por lado |
| `BackupManager` | Exportar/restaurar JSON, validación, copias previas |
| `RoutineShareService` / `RoutineImportService` | Compartir e importar `.appgymroutine` |
| `RoutineSplitShareService` / `SplitImportService` | Compartir e importar `.appgymsplit` |
| `RoutineImportCoordinator` (`ViewModels`) | Recepción de archivos y hojas de confirmación |
| `LiveActivityManager` | Live Activity / Dynamic Island |
| `NotificationManager` | Aviso local de fin de descanso |
| `AudioAlertService` | Sesión de audio, campana, audio en segundo plano |
| `BPMManager` / `HealthKitManager` | Pulso BLE / HealthKit |
| `WidgetStreakStore` | Snapshot de racha compartido con el widget |
| `UserSettingsManager` | Ajustes en `UserDefaults` (una sola fuente de verdad) |
| `ExerciseDeletionService` / `WorkoutSessionDeletionService` | Borrados seguros |
| `WorkoutSessionCleanup` | Cierre/limpieza de sesiones huérfanas al arrancar |

---

## 19. Glosario

- **Aparición (`RoutineExercise`)**: fila de un ejercicio dentro de una rutina, con su propia identidad (`RoutineExercise.id`), series, rango, descanso y notas.
- **Ghost**: referencia de peso/reps de una serie anterior del mismo ejercicio, usada para prellenar la serie actual.
- **Serie (`WorkoutSetLog`)**: registro individual persistido de una serie completada.
- **Registro serializado (`WorkoutSetRecord`)**: copia de una serie dentro de `WorkoutSession.exerciseRecordsData`, escrita al cerrar la sesión.
- **Procedencia muscular**: marca `ExerciseMuscleProvenance` que indica si una lista (principal o secundaria) la eligió el usuario.
- **Ventana móvil**: últimos 7 × 24 h, semiabierta por la izquierda, usada en Progreso.
- **Big Picture**: modo a pantalla completa del entrenamiento.
- **Split**: distribución semanal de rutinas del catálogo (Push/Pull/Legs/Upper/Lower…).
- **Organización**: conjunto de rutinas activas del plan actual; las anteriores se archivan.
