# INFORME — EVOLUCIÓN FÍSICA 02

**Proyecto:** AppGym  
**Fecha de la entrega:** 2 de diciembre de 2026  
**Ámbito:** Prompt 02 — interfaz y experiencia de usuario de Evolución Física, integrada en Progreso y apoyada en la infraestructura de los prompts 01, 01.1 y 01.2.  
**Estado:** implementación completada en el árbol de trabajo y validada estáticamente. **No se ha compilado ni se ha ejecutado XCTest**: el equipo es Windows y no dispone de Xcode, `swiftc`, `xcodebuild` ni simulador iOS. No se afirma lo contrario en ningún apartado.

---

## 1. Resumen de lo implementado

Se ha incorporado **EVOLUCIÓN FÍSICA** como segunda sección dentro de la pestaña **Progreso**, sin crear una pestaña principal nueva:

- Selector horizontal `RENDIMIENTO / EVOLUCIÓN FÍSICA` y `TabView` paginado para el gesto horizontal.
- Calendario mensual de 42 celdas, con semana de lunes a domingo, navegación de mes, botón **HOY**, bloqueo de fechas futuras e indicadores construidos desde los registros reales.
- Indicador amarillo para fotografías, cian para medidas, ambos cuando coexisten y un indicador neutro adicional para registros que solo tienen nota.
- Detalle de día existente, creación de día sin registro y edición del registro sin borrar el registro completo.
- Fotografías múltiples por día y por categoría, desde cámara o `PhotosPicker`, con miniaturas, visor ampliado, borrado individual confirmado y actualización de calendario y galería.
- Formulario de las diez medidas opcionales en kg/cm, con decimales, coma o punto, conversión de campo vacío a `nil`, rechazo de negativos y valores no finitos, y teclado que no bloquea el formulario.
- Nota multilínea opcional, editable y eliminable.
- Galería de fotografías reales, ordenada de más reciente a más antigua, con fecha, categoría, visor y acceso al registro diario.
- Uso de `PhysicalProgressService` y `PhysicalProgressPhotoStorageService` para las operaciones; ninguna vista inserta entidades ni llama a `modelContext.delete`.
- Estados de carga, error de lectura, error de guardado, error de fotografía, almacenamiento no disponible, permisos de cámara y listas vacías, con mensajes en español.

No se ha creado el esquema V10, no se ha modificado la migración V8 → V9, no se ha tocado `BackupManager`, no se ha modificado el workflow ni `EXPECTED_TESTS`, y no se han alterado las cinco rutinas personales.

---

## 2. Arquitectura de las nuevas vistas y ViewModels

La implementación sigue la arquitectura MVVM existente y separa lógica de presentación, estado de pantalla y acceso a datos:

### 2.1. `ProgressSection` y navegación

`ProgressSection` es un tipo de valor puro con dos casos, `.performance` y `.physical`. `AnalyticsView` conserva el contenido de rendimiento y lo envuelve en un `TabView` con `.page(indexDisplayMode: .never)`; el selector `ProgressSectionSwitcher` queda fuera del `TabView` para que la indicación de sección siempre esté visible. El estado seleccionado vive en `AnalyticsView` (`@State`). No se ha creado una pestaña nueva en la barra principal.

### 2.2. `PhysicalProgressViewModel`

Es el estado de la sección:

- `LoadState`: `.idle`, `.loading`, `.loaded`, `.failed(String)`.
- `month`: mes visible.
- `indicators`: diccionario `AAAAMMDD → indicador`.
- `galleryItems`: fotografías preparadas para la galería.
- `entries`: registros leídos.
- `storage` y `storageErrorMessage`: servicio de archivos y su error de preparación.
- `today`: día actual resuelto con la misma convención de calendario de Evolución Física.

`configure(context:storage:)` conecta SwiftData y el almacenamiento. `reload()` hace **una lectura** de todos los registros y reconstruye índice, indicadores y galería. Cambiar de mes (`shiftMonth`) o volver al mes actual (`showCurrentMonth`) solo filtra y recalcula en memoria; no vuelve a consultar SwiftData. Un fallo de lectura publica `.failed` y vacía las colecciones, pero la vista muestra el error, nunca lo interpreta como lista vacía.

