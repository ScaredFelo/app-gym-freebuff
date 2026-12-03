# AGENTS.md — AppGym

Eres un desarrollador experto en iOS y SwiftUI encargado del desarrollo, mantenimiento y refinamiento UI/UX del proyecto "AppGym". Tu objetivo es escribir código Swift moderno, robusto, limpio y seguir estrictamente la arquitectura MVVM.

---
## Sistema de Diseño y Estética (UI)
- **Estética:** Minimalista, oscura y funcional (estilo reloj deportivo / herramienta técnica). Evita degradados llamativos o bordes innecesarios.
- **Paleta:** Fondo principal negro puro (`Color.black`), tarjetas en gris carbón sutil (`Color(white: 0.11)`) con borde fino (`Color.white.opacity(0.08)`), y un único color de acento para acciones principales y datos activos.
- **Tipografía:** Usa fuentes monoespaciadas (`Font.system(..., design: .monospaced)`) o dígitos tabulares (`.monospacedDigit()`) para cronómetros, pulsaciones (BPM), pesos y repeticiones para evitar que los números "bailen" al cambiar.
- **Feedback:** Añade respuesta háptica sutil al completar una serie o iniciar el descanso.

### DIRECTRICES Y REGLAS DE ACTUACIÓN

1. **Estabilidad del Layout y UI/UX:**
   - **Márgenes y Paddings Fijos:** Nunca alteres los márgenes laterales o paddings de las listas (`ScrollView`, `VStack`) cuando se activen, oculten o minimicen componentes flotantes (ej. `MinimizedTimerView`).
   - **Superposiciones (Overlays):** Elementos flotantes como la barra de temporizador minimizada deben estructurarse usando un `ZStack(alignment: .bottom)` para no empujar ni redimensionar el contenido principal de la pantalla.
   - **Consistencia Visual:** Aplica un estilo limpio, minimalista y nativo de iOS (utilizando `Capsule`, `.ultraThinMaterial`, y SF Symbols bien dimensionados con `.fixedSize()`).

2. **Arquitectura y Estado (MVVM):**
   - Mantén la lógica de negocio, temporizadores y cálculos de volumen (bidireccionales) en los ViewModels (`ActiveWorkoutViewModel`, `TimerManager`) o Servicios, dejando las vistas de SwiftUI enfocadas puramente en la presentación.
   - Utiliza `@Binding`, `@StateObject` y `@ObservedObject` de manera eficiente sin provocar re-renders innecesarios.

3. **Audio, Notificaciones y Live Activities:**
   - Asegura la correcta configuración de `AVAudioSession` con categoría `.playback` para que las alertas sonoras y temporizadores funcionen tanto en primer plano como en segundo plano.
   - Garantiza que la Dynamic Island (`WorkoutLiveActivityWidget`) mantenga sincronizado su estado y no corte textos usando `.lineLimit(1)` y `.minimumScaleFactor()`.

4. **Precisión y Ejecución:**
   - Implementa **únicamente** lo que se te solicite en cada prompt. No añadas botones de ajustes globales, menús adicionales o animaciones complejas a menos que hayan sido pedidos explícitamente.
   - Cuando modifiques código existente, especifica el archivo exacto (`Views/...`, `ViewModels/...`) y entrega código completo y listo para compilar.

#### GitHub Actions & CI/CD Execution Guardrail

- **NO automatic compiles or pushes:** Never run `git push` (to branches or tags that trigger GitHub Actions), `gh workflow run`, or any command/script that triggers a remote CI/CD build or compilation unless the user **explicitly requests** it in the current message.
- **Local work is allowed:** Editing files, running local tests/linters, and making local `git commit`s are allowed when asked, as long as nothing is pushed or dispatched to GitHub Actions without explicit permission.
- **Ask first if needed:** If you think a build or push to GitHub is needed, stop and ask for confirmation first instead of executing it.
- **Trigger phrases:** Only push/trigger builds when the user explicitly asks to push, compile on GitHub, run the workflow, or deploy (e.g., *"haz push"*, *"compílalo en GitHub"*, *"lanza el workflow"*).

---
## Protección de datos, persistencia e integridad

### Rutinas iniciales y plantillas originales

Las cinco rutinas iniciales son **plantillas originales de AppGym**, identificadas por UUID estables:

| Rutina | UUID |
|---|---|
| PUSH | 6F0E1A10-0001-4000-8000-000000000001 |
| PULL | 6F0E1A10-0002-4000-8000-000000000002 |
| LEGS | 6F0E1A10-0003-4000-8000-000000000003 |
| UPPER | 6F0E1A10-0004-4000-8000-000000000004 |
| LOWER | 6F0E1A10-0005-4000-8000-000000000005 |

Reglas:

1. Conservar sus definiciones originales en el catálogo interno y en el generador mientras existan en el proyecto. Su descubrimiento e incorporación como easter egg se implementará en una fase futura; no implementarlo todavía.
2. Nunca identificarlas exclusivamente por su nombre. Utilizar sus UUID estables.
3. Una restauración normal restaura **exactamente las rutinas contenidas en el archivo**. No inserta automáticamente estas cinco si no aparecen en él, no las conserva por encima de lo que declara el backup y no añade excepciones especiales en `BackupManager`.
4. No duplicar rutinas ni sobrescribir una rutina del archivo con una plantilla que no esté en él.
5. Las rutinas del usuario se restauran conforme al contenido del backup. Si existe un conflicto que no puede resolverse con seguridad, detener la operación y comunicarlo; no elegir silenciosamente qué información conservar.

### Coordinación de operaciones de Evolución Física

`PhysicalProgressOperationCoordinator.shared` es el acceso exclusivo global del proceso para el estado físico y sus archivos. Debe cubrir la operación completa, no solo el `context.save()`:

1. Pasan por el coordinador el alta, la sustitución y el borrado de fotografías; el borrado de un registro; los cambios de nota o medidas; la creación de registros con fotos; la copia automática; la exportación con Evolución Física; la restauración completa; y las escrituras o borrados directos de `PhysicalProgressPhotoStorageService`.
2. Las rutas síncronas usan `tryAcquire` y fallan con `PhysicalProgressOperationError.operationInProgress` si otra operación tiene el acceso. Nunca esperan bloqueando el hilo principal.
3. Las rutas asíncronas usan `acquire`. Si el acceso está libre, lo obtienen directamente; si está ocupado, se encolan en una cola FIFO de continuaciones y la tarea queda suspendida hasta que el propietario libere el lease o la tarea se cancele. No hay sondeo con `Task.yield`. La cancelación retira la solicitud pendiente de la cola; la concesión y la cancelación se deciden bajo el mismo lock. El lease se libera con `defer` en éxito, error y cancelación.
4. No se anida una adquisición. Las funciones que ya trabajan bajo un lease usan las variantes internas `...Uncoordinated` de almacenamiento o los métodos privados de `BackupManager`; una ruta nueva no debe llamar a esas variantes fuera de una operación coordinada.
5. El coordinador no transfiere `ModelContext` ni entidades SwiftData entre actores. La sección crítica se ejecuta en el actor que ya posee el contexto.
6. No se sustituye este mecanismo por un `isBusy` de ViewModel ni por la desactivación de botones: dos ViewModels o dos tareas pueden competir por el mismo estado.
7. Toda exportación o copia que lea metadatos y bytes conjuntamente, y toda restauración que prepare o aplique archivos, debe mantener el lease durante la lectura, la escritura, la relectura y la verificación.

La suite declarada de 02.4.3 es 1.014 pruebas (180 relacionadas con Evolución Física); `EXPECTED_TESTS` del workflow permanece en 834 hasta que exista autorización expresa para actualizarlo.

Las pruebas de concurrencia usan observadores internos de encolado y concesión para demostrar que una tarea llegó realmente a esperar. No deben usarse `sleep`, esperas temporales ni `Task.yield` como sincronización. Esos observadores no son API pública ni participan en el comportamiento de producción.

### Protección del historial de entrenamiento

- No eliminar registros históricos de entrenamientos al modificar o eliminar ejercicios o rutinas.
- Revisar las relaciones y reglas de borrado de SwiftData antes de modificar modelos.
- Evitar cascadas de eliminación que puedan destruir historial, registros de series o estadísticas.
- No modificar datos existentes mediante migraciones destructivas.
- Las migraciones deben preservar los datos y permitir detectar incompatibilidades.
- Las operaciones de importación y restauración deben validarse antes de modificar la base de datos.
- Cuando sea necesario, utilizar copias de seguridad y operaciones atómicas con posibilidad de rollback.

### Cambios en SwiftData

Antes de modificar modelos persistentes:

1. Analizar las relaciones existentes.
2. Comprobar las migraciones y versiones de esquema.
3. Identificar las consecuencias sobre instalaciones existentes.
4. Revisar los backups antiguos y su compatibilidad.
5. Añadir pruebas de persistencia y migración cuando corresponda.

Nunca asumir que una base de datos vacía representa correctamente una instalación real con historial.

---
## Testing, calidad y validación

### Reglas generales

- No eliminar tests para conseguir que una ejecución pase.
- No desactivar tests existentes.
- No utilizar `XCTSkip` para ocultar errores.
- No reducir las aserciones ni debilitar las condiciones esperadas.
- No modificar los resultados esperados únicamente para adaptarlos a una implementación incorrecta.
- Cuando se corrija un bug, añadir o actualizar una prueba de regresión siempre que sea razonable.

### Gate de XCTest de AppGym

El objetivo vigente del workflow es:

- 834 tests esperados.
- 0 tests fallidos.
- 0 tests omitidos.

El valor `EXPECTED_TESTS` del workflow debe permanecer en 834 mientras no exista una autorización expresa para modificar el alcance de la suite. Las 26 pruebas de ROUTINE PREVIEW 01 (`AppGymTests/RoutinePreviewTests.swift`) cubren la media de duración calculada con sesiones finalizadas de la misma rutina (tres sesiones de 60, 70 y 80 minutos dan 70 minutos), la exclusión de sesiones sin cerrar, con fechas incoherentes, sin duración o de otra rutina, la separación de dos rutinas con el mismo nombre, la precisión en segundos y el formato en minutos y horas; la hoja de ruta en el orden guardado con series, repeticiones, descanso, carga y notas solo cuando existen; que abrir la previsualización no crea sesiones ni deja cambios pendientes en SwiftData y no modifica la rutina; y el inicio desde el popup (una sola sesión con el UUID de la rutina, bloqueo de una segunda pulsación y de un entrenamiento ya activo, e identidades de las apariciones intactas). El recuento pasa de 716 a 742. Las 34 pruebas de ROUTINE PREVIEW 01.1 (`AppGymTests/RoutineSessionLinkTests.swift`) cubren la identidad persistente entre sesión y rutina en la entidad `WorkoutSessionRoutineLink` (esquema `AppSchemaV8`, que solo añade esa tabla y deja V1–V7 intactos): una única relación por sesión con los UUID reales de sesión y rutina, su supervivencia al cerrar y reabrir el contexto, el rechazo de una segunda rutina distinta y la ausencia de resolución arbitraria cuando hay filas contradictorias; el guardado atómico de sesión y relación (un guardado fallido no deja ninguna de las dos, una segunda pulsación o un entrenamiento activo no crean entidades, y la sesión conserva `routineName`, `startDate` y su volumen); la prioridad de la relación explícita en la estimación de duración, con dos rutinas del mismo nombre separadas, el historial antiguo atribuido por `WorkoutSetLog.routineExerciseID` solo cuando es inequívoco, el conflicto explícito cuando la relación contradice las series o hay dos relaciones, y la exclusión de toda sesión sin identidad fiable sin usar el nombre; la copia de seguridad (versión 2: la sesión exporta su rutina y la restauración recupera el vínculo exacto, mientras los archivos de la versión 1 sin el campo siguen importándose y conservan la atribución estructural, las identidades de sesión duplicadas se rechazan antes de insertar, un conflicto se detecta al estimar, una importación rechazada no toca nada y restaurar sustituye las relaciones anteriores sin dejar filas huérfanas); y la migración real V7 → V8 sobre un store temporal en disco (historial, propiedades y apariciones intactos, ninguna relación inventada, la entidad nueva utilizable y el historial antiguo todavía atribuido por su información estructural). El recuento pasa de 742 a 776. Las 40 pruebas nuevas de PROGRESS 02 cubren el historial detallado de entrenamientos pasados y la caducidad de las estadísticas. `AppGymTests/ProgressWorkoutHistoryTests.swift` (12) verifica que una sesión pasada muestra todos sus ejercicios y sus series individuales con los pesos y repeticiones registrados, el orden real de los ejercicios, dos sesiones separadas del mismo día, la sesión vacía que no inventa ejercicios, el nombre histórico que sobrevive al renombrado del catálogo, la ausencia de modificaciones en SwiftData al consultar, los modos de seguimiento (repeticiones, segundos y minutos) y la ausencia de series duplicadas entre relaciones. `AppGymTests/ProgressMuscleMapTests.swift` (18) cubre la iluminación del mapa corporal (un músculo principal se ilumina, un secundario nunca, un principal caducado deja de iluminarse, varios principales a la vez, la porción anterior del deltoides frente a lateral y posterior, las geometrías frontal y posterior reutilizadas, la clasificación personalizada y la lista primaria vacía elegida a mano que no reaparece, el ejercicio secundario que no activa el mapa y el registro sin ejercicio que no inventa músculo) y la gráfica (solo registros dentro de siete días, series caducadas que dejan de sumar, separación principal/secundaria, ausencia de duplicados, estado vacío y referencia temporal compartida con el mapa). `AppGymTests/WeeklyMuscleVolumeTests.swift` (10 nuevas) fija la ventana móvil: siete días menos un segundo cuenta, exactamente siete días queda excluido, los registros antiguos y los futuros quedan fuera, cada serie caduca por su cuenta, la ventana no depende del inicio de semana del calendario, un registro del lunes deja de contar el lunes siguiente a la misma hora, las zonas horarias no alteran la pertenencia y el cálculo usa siempre la `referenceDate` inyectada. El recuento pasa de 643 a 683. Las 23 pruebas de PROGRESS 02.1 cubren la robustez del historial y del respaldo serializado: `AppGymTests/ProgressHistoryFallbackTests.swift` (15) comprueba que dos apariciones distintas de rutina, dos ejercicios de catálogo distintos y dos series sin identidad nunca se agrupan; que el nombre histórico no une ejercicios diferentes; que una correspondencia ambigua conserva las fuentes separadas sin inventar una asignación; que el respaldo serializado se integra ejercicio a ejercicio (Press banca con logs y Remo y Curl solo en el respaldo conservan sus 3, 4 y 2 series), que las series incompletas mantienen su estado junto a las recuperadas, que las sesiones antiguas se reconstruyen íntegramente, que un registro sin series no inventa ninguna y que dos series con el mismo peso y repeticiones no se colapsan; y que una sesión de hace 40 días sigue disponible en el historial mientras queda fuera de la ventana de siete días. `ProgressWorkoutHistoryTests.swift` (2 nuevas) fija el orden de ejecución entre ambas fuentes y que construir el historial no deja cambios en SwiftData ni altera los registros guardados. `WeeklyMuscleVolumeTests.swift` (6 nuevas) separa la existencia de registros de los registros completados: el respaldo por duración solo se aplica a una sesión de cardio sin logs, mientras que los logs completados, los incompletos y las sesiones mixtas lo desactivan y solo aportan minutos o series válidas, sin duplicar la actividad ni inventar minutos sin duración. El recuento pasa de 683 a 706. Las 10 pruebas de PROGRESS 02.2 (`AppGymTests/ProgressIdentityIntegrityTests.swift`) cubren la integridad de identidades del historial: un UUID serializado repetido con contenido idéntico se representa una sola vez; con contenido distinto se conserva como conflicto explícito con todas sus versiones sin sustituir el UUID persistido; una correspondencia temporal única con valores coherentes no duplica la serie; una coincidencia ambigua entre varios logs conserva la serie serializada y su diagnóstico en lugar de elegir un candidato; dos series distintas con el mismo peso, repeticiones y número de serie se conservan ambas; dos apariciones del mismo ejercicio mantienen sus series separadas; dos ejercicios con el mismo nombre y UUID distinto no se fusionan; la serialización de una sesión produce identificadores únicos por ejercicio y por serie; copiar una aparición de rutina genera una identidad nueva sin cambiar el ejercicio del catálogo; y un respaldo con la identidad de un log pero valores distintos no lo duplica y deja constancia del desvío. El recuento pasa de 706 a 716. Las 33 pruebas nuevas de `AppGymTests/ExerciseSettingsIsolationTests.swift` (11) y `AppGymTests/ExerciseDuplicateMergeSafetyTests.swift` (22) cubren el borrador local de la ficha del ejercicio (editar nombre, equipamiento, grupo muscular, rangos y ambas listas sin tocar el objeto persistido; cancelar; fallo de guardado con el borrador intacto; reintento; cambios pendientes de otro objeto que sobreviven; y ausencia de guardados simultáneos) y la seguridad de la unificación de duplicados (fallos inyectados al leer rutinas, sesiones o procedencia, al construir o escribir el backup y al aplicar o guardar la fusión, comprobando que no se elimina ningún ejercicio ni se pierde historial, que la rutina y los registros de sesión siguen apuntando al duplicado y que la bandera no se marca; traslado correcto de series, rutinas y registros; identidad estable del conservado; backup completo anterior a la fusión; un único guardado; y conflictos primario, secundario y de ambas listas con nombres de usuario en el aviso). Las 20 pruebas nuevas de `AppGymTests/RoutineExerciseReferenceMergeTests.swift` cubren la integridad de las referencias históricas de `RoutineExercise`: reasignación de todos los `WorkoutSetLog.routineExerciseID` antes de borrar una aparición duplicada, conservación de la identidad y la configuración de la aparición única, colapso de varias apariciones duplicadas en una sola sin crear filas nuevas (incluidos dos duplicados distintos del mismo grupo en una rutina sin aparición del conservado), borrado sin registros solo tras comprobar la ausencia de referencias, detención sin borrar nada cuando el destino es ambiguo, backup con identidades de aparición, `routineExerciseID`, procedencia por lista y series históricas completas, ciclo de codificación y decodificación, compatibilidad con copias antiguas sin los campos nuevos y cancelación segura ante fallos de lectura de logs, reasignación, escritura de procedencia y guardado. El recuento pasa de 594 a 619. Las 25 pruebas nuevas de `AppGymTests/RoutineExerciseReferenceMergeTests.swift` cubren la atribución inequívoca de `BackupSessionRecord` por UUID (el nombre solo se usa cuando falta el identificador), la sección compartida para registros antiguos ambiguos, la unicidad global de registros y series con aborto explícito del backup, la no reasignación de registros con otro UUID, la protección de las configuraciones de `RoutineExercise` (series, repeticiones, peso, descanso, notas y `hasCustomRest`) mediante un conflicto explícito con aviso `CONFIGURACIÓN DE RUTINA SIN RESOLVER`, el reintento tras resolver manualmente el conflicto, el backup de los grupos bloqueados y la compatibilidad con copias v3. Las 24 pruebas nuevas de `AppGymTests/RoutineExerciseReferenceMergeTests.swift` (SHOULDER 01.4.5) cubren la instantánea global de `WorkoutSetLog`: cada registro aparezca una sola vez aunque lo alcancen `Exercise.logs`, `WorkoutSetLog.exercise` y `WorkoutSetLog.routineExerciseID`; las referencias cruzadas se conservan una única vez en la sección global `sharedLogs` sin atribución arbitraria; la relación `exercise` y `routineExerciseID` se reasignan de forma independiente; un log con ejercicio ausente no se inventa; una aparición inexistente detiene la fusión sin escribir nada; los UUID, pesos, repeticiones, series y fechas permanecen idénticos; no quedan referencias a apariciones eliminadas; la validación global rechaza `BackupLog.id` repetidos, representaciones incompatibles, entradas en dos secciones y registros ausentes; y los fallos de lectura, backup, reasignación y guardado conservan intactas las referencias y los cambios pendientes del contexto compartido. El backup pasa a la versión 5, con lectura de las versiones 3 y 4. El recuento pasa de 619 a 643. Antes, las 25 pruebas de `AppGymTests/ExerciseDuplicateProvenanceTests.swift` cubren la fusión de duplicados con procedencia por lista (personalización del conservado, personalización del duplicado, listas personalizadas vacías que no se rellenan, personalizaciones coincidentes, personalización primaria en uno y secundaria en el otro, conflicto que detiene la fusión sin borrar ejercicios ni historial y resolución independiente de ambas listas), el guardado transaccional de la ficha (éxito, fallo de lectura de procedencia, fallo de escritura, borrador conservado, cambios ajenos intactos, reintento y coherencia entre la lista escrita y su marca), el volumen semanal con procedencia explícita y las lecturas de procedencia en lote frente al error de consulta. El recuento anterior era 516 y, antes, 500; las 16 pruebas de `AppGymTests/MuscleProvenanceRobustnessTests.swift` cubren los errores de lectura de procedencia (las migraciones se detienen y no marcan su bandera), la consolidación de filas duplicadas sin perder ninguna marca, la independencia de las dos listas, el volumen semanal calculado con la clasificación efectiva, la exportación y restauración de las marcas y el borrado de la fila al eliminar un ejercicio. Las 35 pruebas anteriores de `AppGymTests/MigrationProtectionTests.swift` ejecutan las migraciones reales (procedencia, v1 y v2) sobre un `ModelContainer` en memoria, con contextos de migración independientes, y cubren la protección de las clasificaciones musculares manuales (principal, secundario y ambas), las listas vacías elegidas a mano, la procedencia independiente de cada lista, el backfill de datos antiguos, los valores `raw` ambiguos del hombro, los ejercicios propios y los nombres oficiales sin metadato de procedencia, la ejecución consecutiva v1 → v2, la secuencia de arranque, el estado de las banderas, el fallo de persistencia con reintento, el aislamiento de contextos (un cambio ajeno sin guardar sobrevive y un guardado de la interfaz no persiste una migración incompleta), el esquema v7 y la integridad de identificadores e historial. Las 46 anteriores cubrieron la reestructuración del hombro (modelo Hombro → Deltoides → anterior/lateral/posterior), la clasificación del catálogo, la compatibilidad de datos antiguos, el mapa anatómico, la fila única de hombro en Progreso, la agrupación en recuperación y fatiga y la primera protección frente a las migraciones del catálogo.

