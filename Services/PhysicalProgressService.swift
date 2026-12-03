import Foundation
import SwiftData

// MARK: - Errores de Evolución Física

/// Errores controlados de la persistencia de Evolución Física.
///
/// Existen para que un fallo de lectura, un día duplicado o un guardado fallido
/// no se confundan con «no hay registros» ni con una operación completada.
enum PhysicalProgressError: Error, Equatable, LocalizedError, CustomStringConvertible {
    /// SwiftData no pudo leer los registros.
    case readFailed(String)
    /// Ya existe un registro para ese día. No se sobrescribe nada.
    case duplicateEntry(dayKey: Int)
    /// Hay más de un registro para el mismo día (datos manipulados o de una
    /// importación externa). No se elige uno de forma arbitraria.
    case conflictingEntries(dayKey: Int, count: Int)
    /// Alguna medida no es un número finito no negativo.
    case invalidMeasurements([String])
    /// El guardado falló: se ha deshecho lo preparado.
    case saveFailed
    /// El guardado de la fotografía falló y, además, el archivo recién escrito
    /// no se pudo retirar. Queda constancia del nombre para poder limpiarlo.
    case saveFailedWithOrphanedFile(fileName: String)
    /// El día solicitado es posterior al día actual. No se crea nada.
    case futureDateNotAllowed(dayKey: Int)
    /// No se pudo resolver el día actual. Se rechaza la creación para no
    /// saltarse la regla de fechas futuras (validación fail-closed).
    case unableToDetermineCurrentDay
    /// El registro tiene fotografías, pero el almacenamiento privado no está
    /// disponible. No se elimina el registro para no dejar archivos sin
    /// referencia.
    case photoStorageUnavailable

    var errorDescription: String? {
        return description
    }

    var description: String {
        switch self {
        case .readFailed(let details):
            return "No se pudieron leer los registros de Evolución Física: \(details)"
        case .duplicateEntry:
            return "Ya existe un registro para ese día. No se ha creado otro ni se ha sobrescrito el existente."
        case .conflictingEntries(_, let count):
            return "Hay \(count) registros para el mismo día. No se elige ninguno de forma arbitraria: revisa los datos antes de continuar."
        case .invalidMeasurements(let fields):
            let list: String = fields.joined(separator: ", ")
            return "Hay medidas con un valor no válido (\(list)). Deben ser números finitos no negativos; un campo vacío se deja vacío."
        case .saveFailed:
            return "No se han podido guardar los cambios de Evolución Física. Se ha deshecho la operación."
        case .saveFailedWithOrphanedFile(let fileName):
            return "No se ha podido guardar la fotografía y su archivo «\(fileName)» no se ha podido retirar del almacenamiento privado. La fotografía no está registrada, pero el archivo sigue ocupando espacio."
        case .futureDateNotAllowed(let dayKey):
            return "No se puede crear un registro de Evolución Física en una fecha futura (día \(dayKey)). Elige hoy o un día anterior."
        case .unableToDetermineCurrentDay:
            return "No se pudo determinar el día actual del dispositivo. Por seguridad, no se ha creado el registro."
        case .photoStorageUnavailable:
            return "El almacenamiento privado de fotografías no está disponible, así que no se ha eliminado el registro. Así no quedan archivos sin referencia."
        }
    }
}

// MARK: - Fotografía pendiente de creación

/// Fotografía preparada por la interfaz antes de que exista su registro diario.
///
/// La creación de un registro con fotografías necesita que el archivo y los
/// metadatos se preparen juntos: si el guardado falla, no debe quedar ni una
/// fila ni un archivo. Este tipo de valor transporta los bytes y la categoría
/// sin crear ninguna entidad SwiftData.
struct PhysicalProgressPendingPhoto: Equatable, Sendable {
    let data: Data
    let fileExtension: String
    let category: PhysicalProgressPhotoCategory

    init(
        data: Data,
        fileExtension: String = "jpg",
        category: PhysicalProgressPhotoCategory
    ) {
        self.data = data
        self.fileExtension = fileExtension
        self.category = category
    }
}

// MARK: - Resultado del borrado de una fotografía

/// Resultado de eliminar una fotografía.
///
/// El metadato y el archivo se borran en dos pasos porque SwiftData y el
/// sistema de archivos no comparten una transacción. El orden es deliberado:
/// **primero los metadatos y solo después el archivo**. Así un fallo del
/// guardado deja la fotografía y su imagen intactas, y el peor caso posible es
/// un archivo huérfano (nunca una fila apuntando a una imagen ya borrada).
struct PhysicalProgressPhotoRemoval: Equatable {
    let photoID: UUID
    let fileName: String
    /// `true` si el archivo ya no existe al terminar (se ha borrado ahora o ya
    /// no estaba).
    let fileIsGone: Bool
    /// Detalle si el archivo no se pudo retirar; `nil` si no hubo incidencia.
    let fileRemovalFailure: String?
    /// Identidad del registro diario eliminado en la misma operación porque se
    /// quedó sin fotografías, sin nota y sin medidas. `nil` si el registro se
    /// conserva (todavía tiene contenido).
    var deletedEntryID: UUID? = nil

    var hasOrphanedFile: Bool {
        return !fileIsGone
    }

    /// `true` si la baja de la fotografía eliminó también el registro diario.
    var deletedEmptyEntry: Bool {
        return deletedEntryID != nil
    }
}

// MARK: - Resultado de guardar el contenido editable

/// Resultado de guardar la nota y las medidas de un registro diario.
///
/// Un registro sin fotografías puede quedarse sin contenido al borrar sus
/// últimas medidas. En ese caso se elimina en el mismo guardado y esta struct
/// lo declara, para que el editor no siga presentando un registro que ya no
/// existe.
struct PhysicalProgressEntryUpdate: Equatable {
    let entryID: UUID
    let dayKey: Int
    /// `true` si el registro se eliminó porque se quedó sin fotografías, sin
    /// nota y sin medidas.
    let deletedBecauseEmpty: Bool
}

// MARK: - Resultado de la sustitución de una fotografía

/// Resultado de sustituir el contenido de una fotografía existente.
///
/// La identidad (`photoID`), la categoría, la fecha de incorporación y la
/// relación con el registro diario no cambian: solo se reemplaza el archivo.
/// El archivo anterior se retira **después** de que el guardado de SwiftData se
/// haya confirmado. Si esa limpieza falla, la sustitución sigue siendo válida y
/// el fallo se declara aquí para poder detectarlo y limpiarlo más adelante.
struct PhysicalProgressPhotoReplacement: Equatable {
    let photoID: UUID
    let previousFileName: String
    let newFileName: String
    /// `true` si el archivo anterior ya no existe (se retiró ahora o ya no
    /// estaba).
    let previousFileIsGone: Bool
    /// `true` si el archivo anterior se conserva porque otra fotografía lo usa.
    let previousFileRetainedBecauseReferenced: Bool
    /// Detalle si el archivo anterior no se pudo retirar; `nil` si no hubo
    /// incidencia.
    let previousFileCleanupFailure: String?

    var hasOrphanedFile: Bool {
        return previousFileCleanupFailure != nil
    }
}

// MARK: - Resultado del borrado de un registro diario