### 2.3. `PhysicalProgressEntryEditorViewModel`

Gestiona el borrador del editor:

- En creación, las fotografías se guardan como `PendingPhoto` en memoria; seleccionar un día no crea nada.
- En edición, las fotografías existentes se leen del registro y las nuevas se añaden mediante el servicio.
- Mantiene el borrador de las diez medidas y la nota.
- `hasContent` impide guardar un registro sin fotografía, medida ni nota.
- `deletingPhotoWouldLeaveEmptyRecord` consulta el contenido **persistido** del registro, no el borrador, para no crear un registro vacío al borrar la última fotografía.
- `save(context:storage:)` crea con `createEntry` o `createEntryWithPhotos`, y en edición guarda nota y medidas juntas con `setNotesAndMeasurements`.

### 2.4. `PhysicalProgressPresentation`

Contiene tipos y lógica pura, sin SwiftData ni acceso a disco:

- `ProgressSection`.
- `PhysicalProgressMonth`, con construcción de 42 celdas y desplazamiento mensual.
- `PhysicalProgressDayIndicator` y `PhysicalProgressCalendarBuilder`.
- `PhysicalProgressGalleryItem` y `PhysicalProgressGalleryBuilder`.
- `PhysicalProgressMeasurementField`, `PhysicalProgressMeasurementsDraft` y `PhysicalProgressDisplay`.

### 2.5. Vistas

- `PhysicalProgressView`: pantalla principal, estados, selector, hojas de día y visor de galería.
- `PhysicalProgressCalendarView`: calendario, cabecera, leyenda e indicadores.
- `PhysicalProgressGalleryView`: cuadrícula de miniaturas y estado vacío.
- `PhysicalProgressPhotoComponents`: carga eficiente, cámara, `PhotosPicker`, categoría, alertas y visor.
- `PhysicalProgressEntrySheet`: coordina detalle, creación y edición de un día.
- `PhysicalProgressEntryDetailView`: detalle, fotos agrupadas, medidas y nota.
- `PhysicalProgressEntryEditorView`: formulario de fotos, medidas y nota.

La única lectura de SwiftData de la sección la realiza el ViewModel. Las celdas del calendario y las celdas de la galería no lanzan consultas.

---

## 3. Archivos nuevos

Respecto al commit base, el diff acumulado incorpora estos archivos (los modelos y servicios de 01/01.1/01.2 siguen siendo nuevos respecto a ese commit):

| Archivo | Contenido |
|---|---|
| `Models/PhysicalProgressEntry.swift` | Día natural, medidas, registro diario y sus propiedades derivadas. |
| `Models/PhysicalProgressPhoto.swift` | Categorías y metadatos de fotografía; nunca guarda blobs ni rutas absolutas. |
| `Services/PhysicalProgressService.swift` | Lectura, creación, nota, medidas y coordinación de fotografías. |
| `Services/PhysicalProgressPhotoStorageService.swift` | Escritura, lectura y borrado de archivos en Application Support. |
| `ViewModels/PhysicalProgressPresentation.swift` | Tipos puros de sección, mes, indicadores, galería, medidas y formato. |
| `ViewModels/PhysicalProgressViewModel.swift` | Estado de la sección y lectura única. |
| `ViewModels/PhysicalProgressEntryEditorViewModel.swift` | Borradores y operaciones del editor. |
| `Views/Progress/PhysicalProgressView.swift` | Pantalla principal y selector de sección. |
| `Views/Progress/PhysicalProgressCalendarView.swift` | Calendario mensual e indicadores. |
| `Views/Progress/PhysicalProgressGalleryView.swift` | Galería de miniaturas. |
| `Views/Progress/PhysicalProgressPhotoComponents.swift` | Cámara, Fotos, miniaturas, categoría y visor. |
| `Views/Progress/PhysicalProgressEntrySheet.swift` | Contenedor detalle/creación/edición. |
| `Views/Progress/PhysicalProgressEntryDetailView.swift` | Detalle de un registro. |
| `Views/Progress/PhysicalProgressEntryEditorView.swift` | Editor de un registro. |
| `AppGymTests/PhysicalProgressPersistenceTests.swift` | 44 pruebas de persistencia, validación y migración. |
| `AppGymTests/PhysicalProgressPhotoStorageTests.swift` | 17 pruebas del almacenamiento de fotografías. |
| `AppGymTests/PhysicalProgressUITests.swift` | 27 pruebas de presentación y editor. |

