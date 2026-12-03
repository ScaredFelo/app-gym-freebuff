# ENTREGA — EVOLUCIÓN FÍSICA 02.4.3.1

## Corrección del ámbito de `referenceCount` en `BackupManager.swift`

- **Fase:** 02.4.3.1 (corrección de compilación sobre 02.4.3).
- **Base del parche acumulado:** `a964a60` (`prerutina popupv2`).
- **HEAD del repositorio:** `87138a2` (`actualitzacio V3 progress fisic`).
- **Archivos modificados en esta fase:** 1 (`Services/BackupManager.swift`).
- **Estado de Git al entregar:** cambios en el árbol de trabajo, **sin commit y sin push**.
- **Número de tests declarados:** 1.014 (sin cambios). `EXPECTED_TESTS` del workflow: **834** (intacto).

---

## 1. Problema original

Dos errores de compilación en `Services/BackupManager.swift`, en las dos funciones de
exportación de backup que gestionan las fotografías de Evolución Física:

- `createBackupIncludingPhysicalProgressUncoordinated(context:includePhotos:storage:)` — variante síncrona (línea ~706).
- `createBackupIncludingPhysicalProgressAsyncUncoordinated(context:includePhotos:storage:)` — variante asíncrona (línea ~836).

Errores señalados en las líneas aproximadas 740 y 869:
«use of unresolved identifier / cannot find `referenceCount` in scope».

## 2. Causa

En ambas funciones, `referenceCount` se declaraba **dentro** del bloque de validación:

```swift
if includePhotos {
    let referenceCount: Int = snapshot.reduce(0) { ... }
    guard referenceCount <= 50_000 else { throw BackupError.physicalProgressTooLarge }
}
```

Ese bloque cerraba el ámbito de la constante. Sin embargo, más abajo, dentro del bloque
`if includePhotos` que resuelve el almacenamiento de fotografías, se volvía a consultar
`referenceCount` para decidir si hacía falta resolver el almacenamiento:

```swift
if includePhotos {
    let photoStorage: PhysicalProgressPhotoStorageService?
    if referenceCount > 0 { ... }   // fuera de ámbito
}
```

La variable no existía en ese punto: el error es de ámbito léxico, no de lógica. El cálculo
en sí era correcto y la única ejecución posible del uso posterior ocurría con
`includePhotos == true`, por lo que elevar el cálculo al ámbito de la función **no cambia
ningún comportamiento**.

## 3. Corrección aplicada

Se ha elevado el cálculo de `referenceCount` al ámbito de cada función, inmediatamente
después de la validación de `snapshot.count <= 10_000` y **antes** del primer bloque
`if includePhotos`. El cálculo se realiza **una sola vez** y la validación de 50.000
referencias sigue estando **exclusivamente** dentro de `if includePhotos`.

### 3.1. Variante síncrona — `createBackupIncludingPhysicalProgressUncoordinated`

Antes:

```swift
        if includePhotos {
            let referenceCount: Int = snapshot.reduce(0) { (partial: Int, entry: PhysicalProgressEntryExportSnapshot) -> Int in
                return partial + entry.photoReferences.count
            }
            guard referenceCount <= 50_000 else {
                throw BackupError.physicalProgressTooLarge
            }
        }
```

Después:

```swift
        let referenceCount: Int = snapshot.reduce(0) { (partial: Int, entry: PhysicalProgressEntryExportSnapshot) -> Int in
            return partial + entry.photoReferences.count
        }

        if includePhotos {
            guard referenceCount <= 50_000 else {
                throw BackupError.physicalProgressTooLarge
            }
        }
```

Uso posterior (sin cambios):

```swift
        if includePhotos {
            let photoStorage: PhysicalProgressPhotoStorageService?
            if referenceCount > 0 {
                photoStorage = try resolvePhotoStorage(storage)
            } else {
                photoStorage = nil
            }
```

### 3.2. Variante asíncrona — `createBackupIncludingPhysicalProgressAsyncUncoordinated`

Misma corrección, con el bloque idéntico (la única diferencia entre ambas variantes sigue
siendo el uso de `await` en `loadDataAsync` y `validatePhotoDataAsync`, no tocado por esta
corrección):

