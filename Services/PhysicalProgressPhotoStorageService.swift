import Foundation

// MARK: - Errores del almacenamiento de fotografías

/// Errores controlados del almacenamiento local de fotografías.
///
/// Se exponen con un mensaje en español y con los detalles técnicos del error
/// original de Foundation, para que un fallo de disco no se convierta en una
/// fotografía «guardada» que en realidad no existe.
enum PhysicalProgressPhotoStorageError: Error, Equatable, LocalizedError, CustomStringConvertible {
    /// La app no tiene un directorio privado de Application Support.
    case directoryUnavailable
    /// No se pudo crear el directorio o la ruta existe y no es una carpeta.
    case directoryCreationFailed(details: String)
    /// No se pudo listar el contenido del directorio.
    case directoryReadFailed(details: String)
    /// La extensión no es una imagen admitida.
    case unsupportedFileExtension(String)
    /// El nombre contiene separadores, empieza por punto o intenta salir del
    /// directorio.
    case invalidFileName(String)
    /// No hay datos que guardar.
    case emptyData
    /// No se pudo encontrar un nombre libre (prácticamente imposible con UUID).
    case fileNameCollision
    case writeFailed(fileName: String, details: String)
    case fileNotFound(String)
    case readFailed(fileName: String, details: String)
    case removeFailed(fileName: String, details: String)

    var errorDescription: String? {
        return description
    }

    var description: String {
        switch self {
        case .directoryUnavailable:
            return "No se ha podido acceder al directorio privado de la app para guardar las fotografías."
        case .directoryCreationFailed(let details):
            return "No se ha podido preparar el directorio de fotografías: \(details)"
        case .directoryReadFailed(let details):
            return "No se ha podido leer el directorio de fotografías: \(details)"
        case .unsupportedFileExtension(let value):
            return "La extensión «\(value)» no es una imagen admitida (jpg, jpeg, png o heic)."
        case .invalidFileName(let value):
            return "El nombre de archivo «\(value)» no es válido: debe ser un nombre relativo sin separadores de ruta."
        case .emptyData:
            return "La imagen no contiene datos."
        case .fileNameCollision:
            return "No se ha podido asignar un nombre único al archivo de la fotografía."
        case .writeFailed(let fileName, let details):
            return "No se ha podido guardar la fotografía «\(fileName)»: \(details)"
        case .fileNotFound(let fileName):
            return "La fotografía «\(fileName)» no existe en el almacenamiento privado de la app."
        case .readFailed(let fileName, let details):
            return "No se ha podido leer la fotografía «\(fileName)»: \(details)"
        case .removeFailed(let fileName, let details):
            return "No se ha podido eliminar la fotografía «\(fileName)»: \(details)"
        }
    }
}

// MARK: - Almacenamiento local de fotografías

/// Guarda, recupera y elimina las imágenes de Evolución Física en el
/// directorio privado de la app.
///
/// ## Decisiones
///
/// - **Nada de blobs en SwiftData**: el modelo solo guarda el nombre del
///   archivo; la imagen vive en disco.
/// - **Nada de rutas absolutas**: el modelo nunca guarda una URL. El nombre es
///   relativo al directorio raíz del servicio, así que cambiar de dispositivo o
///   de contenedor no invalida las referencias.
/// - **Nada de nombres temporales**: el archivo se nombra con un UUID propio y
///   se escribe con `.atomic`, de modo que un fallo a mitad de escritura no
///   deja un archivo parcial ni pisa el de otra fotografía.
/// - **Nada fuera del directorio**: `fileURL(for:)` rechaza separadores,
///   `..` y nombres que empiecen por punto. Una fila manipulada no puede hacer
///   que la app lea o borre archivos ajenos.
/// - **Nada en servidores propios**: todo queda en Application Support, dentro
///   del contenedor privado de la app; AppGym no envía las imágenes a ningún
///   servicio externo ni implementa sincronización en la nube.
/// - **Copias de seguridad del sistema**: las fotografías permanecen
///   **elegibles** para las copias de iOS (iCloud o copia del dispositivo). El
///   directorio no se marca con `isExcludedFromBackup` y no se aplica ninguna
///   exclusión a su carpeta padre; iOS decide si lo incluye según la
///   configuración del usuario. Que iOS pueda copiarlo no significa que AppGym
///   use un servicio de nube propio.
///
/// El servicio no conoce SwiftData ni decide cuándo se crea o se elimina una
/// fila: esa coordinación (y la compensación si el guardado falla) vive en
/// `PhysicalProgressService`.
///
/// La raíz se inyecta en las pruebas con un directorio temporal; en la app se
/// usa el inicializador que resuelve Application Support.
struct PhysicalProgressPhotoStorageService {
    /// Nombre de la carpeta dentro de Application Support.
    static let defaultDirectoryName: String = "PhysicalProgressPhotos"