---

## 4. Archivos modificados

En el diff acumulado aparecen estos archivos ya existentes:

| Archivo | Cambio |
|---|---|
| `Views/AnalyticsView.swift` | Selector y `TabView` de RENDIMIENTO / EVOLUCIÓN FÍSICA; el contenido de rendimiento se conserva. |
| `Info.plist` | `NSCameraUsageDescription` para la cámara. |
| `project.yml` | La misma clave de cámara en la configuración de XcodeGen. |
| `App.swift` | Esquema V9 y migración V8 → V9 de la infraestructura de 01, ya presentes antes de este prompt; no se ha creado V10. |
| `AppGymTests/MigrationProtectionTests.swift` | Ajustes de la suite de migración de la infraestructura anterior. |
| `AppGymTests/RoutineSessionLinkTests.swift` | Ajustes de la suite de vínculos de sesión de la infraestructura anterior. |

Los tres últimos forman parte del diff acumulado 01/01.1/01.2; no son cambios funcionales nuevos del Prompt 02. `Views/AnalyticsView.swift`, `Info.plist` y `project.yml` son los únicos archivos ajenos a Evolución Física que ha tocado esta fase, y lo hacen por la navegación de Progreso y por el permiso de cámara.

---

## 5. Funcionamiento del calendario

- Se construye con `PhysicalProgressMonth`, que genera **42 celdas** (seis filas de siete).
- La semana empieza en lunes (`firstWeekday = 2`) y termina en domingo; la cabecera muestra `L M X J V S D`.
- Los días se identifican por `PhysicalProgressDay.key` (`AAAAMMDD`). No se comparan horas absolutas para decidir si dos fechas son el mismo día.
- Al entrar se muestra el mes y el año actuales, resueltos con el calendario de Evolución Física.
- Las flechas permiten mes anterior y siguiente; **HOY** vuelve al mes actual.
- Las fechas posteriores a hoy quedan deshabilitadas y no abren ninguna hoja. Si el mes entero es futuro, se muestra un aviso.
- Los indicadores se construyen de una sola pasada sobre los registros ya leídos:
  - amarillo si el registro tiene al menos una fotografía;
  - cian si tiene al menos una medida;
  - ambos si tiene las dos cosas;
  - neutro si solo tiene nota (extensión para que un registro válido no parezca vacío).
- Un registro sin contenido no genera indicador.
- Si hay más de un registro para el mismo día, el día no se abre de forma arbitraria: se muestra un aviso de conflicto.
- Tocar un día con registro abre el detalle; tocar un día sin registro abre el editor de creación. La selección **no inserta** nada.
- No se hace una consulta por celda ni una consulta por cada cambio de mes. El ViewModel lee una vez y filtra en memoria.

---

## 6. Funcionamiento de la galería

- `PhysicalProgressGalleryBuilder` recorre los registros leídos y construye una lista efímera de fotografías con su registro, día y categoría.
- El orden es de más reciente a más antigua por `addedAt`; en empate se usa el UUID para que el orden sea determinista.
- La galería muestra una cuadrícula de tres columnas con miniatura, fecha y categoría.
- No mantiene una segunda colección persistente: se reconstruye desde los registros y metadatos existentes.
- Al tocar una miniatura se abre el visor ampliado; desde él se puede abrir el registro diario.
- Las miniaturas se leen y decodifican con ImageIO a un tamaño máximo reducido, en una tarea detached, y se guardan en una `NSCache`. La galería no carga todos los originales simultáneamente.
- Después de crear, añadir o eliminar fotografías, el padre llama a `reload()`; calendario y galería se actualizan sin reiniciar la app.
- Una fotografía con categoría desconocida se conserva como «SIN CATEGORÍA» y no se aproxima a una categoría existente.

---

## 7. Integración de cámara y Fotos