```swift
        let referenceCount: Int = snapshot.reduce(0) { (partial: Int, entry: PhysicalProgressEntryExportSnapshot) -> Int in
            return partial + entry.photoReferences.count
        }

        if includePhotos {
            guard referenceCount <= 50_000 else {
                throw BackupError.physicalProgressTooLarge
            }
        }
```

### 3.3. Invariantes conservados

- Una sola evaluación de `snapshot.reduce(...)` por función (no se duplica el cálculo).
- Límite de 50.000 referencias sin cambios.
- La validación del límite solo se ejecuta con `includePhotos == true`.
- Con `includePhotos == false` no se añade ninguna validación nueva ni ningún efecto: el
  valor calculado se descarta y la rama `else` de `entryDTOs` sigue siendo la misma.
- Lógica de `resolvePhotoStorage(storage)` sin tocar.
- Ambas variantes (síncrona y asíncrona) quedan con la misma estructura y el mismo orden
  de operaciones.
- Diff de esta fase: `8 inserciones, 6 eliminaciones` en un único archivo. Neto: 2 líneas
  (la declaración y una línea en blanco), sin cambios funcionales.

## 4. Verificaciones realizadas

Todas las comprobaciones siguientes se han ejecutado realmente en el entorno local
(Windows, Git Bash). Se indica el comando y el resultado.

| # | Comprobación | Comando / método | Resultado |
|---|---|---|---|
| 1 | `referenceCount` calculado antes de usarse | lectura de `Services/BackupManager.swift` líneas 706–820 y 836–950 | Correcto en ambas funciones: declaración en 726 y 856, usos en 731/741 y 861/871 |
| 2 | Todas las apariciones en el proyecto | `grep -n "referenceCount" Services/BackupManager.swift` (búsqueda global con ripgrep: 6 coincidencias, todas en ese archivo) | 6 apariciones: 2 declaraciones + 4 usos, todas dentro del ámbito de su función |
| 3 | Sin referencias fuera de ámbito | revisión de las 6 apariciones y de las llaves de ambas funciones | Ninguna fuera de ámbito |
| 4 | Límite de 50.000 solo con `includePhotos` | lectura del código resultante | `guard referenceCount <= 50_000` únicamente dentro de `if includePhotos` |
| 5 | Paridad síncrona/asíncrona | comparación de ambos bloques | Estructura idéntica; solo difieren en `await` (preexistente) |
| 6 | `git diff --check` (cambio local) | `git diff --check` | Sin errores, `exit=0` |
| 7 | `git diff --check` (acumulado desde `a964a60`) | `git diff --check a964a60` | Sin errores, `exit=0` |
| 8 | Alcance del diff de esta fase | `git diff --stat` | `Services/BackupManager.swift \| 14 ++++++++------`, 1 archivo, 8 inserciones / 6 eliminaciones |
| 9 | Alcance del parche acumulado | `git diff --shortstat a964a60` | 32 archivos, 15.093 inserciones, 107 eliminaciones (incluye esta corrección) |
| 10 | El parche acumulado corresponde al árbol actual | `git apply --check --reverse FULL_DIFF.patch` | Aplica en reversa sin errores (y por tanto aplica en directo sobre `a964a60`) |
| 11 | Integridad del ZIP | `unzip -t` / `Expand-Archive` según plataforma | CRC correcto |
| 12 | Hashes de la entrega | `sha256sum -c SHA256SUMS.txt` | Todos OK |
| 13 | `EXPECTED_TESTS` intacto | `grep EXPECTED_TESTS .github/workflows/build.yml` | 834, sin cambios |
| 14 | Workflow sin cambios | `git status` / `git diff a964a60 -- .github` | Nada modificado en `.github/` |

Resultado de `git diff --check` (contenido de `DIFF_CHECK.txt`): sin avisos de espacio en
blanco ni de fin de archivo en ninguna de las dos invocaciones.

## 5. Tests y limitaciones del entorno

- **No se ha compilado.** El entorno disponible es Windows con Git Bash; **no hay macOS,
  Xcode, `swiftc` ni `xcodebuild`**, y no existe `swift` en el `PATH`. No se ha ejecutado
  una compilación real de Xcode ni una ejecución real de XCTest.