Las 17 pruebas nuevas de ROUTINE PREVIEW 01.2 (`AppGymTests/RoutineLinkCleanupTests.swift`) cubren la limpieza segura de las relaciones sesión ↔ rutina: la eliminación de las relaciones de una sesión sin tocar las de otra ni guardar por su cuenta, la sesión sin relaciones que termina sin error, la eliminación de todas las relaciones conservando las sesiones, el fallo de lectura que nunca se interpreta como tabla vacía, la repetición de una limpieza correcta, el descarte de un entrenamiento que no borra nada si falla la limpieza, la eliminación desde Progreso que conserva sesión, series y relación, la baja completa sin asociaciones huérfanas, el guardado fallido que deshace la baja, la cancelación desde `ActiveWorkoutViewModel` que conserva la sesión abierta, la limpieza de sesiones abandonadas que solo elimina con la relación ya limpia, la sesión con series que se cierra sin perder su vínculo, el entrenamiento activo que la limpieza nunca toca y la restauración de una copia que aborta con rollback ante un fallo de limpieza (manteniendo sesiones, relaciones y rutinas anteriores) o que conserva el vínculo de cada sesión restaurada. Las 24 pruebas nuevas de EXERCISE EDITOR 01 (`AppGymTests/ExerciseEditorProvenanceTests.swift`) cubren los estados de la lectura de procedencia de la ficha: lectura válida con sus flags, músculos principales y secundarios recuperados, clasificación personalizada y lista manualmente vacía conservadas, clasificación automática identificada y procedencia ajena que no se recibe; ausencia legítima de fila distinguida de un fallo de consulta, la escritura de marcas vacías que no materializa filas, la lectura que no modifica el ejercicio ni inserta registros; el fallo de consulta que produce el estado de `AVS.00` sin tocar `Exercise` ni `ExerciseMuscleProvenance`, el reintento que recupera el estado editable, el reintento fallido que conserva músculos y borrador, el portero que evita consultas concurrentes y las filas contradictorias que producen un conflicto explícito (mientras las filas idénticas no pierden ninguna marca); editar y cancelar sin cambios, el guardado de una clasificación principal o secundaria que solo actualiza su procedencia, las listas manualmente vacías que sobreviven a guardar y reabrir, la fusión de ejercicios que conserva la procedencia del destino, la restauración de una copia que conserva las clasificaciones y el guardado fallido que no deja modificaciones parciales. El recuento pasa de 776 a 817. Las 17 pruebas nuevas de ROUTINE PREVIEW 01.2.1 + EXERCISE EDITOR 01.1 cubren la atomicidad del guardado de la limpieza de sesiones y el bloqueo del editor mientras la procedencia no está disponible. `AppGymTests/RoutineLinkCleanupTests.swift` (7 nuevas) comprueba que un guardado fallido de `WorkoutSessionCleanup` deshace todo lo preparado y conserva la sesión, su relación, sus series y su `endDate` (tanto una sesión sin series que se había preparado para borrar como una con series que se había cerrado), que una limpieza mixta no deja estado parcial, series perdidas ni relaciones huérfanas, que los cambios pendientes de otras tareas del arranque se persisten antes de limpiar y sobreviven al rollback de la limpieza, que la limpieza no empieza —ni descarta nada— cuando esos cambios pendientes no se pueden persistir, que el resultado no anuncia como eliminada ni cerrada ninguna sesión revertida (`removedSessionIDs`/`closedSessionIDs` vacíos, `revertedSessionIDs`, `saveFailed`, `pendingChangesUnpersisted`) y que `WidgetStreakStore` no recibe una limpieza que solo existía en memoria; además de que una cancelación con guardado fallido conserva el descanso y el estado de ejecución de un entrenamiento que la pantalla sigue mostrando activo. `AppGymTests/ExerciseEditorProvenanceTests.swift` (10 nuevas) fija los permisos derivados del estado de procedencia: `.idle`, `.loading` y `.failed` dejan el formulario en solo lectura y sin guardado, `.loaded(.none)` y `.loaded` con marcas personalizadas lo habilitan, REINTENTAR LECTURA sigue disponible en `.failed` y acepta una lectura nueva (una sola a la vez), un reintento correcto habilita la edición y uno fallido la mantiene bloqueada, y una lectura fallida no pierde ninguna personalización guardada ni escribe clasificación o procedencia. El recuento pasa de 817 a 834.