/// Resultado de eliminar un registro diario completo.
///
/// Los metadatos se eliminan y se guardan antes de tocar ningún archivo. Los
/// nombres se dividen en tres grupos para que la interfaz y el diagnóstico
/// distingan lo que se limpió, lo que se conservó porque otra entidad lo usa y
/// lo que quedó ocupando espacio por un fallo de limpieza.
struct PhysicalProgressEntryDeletion: Equatable {
    let entryID: UUID
    let dayKey: Int
    let photoIDs: [UUID]
    /// Nombres de archivo que pertenecían al registro, únicos y ordenados.
    let fileNames: [String]
    /// Archivos que ya no existen al terminar (retirados ahora o ausentes).
    var removedFileNames: [String] = []
    /// Archivos conservados porque otra fotografía sigue usándolos.
    var retainedFileNames: [String] = []
    /// Archivos que no se pudieron retirar; quedan para limpieza posterior.
    var orphanedFileNames: [String] = []

    var deletedPhotoCount: Int {
        return photoIDs.count
    }

    var hasOrphanedFiles: Bool {
        return !orphanedFileNames.isEmpty
    }
}

// MARK: - Diagnóstico de archivos y metadatos

/// Fotografía cuyo archivo ya no está en disco.
struct PhysicalProgressMissingPhotoFile: Equatable, Sendable {
    let photoID: UUID
    let fileName: String
}

/// Diagnóstico de coherencia entre las filas de SwiftData y los archivos del
/// almacenamiento privado.
///
/// Es de solo lectura: no borra ni repara nada. Sirve para detectar los dos
/// casos que una caída a mitad de operación puede dejar (un metadato sin
/// archivo o un archivo sin metadato) sin que una fase posterior tenga que
/// adivinar.
struct PhysicalProgressStorageAudit: Equatable {
    /// Metadatos cuya imagen ya no existe, ordenados por nombre y UUID.
    var missingFiles: [PhysicalProgressMissingPhotoFile] = []
    /// Archivos del directorio que ninguna fotografía referencia, ordenados.
    var orphanedFileNames: [String] = []

    var isConsistent: Bool {
        return missingFiles.isEmpty && orphanedFileNames.isEmpty
    }
}

// MARK: - Servicio de Evolución Física

/// Punto único de creación, lectura y modificación de los registros diarios de
/// Evolución Física y de sus fotografías.
///
/// ## Reglas
///
/// - **Un registro por día**: `createEntry` rechaza un segundo registro para el
///   mismo día (`duplicateEntry`). No se usa `@Attribute(.unique)` porque el
///   índice único de SwiftData puede actualizar una fila existente al guardar y
///   convertir un duplicado en una sobrescritura silenciosa.
/// - **Sin fechas futuras**: `createEntry` rechaza un día posterior al día de
///   `now` (`futureDateNotAllowed`). La regla vive en el servicio, no solo en
///   la interfaz, y se comprueba antes de insertar o guardar nada. Si el día
///   actual no se puede resolver, también se rechaza
///   (`unableToDetermineCurrentDay`): la validación es fail-closed.
/// - **Sin registros vacíos**: leer un día no crea nada. Un registro solo
///   existe cuando el llamante lo pide explícitamente, y deja de existir cuando
///   se queda sin fotografías, sin medidas y sin nota. `removePhoto` y
///   `saveNotesAndMeasurements` eliminan ese registro vacío en el mismo
///   guardado de la operación que lo vació.
/// - **Las lecturas propagan el error**: un fallo de consulta lanza
///   `PhysicalProgressError.readFailed`; nunca se devuelve `[]` como si no
///   hubiera datos.
/// - **Un solo punto de guardado**: `PersistenceService.saveOrRollback` por
///   defecto, inyectable en las pruebas. Un guardado fallido deshace lo
///   preparado y se informa; no se usa `try? context.save()`.
/// - **Coordinación archivo ↔ SwiftData**: al añadir una fotografía se escribe
///   primero el archivo y, si el guardado de los metadatos falla, se retira el
///   archivo (compensación). Al eliminarla se guarda primero la baja del
///   metadato y solo después se borra el archivo. No se simula una transacción
///   atómica entre ambos sistemas: se elige el orden que nunca deja una fila
///   apuntando a una imagen inexistente.
enum PhysicalProgressService {

    /// Operación de guardado. En la app es `PersistenceService.saveOrRollback`;
    /// las pruebas la sustituyen para reproducir un fallo.
    typealias SaveOperation = (ModelContext, String) -> Bool

    static func defaultSave(_ context: ModelContext, _ operation: String) -> Bool {
        return PersistenceService.saveOrRollback(context, operation: operation)
    }

    /// Eliminación de un archivo concreto. En la app es
    /// `removeIfPresent`; las pruebas la sustituyen para reproducir un fallo de
    /// limpieza posterior al guardado.
    typealias FileRemoval = (PhysicalProgressPhotoStorageService, String) throws -> Bool

    /// Variante asíncrona de `FileRemoval`.
    typealias AsyncFileRemoval = (URL, String) async throws -> Bool

    static func defaultRemoveFile(
        _ storage: PhysicalProgressPhotoStorageService,
        _ fileName: String
    ) throws -> Bool {
        return try storage.removeIfPresentUncoordinated(fileName: fileName)
    }

    static func defaultRemoveFileAsync(
        rootDirectory: URL,
        fileName: String
    ) async throws -> Bool {
        return try await PhysicalProgressPhotoStorageService.removeIfPresentAsyncUncoordinated(
            rootDirectory: rootDirectory,
            fileName: fileName
        )
    }

    // MARK: Coordinación

    /// Ejecuta una modificación física bajo el coordinador global. Las rutas
    /// síncronas no esperan: si una copia o una restauración está en curso,
    /// lanzan `operationInProgress` sin tocar datos ni archivos.
    private static func withOperationAccess<T>(_ body: () throws -> T) throws -> T {
        return try PhysicalProgressOperationCoordinator.shared.withExclusiveAccess(body)
    }

    /// Variante asíncrona. Espera de forma cooperativa para que la operación
    /// fotográfica pueda completar su escritura fuera del hilo principal; el
    /// lease cubre también la persistencia de SwiftData y la compensación.
    @MainActor
    private static func withOperationAccess<T>(_ body: () async throws -> T) async throws -> T {
        let lease: PhysicalProgressOperationCoordinator.Lease = try await PhysicalProgressOperationCoordinator.shared.acquire()
        defer { PhysicalProgressOperationCoordinator.shared.release(lease) }
        return try await body()
    }

    // MARK: Lectura

    /// Todos los registros, ordenados por día ascendente y, en caso de empate
    /// (solo con datos manipulados), por fecha de creación.
    ///
    /// - Throws: `PhysicalProgressError.readFailed` si SwiftData no puede leer.
    static func entries(in context: ModelContext) throws -> [PhysicalProgressEntry] {
        let descriptor: FetchDescriptor<PhysicalProgressEntry> = FetchDescriptor<PhysicalProgressEntry>(
            sortBy: [
                SortDescriptor(\PhysicalProgressEntry.dayKey),
                SortDescriptor(\PhysicalProgressEntry.createdAt)
            ]
        )

        do {
            return try context.fetch(descriptor)
        } catch {
            print("[Evolución Física] No se pudieron leer los registros diarios: \(error)")
            throw PhysicalProgressError.readFailed(String(describing: error))
        }
    }