- **No se ha ejecutado XCTest.** No se ha ejecutado ninguna prueba, ni parcial ni total.
  No se afirma que la suite de 1.014 tests pase: solo se declara que **no se ha modificado
  ningún test** y que el número declarado (1.014) sigue siendo el mismo.
- **No se ha generado ni validado ningún IPA.**
- **No se ha lanzado GitHub Actions** ni se ha hecho commit o push: el gate de CI
  (`EXPECTED_TESTS=834`) permanece sin ejecutar por esta fase.
- Las verificaciones de las filas 1–10 y 13–14 son **análisis estático y comprobaciones de
  Git**; no sustituyen a una compilación real. La corrección elimina los dos errores de
  ámbito señalados, pero la confirmación definitiva de compilación requiere macOS + Xcode.
- **No se han añadido tests.** Esta fase solo corrige el ámbito de una constante; el
  comportamiento observable (límite de 50.000 referencias y resolución del almacenamiento)
  no cambia y ya está cubierto por las pruebas existentes de backup de Evolución Física
  (`AppGymTests/PhysicalProgressBackupTests.swift`). Añadir una prueba del ámbito de una
  variable local no aportaría una verificación de comportamiento.
- El repositorio avisa de `LF will be replaced by CRLF` al generar el diff; es una
  advertencia preexistente de `core.autocrlf` en Windows, no un cambio de contenido
  (el diff de esta fase es de 8/6 líneas, no de archivo completo).

## 6. Restricciones respetadas (confirmación)

No se ha modificado nada de lo siguiente:

- `PhysicalProgressOperationCoordinator` (FIFO, continuaciones, cancelación, leases): intacto.
- Modelos SwiftData, `AppSchemaV9`, migraciones: intactos.
- Formato JSON v3 del backup y compatibilidad con backups v1 y v2: intactos.
- Copia automática previa a una restauración: intacta.
- Política de restauración de rutinas personales y plantillas originales: intacta.
- `PhysicalProgressPhotoStorageService` y el almacenamiento de fotografías: intactos.
- Tests: ninguno eliminado, desactivado ni debilitado.
- `.github/workflows/build.yml`: sin cambios; `EXPECTED_TESTS=834` intacto.
- Fase 02.5: no iniciada.
- No hay refactorizaciones adicionales: el diff contiene únicamente el movimiento del
  cálculo de `referenceCount` en las dos funciones.

## 7. Estado de Git

```
$ git status
En la rama master
...
Cambios no rastreados para el commit:
        modificado:         Services/BackupManager.swift
```

(Consulte `GIT_STATUS.txt` para la salida completa e íntegra, incluida la carpeta de esta
entrega como contenido no rastreado.)

- Sin `git add`, sin commit, sin push y sin ejecución de workflows.

## 8. Contenido de la entrega

| Archivo | Descripción |
|---|---|
| `INFORME.md` | Este informe. |
| `FULL_DIFF.patch` | Parche acumulado completo desde `a964a60` (`git diff a964a60`), incluida esta corrección. |
| `GIT_STATUS.txt` | Salida completa de `git status` al finalizar. |
| `DIFF_CHECK.txt` | Salida de `git diff --check` y `git diff --check a964a60`. |
| `verificar_entrega.sh` | Script reproducible de verificación de integridad. |
| `SHA256SUMS.txt` | SHA-256 de los archivos de la entrega **y del ZIP**. |
| `EVOLUCION_FISICA_02.4.3.1.zip` | ZIP de la entrega con rutas relativas. |

Nota sobre el ZIP: `SHA256SUMS.txt` incluye el hash del propio ZIP, por lo que ese archivo
no puede formar parte de su contenido sin una autorreferencia imposible. El ZIP contiene los
cinco artefactos de contenido (`INFORME.md`, `FULL_DIFF.patch`, `GIT_STATUS.txt`,
`DIFF_CHECK.txt`, `verificar_entrega.sh`) y su integridad se comprueba por CRC y por el hash
de `SHA256SUMS.txt`.