Ninguna migración (ni la de procedencia, ni v1 ni v2) puede sobrescribir una clasificación muscular elegida a mano porque el nombre del ejercicio pertenezca al catálogo oficial: la procedencia se decide con `catalogPrimaryMusclesText`/`catalogSecondaryMusclesText`, se persiste por lista en `ExerciseMuscleProvenance` (esquema `AppSchemaV7`, una entidad añadida; la tabla de ejercicios existente no cambia) y `ExerciseKnowledgeService.reconciledMuscleList(stored:storedRaw:inferred:catalog:isCustom:)` es el único punto donde se decide. Una lista vacía marcada como personalizada no se vuelve a rellenar.

Las migraciones del catálogo abren su propio `ModelContext` a partir del contenedor: nunca escriben en el contexto de la interfaz, `rollback()` solo puede descartar lo que ha escrito la propia migración, un guardado de la interfaz no puede persistir una pasada incompleta y la v2 solo se ejecuta si la v1 ha quedado persistida.

Las lecturas de procedencia propagan sus errores: `MuscleProvenanceStore` lanza `MuscleProvenanceError` y solo una consulta correcta sin filas devuelve `.none` o `[:]`. Un fallo de lectura detiene las migraciones (sin marcar su bandera), la exportación de copias y la unificación de duplicados; nunca autoriza a sobrescribir una clasificación manual. Las pantallas obtienen las marcas en lote con `MuscleProvenanceStore.snapshot(in:)` (`ModelContext.fetch`, que propaga errores) y no con `@Query`, que no expone el fallo de su lectura; una consulta correcta sin filas sigue siendo `.loaded([:])` y un fallo es `.failed`.

