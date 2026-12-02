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

    var hasOrphanedFile: Bool {
        return !fileIsGone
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
/// - **Sin registros vacíos automáticos**: leer un día no crea nada. Un
///   registro solo existe cuando el llamante lo pide explícitamente.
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

        try ensureCreationIsAllowed(
            for: day,
            measurements: measurements,
            now: now,
            in: context
        )

        var fileNames: [String] = []
        do {
            for photo in photos {
                let fileName: String = try storage.save(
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

        try ensureCreationIsAllowed(
            for: day,
            measurements: measurements,
            now: now,
            in: context
        )

        var fileNames: [String] = []
        do {
            for photo in photos {
                let fileName: String = try await PhysicalProgressPhotoStorageService.saveAsync(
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

    // MARK: Nota

    /// Guarda la nota personal del registro. Una cadena vacía borra la nota.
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
        entry.notes = notes
        entry.updatedAt = now

        guard save(context, "guardar la nota del registro de Evolución Física") else {
            context.rollback()
            throw PhysicalProgressError.saveFailed
        }
        return entry
    }

    /// Guarda la nota y las medidas en **una sola transacción**.
    ///
    /// El editor puede cambiar ambos campos a la vez; hacerlo con dos guardados
    /// dejaría la nota modificada si el segundo fallase. Esta operación valida
    /// las medidas antes de tocar la entidad y deshace todo si el guardado no
    /// se completa.
    @discardableResult
    static func setNotesAndMeasurements(
        _ notes: String,
        measurements: PhysicalProgressMeasurements,
        on entry: PhysicalProgressEntry,
        now: Date = Date(),
        in context: ModelContext,
        save: SaveOperation = defaultSave
    ) throws -> PhysicalProgressEntry {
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

    // MARK: Medidas

    /// Guarda las medidas corporales del registro.
    ///
    /// Los campos `nil` se guardan vacíos; nunca se convierten en cero. Un
    /// valor no finito o negativo se rechaza antes de tocar la entidad
    /// (`invalidMeasurements`) y el registro queda exactamente como estaba.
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
        try validate(measurements)

        entry.measurements = measurements
        entry.updatedAt = now

        guard save(context, "guardar las medidas del registro de Evolución Física") else {
            context.rollback()
            throw PhysicalProgressError.saveFailed
        }
        return entry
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
        let fileName: String = try storage.save(data: data, fileExtension: fileExtension)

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
                _ = try storage.removeIfPresent(fileName: fileName)
            } catch {
                print("[Evolución Física] La fotografía «\(fileName)» no se pudo retirar tras un guardado fallido: \(error)")
                throw PhysicalProgressError.saveFailedWithOrphanedFile(fileName: fileName)
            }
            throw PhysicalProgressError.saveFailed
        }

        return photo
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
        let fileName: String = try await PhysicalProgressPhotoStorageService.saveAsync(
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
                _ = try await PhysicalProgressPhotoStorageService.removeIfPresentAsync(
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
    /// - Throws: `saveFailed` si no se pudo eliminar el metadato. En ese caso no
    ///   se ha modificado ni la fotografía ni el archivo.
    @discardableResult
    static func removePhoto(
        _ photo: PhysicalProgressPhoto,
        now: Date = Date(),
        in context: ModelContext,
        storage: PhysicalProgressPhotoStorageService,
        save: SaveOperation = defaultSave
    ) throws -> PhysicalProgressPhotoRemoval {
        let photoID: UUID = photo.id
        let fileName: String = photo.fileName
        let entry: PhysicalProgressEntry? = photo.entry

        context.delete(photo)
        entry?.updatedAt = now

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
                _ = try storage.removeIfPresent(fileName: fileName)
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
            fileRemovalFailure: failure
        )
    }

    /// Variante asíncrona de `removePhoto`. Primero elimina y guarda el
    /// metadato en `MainActor`; solo si el guardado ha terminado bien retira el
    /// archivo fuera del hilo principal. Así un fallo nunca deja una fila
    /// apuntando a una imagen ya borrada.
    @MainActor
    @discardableResult
    static func removePhotoAsync(
        _ photo: PhysicalProgressPhoto,
        now: Date = Date(),
        in context: ModelContext,
        storage: PhysicalProgressPhotoStorageService,
        save: SaveOperation = defaultSave
    ) async throws -> PhysicalProgressPhotoRemoval {
        let photoID: UUID = photo.id
        let fileName: String = photo.fileName
        let entry: PhysicalProgressEntry? = photo.entry

        context.delete(photo)
        entry?.updatedAt = now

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
                _ = try await PhysicalProgressPhotoStorageService.removeIfPresentAsync(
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
            fileRemovalFailure: failure
        )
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
                _ = try storage.removeIfPresent(fileName: fileName)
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
                _ = try await PhysicalProgressPhotoStorageService.removeIfPresentAsync(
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