    /// Registros de un día concreto. Devuelve **todas** las filas que haya, sin
    /// quedarse con la primera: quien llama decide si varias son un conflicto.
    ///
    /// - Throws: `PhysicalProgressError.readFailed` si SwiftData no puede leer.
    static func entries(
        for day: PhysicalProgressDay,
        in context: ModelContext
    ) throws -> [PhysicalProgressEntry] {
        let key: Int = day.key
        let descriptor: FetchDescriptor<PhysicalProgressEntry> = FetchDescriptor<PhysicalProgressEntry>(
            predicate: #Predicate<PhysicalProgressEntry> { (entry: PhysicalProgressEntry) -> Bool in
                return entry.dayKey == key
            },
            sortBy: [SortDescriptor(\PhysicalProgressEntry.createdAt)]
        )

        do {
            return try context.fetch(descriptor)
        } catch {
            print("[Evolución Física] No se pudo leer el registro del día \(day.keyText): \(error)")
            throw PhysicalProgressError.readFailed(String(describing: error))
        }
    }

    /// Registro del día, o `nil` si ese día no tiene ninguno.
    ///
    /// - Throws: `conflictingEntries` si hay más de una fila para el día;
    ///   `readFailed` si la consulta falla.
    static func entry(
        for day: PhysicalProgressDay,
        in context: ModelContext
    ) throws -> PhysicalProgressEntry? {
        let matches: [PhysicalProgressEntry] = try entries(for: day, in: context)
        switch matches.count {
        case 0:
            return nil
        case 1:
            return matches[0]
        default:
            throw PhysicalProgressError.conflictingEntries(dayKey: day.key, count: matches.count)
        }
    }

    // MARK: Creación

    /// Crea el registro de un día.
    ///
    /// No se llama automáticamente al abrir un día: la pantalla debe pedirlo
    /// solo cuando haya algo que guardar. Si el día ya tiene registro, se lanza
    /// `duplicateEntry` y no se modifica nada.
    ///
    /// - Throws: `unableToDetermineCurrentDay` si no se puede resolver el día
    ///   de `now`; `futureDateNotAllowed` si el día es posterior; y
    ///   `invalidMeasurements`, `duplicateEntry`, `readFailed` o `saveFailed`
    ///   en el resto de casos.
    @discardableResult
    static func createEntry(
        for day: PhysicalProgressDay,
        notes: String = "",
        measurements: PhysicalProgressMeasurements = .empty,
        now: Date = Date(),
        in context: ModelContext,
        save: SaveOperation = defaultSave
    ) throws -> PhysicalProgressEntry {
        return try withOperationAccess {
            try ensureCreationIsAllowed(
                for: day,
                measurements: measurements,
                now: now,
                in: context
            )

            let entry: PhysicalProgressEntry = PhysicalProgressEntry(
                day: day,
                createdAt: now,
                notes: notes,
                measurements: measurements
            )
            context.insert(entry)

            guard save(context, "crear el registro diario de Evolución Física") else {
                context.rollback()
                throw PhysicalProgressError.saveFailed
            }
            return entry
        }
    }

    /// Crea un registro diario con una o varias fotografías de forma atómica
    /// respecto a lo que el usuario puede observar.
    ///
    /// Las validaciones de fecha, medidas y duplicado se ejecutan **antes** de
    /// escribir ningún archivo. Después se escriben todos los archivos y solo
    /// entonces se insertan el registro y sus metadatos. Si un archivo falla, se
    /// retiran los ya escritos; si el guardado falla, se deshace el contexto y se
    /// retiran todos los archivos. Nunca se crea un registro vacío por un fallo
    /// de almacenamiento.
    ///
    /// Con `photos` vacío se delega en `createEntry`, conservando exactamente el
    /// comportamiento de los registros sin fotografías.
    ///
    /// - Throws: los mismos errores que `createEntry`, errores del servicio de
    ///   almacenamiento, o `saveFailedWithOrphanedFile` si además falla la
    ///   compensación.
    @discardableResult
    static func createEntryWithPhotos(
        for day: PhysicalProgressDay,
        notes: String = "",
        measurements: PhysicalProgressMeasurements = .empty,
        photos: [PhysicalProgressPendingPhoto],
        storage: PhysicalProgressPhotoStorageService,
        now: Date = Date(),
        in context: ModelContext,
        save: SaveOperation = defaultSave
    ) throws -> PhysicalProgressEntry {
        guard !photos.isEmpty else {
            return try createEntry(
                for: day,
                notes: notes,
                measurements: measurements,
                now: now,
                in: context,
                save: save
            )
        }

        return try withOperationAccess {
            try ensureCreationIsAllowed(
                for: day,
                measurements: measurements,
                now: now,
                in: context
            )

            var fileNames: [String] = []
            do {
                for photo in photos {
                    let fileName: String = try storage.saveUncoordinated(
                        data: photo.data,
                        fileExtension: photo.fileExtension
                    )
                    fileNames.append(fileName)
                }
            } catch {
                if let orphanedFileName = removeFilesAfterFailedCreation(fileNames, storage: storage) {
                    throw PhysicalProgressError.saveFailedWithOrphanedFile(fileName: orphanedFileName)
                }
                throw error
            }

            let entry: PhysicalProgressEntry = PhysicalProgressEntry(
                day: day,
                createdAt: now,
                notes: notes,
                measurements: measurements
            )
            context.insert(entry)

            for (index, pending) in photos.enumerated() {
                let photo: PhysicalProgressPhoto = PhysicalProgressPhoto(
                    entry: entry,
                    category: pending.category,
                    fileName: fileNames[index],
                    addedAt: now
                )
                context.insert(photo)
            }
            entry.updatedAt = now

            guard save(context, "crear el registro diario con fotografías de Evolución Física") else {
                context.rollback()
                if let orphanedFileName = removeFilesAfterFailedCreation(fileNames, storage: storage) {
                    throw PhysicalProgressError.saveFailedWithOrphanedFile(fileName: orphanedFileName)
                }
                throw PhysicalProgressError.saveFailed
            }

            return entry
        }
    }

    /// Variante asíncrona de `createEntryWithPhotos`: las escrituras de los
    /// archivos se hacen fuera del hilo principal y la inserción y el guardado
    /// de SwiftData siguen ocurriendo en el `MainActor`, junto al contexto que
    /// les corresponde. Las validaciones y la compensación son las mismas que
    /// en la versión síncrona.
    @MainActor
    @discardableResult
    static func createEntryWithPhotosAsync(
        for day: PhysicalProgressDay,
        notes: String = "",
        measurements: PhysicalProgressMeasurements = .empty,
        photos: [PhysicalProgressPendingPhoto],
        storage: PhysicalProgressPhotoStorageService,
        now: Date = Date(),
        in context: ModelContext,
        save: SaveOperation = defaultSave
    ) async throws -> PhysicalProgressEntry {
        guard !photos.isEmpty else {
            return try createEntry(
                for: day,
                notes: notes,
                measurements: measurements,
                now: now,
                in: context,
                save: save
            )
        }

        return try await withOperationAccess {
            try ensureCreationIsAllowed(
                for: day,
                measurements: measurements,
                now: now,
                in: context
            )

            var fileNames: [String] = []
            do {
                for photo in photos {
                    let fileName: String = try await PhysicalProgressPhotoStorageService.saveAsyncUncoordinated(
                        rootDirectory: storage.rootDirectory,
                        data: photo.data,
                        fileExtension: photo.fileExtension
                    )
                    fileNames.append(fileName)
                }
            } catch {
                if let orphanedFileName = await removeFilesAfterFailedCreationAsync(
                    fileNames,
                    rootDirectory: storage.rootDirectory
                ) {
                    throw PhysicalProgressError.saveFailedWithOrphanedFile(fileName: orphanedFileName)
                }
                throw error
            }

            let entry: PhysicalProgressEntry = PhysicalProgressEntry(
                day: day,
                createdAt: now,
                notes: notes,
                measurements: measurements
            )
            context.insert(entry)

            for (index, pending) in photos.enumerated() {
                let photo: PhysicalProgressPhoto = PhysicalProgressPhoto(
                    entry: entry,
                    category: pending.category,
                    fileName: fileNames[index],
                    addedAt: now
                )
                context.insert(photo)
            }
            entry.updatedAt = now

            guard save(context, "crear el registro diario con fotografías de Evolución Física") else {
                context.rollback()
                if let orphanedFileName = await removeFilesAfterFailedCreationAsync(
                    fileNames,
                    rootDirectory: storage.rootDirectory
                ) {
                    throw PhysicalProgressError.saveFailedWithOrphanedFile(fileName: orphanedFileName)
                }
                throw PhysicalProgressError.saveFailed
            }

            return entry
        }
    }

    // MARK: Nota

    /// Guarda la nota personal del registro. Una cadena vacía borra la nota.
    ///
    /// Es una escritura de bajo nivel: no elimina el registro si la nota era el
    /// único contenido. Para eso existe `saveNotesAndMeasurements`.
    ///
    /// - Throws: `saveFailed` si el guardado falla (se deshace el cambio).
    @discardableResult
    static func setNotes(
        _ notes: String,
        on entry: PhysicalProgressEntry,
        now: Date = Date(),
        in context: ModelContext,
        save: SaveOperation = defaultSave
    ) throws -> PhysicalProgressEntry {
        return try withOperationAccess {
            entry.notes = notes
            entry.updatedAt = now

            guard save(context, "guardar la nota del registro de Evolución Física") else {
                context.rollback()
                throw PhysicalProgressError.saveFailed
            }
            return entry
        }
    }

    /// Guarda la nota y las medidas en **una sola transacción**.
    ///
    /// El editor puede cambiar ambos campos a la vez; hacerlo con dos guardados
    /// dejaría la nota modificada si el segundo fallase. Esta operación valida
    /// las medidas antes de tocar la entidad y deshace todo si el guardado no
    /// se completa.
    ///
    /// Es una escritura de bajo nivel: no decide sobre el registro vacío. Las
    /// rutas que pueden vaciar un registro usan `saveNotesAndMeasurements`, que
    /// lo elimina en el mismo guardado.
    @discardableResult
    static func setNotesAndMeasurements(
        _ notes: String,
        measurements: PhysicalProgressMeasurements,
        on entry: PhysicalProgressEntry,
        now: Date = Date(),
        in context: ModelContext,
        save: SaveOperation = defaultSave
    ) throws -> PhysicalProgressEntry {
        return try withOperationAccess {
            try validate(measurements)

            entry.notes = notes
            entry.measurements = measurements
            entry.updatedAt = now

            guard save(context, "guardar la nota y las medidas del registro de Evolución Física") else {
                context.rollback()
                throw PhysicalProgressError.saveFailed
            }
            return entry
        }
    }

    /// Guarda la nota y las medidas del registro y, si la operación lo deja sin
    /// fotografías, sin nota y sin medidas, elimina el registro diario vacío en
    /// el **mismo guardado**.
    ///
    /// Es la ruta del editor: borrar la última medida de un día que no tiene
    /// fotografías ni nota no se bloquea, se completa eliminando el registro
    /// vacío. No se retira ningún archivo porque este camino solo puede llegar a
    /// la eliminación cuando el registro no tiene fotografías; las bajas con
    /// archivos pasan por `removePhoto` o `deleteEntry`, que sí coordinan el
    /// almacenamiento.
    ///
    /// - Throws: `invalidMeasurements` si alguna medida no es válida (no se
    ///   modifica nada); `saveFailed` si SwiftData no guarda (se deshace todo,
    ///   incluida la eliminación del registro vacío).
    @discardableResult
    static func saveNotesAndMeasurements(
        _ notes: String,
        measurements: PhysicalProgressMeasurements,
        on entry: PhysicalProgressEntry,
        now: Date = Date(),
        in context: ModelContext,
        save: SaveOperation = defaultSave
    ) throws -> PhysicalProgressEntryUpdate {
        return try withOperationAccess {
            try validate(measurements)

            let entryID: UUID = entry.id
            let dayKey: Int = entry.dayKey

            entry.notes = notes
            entry.measurements = measurements

            if entry.content.isEmpty {
                // Un registro vacío no se conserva. La baja se decide con el
                // contenido ya escrito y se guarda una sola vez: un fallo
                // deshace también la eliminación.
                context.delete(entry)

                guard save(context, "eliminar el registro diario vacío de Evolución Física") else {
                    context.rollback()
                    throw PhysicalProgressError.saveFailed
                }

                return PhysicalProgressEntryUpdate(
                    entryID: entryID,
                    dayKey: dayKey,
                    deletedBecauseEmpty: true
                )
            }

            entry.updatedAt = now

            guard save(context, "guardar la nota y las medidas del registro de Evolución Física") else {
                context.rollback()
                throw PhysicalProgressError.saveFailed
            }

            return PhysicalProgressEntryUpdate(
                entryID: entryID,
                dayKey: dayKey,
                deletedBecauseEmpty: false
            )
        }
    }

    // MARK: Medidas

    /// Guarda las medidas corporales del registro.
    ///
    /// Los campos `nil` se guardan vacíos; nunca se convierten en cero. Un
    /// valor no finito o negativo se rechaza antes de tocar la entidad
    /// (`invalidMeasurements`) y el registro queda exactamente como estaba.
    ///
    /// Es una escritura de bajo nivel: no elimina el registro si las medidas lo
    /// dejan vacío. Para eso existe `saveNotesAndMeasurements`.
    ///
    /// - Throws: `invalidMeasurements` o `saveFailed`.
    @discardableResult
    static func setMeasurements(
        _ measurements: PhysicalProgressMeasurements,
        on entry: PhysicalProgressEntry,
        now: Date = Date(),
        in context: ModelContext,
        save: SaveOperation = defaultSave
    ) throws -> PhysicalProgressEntry {
        return try withOperationAccess {
            try validate(measurements)

            entry.measurements = measurements
            entry.updatedAt = now

            guard save(context, "guardar las medidas del registro de Evolución Física") else {
                context.rollback()
                throw PhysicalProgressError.saveFailed
            }
            return entry
        }
    }

    // MARK: Fotografías

    /// Añade una fotografía al registro.
    ///
    /// Orden de la operación:
    ///
    /// 1. El servicio de almacenamiento escribe el archivo con un nombre único.
    /// 2. Se inserta el metadato (`PhysicalProgressPhoto`) y se guarda junto con
    ///    el registro.
    /// 3. Si el guardado falla, se deshace el contexto y se retira el archivo
    ///    recién escrito. Si retirarlo también falla, se informa con
    ///    `saveFailedWithOrphanedFile`: nunca se presenta como guardado.
    ///
    /// Nunca se borra ni se sobrescribe el archivo de otra fotografía.
    ///
    /// - Throws: errores de `PhysicalProgressPhotoStorageService`, `readFailed`
    ///   (no aplica aquí), `saveFailed` o `saveFailedWithOrphanedFile`.
    @discardableResult
    static func addPhoto(
        data: Data,
        fileExtension: String = "jpg",
        category: PhysicalProgressPhotoCategory,
        to entry: PhysicalProgressEntry,
        storage: PhysicalProgressPhotoStorageService,
        addedAt: Date = Date(),
        in context: ModelContext,
        save: SaveOperation = defaultSave
    ) throws -> PhysicalProgressPhoto {
        return try withOperationAccess {
            let fileName: String = try storage.saveUncoordinated(data: data, fileExtension: fileExtension)

            let photo: PhysicalProgressPhoto = PhysicalProgressPhoto(
                entry: entry,
                category: category,
                fileName: fileName,
                addedAt: addedAt
            )
            context.insert(photo)
            entry.updatedAt = addedAt

            guard save(context, "guardar la fotografía de Evolución Física") else {
                context.rollback()
                do {
                    _ = try storage.removeIfPresentUncoordinated(fileName: fileName)
                } catch {
                    print("[Evolución Física] La fotografía «\(fileName)» no se pudo retirar tras un guardado fallido: \(error)")
                    throw PhysicalProgressError.saveFailedWithOrphanedFile(fileName: fileName)
                }
                throw PhysicalProgressError.saveFailed
            }

            return photo
        }
    }

    /// Variante asíncrona de `addPhoto`. El archivo se escribe fuera del hilo
    /// principal; la entidad y el contexto de SwiftData se tocan únicamente en
    /// `MainActor`. Si el guardado falla, el archivo recién escrito se retira
    /// antes de propagar el error.
    @MainActor
    @discardableResult
    static func addPhotoAsync(
        data: Data,
        fileExtension: String = "jpg",
        category: PhysicalProgressPhotoCategory,
        to entry: PhysicalProgressEntry,
        storage: PhysicalProgressPhotoStorageService,
        addedAt: Date = Date(),
        in context: ModelContext,
        save: SaveOperation = defaultSave
    ) async throws -> PhysicalProgressPhoto {
        return try await withOperationAccess {
            let fileName: String = try await PhysicalProgressPhotoStorageService.saveAsyncUncoordinated(
                rootDirectory: storage.rootDirectory,
                data: data,
                fileExtension: fileExtension
            )

            let photo: PhysicalProgressPhoto = PhysicalProgressPhoto(
                entry: entry,
                category: category,
                fileName: fileName,
                addedAt: addedAt
            )
            context.insert(photo)
            entry.updatedAt = addedAt

            guard save(context, "guardar la fotografía de Evolución Física") else {
                context.rollback()
                do {
                    _ = try await PhysicalProgressPhotoStorageService.removeIfPresentAsyncUncoordinated(
                        rootDirectory: storage.rootDirectory,
                        fileName: fileName
                    )
                } catch {
                    print("[Evolución Física] La fotografía «\(fileName)» no se pudo retirar tras un guardado fallido: \(error)")
                    throw PhysicalProgressError.saveFailedWithOrphanedFile(fileName: fileName)
                }
                throw PhysicalProgressError.saveFailed
            }

            return photo
        }
    }

    /// Elimina una fotografía y su archivo.
    ///
    /// Orden de la operación:
    ///
    /// 1. Se borra el metadato y se guarda. Si el guardado falla, se deshace y
    ///    **el archivo no se toca**: la fotografía sigue completa.
    /// 2. Solo después se retira el archivo. Si otro metadato (datos
    ///    manipulados) usara el mismo nombre, el archivo se conserva para no
    ///    romper esa otra fotografía.
    /// 3. Si el borrado del archivo falla, el metadato ya no existe y se
    ///    informa del archivo huérfano en el resultado; no se lanza un error que
    ///    pudiera interpretarse como «la fotografía sigue guardada».
    ///
    /// Si `deleteEntryWhenEmpty` es `true` (el valor por defecto) y la
    /// fotografía es la última de un registro sin nota ni medidas, el registro
    /// diario se elimina **en el mismo guardado**: no se deja un registro vacío
    /// y no hay un segundo guardado que pudiera fallar a medias.
    ///
    /// - Throws: `saveFailed` si no se pudo eliminar el metadato. En ese caso no
    ///   se ha modificado ni la fotografía, ni el archivo, ni el registro.
    @discardableResult
    static func removePhoto(
        _ photo: PhysicalProgressPhoto,
        now: Date = Date(),
        in context: ModelContext,
        storage: PhysicalProgressPhotoStorageService,
        deleteEntryWhenEmpty: Bool = true,
        save: SaveOperation = defaultSave
    ) throws -> PhysicalProgressPhotoRemoval {
        return try withOperationAccess {
            let photoID: UUID = photo.id
            let fileName: String = photo.fileName
            let entry: PhysicalProgressEntry? = photo.entry

            // La decisión se toma antes de borrar nada y con el contenido real
            // del registro: un borrador sin guardar no cuenta como contenido.
            let deletedEntryID: UUID? = removalDeletesEntry(
                entry,
                whenDeletingPhoto: deleteEntryWhenEmpty
            )

            context.delete(photo)
            if let deletedEntryID {
                if let entry {
                    context.delete(entry)
                }
            } else {
                entry?.updatedAt = now
            }

            guard save(context, "eliminar la fotografía de Evolución Física") else {
                context.rollback()
                throw PhysicalProgressError.saveFailed
            }

            var fileIsGone: Bool = false
            var failure: String? = nil

            do {
                let stillReferenced: Bool = try isFileReferenced(fileName: fileName, in: context)
                if stillReferenced {
                    failure = "El archivo lo usa otra fotografía; se conserva para no romperla."
                } else {
                    _ = try storage.removeIfPresentUncoordinated(fileName: fileName)
                    fileIsGone = true
                }
            } catch {
                print("[Evolución Física] El metadato de la fotografía \(photoID.uuidString) se eliminó, pero su archivo «\(fileName)» no: \(error)")
                failure = String(describing: error)
            }

            return PhysicalProgressPhotoRemoval(
                photoID: photoID,
                fileName: fileName,
                fileIsGone: fileIsGone,
                fileRemovalFailure: failure,
                deletedEntryID: deletedEntryID
            )
        }
    }

    /// Variante asíncrona de `removePhoto`. Primero elimina y guarda el
    /// metadato en `MainActor`; solo si el guardado ha terminado bien retira el
    /// archivo fuera del hilo principal. Así un fallo nunca deja una fila
    /// apuntando a una imagen ya borrada. La eliminación del registro vacío,
    /// cuando corresponde, forma parte del mismo guardado.
    @MainActor
    @discardableResult
    static func removePhotoAsync(
        _ photo: PhysicalProgressPhoto,
        now: Date = Date(),
        in context: ModelContext,
        storage: PhysicalProgressPhotoStorageService,
        deleteEntryWhenEmpty: Bool = true,
        save: SaveOperation = defaultSave
    ) async throws -> PhysicalProgressPhotoRemoval {
        return try await withOperationAccess {
            let photoID: UUID = photo.id
            let fileName: String = photo.fileName
            let entry: PhysicalProgressEntry? = photo.entry

            let deletedEntryID: UUID? = removalDeletesEntry(
                entry,
                whenDeletingPhoto: deleteEntryWhenEmpty
            )

            context.delete(photo)
            if let deletedEntryID {
                if let entry {
                    context.delete(entry)
                }
            } else {
                entry?.updatedAt = now
            }

            guard save(context, "eliminar la fotografía de Evolución Física") else {
                context.rollback()
                throw PhysicalProgressError.saveFailed
            }

            var fileIsGone: Bool = false
            var failure: String? = nil

            do {
                let stillReferenced: Bool = try isFileReferenced(fileName: fileName, in: context)
                if stillReferenced {
                    failure = "El archivo lo usa otra fotografía; se conserva para no romperla."
                } else {
                    _ = try await PhysicalProgressPhotoStorageService.removeIfPresentAsyncUncoordinated(
                        rootDirectory: storage.rootDirectory,
                        fileName: fileName
                    )
                    fileIsGone = true
                }
            } catch {
                print("[Evolución Física] El metadato de la fotografía \(photoID.uuidString) se eliminó, pero su archivo «\(fileName)» no: \(error)")
                failure = String(describing: error)
            }

            return PhysicalProgressPhotoRemoval(
                photoID: photoID,
                fileName: fileName,
                fileIsGone: fileIsGone,
                fileRemovalFailure: failure,
                deletedEntryID: deletedEntryID
            )
        }
    }

    /// Identidad del registro que debe eliminarse junto con la baja de una
    /// fotografía, o `nil` si el registro se conserva.
    ///
    /// Solo se elimina cuando la fotografía es la última y el registro no tiene
    /// nota ni medidas: si queda cualquier contenido, el registro diario se
    /// mantiene. La comprobación usa el contenido persistido, no el borrador del
    /// editor.
    private static func removalDeletesEntry(
        _ entry: PhysicalProgressEntry?,
        whenDeletingPhoto isEnabled: Bool
    ) -> UUID? {
        guard isEnabled, let entry else { return nil }
        guard entry.content.removingOnePhoto().isEmpty else { return nil }
        return entry.id
    }

    // MARK: Sustitución de una fotografía

    /// Sustituye el contenido de una fotografía existente sin cambiar su
    /// identidad, su categoría, su fecha de incorporación ni su registro diario.
    ///
    /// Orden de la operación:
    ///
    /// 1. Se valida la imagen y se escribe el archivo nuevo con un nombre único
    ///    (la escritura del servicio es atómica). El archivo anterior **no se
    ///    toca** en este paso.
    /// 2. Se actualiza `fileName` de la entidad existente y se guarda.
    /// 3. Si el guardado falla, se deshace el contexto (la entidad vuelve a
    ///    apuntar al archivo anterior) y se retira el archivo nuevo. El anterior
    ///    sigue intacto.
    /// 4. Solo después de un guardado confirmado se retira el archivo anterior,
    ///    siempre que ninguna otra fotografía lo use. Si esa limpieza falla, la
    ///    sustitución se mantiene y el fallo se declara en el resultado.
    ///
    /// Nunca se sobrescribe el archivo anterior y nunca se crea una segunda
    /// entidad `PhysicalProgressPhoto`.
    ///
    /// - Throws: `PhysicalProgressPhotoStorageError.emptyData` si la imagen está
    ///   vacía; errores del almacenamiento si el archivo nuevo no se puede
    ///   escribir; `saveFailed` si SwiftData no guarda (el anterior se conserva);
    ///   o `saveFailedWithOrphanedFile` si además falla la retirada del archivo
    ///   nuevo.
    @discardableResult
    static func replacePhoto(
        _ photo: PhysicalProgressPhoto,
        data: Data,
        fileExtension: String = "jpg",
        storage: PhysicalProgressPhotoStorageService,
        now: Date = Date(),
        in context: ModelContext,
        save: SaveOperation = defaultSave,
        removeFile: FileRemoval = PhysicalProgressService.defaultRemoveFile
    ) throws -> PhysicalProgressPhotoReplacement {
        return try withOperationAccess {
            guard !data.isEmpty else {
                throw PhysicalProgressPhotoStorageError.emptyData
            }

            let photoID: UUID = photo.id
            let previousFileName: String = photo.fileName

            // Primero el archivo nuevo. Si esta escritura falla, la entidad y el
            // archivo anterior no se han modificado en absoluto.
            let newFileName: String = try storage.saveUncoordinated(data: data, fileExtension: fileExtension)

        photo.fileName = newFileName
        photo.entry?.updatedAt = now

        guard save(context, "sustituir la fotografía de Evolución Física") else {
            context.rollback()

            var orphanedFileName: String? = nil
            do {
                _ = try removeFile(storage, newFileName)
            } catch {
                print("[Evolución Física] El archivo nuevo «\(newFileName)» de la sustitución no se pudo retirar tras un guardado fallido: \(error)")
                orphanedFileName = newFileName
            }

            if let orphanedFileName {
                throw PhysicalProgressError.saveFailedWithOrphanedFile(fileName: orphanedFileName)
            }
            throw PhysicalProgressError.saveFailed
        }

            return cleanupPreviousFile(
                photoID: photoID,
                previousFileName: previousFileName,
                newFileName: newFileName,
                storage: storage,
                in: context,
                removeFile: removeFile
            )
        }
    }

    /// Variante asíncrona de `replacePhoto`. La escritura del archivo nuevo y
    /// la retirada del anterior se hacen fuera del hilo principal; la entidad y
    /// el contexto de SwiftData solo se tocan en `MainActor`.
    @MainActor
    @discardableResult
    static func replacePhotoAsync(
        _ photo: PhysicalProgressPhoto,
        data: Data,
        fileExtension: String = "jpg",
        storage: PhysicalProgressPhotoStorageService,
        now: Date = Date(),
        in context: ModelContext,
        save: SaveOperation = defaultSave,
        removeFile: AsyncFileRemoval = PhysicalProgressService.defaultRemoveFileAsync
    ) async throws -> PhysicalProgressPhotoReplacement {
        return try await withOperationAccess {
            guard !data.isEmpty else {
                throw PhysicalProgressPhotoStorageError.emptyData
            }

            let photoID: UUID = photo.id
            let previousFileName: String = photo.fileName

            let newFileName: String = try await PhysicalProgressPhotoStorageService.saveAsyncUncoordinated(
                rootDirectory: storage.rootDirectory,
                data: data,
                fileExtension: fileExtension
            )

        photo.fileName = newFileName
        photo.entry?.updatedAt = now

        guard save(context, "sustituir la fotografía de Evolución Física") else {
            context.rollback()

            var orphanedFileName: String? = nil
            do {
                _ = try await removeFile(storage.rootDirectory, newFileName)
            } catch {
                print("[Evolución Física] El archivo nuevo «\(newFileName)» de la sustitución no se pudo retirar tras un guardado fallido: \(error)")
                orphanedFileName = newFileName
            }

            if let orphanedFileName {
                throw PhysicalProgressError.saveFailedWithOrphanedFile(fileName: orphanedFileName)
            }
            throw PhysicalProgressError.saveFailed
        }

        var previousFileIsGone: Bool = false
        var retainedBecauseReferenced: Bool = false
        var cleanupFailure: String? = nil

        do {
            let stillReferenced: Bool = try isFileReferenced(fileName: previousFileName, in: context)
            if stillReferenced {
                retainedBecauseReferenced = true
            } else {
                _ = try await removeFile(storage.rootDirectory, previousFileName)
                previousFileIsGone = true
            }
        } catch {
            print("[Evolución Física] La fotografía \(photoID.uuidString) se sustituyó, pero su archivo anterior «\(previousFileName)» no se pudo limpiar: \(error)")
            cleanupFailure = String(describing: error)
        }

            return PhysicalProgressPhotoReplacement(
                photoID: photoID,
                previousFileName: previousFileName,
                newFileName: newFileName,
                previousFileIsGone: previousFileIsGone,
                previousFileRetainedBecauseReferenced: retainedBecauseReferenced,
                previousFileCleanupFailure: cleanupFailure
            )
        }
    }

    /// Retira el archivo anterior de una sustitución ya guardada. No revierte
    /// nada: si el archivo lo usa otra fotografía se conserva, y si la limpieza
    /// falla se declara en el resultado.
    private static func cleanupPreviousFile(
        photoID: UUID,
        previousFileName: String,
        newFileName: String,
        storage: PhysicalProgressPhotoStorageService,
        in context: ModelContext,
        removeFile: FileRemoval
    ) -> PhysicalProgressPhotoReplacement {
        var previousFileIsGone: Bool = false
        var retainedBecauseReferenced: Bool = false
        var cleanupFailure: String? = nil

        do {
            let stillReferenced: Bool = try isFileReferenced(fileName: previousFileName, in: context)
            if stillReferenced {
                retainedBecauseReferenced = true
            } else {
                _ = try removeFile(storage, previousFileName)
                previousFileIsGone = true
            }
        } catch {
            print("[Evolución Física] La fotografía \(photoID.uuidString) se sustituyó, pero su archivo anterior «\(previousFileName)» no se pudo limpiar: \(error)")
            cleanupFailure = String(describing: error)
        }

        return PhysicalProgressPhotoReplacement(
            photoID: photoID,
            previousFileName: previousFileName,
            newFileName: newFileName,
            previousFileIsGone: previousFileIsGone,
            previousFileRetainedBecauseReferenced: retainedBecauseReferenced,
            previousFileCleanupFailure: cleanupFailure
        )
    }

    // MARK: Borrado completo de un registro

    /// Elimina un registro diario completo junto con sus fotografías, medidas y
    /// nota.
    ///
    /// Orden de la operación:
    ///
    /// 1. Se identifican las fotografías y sus archivos **antes** de borrar
    ///    nada. Si el registro tiene archivos y no hay almacenamiento, se
    ///    rechaza la operación: borrar los metadatos dejaría archivos sin
    ///    referencia.
    /// 2. Se eliminan las fotografías y el registro, y se guarda. Si el guardado
    ///    falla, se deshace todo (`rollback`): el registro, sus fotos y sus
    ///    archivos siguen como estaban.
    /// 3. Solo con el guardado confirmado se retiran los archivos que ya no usa
    ///    ninguna otra fotografía. Un archivo compartido se conserva; un fallo de
    ///    limpieza se declara en `orphanedFileNames` y no revierte la baja.
    ///
    /// No usa la cascada de SwiftData como única garantía: las fotografías se
    /// borran explícitamente antes que su registro.
    ///
    /// - Throws: `photoStorageUnavailable` si hay archivos y no hay
    ///   almacenamiento; `saveFailed` si SwiftData no guarda (nada se pierde).
    @discardableResult
    static func deleteEntry(
        _ entry: PhysicalProgressEntry,
        storage: PhysicalProgressPhotoStorageService?,
        in context: ModelContext,
        save: SaveOperation = defaultSave,
        removeFile: FileRemoval = PhysicalProgressService.defaultRemoveFile
    ) throws -> PhysicalProgressEntryDeletion {
        return try withOperationAccess {
            let entryID: UUID = entry.id
            let dayKey: Int = entry.dayKey
            let photos: [PhysicalProgressPhoto] = entry.sortedPhotos
        let photoIDs: [UUID] = photos.map { (photo: PhysicalProgressPhoto) -> UUID in
            return photo.id
        }
        let fileNames: [String] = Array(
            Set(photos.map { (photo: PhysicalProgressPhoto) -> String in
                return photo.fileName
            })
        ).sorted()

        if !fileNames.isEmpty && storage == nil {
            throw PhysicalProgressError.photoStorageUnavailable
        }

        for photo in photos {
            context.delete(photo)
        }
        context.delete(entry)

        guard save(context, "eliminar el registro diario de Evolución Física") else {
            context.rollback()
            throw PhysicalProgressError.saveFailed
        }

        var result: PhysicalProgressEntryDeletion = PhysicalProgressEntryDeletion(
            entryID: entryID,
            dayKey: dayKey,
            photoIDs: photoIDs,
            fileNames: fileNames
        )

        guard let storage else {
            return result
        }

        for fileName in fileNames {
            do {
                let stillReferenced: Bool = try isFileReferenced(fileName: fileName, in: context)
                if stillReferenced {
                    result.retainedFileNames.append(fileName)
                } else {
                    _ = try removeFile(storage, fileName)
                    result.removedFileNames.append(fileName)
                }
            } catch {
                print("[Evolución Física] El registro \(entryID.uuidString) se eliminó, pero su archivo «\(fileName)» no se pudo limpiar: \(error)")
                result.orphanedFileNames.append(fileName)
            }
        }

            return result
        }
    }

    /// Variante asíncrona de `deleteEntry`. La eliminación de los archivos se
    /// hace fuera del hilo principal; las entidades y el contexto solo se tocan
    /// en `MainActor`.
    @MainActor
    @discardableResult
    static func deleteEntryAsync(
        _ entry: PhysicalProgressEntry,
        storage: PhysicalProgressPhotoStorageService?,
        in context: ModelContext,
        save: SaveOperation = defaultSave,
        removeFile: AsyncFileRemoval = PhysicalProgressService.defaultRemoveFileAsync
    ) async throws -> PhysicalProgressEntryDeletion {
        return try await withOperationAccess {
            let entryID: UUID = entry.id
            let dayKey: Int = entry.dayKey
            let photos: [PhysicalProgressPhoto] = entry.sortedPhotos
        let photoIDs: [UUID] = photos.map { (photo: PhysicalProgressPhoto) -> UUID in
            return photo.id
        }
        let fileNames: [String] = Array(
            Set(photos.map { (photo: PhysicalProgressPhoto) -> String in
                return photo.fileName
            })
        ).sorted()

        if !fileNames.isEmpty && storage == nil {
            throw PhysicalProgressError.photoStorageUnavailable
        }

        for photo in photos {
            context.delete(photo)
        }
        context.delete(entry)

        guard save(context, "eliminar el registro diario de Evolución Física") else {
            context.rollback()
            throw PhysicalProgressError.saveFailed
        }

        var result: PhysicalProgressEntryDeletion = PhysicalProgressEntryDeletion(
            entryID: entryID,
            dayKey: dayKey,
            photoIDs: photoIDs,
            fileNames: fileNames
        )

        guard let storage else {
            return result
        }

        for fileName in fileNames {
            do {
                let stillReferenced: Bool = try isFileReferenced(fileName: fileName, in: context)
                if stillReferenced {
                    result.retainedFileNames.append(fileName)
                } else {
                    _ = try await removeFile(storage.rootDirectory, fileName)
                    result.removedFileNames.append(fileName)
                }
            } catch {
                print("[Evolución Física] El registro \(entryID.uuidString) se eliminó, pero su archivo «\(fileName)» no se pudo limpiar: \(error)")
                result.orphanedFileNames.append(fileName)
            }
        }

            return result
        }
    }

    // MARK: Diagnóstico

    /// Compara los metadatos persistidos con los archivos del directorio.
    ///
    /// Solo lee: no elimina archivos ni filas. Un fallo de cualquiera de las dos
    /// lecturas se propaga; nunca se interpreta como «todo coherente».
    static func auditFiles(
        in context: ModelContext,
        storage: PhysicalProgressPhotoStorageService
    ) throws -> PhysicalProgressStorageAudit {
        let photos: [PhysicalProgressPhoto]
        do {
            photos = try context.fetch(FetchDescriptor<PhysicalProgressPhoto>())
        } catch {
            throw PhysicalProgressError.readFailed(String(describing: error))
        }

        let files: Set<String> = Set(try storage.storedFileNames())

        var missing: [PhysicalProgressMissingPhotoFile] = []
        var referenced: Set<String> = []
        for photo in photos {
            referenced.insert(photo.fileName)
            if !files.contains(photo.fileName) {
                missing.append(
                    PhysicalProgressMissingPhotoFile(
                        photoID: photo.id,
                        fileName: photo.fileName
                    )
                )
            }
        }

        missing.sort { (lhs: PhysicalProgressMissingPhotoFile, rhs: PhysicalProgressMissingPhotoFile) -> Bool in
            if lhs.fileName != rhs.fileName {
                return lhs.fileName < rhs.fileName
            }
            return lhs.photoID.uuidString < rhs.photoID.uuidString
        }

        return PhysicalProgressStorageAudit(
            missingFiles: missing,
            orphanedFileNames: files.subtracting(referenced).sorted()
        )
    }

    // MARK: Interno

    /// `true` si alguna fotografía persistida usa este archivo.
    ///
    /// Se consulta **después** de guardar la baja del metadato: el borrado
    /// físico del archivo nunca puede romper otra fila.
    private static func isFileReferenced(
        fileName: String,
        in context: ModelContext
    ) throws -> Bool {
        let name: String = fileName
        let descriptor: FetchDescriptor<PhysicalProgressPhoto> = FetchDescriptor<PhysicalProgressPhoto>(
            predicate: #Predicate<PhysicalProgressPhoto> { (photo: PhysicalProgressPhoto) -> Bool in
                return photo.fileName == name
            }
        )

        do {
            return try context.fetchCount(descriptor) > 0
        } catch {
            throw PhysicalProgressError.readFailed(String(describing: error))
        }
    }

    /// Comprueba fecha, medidas y duplicado antes de cualquier escritura.
    private static func ensureCreationIsAllowed(
        for day: PhysicalProgressDay,
        measurements: PhysicalProgressMeasurements,
        now: Date,
        in context: ModelContext
    ) throws {
        // La regla se aplica aquí, no solo en la interfaz. Se compara el día
        // natural (`AAAAMMDD`) con el día de `now`, usando la misma convención
        // de calendario que el resto de Evolución Física. No se comparan horas
        // absolutas ni `startOfDay` de calendarios distintos.
        //
        // `now` es inyectable para que la validación sea determinista en las
        // pruebas y no dependa del reloj del equipo. Si el día actual no se
        // puede resolver, la función lanza `unableToDetermineCurrentDay`: la
        // validación nunca deja pasar la creación por falta de ese dato.
        try ensureCreationDayIsNotFuture(
            day,
            currentDay: PhysicalProgressDay(date: now)
        )

        try validate(measurements)

        let existing: [PhysicalProgressEntry] = try entries(for: day, in: context)
        guard existing.isEmpty else {
            throw PhysicalProgressError.duplicateEntry(dayKey: day.key)
        }
    }

    /// Retira los archivos recién escritos tras un fallo. Devuelve el primer
    /// nombre que no se pudo retirar, si lo hay.
    private static func removeFilesAfterFailedCreation(
        _ fileNames: [String],
        storage: PhysicalProgressPhotoStorageService
    ) -> String? {
        var orphanedFileName: String? = nil
        for fileName in fileNames {
            do {
                _ = try storage.removeIfPresentUncoordinated(fileName: fileName)
            } catch {
                print("[Evolución Física] El archivo «\(fileName)» no se pudo retirar tras un fallo de creación: \(error)")
                if orphanedFileName == nil {
                    orphanedFileName = fileName
                }
            }
        }
        return orphanedFileName
    }

    /// Compensación asíncrona de los archivos escritos antes de que fallase una
    /// creación. La eliminación se hace fuera del hilo principal; el resultado
    /// conserva el primer archivo que no se pudo retirar.
    @MainActor
    private static func removeFilesAfterFailedCreationAsync(
        _ fileNames: [String],
        rootDirectory: URL
    ) async -> String? {
        var orphanedFileName: String? = nil
        for fileName in fileNames {
            do {
                _ = try await PhysicalProgressPhotoStorageService.removeIfPresentAsyncUncoordinated(
                    rootDirectory: rootDirectory,
                    fileName: fileName
                )
            } catch {
                print("[Evolución Física] El archivo «\(fileName)» no se pudo retirar tras un fallo de creación: \(error)")
                if orphanedFileName == nil {
                    orphanedFileName = fileName
                }
            }
        }
        return orphanedFileName
    }

    /// Aplica la regla fail-closed de fechas futuras.
    ///
    /// Es una función pura (no recibe ni toca el contexto) para poder probar el
    /// caso en que el día actual no se puede resolver sin añadir parámetros
    /// artificiales a `createEntry`.
    ///
    /// El calendario gregoriano de AppGym resuelve cualquier `Date` válida en
    /// año, mes y día, por lo que `currentDay == nil` no ocurre en condiciones
    /// normales. El `guard` se mantiene para que un cambio futuro de calendario
    /// o una plataforma que no resuelva la fecha no permita crear el registro
    /// silenciosamente.
    ///
    /// - Throws: `unableToDetermineCurrentDay` si `currentDay` es `nil`;
    ///   `futureDateNotAllowed` si `day` es posterior a `currentDay`.
    static func ensureCreationDayIsNotFuture(
        _ day: PhysicalProgressDay,
        currentDay: PhysicalProgressDay?
    ) throws {
        guard let currentDay else {
            throw PhysicalProgressError.unableToDetermineCurrentDay
        }
        guard day.key <= currentDay.key else {
            throw PhysicalProgressError.futureDateNotAllowed(dayKey: day.key)
        }
    }

    /// Valida las medidas antes de escribir nada.
    private static func validate(_ measurements: PhysicalProgressMeasurements) throws {
        var invalid: [String] = []

        func check(_ value: Double?, _ field: String) {
            guard let value else { return }
            if !value.isFinite || value < 0 {
                invalid.append(field)
            }
        }

        check(measurements.weightKg, "weightKg")
        check(measurements.chestCm, "chestCm")
        check(measurements.waistCm, "waistCm")
        check(measurements.hipsCm, "hipsCm")
        check(measurements.leftArmCm, "leftArmCm")
        check(measurements.rightArmCm, "rightArmCm")
        check(measurements.leftThighCm, "leftThighCm")
        check(measurements.rightThighCm, "rightThighCm")
        check(measurements.leftCalfCm, "leftCalfCm")
        check(measurements.rightCalfCm, "rightCalfCm")

        guard invalid.isEmpty else {
            throw PhysicalProgressError.invalidMeasurements(invalid)
        }
    }
}