Un cambio en el número de tests solo está permitido cuando se han añadido o eliminado pruebas justificadamente, con autorización y actualización coherente del control de calidad.

Nunca presentar una ejecución parcial como una validación satisfactoria.

### Diferenciar tipos de validación

Los informes deben distinguir claramente entre:

1. Análisis estático del código.
2. Validación de sintaxis.
3. Tests simulados o ejecutados con herramientas falsas.
4. Compilación real en Xcode.
5. Ejecución real de XCTest.
6. Validación del IPA generado.

No afirmar que una compilación o prueba ha tenido éxito si no se ha ejecutado realmente.

Si el entorno no dispone de macOS, Xcode o herramientas Swift necesarias, indicarlo explícitamente.

### Diagnóstico de XCTest y GitHub Actions

Cuando XCTest falle:

- Analizar primero el resultado completo de GitHub Actions.
- Revisar `test.log` y los artefactos `.xcresult`.
- Revisar los registros de CoreSimulator, testmanagerd, xcodebuild y del test runner.
- Diferenciar fallos de código de problemas de infraestructura, simulador, permisos, tiempos de espera o configuración.
- Determinar en qué fase se detuvo la ejecución.
- No atribuir automáticamente un bloqueo del simulador a un error de Swift.
- No modificar la aplicación para solucionar un problema que todavía no se ha demostrado que pertenezca a la aplicación.