- **Biblioteca:** `PhotosPicker` de PhotosUI, con `matching: .images` y `photoLibrary: .shared()`. Se permite elegir una imagen por operación; se pueden repetir operaciones para acumular varias fotografías en el mismo día y en la misma categoría.
- **Cámara:** `UIImagePickerController` con `sourceType = .camera` y `cameraCaptureMode = .photo`, presentado solo después de comprobar disponibilidad y autorización.
- **Permisos:** se consulta `AVCaptureDevice.authorizationStatus(for: .video)`. Si no está determinado se solicita; si está denegado o restringido se muestra una alerta con opción de abrir Ajustes. La app no se bloquea y la biblioteca sigue disponible.
- **Cancelación:** cancelar el selector de Fotos o la cámara no crea ni modifica nada.
- **Errores:** se muestran alertas para imagen no válida, fallo de lectura y cámara no disponible. El fallo de almacenamiento se presenta desde el editor/detalle.
- **Categorías:** FRONTAL, LATERAL, ESPALDA y LIBRE; se eligen antes de capturar o seleccionar. Varias fotografías pueden compartir categoría.
- **Datos:** la cámara entrega JPEG; la biblioteca usa la extensión preferida del tipo de contenido y cae a `jpg` si no existe. El servicio de almacenamiento valida las extensiones admitidas.
- **Privacidad:** se añadió `NSCameraUsageDescription`. **No se añadió `NSPhotoLibraryUsageDescription`** porque `PhotosPicker` es un selector del sistema que no la requiere; si en el futuro se accediera directamente a PHPhotoLibrary habría que añadirla.
- **Almacenamiento:** los bytes pasan por `PhysicalProgressPhotoStorageService`; el modelo solo guarda el nombre relativo. La vista no escribe archivos directamente ni usa rutas absolutas persistidas.

---

## 8. Gestión de medidas y notas

### Medidas

- Se usan las diez propiedades reales de `PhysicalProgressMeasurements`: peso, pecho, cintura, cadera, brazo izquierdo/derecho, muslo izquierdo/derecho y gemelo izquierdo/derecho.
- Todos los campos son opcionales. Un campo vacío se convierte en `nil`, nunca en `0`.
- Se aceptan coma y punto decimal; se rechazan valores negativos, no numéricos y no finitos.
- El formulario muestra la unidad (`KG` o `CM`) y una rejilla de dos columnas.
- Al editar, el borrador se rellena con los valores guardados. Se limita el redondeo de presentación para no perder medidas con varios decimales.
- El botón de guardado se deshabilita si no hay contenido; la validación de medidas se ejecuta antes de escribir.
- El teclado decimal no bloquea el formulario: `ScrollView`, avoidance de SwiftUI, botón de ocultar teclado y descarte interactivo.
- En edición, nota y medidas se guardan en **una sola transacción** mediante `setNotesAndMeasurements`; si falla, se deshace todo.

### Nota

- `TextField` multilínea con `axis: .vertical`.
- Se recorta el espacio exterior al guardar; una nota vacía se guarda como cadena vacía y el detalle no muestra el apartado.
- Se puede editar y borrar; el detalle solo muestra la nota cuando tiene texto.

---

## 9. Operaciones de persistencia utilizadas

| Operación | Servicio | Uso |
|---|---|---|
| Lectura de registros | `PhysicalProgressService.entries(in:)` | Carga única del ViewModel. |
| Creación sin fotos | `PhysicalProgressService.createEntry` | Nota y/o medidas. |
| Creación con fotos | `PhysicalProgressService.createEntryWithPhotos` | Solo fotos o combinación con nota/medidas; escribe archivos y metadatos de forma compensada. |
| Alta de foto existente | `PhysicalProgressService.addPhoto` | Detalle y editor de un registro ya creado. |
| Baja de foto | `PhysicalProgressService.removePhoto` | Borrado individual con confirmación; primero metadato, después archivo. |
| Nota + medidas | `PhysicalProgressService.setNotesAndMeasurements` | Guardado atómico de la edición. |
| Diagnóstico | `PhysicalProgressService.auditFiles` | Infraestructura de 01; no se usa desde la interfaz. |

Reglas respetadas:

- Las vistas no insertan entidades ni llaman a `modelContext.delete`.
- No se usa `try?` para ocultar errores de persistencia.
- Los servicios usan `PersistenceService.saveOrRollback` por defecto, con `rollback()` ante fallo.
- Un error de lectura se propaga como `.failed`, nunca como lista vacía.
- No se borra un `PhysicalProgressEntry` completo; esa operación queda fuera de alcance.
- Si al borrar la última fotografía el registro persistido quedaría sin nota, medidas ni fotos, la interfaz lo impide y pide guardar antes otro contenido.
- No se ha creado un segundo almacenamiento ni se han añadido blobs a SwiftData.

### APIs añadidas a `PhysicalProgressService`

Para cumplir la creación solo con fotos sin guardar un registro vacío y para que la edición de nota + medidas sea atómica, se añadieron dos operaciones mínimas:

1. `createEntryWithPhotos(for:notes:measurements:photos:storage:now:in:save:)`
2. `setNotesAndMeasurements(_:measurements:on:now:in:save:)`

Ambas validan antes de escribir, usan una sola operación de guardado y hacen rollback/compensación. Se documentan como desviación mínima en el apartado 16.

---

## 10. Tests añadidos y recuento total

### Recuento

| Bloque | Pruebas |
|---|---:|
| Suite anterior a Evolución Física | 834 |
| Prompt 01 | 52 |
| Prompt 01.1 | 5 |
| Prompt 01.2 | 2 |
| **Total previo documentado** | **893** |
| Prompt 02: `PhysicalProgressUITests` | 27 |
| Prompt 02: 2 pruebas nuevas en `PhysicalProgressPersistenceTests` | 2 |
| **Total previsto** | **922** |

Los archivos de Evolución Física contienen 88 pruebas: 44 en persistencia, 17 en almacenamiento y 27 en interfaz/presentación. De ellas, 29 son nuevas de esta fase y 59 pertenecen a 01/01.1/01.2.

### Cobertura nueva

`PhysicalProgressUITests` cubre, entre otras cosas:

- exposición y orden de RENDIMIENTO / EVOLUCIÓN FÍSICA;
- mes de 42 celdas, inicio en lunes, cruce de año y navegación;
- indicadores independientes de fotos y medidas, ambos, solo nota y fuera del mes;
- fusión de indicadores de registros duplicados y registro vacío sin indicador;
- conversión de campos vacíos a `nil`, coma/punto, medidas parciales y rechazo de negativos/no numéricos;
- ida y vuelta de los diez campos;
- galería ordenada, categoría desconocida y galería vacía;
- ViewModel con una sola lectura, navegación mensual sin nueva consulta, error de lectura y conflicto de día;
- detección de día actual/futuro;
- creación con fotos, rollback sin entidad ni archivo;
- editor: creación solo con fotos, rechazo de registro vacío, protección de la última foto y conversión de medidas.

`PhysicalProgressPersistenceTests` añade dos pruebas específicas:

- `testNotesAndMeasurementsAreSavedTogether`;
- `testAFailedCombinedSaveKeepsBothStoredValues`.

No se ha eliminado, modificado ni debilitado ningún test anterior. No se usa `XCTSkip`. Las pruebas de presentación no usan cámara, permisos reales ni reloj real; las que necesitan fecha usan `PhysicalProgressDay`/`now` controlados.

**`EXPECTED_TESTS` sigue siendo 834.** No se ha modificado el workflow. Como la suite prevista es 922, el CI fallará por exceso hasta que se autorice expresamente actualizar ese valor; es una consecuencia deliberada de no tocar el workflow en esta fase.

---

## 11. Validaciones estáticas realizadas

Se han ejecutado comprobaciones estáticas, no compilación:

1. **Parser Swift:** `tree-sitter` + `tree-sitter-swift` sobre los 18 archivos nuevos/modificados de Evolución Física y `AnalyticsView.swift`; sin nodos `ERROR` ni nodos faltantes. Es una validación sintáctica, no de tipos.
2. **Delimitadores:** comprobador propio de paréntesis, corchetes y llaves con manejo de cadenas y comentarios; todos los archivos afectados OK.
3. **`Info.plist`:** parseado como XML con PowerShell; OK. Contiene `NSCameraUsageDescription`.
4. **`project.yml`:** parseado como YAML con el paquete `yaml`; OK; los tres targets siguen presentes.
5. **Auditoría de prohibiciones:** búsqueda de `@Query` de Evolución Física, `modelContext.delete` en vistas, `AppSchemaV10` y `try?` de persistencia; sin usos prohibidos (solo comentarios explicativos).
6. **`git diff --check`:** ejecutado con `core.autocrlf=false`; salida vacía, `exit=0` (sin errores de whitespace). El archivo `diff_check` conserva el resultado.
7. **Diff acumulado:** 23 archivos; se aplicó con `git apply --check` y `git apply` sobre una copia limpia de `HEAD` en `/tmp`, y se comprobó que aparece el ViewModel nuevo, V9 y la clave de cámara.
8. **Recuento:** 44 + 17 + 27 = 88 pruebas de Evolución Física; 893 + 29 = 922 previstas. `grep -R "func test" AppGymTests` devuelve 922, coherente con el recuento documentado.
9. **Alcance:** `git diff` de `.github/workflows/build.yml` y `Services/BackupManager.swift` vacío; `EXPECTED_TESTS` sigue en 834.

No se ha ejecutado un typecheck real de Swift. Las firmas se han revisado manualmente contra los modelos, servicios y componentes existentes; esa revisión no sustituye al compilador.

---

## 12. Compilación y XCTest

**No se ha compilado y no se ha ejecutado XCTest.** El entorno es Windows y no dispone de:

- Xcode;
- `swiftc`;
- `xcodebuild`;
- simulador iOS.

Por tanto:

- no se afirma que el proyecto compile;
- no se afirma que las 922 pruebas pasen;
- no se simulan resultados de compilación ni de tests;
- no se han probado en dispositivo cámara, `PhotosPicker`, permisos, iCloud ni la interfaz real;
- no se han podido verificar visualmente las vistas.

La entrega incluye el código y las pruebas, pero la compilación y ejecución quedan pendientes en un Mac con Xcode.

---

## 13. Confirmación sobre V9 y BackupManager

- **V9:** `AppSchemaV9` sigue incluyendo las entidades de Evolución Física (`PhysicalProgressEntry` y `PhysicalProgressPhoto`) y la migración `V8 → V9` se mantiene. **No se ha creado V10.**
- Los modelos SwiftData existentes no se han modificado; las entidades de Evolución Física son nuevas respecto al commit base y ya estaban en V9 antes de esta fase.
- **`BackupManager`:** `git diff -- Services/BackupManager.swift` está vacío. No se ha tocado. Las fotografías no se exportan en el backup propio, conforme al alcance.
- **Workflow:** `git diff -- .github/workflows/build.yml` está vacío. `EXPECTED_TESTS` sigue en 834.
- **Almacenamiento:** no se ha creado un segundo sistema ni se ha cambiado la política de archivos de la infraestructura.

---

## 14. Confirmación sobre las cinco rutinas personales

No se ha modificado ningún archivo de rutinas, generación de rutinas, matriz de splits ni UUID de PUSH, PULL, LEGS, UPPER y LOWER. El diff acumulado no incluye esos archivos. Las únicas modificaciones ajenas a Evolución Física son la navegación de Progreso (`AnalyticsView`), las claves de cámara (`Info.plist`/`project.yml`) y los ajustes de tests de infraestructura anterior que ya formaban parte del diff.

---

## 15. Riesgos pendientes y limitaciones