    /// Extensiones admitidas, ya normalizadas.
    private static let supportedExtensions: Set<String> = ["jpg", "jpeg", "png", "heic"]

    /// Directorio raíz de las imágenes.
    let rootDirectory: URL

    private let fileManager: FileManager

    /// Inicializador para pruebas y para cualquier llamante que ya tenga una
    /// raíz (por ejemplo, un directorio temporal).
    init(rootDirectory: URL, fileManager: FileManager = .default) {
        self.rootDirectory = rootDirectory
        self.fileManager = fileManager
    }

    /// Raíz de producción: `Application Support/PhysicalProgressPhotos`.
    ///
    /// Es almacenamiento privado del contenedor de la app (no visible en la app
    /// Archivos) y no requiere ningún servicio externo.
    ///
    /// El directorio **no** se marca como excluido de las copias de seguridad
    /// del sistema: las fotografías siguen siendo elegibles para iCloud o para
    /// la copia del dispositivo. AppGym no las envía a servidores propios.
    init(fileManager: FileManager = .default) throws {
        guard let base: URL = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw PhysicalProgressPhotoStorageError.directoryUnavailable
        }
        self.init(
            rootDirectory: base.appendingPathComponent(
                PhysicalProgressPhotoStorageService.defaultDirectoryName,
                isDirectory: true
            ),
            fileManager: fileManager
        )
    }

    // MARK: Guardar

    /// Guarda una imagen y devuelve el nombre de archivo que hay que persistir
    /// en `PhysicalProgressPhoto.fileName`.
    ///
    /// La escritura es atómica: Foundation escribe en un archivo temporal del
    /// mismo directorio y lo renombra al terminar. Si algo falla, se intenta
    /// retirar el temporal y no se devuelve ningún nombre.
    ///
    /// - Parameters:
    ///   - data: bytes de la imagen. Un `Data` vacío se rechaza.
    ///   - fileExtension: extensión sin punto; `jpeg` se normaliza a `jpg`.
    /// - Returns: nombre relativo del archivo, único dentro del directorio.
    ///
    /// La operación completa se ejecuta bajo el coordinador global. Las rutas
    /// internas que ya tienen un lease (por ejemplo, un alta de registro con
    /// varias fotos) usan `saveUncoordinated` para no anidar adquisiciones.
    func save(data: Data, fileExtension: String = "jpg") throws -> String {
        return try PhysicalProgressOperationCoordinator.shared.withExclusiveAccess {
            try saveUncoordinated(data: data, fileExtension: fileExtension)
        }
    }

    /// Variante interna de `save` para llamantes que ya poseen el lease del
    /// coordinador. No debe usarse fuera de una operación coordinada.
    func saveUncoordinated(data: Data, fileExtension: String = "jpg") throws -> String {
        guard !data.isEmpty else {
            throw PhysicalProgressPhotoStorageError.emptyData
        }

        let extensionValue: String = try normalizedExtension(fileExtension)
        try ensureDirectoryExists()

        let fileName: String = try uniqueFileName(fileExtension: extensionValue)
        let url: URL = rootDirectory.appendingPathComponent(fileName, isDirectory: false)

        do {
            try data.write(to: url, options: [.atomic])
        } catch {
            // La escritura atómica no debería dejar nada, pero si el sistema
            // dejó un archivo a medias no se convierte en una imagen huérfana
            // silenciosa: se intenta retirar y se informa del fallo original.
            if fileManager.fileExists(atPath: url.path) {
                do {
                    try fileManager.removeItem(at: url)
                } catch {
                    print("[Evolución Física] No se pudo retirar el archivo incompleto «\(fileName)»: \(error)")
                }
            }
            throw PhysicalProgressPhotoStorageError.writeFailed(
                fileName: fileName,
                details: String(describing: error)
            )
        }

        return fileName
    }

    /// Variante asíncrona de `save` para no bloquear el hilo principal con
    /// imágenes grandes. Solo se transportan valores `Sendable` (la raíz del
    /// directorio, los bytes y la extensión); el servicio se reconstruye dentro
    /// de la tarea para no compartir `FileManager` ni estado mutable.
    static func saveAsync(
        rootDirectory: URL,
        data: Data,
        fileExtension: String = "jpg"
    ) async throws -> String {
        return try await PhysicalProgressOperationCoordinator.shared.withExclusiveAccess {
            try await saveAsyncUncoordinated(
                rootDirectory: rootDirectory,
                data: data,
                fileExtension: fileExtension
            )
        }
    }

    /// Variante interna asíncrona para llamantes que ya poseen el lease. No
    /// debe usarse fuera de una operación coordinada.
    static func saveAsyncUncoordinated(
        rootDirectory: URL,
        data: Data,
        fileExtension: String = "jpg"
    ) async throws -> String {
        return try await Task.detached(priority: .userInitiated) {
            let service: PhysicalProgressPhotoStorageService = PhysicalProgressPhotoStorageService(
                rootDirectory: rootDirectory
            )
            return try service.saveUncoordinated(data: data, fileExtension: fileExtension)
        }.value
    }

    func saveAsync(data: Data, fileExtension: String = "jpg") async throws -> String {
        return try await Self.saveAsync(
            rootDirectory: rootDirectory,
            data: data,
            fileExtension: fileExtension
        )
    }

    func saveAsyncUncoordinated(data: Data, fileExtension: String = "jpg") async throws -> String {
        return try await Self.saveAsyncUncoordinated(
            rootDirectory: rootDirectory,
            data: data,
            fileExtension: fileExtension
        )
    }

    // MARK: Leer

    /// Bytes de una imagen guardada.
    ///
    /// Distingue «el archivo no existe» (`fileNotFound`) de «existe pero no se
    /// puede leer» (`readFailed`): un fallo de lectura nunca se convierte en
    /// una imagen vacía.
    func loadData(fileName: String) throws -> Data {
        let url: URL = try validatedURL(for: fileName)
        guard fileManager.fileExists(atPath: url.path) else {
            throw PhysicalProgressPhotoStorageError.fileNotFound(fileName)
        }

        do {
            return try Data(contentsOf: url)
        } catch {
            throw PhysicalProgressPhotoStorageError.readFailed(
                fileName: fileName,
                details: String(describing: error)
            )
        }
    }

    /// Variante asíncrona de `loadData` para lecturas fuera del hilo principal.
    static func loadDataAsync(rootDirectory: URL, fileName: String) async throws -> Data {
        return try await Task.detached(priority: .userInitiated) {
            let service: PhysicalProgressPhotoStorageService = PhysicalProgressPhotoStorageService(
                rootDirectory: rootDirectory
            )
            return try service.loadData(fileName: fileName)
        }.value
    }

    func loadDataAsync(fileName: String) async throws -> Data {
        return try await Self.loadDataAsync(
            rootDirectory: rootDirectory,
            fileName: fileName
        )
    }

    /// `true` si el archivo existe dentro del directorio y es un archivo
    /// normal. Un nombre inválido devuelve `false` sin tocar el disco.
    func fileExists(fileName: String) -> Bool {
        guard let url: URL = sanitizedURL(for: fileName) else { return false }
        var isDirectory: ObjCBool = false
        let exists: Bool = fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory)
        return exists && !isDirectory.boolValue
    }

    /// URL absoluta de un archivo guardado. Es la única forma de obtener una
    /// ruta para mostrar la imagen; esa ruta **no** se persiste nunca en
    /// SwiftData.
    func fileURL(for fileName: String) throws -> URL {
        return try validatedURL(for: fileName)
    }

    /// Nombres de todos los archivos regulares del directorio, ordenados.
    ///
    /// Si el directorio aún no existe devuelve `[]` (no hay nada guardado); un
    /// fallo real de lectura se propaga. Las subcarpetas no se incluyen.
    func storedFileNames() throws -> [String] {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: rootDirectory.path, isDirectory: &isDirectory) else {
            return []
        }
        guard isDirectory.boolValue else {
            throw PhysicalProgressPhotoStorageError.directoryReadFailed(
                details: "La ruta de fotografías existe y no es una carpeta."
            )
        }

        do {
            let urls: [URL] = try fileManager.contentsOfDirectory(
                at: rootDirectory,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )
            let names: [String] = try urls.compactMap { (url: URL) -> String? in
                let values: URLResourceValues = try url.resourceValues(forKeys: [.isRegularFileKey])
                return values.isRegularFile == true ? url.lastPathComponent : nil
            }
            return names.sorted()
        } catch {
            throw PhysicalProgressPhotoStorageError.directoryReadFailed(details: String(describing: error))
        }
    }

    // MARK: Eliminar

    /// Elimina un archivo concreto. Otros archivos del directorio no se tocan.
    ///
    /// - Throws: `fileNotFound` si ya no existe, `removeFailed` si el sistema
    ///   no puede borrarlo.
    func remove(fileName: String) throws {
        try PhysicalProgressOperationCoordinator.shared.withExclusiveAccess {
            try removeUncoordinated(fileName: fileName)
        }
    }

    /// Variante interna de `remove` para llamantes que ya poseen el lease. No
    /// debe usarse fuera de una operación coordinada.
    func removeUncoordinated(fileName: String) throws {
        let url: URL = try validatedURL(for: fileName)
        guard fileManager.fileExists(atPath: url.path) else {
            throw PhysicalProgressPhotoStorageError.fileNotFound(fileName)
        }

        do {
            try fileManager.removeItem(at: url)
        } catch {
            throw PhysicalProgressPhotoStorageError.removeFailed(
                fileName: fileName,
                details: String(describing: error)
            )
        }
    }

    /// Elimina el archivo si existe.
    ///
    /// - Returns: `true` si lo ha eliminado, `false` si ya no estaba.
    /// - Throws: `removeFailed` si existe y no se puede borrar. Es la operación
    ///   que usa la compensación: retirar algo que ya no está no es un error.
    @discardableResult
    func removeIfPresent(fileName: String) throws -> Bool {
        try PhysicalProgressOperationCoordinator.shared.withExclusiveAccess {
            try removeIfPresentUncoordinated(fileName: fileName)
        }
    }

    /// Variante interna de `removeIfPresent` para llamantes que ya poseen el
    /// lease. No debe usarse fuera de una operación coordinada.
    @discardableResult
    func removeIfPresentUncoordinated(fileName: String) throws -> Bool {
        guard fileExists(fileName: fileName) else { return false }
        try removeUncoordinated(fileName: fileName)
        return true
    }

    /// Variante asíncrona de `removeIfPresent` para no bloquear el hilo
    /// principal al eliminar archivos de imagen.
    static func removeIfPresentAsync(rootDirectory: URL, fileName: String) async throws -> Bool {
        return try await PhysicalProgressOperationCoordinator.shared.withExclusiveAccess {
            try await removeIfPresentAsyncUncoordinated(
                rootDirectory: rootDirectory,
                fileName: fileName
            )
        }
    }

    /// Variante interna asíncrona para llamantes que ya poseen el lease. No
    /// debe usarse fuera de una operación coordinada.
    static func removeIfPresentAsyncUncoordinated(rootDirectory: URL, fileName: String) async throws -> Bool {
        return try await Task.detached(priority: .userInitiated) {
            let service: PhysicalProgressPhotoStorageService = PhysicalProgressPhotoStorageService(
                rootDirectory: rootDirectory
            )
            return try service.removeIfPresentUncoordinated(fileName: fileName)
        }.value
    }

    func removeIfPresentAsync(fileName: String) async throws -> Bool {
        return try await Self.removeIfPresentAsync(
            rootDirectory: rootDirectory,
            fileName: fileName
        )
    }

    func removeIfPresentAsyncUncoordinated(fileName: String) async throws -> Bool {
        return try await Self.removeIfPresentAsyncUncoordinated(
            rootDirectory: rootDirectory,
            fileName: fileName
        )
    }

    // MARK: Interno

    /// Prepara la raíz. Si la ruta existe y es un archivo, se informa en lugar
    /// de intentar escribir dentro.
    private func ensureDirectoryExists() throws {
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: rootDirectory.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw PhysicalProgressPhotoStorageError.directoryCreationFailed(
                    details: "La ruta de fotografías existe y no es una carpeta."
                )
            }
            return
        }

        do {
            // Sin atributos de exclusión: no se marca `isExcludedFromBackup` ni
            // se aplica una exclusión indirecta. Las fotografías quedan
            // elegibles para la copia de seguridad del sistema iOS.
            try fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        } catch {
            throw PhysicalProgressPhotoStorageError.directoryCreationFailed(details: String(describing: error))
        }
    }

    /// Extensión admitida, en minúsculas y sin punto. `jpeg` se unifica con
    /// `jpg` para no crear dos familias de archivos equivalentes.
    private func normalizedExtension(_ raw: String) throws -> String {
        var value: String = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix(".") {
            value.removeFirst()
        }
        guard Self.supportedExtensions.contains(value) else {
            throw PhysicalProgressPhotoStorageError.unsupportedFileExtension(raw)
        }
        return value == "jpeg" ? "jpg" : value
    }

    /// Nombre libre dentro del directorio. El UUID hace que una colisión sea
    /// prácticamente imposible; si ocurriera, se prueba con otro antes de
    /// renunciar.
    private func uniqueFileName(fileExtension: String) throws -> String {
        for _ in 0..<8 {
            let identifier: String = UUID().uuidString
                .replacingOccurrences(of: "-", with: "")
                .lowercased()
            let candidate: String = "\(identifier).\(fileExtension)"
            if !fileManager.fileExists(atPath: rootDirectory.appendingPathComponent(candidate).path) {
                return candidate
            }
        }
        throw PhysicalProgressPhotoStorageError.fileNameCollision
    }

    /// URL segura para un nombre, o `nil` si el nombre intenta salir del
    /// directorio o no es un nombre relativo simple.
    private func sanitizedURL(for fileName: String) -> URL? {
        let trimmed: String = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed == fileName,
              !trimmed.hasPrefix("."),
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains(".."),
              trimmed.rangeOfCharacter(from: .controlCharacters) == nil,
              URL(fileURLWithPath: trimmed).lastPathComponent == trimmed else {
            return nil
        }
        return rootDirectory.appendingPathComponent(trimmed, isDirectory: false)
    }

    private func validatedURL(for fileName: String) throws -> URL {
        guard let url: URL = sanitizedURL(for: fileName) else {
            throw PhysicalProgressPhotoStorageError.invalidFileName(fileName)
        }
        return url
    }
}