Si XCTest no ha ejecutado ningún test, informar de `0/N` y no inventar resultados.

### GitHub Actions

- Mantener las garantías del workflow.
- No aumentar timeouts sin una justificación basada en registros.
- No modificar el comando principal de XCTest si el problema está en otra fase.
- No alterar los pasos de compilación o empaquetado cuando no estén relacionados con el error.
- Mantener la publicación de resultados y diagnósticos aunque falle una fase anterior, siempre que sea técnicamente posible.

---
## Protocolo de depuración y resolución de problemas

### Uso de systematic-debugging

La Skill `systematic-debugging` debe utilizarse cuando se investiguen errores, regresiones, bloqueos, comportamientos inesperados o fallos de CI.

Seguir su metodología para:

1. Comprender el síntoma.
2. Recopilar evidencias.
3. Identificar y demostrar la causa raíz.
4. Formular una hipótesis verificable.
5. Diseñar una corrección mínima.
6. Comprobar que la corrección resuelve el problema.
7. Verificar que no introduce regresiones.

No saltarse la investigación para empezar a modificar archivos inmediatamente.

### Reglas de intervención

- Evitar cambios especulativos.
- No realizar varias correcciones independientes simultáneamente si impiden identificar cuál ha resuelto el problema.
- No introducir refactorizaciones no solicitadas durante una corrección.
- No cambiar arquitectura, modelos o persistencia para solucionar problemas de infraestructura sin evidencias.
- No ocultar errores mediante `try?`, valores por defecto o supresión de excepciones sin justificarlo.
- No convertir un fallo real en un falso éxito.