1. **Sin compilación ni XCTest:** es la limitación principal. Puede haber errores de tipos o de API de SwiftUI/PhotosUI que el parser sintáctico no detecta.
2. **Sin prueba en dispositivo:** cámara, permisos, `PhotosPicker`, iCloud, miniaturas y visor no se han ejecutado. La denegación de cámara y la cancelación están implementadas, pero no verificadas visualmente.
3. **Gestos anidados:** el `TabView` exterior de secciones convive con el `TabView` interno de `MonthlyCalendarPagerView` en RENDIMIENTO. Es posible que el gesto horizontal del calendario compita con el cambio de sección; el selector superior sigue siendo una alternativa. Debe verificarse en dispositivo.
4. **Trabajo de disco en el hilo principal:** la lectura/decodificación de miniaturas es detached, pero las escrituras y borrados de `PhysicalProgressPhotoStorageService` se invocan de forma síncrona desde las acciones de la interfaz. Con imágenes grandes puede notarse una pausa; no se ha medido.
5. **Día actual fijado al crear el ViewModel:** si la app permanece abierta durante la medianoche, `today` puede quedar en el día anterior hasta que se recree la vista. Es un caso límite no cubierto por las pruebas.
6. **Formatos de imagen:** el almacenamiento admite jpg/jpeg/png/heic. Un RAW/DNG/GIF elegido en Fotos puede rechazarse con un error comprensible; no se convierte silenciosamente.
7. **Estado vacío del mes:** el mensaje «Sin registros» se muestra cuando no hay ningún registro global; si hay registros en otros meses, el mes visible puede aparecer vacío sin un mensaje específico de «este mes no tiene registros». La galería y la navegación siguen disponibles.
8. **Conflictos de datos:** si existen varias filas para un día, la interfaz avisa y no elige una; no se ofrece reparación desde esta pantalla.
9. **Sin borrado completo de registro:** deliberado. Para dejar de ver un registro con contenido no hay una acción de borrado total en esta fase.
10. **Sin backup de fotos:** las imágenes no se incluyen en el backup propio; sí quedan elegibles para las copias del sistema según la infraestructura anterior.
11. **CI:** la suite prevista 922 supera `EXPECTED_TESTS = 834`; el workflow fallará por exceso hasta autorización expresa.
12. **`NSPhotoLibraryUsageDescription`:** no se añadió porque `PhotosPicker` no la requiere. Si se cambia a acceso directo a la fototeca, habrá que añadirla.
13. **Xcode project:** no se ha regenerado `AppGym.xcodeproj` en Windows; el workflow ejecuta `xcodegen generate` y `project.yml` incluye los directorios `Models`, `Services`, `ViewModels` y `Views`, por lo que los archivos nuevos entran en el target al regenerar.

---

## 16. Desviaciones respecto al prompt

1. **Dos operaciones nuevas en `PhysicalProgressService`:** `createEntryWithPhotos` y `setNotesAndMeasurements`. Son necesarias para (a) crear solo con fotos sin registro vacío y con compensación de archivos y (b) guardar nota y medidas en una sola transacción. No cambian el esquema ni duplican el servicio.
2. **Indicador neutro para registros solo-nota:** el prompt define amarillo/cian; se añadió un tercer indicador discreto para que un registro con solo nota no quede invisible en el calendario. No sustituye a los dos indicadores requeridos.
3. **`NSCameraUsageDescription`:** añadida en `Info.plist` y `project.yml`. Es una clave de privacidad necesaria para la cámara, no un cambio de alcance funcional.
4. **`NSPhotoLibraryUsageDescription` no añadida:** decisión deliberada por usar `PhotosPicker`. Se documenta para que no se interprete como olvido.
5. **Protección de la última fotografía:** si borrarla dejaría el registro sin contenido, se bloquea y se pide guardar antes una nota o medida. Es la forma de cumplir «no borrar el registro completo» sin dejar entidades vacías.
6. **Navegación:** se usó un `TabView` paginado dentro de Progreso, no una pestaña principal nueva. El selector es la indicación visual y la alternativa accesible.
7. **Sin cambios en V9, migración, BackupManager, workflow, `EXPECTED_TESTS`, rutinas, commit, push ni GitHub Actions.**

---

## Archivos de la entrega

- `INFORME.md`: este documento.
- `FULL_DIFF.patch`: diff acumulado 01 + 01.1 + 01.2 + 02, con archivos nuevos incluidos; 23 archivos.
- `GIT_STATUS`: estado del árbol en el momento de la entrega.
- `diff_check`: resultado de `git diff --check` (sin errores; `exit=0`).
- `EVOLUCION_FISICA_02.zip`: código y pruebas con rutas relativas al proyecto.
- `scripts/verificar_entrega.sh`: comprobación de integridad y rutas del ZIP.

La compilación y XCTest quedan pendientes y no se presentan como realizados.