### Investigación de infraestructura

Cuando el problema esté relacionado con GitHub Actions, simuladores o herramientas externas:

- Separar el entorno local del entorno remoto.
- Identificar las herramientas y versiones utilizadas.
- Registrar timestamps, códigos de salida y procesos relevantes.
- Establecer límites de tiempo razonables para las operaciones potencialmente bloqueantes.
- Evitar procesos huérfanos.
- No reiniciar, borrar o modificar simuladores sin justificarlo.
- No asumir que un comando que funciona en Linux funciona igual en macOS.

Cuando una hipótesis no pueda verificarse en el entorno disponible, declararlo explícitamente.

---
## Revisión de código, alcance y control de cambios

### Antes de modificar código

1. Identificar los archivos implicados.
2. Leer la implementación existente.
3. Revisar las dependencias y llamadas relacionadas.
4. Identificar los posibles efectos secundarios.
5. Comprobar si existen tests relacionados.
6. Respetar estrictamente el alcance solicitado.

### Durante la implementación

- Modificar únicamente los archivos autorizados.
- Evitar cambios colaterales.
- No eliminar funcionalidad existente para simplificar una implementación.
- Mantener la compatibilidad con las versiones anteriores cuando sea necesaria.
- Seguir las convenciones y arquitectura existentes.
- No duplicar lógica si ya existe un servicio o componente responsable.

### Revisión obligatoria del diff

Antes de entregar cualquier modificación:

1. Revisar `git status`.
2. Revisar el diff completo.
3. Comprobar que solo se han modificado los archivos autorizados.
4. Detectar cambios accidentales.
5. Comprobar que no se han eliminado pruebas, datos o funcionalidades.
6. Revisar los posibles riesgos de regresión.
7. Informar de los archivos modificados y del número de inserciones y eliminaciones.

Si aparecen modificaciones ajenas al encargo, no descartarlas ni sobrescribirlas automáticamente. Identificarlas y solicitar instrucciones.

### Informe de entrega

Todo cambio debe finalizar con un informe que incluya:

- Objetivo del cambio.
- Archivos modificados.
- Resumen de los cambios.
- Verificaciones realizadas.
- Tests ejecutados y resultados.
- Verificaciones pendientes.
- Limitaciones del entorno.
- Riesgos conocidos.
- Estado de Git.

Distinguir siempre entre lo que se ha comprobado y lo que simplemente se espera que funcione.

### Commits y pushes

- Nunca realizar `git push`, lanzar workflows ni desplegar sin autorización expresa del usuario en el mensaje actual.
- No asumir que la autorización para modificar archivos incluye autorización para hacer commit o push.
- No realizar commits automáticamente salvo que el usuario lo solicite expresamente.
- Antes de un commit autorizado, revisar el diff y comprobar los archivos staged.
- No incluir archivos ajenos al encargo.
