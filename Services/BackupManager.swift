import Foundation
import CryptoKit
import ImageIO
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Errores de copia de seguridad

/// Errores controlados del motor de copia de seguridad. Todos exponen un
/// mensaje en español listo para mostrarse en la alerta de resultado.
enum BackupError: LocalizedError {
    case readFailed
    case invalidFile
    case unsupportedVersion(version: Int)
    case encodingFailed
    case safetyCopyFailed
    case restoreFailed
    case validationFailed(BackupValidationReport)
    /// No se pudieron leer los registros de Evolución Física al exportar.
    case physicalProgressReadFailed
    /// Una fotografía no se pudo leer o no es una imagen válida.
    case physicalProgressPhotoReadFailed
    /// El conjunto de fotografías supera el límite seguro del formato.
    case physicalProgressTooLarge
    /// La preparación de los archivos de la restauración falló.
    case physicalProgressRestoreFailed
    /// El almacenamiento privado de fotografías no está disponible.
    case physicalProgressStorageUnavailable

    var errorDescription: String? {
        switch self {
        case .readFailed:
            return "No se ha podido leer el archivo seleccionado."
        case .invalidFile:
            return "El archivo no es una copia de seguridad válida de AppGym."
        case .unsupportedVersion(let version):
            return "El archivo pertenece a una versión más reciente de AppGym (v\(version)). Actualiza la app para poder importarlo."
        case .encodingFailed:
            return "No se ha podido generar el archivo de copia de seguridad."
        case .safetyCopyFailed:
            return "No se ha podido guardar la copia automática de tus datos actuales, así que la importación se ha cancelado."
        case .restoreFailed:
            return "No se ha podido aplicar la importación. Tus datos actuales se han conservado."
        case .validationFailed(let report):
            return report.localizedMessage
        case .physicalProgressReadFailed:
            return "No se han podido leer los registros de Evolución Física, así que la copia no se ha generado. No se ha modificado ningún dato."
        case .physicalProgressPhotoReadFailed:
            return "No se ha podido leer una fotografía de Evolución Física o su contenido no es una imagen válida. La copia no se ha generado."
        case .physicalProgressTooLarge:
            return "Las fotografías de Evolución Física superan el tamaño máximo seguro de una copia. No se ha generado ningún archivo incompleto."
        case .physicalProgressRestoreFailed:
            return "No se han podido preparar las fotografías de la copia. No se ha modificado ningún dato."
        case .physicalProgressStorageUnavailable:
            return "El almacenamiento privado de fotografías no está disponible en este dispositivo."
        }
    }
}

// MARK: - Resultado estructurado de validación

/// Categoría de una incidencia. Solo `warning` permite continuar; las demás
/// bloquean la sustitución de datos.
enum BackupIssueCategory: String, Codable, Equatable {
    case warning
    case incompatible
    case corrupt
    case conflict

    var blocksImport: Bool {
        return self != .warning
    }
}

/// Motivos estables para poder probar y presentar las incidencias sin depender
/// del texto exacto del mensaje.
enum BackupIssueCode: String, Codable, Equatable {
    case unsupportedVersion
    case tooLarge
    case duplicateRoutineID
    case duplicateRoutineExerciseID
    case duplicateExerciseIDWithDifferentContent
    case duplicateSessionID
    case duplicateSessionExerciseID
    case duplicateSetID
    case duplicateAssistedPlanID
    case missingRoutineName
    case missingExerciseName
    case invalidTargetSets
    case invalidRepetitions
    case invalidRest
    case invalidWeight
    case invalidSortOrder
    case invalidExerciseID
    case missingExerciseRelation
    case missingExerciseSnapshot
    /// Copia antigua cuyo ejercicio no guardó UUID. Se puede restaurar
    /// resolviendo por nombre solo si la coincidencia es única.
    case missingExerciseUUID
    case ambiguousExerciseName
    case invalidRoutineSource
    case cannotReadCurrentData
    case corruptAssistedPlan
    case incompleteAssistedPlan
    case duplicateAssistedWeekday
    case invalidAssistedPlanDay
    case multipleActiveAssistedPlans
    case missingSessionHistory
    case invalidSessionData
    case invalidSettings
    case duplicateFolderID
    case missingFolderName
    case unknownRoutineFolder
    /// La base tiene más de una relación sesión → rutina para una misma sesión.
    case duplicateSessionRoutineLink
    /// La copia declara una rutina para una sesión, pero esa rutina no está en
    /// el archivo. La identidad se conserva: no se pierde historial.
    case unknownSessionRoutineID
    /// No se pudieron leer las relaciones sesión ↔ rutina al exportar: la copia
    /// se genera sin esa identidad y no se inventa ninguna rutina.
    case unreadableSessionRoutineLink
    case duplicatePhysicalProgressEntryID
    case duplicatePhysicalProgressDay
    case invalidPhysicalProgressDay
    case invalidPhysicalProgressMeasurements
    case duplicatePhysicalProgressPhotoID
    case invalidPhysicalProgressPhoto
    case physicalProgressPhotosNotIncluded
    case physicalProgressPhotoHashMismatch
    case physicalProgressPhotoDataTooLarge
    case physicalProgressPhotoStorageUnavailable
}

struct BackupIssue: Identifiable, Equatable {
    let id: UUID
    let category: BackupIssueCategory
    let code: BackupIssueCode
    let message: String
    let routineID: UUID?
    let exerciseID: UUID?

    init(
        id: UUID = UUID(),
        category: BackupIssueCategory,
        code: BackupIssueCode,
        message: String,
        routineID: UUID? = nil,
        exerciseID: UUID? = nil
    ) {
        self.id = id
        self.category = category
        self.code = code
        self.message = message
        self.routineID = routineID
        self.exerciseID = exerciseID
    }
}

enum BackupValidationStatus: String, Equatable {
    case valid
    case validWithWarnings
    case incompatible
    case corrupt
    case requiresUserIntervention
}

struct BackupValidationReport: Equatable {
    let issues: [BackupIssue]

    var blockingIssues: [BackupIssue] {
        return issues.filter { (issue: BackupIssue) -> Bool in issue.category.blocksImport }
    }

    var warnings: [BackupIssue] {
        return issues.filter { (issue: BackupIssue) -> Bool in issue.category == .warning }
    }

    var canImport: Bool {
        return blockingIssues.isEmpty
    }

    var status: BackupValidationStatus {
        if issues.contains(where: { $0.category == .corrupt }) { return .corrupt }
        if issues.contains(where: { $0.category == .incompatible }) { return .incompatible }
        if issues.contains(where: { $0.category == .conflict }) { return .requiresUserIntervention }
        return issues.isEmpty ? .valid : .validWithWarnings
    }

    var localizedMessage: String {
        let blocking: [BackupIssue] = blockingIssues
        guard !blocking.isEmpty else {
            return warnings.isEmpty
                ? "La copia de seguridad es válida."
                : "La copia de seguridad es válida con \(warnings.count) aviso(s)."
        }

        let details: String = blocking.prefix(3)
            .map { (issue: BackupIssue) -> String in "• \(issue.message)" }
            .joined(separator: "\n")
        let extra: String = blocking.count > 3 ? "\n• Y \(blocking.count - 3) problema(s) más." : ""
        return "La copia no se puede importar. No se ha modificado ningún dato.\n\(details)\(extra)"
    }
}

/// Resultado de exportación: incluye avisos que impiden presentar el archivo
/// como una copia íntegra, aunque el archivo se pueda generar.
struct BackupExportResult {
    let document: WorkoutBackupDocument
    let report: BackupValidationReport
    /// Fotografías realmente incorporadas al archivo. `0` si no se incluyeron.
    var includedPhotoCount: Int = 0
    /// `true` cuando la copia declara la sección de Evolución Física con imágenes.
    var includesPhysicalProgressPhotos: Bool = false
    /// Registros diarios incluidos en la sección de Evolución Física.
    var includedPhysicalProgressEntryCount: Int = 0
}

/// Plan de importación ya validado. No contiene cambios aplicados.
struct BackupImportPlan: Identifiable {
    /// Identidad del plan. Permite descartar una preparación anterior cuando el
    /// usuario selecciona otro archivo y comprobar que el diálogo de
    /// confirmación y la restauración usan el mismo resultado.
    let id: UUID = UUID()
    let backup: AppBackupData
    let report: BackupValidationReport
    /// `true` cuando aplicar este plan sustituiría un historial de sesiones
    /// existente por uno vacío. Se calcula en `prepareImport`, sin modificar
    /// SwiftData, y es el único dato que decide si hace falta confirmación.
    let replacesSessionHistoryWithEmpty: Bool
}

/// Resultado de una importación ya aplicada.
struct BackupImportResult {
    let report: BackupValidationReport
    let importedRoutineIDs: [UUID]
    /// Fotografías restauradas y verificadas.
    var importedPhotoCount: Int = 0
    /// Registros diarios restaurados desde la sección de Evolución Física.
    var importedPhysicalProgressEntryCount: Int = 0
    /// Archivos antiguos que no se pudieron retirar después de confirmar la
    /// restauración. No rompen ninguna referencia: solo ocupan espacio.
    var orphanedPhotoFileNames: [String] = []
}

/// Resumen de Evolución Física para decidir si hace falta preguntar por las
/// fotografías durante la exportación.
struct PhysicalProgressBackupSummary: Equatable {
    let entryCount: Int
    let photoCount: Int
}

// MARK: - DTOs de ejercicios y rutinas

/// Snapshot completo de un `Exercise` para no depender del modelo `@Model`
/// al serializar.
struct ExerciseBackupDTO: Codable, Equatable {
    /// Identidad original del ejercicio. Es opcional para leer copias creadas
    /// antes de que el formato la guardara.
    var id: UUID? = nil
    var name: String
    var muscleGroupRaw: String
    var equipmentTypeRaw: String
    var requiresStraps: Bool
    var targetRepsMin: Int
    var targetRepsMax: Int
    var defaultRestSeconds: Int?
    var defaultRestTargetBPM: Int?
    /// Unidad de registro (`reps`, `seconds`, `minutes`). Opcional para poder
    /// leer archivos exportados antes de existir el campo.
    var trackingModeRaw: String?

    // MARK: Campos añadidos después de la versión 1
    //
    // Todos son opcionales para seguir leyendo archivos antiguos. Sin ellos la
    // importación perdía las notas y los ajustes manuales del usuario.

    var isCompound: Bool? = nil
    var primaryMusclesRaw: String? = nil
    var secondaryMusclesRaw: String? = nil
    var notes: String? = nil
    var whyGoodExercise: String? = nil
    var whyBadExercise: String? = nil
    var whenRecommended: String? = nil
    var whenNotRecommended: String? = nil
    var hasCustomRequiresStraps: Bool? = nil
    var hasCustomEquipment: Bool? = nil
    var hasCustomRestCondition: Bool? = nil
    /// Texto muscular original del catálogo (versión 3).
    var catalogPrimaryMusclesText: String? = nil
    var catalogSecondaryMusclesText: String? = nil
    /// Procedencia de cada lista muscular (versión 7). Opcional para seguir
    /// leyendo copias anteriores, que no la llevan.
    var hasCustomPrimaryMuscles: Bool? = nil
    var hasCustomSecondaryMuscles: Bool? = nil
}

extension ExerciseBackupDTO {
    /// Reconstruye la condición de descanso original (temporizador o caída de BPM).
    var restCondition: RestCondition {
        if let targetBPM: Int = defaultRestTargetBPM {
            return .bpmDrop(targetBpm: targetBPM)
        }
        return .timer(seconds: max(0, defaultRestSeconds ?? 90))
    }
}

/// Snapshot de un `RoutineExercise` junto con los datos de su ejercicio.
struct RoutineExerciseBackupDTO: Codable {
    var id: UUID
    var sortOrder: Int
    var targetSets: Int
    var targetRepsMin: Int
    var targetRepsMax: Int
    var targetWeight: Double
    var restSeconds: Int
    var notes: String
    /// Puede faltar si el enlace se quedó sin ejercicio. Se conserva el enlace
    /// para no perder series, repeticiones, descanso ni notas.
    var exercise: ExerciseBackupDTO?
    /// UUID del ejercicio relacionado, independiente del snapshot. Opcional en
    /// copias antiguas.
    var exerciseID: UUID? = nil
    /// `true` si el usuario fijó el descanso del enlace a mano.
    var hasCustomRest: Bool? = nil
}

/// Snapshot de una `Routine` con su lista ordenada de ejercicios.
struct RoutineBackupDTO: Codable {
    var id: UUID
    var name: String
    var isTemplate: Bool
    var sortOrder: Int
    /// Opcional para seguir leyendo copias creadas antes de existir la
    /// procedencia. Sin valor se restaura como manual (no se archiva sola).
    var source: String? = nil
    var exercises: [RoutineExerciseBackupDTO]
    /// Estado de archivado. Opcional para copias anteriores: en una copia
    /// antigua se restaura como no archivada.
    var isArchived: Bool? = nil
    /// Carpeta que contiene la rutina. Opcional para seguir leyendo copias
    /// creadas antes de existir las carpetas: se restaura sin carpeta.
    var folderID: UUID? = nil
}

/// Snapshot de una semana asistida. Es opcional en la raíz para seguir leyendo
/// copias creadas antes del constructor de siete días.
struct AssistedWeekPlanBackupDTO: Codable {
    var id: UUID
    var createdAt: Date
    var isActivePlan: Bool
    var days: [AssistedWeekDayRecord]
    /// Datos originales del plan. Permite conservar un plan que no se puede
    /// decodificar en lugar de exportarlo silenciosamente como vacío.
    var daysData: Data? = nil
}

/// Snapshot de una carpeta de rutinas. Es opcional en la raíz para seguir
/// leyendo copias creadas antes de existir las carpetas.
struct RoutineFolderBackupDTO: Codable, Equatable {
    var id: UUID
    var name: String
    var sortOrder: Int
}

// MARK: - DTOs de sesiones

/// Snapshot de una serie completada con sus marcas temporales.
struct WorkoutSetBackupDTO: Codable {
    var id: UUID
    var setNumber: Int
    var weight: Double
    var reps: Int
    var setCompletedTime: Date
    var restDuration: TimeInterval
    /// Campos opcionales para conservar el estado real de `WorkoutSetLog` y
    /// seguir leyendo copias anteriores que no los incluían.
    var targetRepsMin: Int? = nil
    var targetRepsMax: Int? = nil
    var isCompleted: Bool? = nil
    var routineExerciseID: UUID? = nil
    var workoutStartDate: Date? = nil
}

/// Snapshot del bloque de ejecución de un ejercicio dentro de la sesión.
struct WorkoutExerciseBackupDTO: Codable {
    var id: UUID
    var exerciseName: String
    var exercise: ExerciseBackupDTO?
    var exerciseID: UUID? = nil
    var exerciseStartTime: Date
    var exerciseEndTime: Date
    var sets: [WorkoutSetBackupDTO]
}

/// Snapshot de una muestra de pulso.
struct BPMSampleBackupDTO: Codable {
    var id: UUID
    var timestamp: Date
    var bpm: Double
}

/// Snapshot de una `WorkoutSession` con su historial completo.
struct WorkoutSessionBackupDTO: Codable {
    var id: UUID
    var routineName: String
    var startDate: Date
    /// Rutina desde la que se inició la sesión (identidad de
    /// `WorkoutSessionRoutineLink`). Opcional para seguir leyendo copias
    /// anteriores al vínculo: una sesión sin él se restaura sin relación y se
    /// atribuye por su información estructural, como siempre.
    ///
    /// Viaja dentro de la sesión, y no como una lista aparte, porque la relación
    /// es 1:1 y así el formato no puede contener dos vínculos para una misma
    /// sesión (el UUID de sesión ya es único).
    var routineID: UUID? = nil
    var endDate: Date?
    var totalVolumeKg: Double
    var exercises: [WorkoutExerciseBackupDTO]
    var bpmSamples: [BPMSampleBackupDTO]
}

// MARK: - DTOs de ajustes

/// Ajustes del gimnasio y de frecuencia cardíaca gestionados por
/// `UserSettingsManager` (persistidos en `UserDefaults`).
struct SettingsBackupDTO: Codable {
    var isBigPictureMode: Bool
    var multipowerBarWeight: Double
    var ezBarWeight: Double
    /// Opcional para seguir leyendo copias anteriores. Si falta, la
    /// restauración conserva el valor actual del usuario.
    var standardBarWeight: Double? = nil
    var availablePlates: [Double]
    var hrMax: Double
    var hrRest: Double
}

// MARK: - DTOs de Evolución Física

/// Medidas corporales serializadas. Se guardan como un objeto de diez campos
/// opcionales para no cambiar `PhysicalProgressMeasurements` ni el esquema.
struct PhysicalProgressMeasurementsBackupDTO: Codable, Equatable, Sendable {
    var weightKg: Double? = nil
    var chestCm: Double? = nil
    var waistCm: Double? = nil
    var hipsCm: Double? = nil
    var leftArmCm: Double? = nil
    var rightArmCm: Double? = nil
    var leftThighCm: Double? = nil
    var rightThighCm: Double? = nil
    var leftCalfCm: Double? = nil
    var rightCalfCm: Double? = nil

    init(_ measurements: PhysicalProgressMeasurements) {
        self.weightKg = measurements.weightKg
        self.chestCm = measurements.chestCm
        self.waistCm = measurements.waistCm
        self.hipsCm = measurements.hipsCm
        self.leftArmCm = measurements.leftArmCm
        self.rightArmCm = measurements.rightArmCm
        self.leftThighCm = measurements.leftThighCm
        self.rightThighCm = measurements.rightThighCm
        self.leftCalfCm = measurements.leftCalfCm
        self.rightCalfCm = measurements.rightCalfCm
    }

    var measurements: PhysicalProgressMeasurements {
        return PhysicalProgressMeasurements(
            weightKg: weightKg,
            chestCm: chestCm,
            waistCm: waistCm,
            hipsCm: hipsCm,
            leftArmCm: leftArmCm,
            rightArmCm: rightArmCm,
            leftThighCm: leftThighCm,
            rightThighCm: rightThighCm,
            leftCalfCm: leftCalfCm,
            rightCalfCm: rightCalfCm
        )
    }
}

/// Fotografía autocontenida: metadatos, relación y bytes de la imagen.
///
/// Los bytes viajan en el mismo JSON (Codable los codifica en Base64). No se
/// guarda ninguna ruta absoluta: `fileName` es el nombre relativo original y en
/// la restauración se genera un nombre nuevo y único en el directorio privado.
struct PhysicalProgressPhotoBackupDTO: Codable, Equatable, Sendable {
    var id: UUID
    var categoryRaw: String
    var fileName: String
    var addedAt: Date
    var byteCount: Int
    var sha256: String
    var data: Data
}

/// Registro diario con su identidad, medidas, notas y fotografías.
struct PhysicalProgressEntryBackupDTO: Codable, Equatable, Sendable {
    var id: UUID
    var dayKey: Int
    var createdAt: Date
    var updatedAt: Date
    var notes: String
    var measurements: PhysicalProgressMeasurementsBackupDTO
    var photos: [PhysicalProgressPhotoBackupDTO]
}

/// Sección opcional de Evolución Física.
///
/// `includesPhotos` distingue una copia en la que el usuario decidió excluir
/// las imágenes de una copia que declara archivos. Si es `false`, ninguna
/// entrada debe llevar fotografías: se restauran los días con sus medidas y
/// notas, sin crear referencias a archivos que no están en el archivo.
struct PhysicalProgressBackupDTO: Codable, Equatable, Sendable {
    var includesPhotos: Bool
    var entries: [PhysicalProgressEntryBackupDTO]
}

// MARK: - Copia completa

/// Raíz del archivo JSON de copia de seguridad.
struct AppBackupData: Codable {
    /// Versión del formato de copia soportada por esta build.
    ///
    /// - 1: formato inicial (rutinas, sesiones, ajustes).
    /// - 2: la sesión puede declarar la rutina con la que se inició
    ///   (`WorkoutSessionBackupDTO.routineID`). El campo es opcional, así que
    ///   las copias de la versión 1 se siguen leyendo y se restauran sin
    ///   relación explícita.
    /// - 3: se añade `physicalProgress` de forma opcional. Las copias v1 y v2
    ///   se siguen leyendo exactamente igual; si no traen la sección, la
    ///   restauración conserva los registros de Evolución Física actuales.
    static let currentVersion: Int = 3

    var version: Int
    var exportDate: Date
    var routines: [RoutineBackupDTO]
    var sessions: [WorkoutSessionBackupDTO]
    var settings: SettingsBackupDTO
    var assistedWeeks: [AssistedWeekPlanBackupDTO]? = nil
    /// Carpetas de la pestaña Rutinas. Opcional para compatibilidad hacia
    /// atrás: un archivo antiguo se importa con todas las rutinas sin carpeta.
    var folders: [RoutineFolderBackupDTO]? = nil
    /// Sección opcional de Evolución Física (versión 3). Si falta, la copia es
    /// antigua y la restauración no toca los registros de Evolución Física del
    /// dispositivo. Si está presente, sustituye ese bloque completo.
    var physicalProgress: PhysicalProgressBackupDTO? = nil

    /// Comprobaciones estructurales mínimas antes de sustituir la base de datos.
    /// Un archivo con fechas invertidas o tamaños absurdos se rechaza en lugar
    /// de aplicarse y dejar el historial incoherente.
    var isStructurallyValid: Bool {
        guard routines.count <= 5_000, sessions.count <= 50_000 else { return false }

        for routine in routines where routine.exercises.count > 5_000 {
            return false
        }

        for week in assistedWeeks ?? [] where week.days.count > 7 {
            return false
        }

        if (folders ?? []).count > 1_000 {
            return false
        }

        if let physicalProgress {
            guard physicalProgress.entries.count <= 10_000 else { return false }
            var photoCount: Int = 0
            for entry in physicalProgress.entries {
                guard entry.photos.count <= 5_000 else { return false }
                photoCount += entry.photos.count
            }
            guard photoCount <= 50_000 else { return false }
        }

        for session in sessions {
            guard session.exercises.count <= 5_000 else { return false }
            if let endDate = session.endDate, endDate < session.startDate {
                return false
            }
        }

        return true
    }
}

// MARK: - Documento para SwiftUI

/// Documento que integra el backup con `.fileExporter` / `.fileImporter`.
struct WorkoutBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let contents: Data = configuration.file.regularFileContents else {
            throw BackupError.invalidFile
        }
        self.data = contents
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        return FileWrapper(regularFileWithContents: data)
    }
}

// MARK: - Copias automáticas previas

/// Copia de seguridad que la app guarda en disco antes de sobrescribir los
/// datos al importar, para poder recuperarlos después.
struct PreImportBackup: Identifiable, Hashable {
    let id: String
    let url: URL
    let date: Date
    let byteCount: Int
}

// MARK: - Motor de copia de seguridad

/// Exporta e importa toda la base de datos SwiftData y los ajustes del
/// gimnasio en un único archivo JSON.
///
/// Los ajustes se leen y escriben a través de `UserSettingsManager` (utilidades
/// estáticas sobre `UserDefaults`), que es la única fuente de verdad de la
/// configuración del gimnasio.
enum BackupManager {
    // MARK: - Export

    /// Nombre por defecto del archivo: `AppGym_Backup_YYYY-MM-DD.json`.
    static func defaultFileName() -> String {
        return "AppGym_Backup_\(makeDateFormatter("yyyy-MM-dd").string(from: Date())).json"
    }

    /// Genera el documento JSON con rutinas, ejercicios, sesiones (series,
    /// tiempos y muestras de BPM) y ajustes del gimnasio.
    ///
    /// Se mantiene por compatibilidad con las llamadas existentes. Para poder
    /// mostrar avisos de integridad, usar `createBackup(context:)`.
    static func createBackupDocument(context: ModelContext) throws -> WorkoutBackupDocument {
        return try createBackup(context: context).document
    }

    /// Genera el backup y devuelve también las incidencias detectadas durante
    /// la exportación. Un aviso no impide generar el archivo, pero evita
    /// presentarlo como una copia completamente íntegra.
    static func createBackup(context: ModelContext) throws -> BackupExportResult {
        return try PhysicalProgressOperationCoordinator.shared.withExclusiveAccess {
            try createBackupUncoordinated(context: context)
        }
    }

    private static func createBackupUncoordinated(context: ModelContext) throws -> BackupExportResult {
        let build: BackupBuild = try makeBackupData(
            context: context,
            exportDate: Date()
        )
        return try encodeBackup(build.backup, issues: build.issues)
    }

    /// Número de registros y fotografías de Evolución Física. Se usa para
    /// decidir si hace falta preguntar por las imágenes antes de exportar. Un
    /// fallo de lectura se propaga: no se interpreta como «no hay fotografías».
    static func physicalProgressSummary(context: ModelContext) throws -> PhysicalProgressBackupSummary {
        let entries: [PhysicalProgressEntry]
        do {
            entries = try PhysicalProgressService.entries(in: context)
        } catch {
            throw BackupError.physicalProgressReadFailed
        }
        let photoCount: Int = entries.reduce(0) { (partial: Int, entry: PhysicalProgressEntry) -> Int in
            return partial + entry.photos.count
        }
        return PhysicalProgressBackupSummary(entryCount: entries.count, photoCount: photoCount)
    }

    /// Exporta incluyendo la sección de Evolución Física. Con `includePhotos`
    /// falso se conservan registros, medidas y notas, pero no se incluye ninguna
    /// entidad fotográfica ni ningún byte de imagen.
    ///
    /// Es la variante síncrona para pruebas y llamadas que ya están fuera del
    /// hilo principal. La interfaz usa la variante asíncrona para no leer las
    /// imágenes en el hilo principal.
    static func createBackupIncludingPhysicalProgress(
        context: ModelContext,
        includePhotos: Bool,
        storage: PhysicalProgressPhotoStorageService? = nil
    ) throws -> BackupExportResult {
        return try PhysicalProgressOperationCoordinator.shared.withExclusiveAccess {
            try createBackupIncludingPhysicalProgressUncoordinated(
                context: context,
                includePhotos: includePhotos,
                storage: storage
            )
        }
    }

    /// Variante interna para llamantes que ya poseen el lease (por ejemplo, la
    /// copia automática dentro de una restauración).
    private static func createBackupIncludingPhysicalProgressUncoordinated(
        context: ModelContext,
        includePhotos: Bool,
        storage: PhysicalProgressPhotoStorageService? = nil
    ) throws -> BackupExportResult {
        let build: BackupBuild = try makeBackupData(
            context: context,
            exportDate: Date()
        )
        let snapshot: [PhysicalProgressEntryExportSnapshot] = try makePhysicalProgressExportSnapshot(
            context: context,
            includePhotos: includePhotos
        )

        guard !snapshot.isEmpty else {
            return try encodeBackup(build.backup, issues: build.issues)
        }
        guard snapshot.count <= 10_000 else {
            throw BackupError.physicalProgressTooLarge
        }
        if includePhotos {
            let referenceCount: Int = snapshot.reduce(0) { (partial: Int, entry: PhysicalProgressEntryExportSnapshot) -> Int in
                return partial + entry.photoReferences.count
            }
            guard referenceCount <= 50_000 else {
                throw BackupError.physicalProgressTooLarge
            }
        }

        var photoCount: Int = 0
        var entryDTOs: [PhysicalProgressEntryBackupDTO] = []
        entryDTOs.reserveCapacity(snapshot.count)
        if includePhotos {
            let photoStorage: PhysicalProgressPhotoStorageService?
            if referenceCount > 0 {
                photoStorage = try resolvePhotoStorage(storage)
            } else {
                photoStorage = nil
            }
            var totalPhotoBytes: Int = 0

            for entry in snapshot {
                var photoDTOs: [PhysicalProgressPhotoBackupDTO] = []
                photoDTOs.reserveCapacity(entry.photoReferences.count)
                for reference in entry.photoReferences {
                    guard let photoStorage else {
                        throw BackupError.physicalProgressStorageUnavailable
                    }
                    let data: Data
                    do {
                        data = try photoStorage.loadData(fileName: reference.fileName)
                    } catch {
                        throw BackupError.physicalProgressPhotoReadFailed
                    }
                    let validated: PhysicalProgressValidatedPhoto = try validatePhotoData(
                        data,
                        fileName: reference.fileName
                    )
                    totalPhotoBytes += data.count
                    guard totalPhotoBytes <= maximumPhysicalProgressTotalPhotoBytes else {
                        throw BackupError.physicalProgressTooLarge
                    }
                    photoDTOs.append(
                        PhysicalProgressPhotoBackupDTO(
                            id: reference.id,
                            categoryRaw: reference.categoryRaw,
                            fileName: reference.fileName,
                            addedAt: reference.addedAt,
                            byteCount: data.count,
                            sha256: validated.sha256,
                            data: data
                        )
                    )
                    photoCount += 1
                }
                entryDTOs.append(entry.dto(photos: photoDTOs))
            }
        } else {
            entryDTOs = snapshot.map { (entry: PhysicalProgressEntryExportSnapshot) -> PhysicalProgressEntryBackupDTO in
                return entry.dto(photos: [])
            }
        }

        var backup: AppBackupData = build.backup
        backup.physicalProgress = PhysicalProgressBackupDTO(
            includesPhotos: includePhotos,
            entries: entryDTOs
        )
        var issues: [BackupIssue] = build.issues
        if !includePhotos && !entryDTOs.isEmpty {
            issues.append(
                BackupIssue(
                    category: .warning,
                    code: .physicalProgressPhotosNotIncluded,
                    message: "La copia incluye los registros de Evolución Física sin fotografías. Al restaurarla se conservarán las medidas y las notas, pero no las imágenes."
                )
            )
        }
        return try encodeBackup(
            backup,
            issues: issues,
            includedPhotoCount: photoCount,
            includesPhysicalProgressPhotos: includePhotos,
            includedPhysicalProgressEntryCount: entryDTOs.count
        )
    }

    /// Variante asíncrona para la interfaz. La instantánea de SwiftData se
    /// construye en el actor que llama y las lecturas/decodificaciones de las
    /// imágenes se ejecutan fuera del hilo principal. No se transfieren
    /// entidades ni `ModelContext` entre actores.
    @MainActor
    static func createBackupIncludingPhysicalProgressAsync(
        context: ModelContext,
        includePhotos: Bool,
        storage: PhysicalProgressPhotoStorageService? = nil
    ) async throws -> BackupExportResult {
        let lease: PhysicalProgressOperationCoordinator.Lease = try await PhysicalProgressOperationCoordinator.shared.acquire()
        defer { PhysicalProgressOperationCoordinator.shared.release(lease) }
        return try await createBackupIncludingPhysicalProgressAsyncUncoordinated(
            context: context,
            includePhotos: includePhotos,
            storage: storage
        )
    }

    /// Variante interna asíncrona para llamantes que ya poseen el lease. No
    /// debe llamarse sin coordinación.
    @MainActor
    private static func createBackupIncludingPhysicalProgressAsyncUncoordinated(
        context: ModelContext,
        includePhotos: Bool,
        storage: PhysicalProgressPhotoStorageService? = nil
    ) async throws -> BackupExportResult {
        let build: BackupBuild = try makeBackupData(
            context: context,
            exportDate: Date()
        )
        let snapshot: [PhysicalProgressEntryExportSnapshot] = try makePhysicalProgressExportSnapshot(
            context: context,
            includePhotos: includePhotos
        )

        guard !snapshot.isEmpty else {
            return try encodeBackup(build.backup, issues: build.issues)
        }
        guard snapshot.count <= 10_000 else {
            throw BackupError.physicalProgressTooLarge
        }
        if includePhotos {
            let referenceCount: Int = snapshot.reduce(0) { (partial: Int, entry: PhysicalProgressEntryExportSnapshot) -> Int in
                return partial + entry.photoReferences.count
            }
            guard referenceCount <= 50_000 else {
                throw BackupError.physicalProgressTooLarge
            }
        }

        var photoCount: Int = 0
        var entryDTOs: [PhysicalProgressEntryBackupDTO] = []
        entryDTOs.reserveCapacity(snapshot.count)
        if includePhotos {
            let photoStorage: PhysicalProgressPhotoStorageService?
            if referenceCount > 0 {
                photoStorage = try resolvePhotoStorage(storage)
            } else {
                photoStorage = nil
            }
            var totalPhotoBytes: Int = 0

            for entry in snapshot {
                var photoDTOs: [PhysicalProgressPhotoBackupDTO] = []
                photoDTOs.reserveCapacity(entry.photoReferences.count)
                for reference in entry.photoReferences {
                    guard let photoStorage else {
                        throw BackupError.physicalProgressStorageUnavailable
                    }
                    let data: Data
                    do {
                        data = try await photoStorage.loadDataAsync(fileName: reference.fileName)
                    } catch {
                        throw BackupError.physicalProgressPhotoReadFailed
                    }
                    let validated: PhysicalProgressValidatedPhoto = try await validatePhotoDataAsync(
                        data,
                        fileName: reference.fileName
                    )
                    totalPhotoBytes += data.count
                    guard totalPhotoBytes <= maximumPhysicalProgressTotalPhotoBytes else {
                        throw BackupError.physicalProgressTooLarge
                    }
                    photoDTOs.append(
                        PhysicalProgressPhotoBackupDTO(
                            id: reference.id,
                            categoryRaw: reference.categoryRaw,
                            fileName: reference.fileName,
                            addedAt: reference.addedAt,
                            byteCount: data.count,
                            sha256: validated.sha256,
                            data: data
                        )
                    )
                    photoCount += 1
                }
                entryDTOs.append(entry.dto(photos: photoDTOs))
            }
        } else {
            entryDTOs = snapshot.map { (entry: PhysicalProgressEntryExportSnapshot) -> PhysicalProgressEntryBackupDTO in
                return entry.dto(photos: [])
            }
        }

        var backup: AppBackupData = build.backup
        backup.physicalProgress = PhysicalProgressBackupDTO(
            includesPhotos: includePhotos,
            entries: entryDTOs
        )
        var issues: [BackupIssue] = build.issues
        if !includePhotos && !entryDTOs.isEmpty {
            issues.append(
                BackupIssue(
                    category: .warning,
                    code: .physicalProgressPhotosNotIncluded,
                    message: "La copia incluye los registros de Evolución Física sin fotografías. Al restaurarla se conservarán las medidas y las notas, pero no las imágenes."
                )
            )
        }
        return try encodeBackup(
            backup,
            issues: issues,
            includedPhotoCount: photoCount,
            includesPhysicalProgressPhotos: includePhotos,
            includedPhysicalProgressEntryCount: entryDTOs.count
        )
    }

    private static func encodeBackup(
        _ backup: AppBackupData,
        issues: [BackupIssue],
        includedPhotoCount: Int = 0,
        includesPhysicalProgressPhotos: Bool = false,
        includedPhysicalProgressEntryCount: Int = 0
    ) throws -> BackupExportResult {
        do {
            let data: Data = try makeEncoder().encode(backup)
            return BackupExportResult(
                document: WorkoutBackupDocument(data: data),
                report: BackupValidationReport(issues: issues),
                includedPhotoCount: includedPhotoCount,
                includesPhysicalProgressPhotos: includesPhysicalProgressPhotos,
                includedPhysicalProgressEntryCount: includedPhysicalProgressEntryCount
            )
        } catch {
            throw BackupError.encodingFailed
        }
    }

    // MARK: - Import

    /// Lee, valida y prepara la importación sin modificar SwiftData.
    ///
    /// La base actual solo se usa para validar las referencias de ejercicios y
    /// para saber si la restauración vaciaría un historial existente. Ninguna
    /// rutina concreta tiene un trato especial: las del archivo sustituyen a
    /// todas las actuales, sin excepciones por UUID.
    static func prepareImport(from url: URL, context: ModelContext) throws -> BackupImportPlan {
        let data: Data = try readBackupData(from: url)

        // Un archivo enorme no puede ser una copia legítima de esta app.
        guard data.count <= maximumBackupBytes else {
            let issue: BackupIssue = BackupIssue(
                category: .incompatible,
                code: .tooLarge,
                message: "El archivo supera el tamaño máximo permitido para una copia de AppGym."
            )
            throw BackupError.validationFailed(BackupValidationReport(issues: [issue]))
        }

        let backup: AppBackupData
        do {
            backup = try makeDecoder().decode(AppBackupData.self, from: data)
        } catch {
            throw BackupError.invalidFile
        }

        let currentExercises: [Exercise]
        let currentSessionCount: Int
        do {
            currentExercises = try context.fetch(FetchDescriptor<Exercise>())
            currentSessionCount = try context.fetchCount(FetchDescriptor<WorkoutSession>())
        } catch {
            let issue: BackupIssue = BackupIssue(
                category: .conflict,
                code: .cannotReadCurrentData,
                message: "No se ha podido leer la base actual. Para no arriesgar tus rutinas, la importación no se realizará."
            )
            return BackupImportPlan(
                backup: backup,
                report: BackupValidationReport(issues: [issue]),
                // Sin poder leer la base actual no se puede afirmar que se
                // pierda historial; la importación ya está bloqueada.
                replacesSessionHistoryWithEmpty: false
            )
        }

        let report: BackupValidationReport = validate(
            backup,
            currentExercises: currentExercises,
            currentSessionCount: currentSessionCount
        )

        return BackupImportPlan(
            backup: backup,
            report: report,
            // Solo hay pérdida si hoy existen sesiones y la copia no trae
            // ninguna; el resto de combinaciones no necesita confirmación.
            replacesSessionHistoryWithEmpty: backup.sessions.isEmpty && currentSessionCount > 0
        )
    }

    /// Limpieza de la tabla de relaciones sesión ↔ rutina antes de sustituir el
    /// historial. Se inyecta en las pruebas para reproducir un fallo de lectura;
    /// en la app es `WorkoutSessionRoutineLinkStore.deleteAllLinks(in:)`.
    typealias LinkCleaner = (ModelContext) throws -> Void

    /// Sustituye las rutinas, las sesiones y los ajustes actuales por los del
    /// archivo indicado, guardando antes una copia automática de los datos que
    /// se van a sobrescribir.
    ///
    /// La validación se ejecuta antes de crear la copia de seguridad y antes de
    /// tocar SwiftData. Si falla, no se modifica nada.
    @discardableResult
    static func restoreBackup(
        from url: URL,
        context: ModelContext,
        safetyCopyDirectory overrideDirectory: URL? = nil,
        photoStorage: PhysicalProgressPhotoStorageService? = nil
    ) throws -> BackupImportResult {
        let plan: BackupImportPlan = try prepareImport(from: url, context: context)
        return try restoreBackup(
            using: plan,
            context: context,
            safetyCopyDirectory: overrideDirectory,
            photoStorage: photoStorage
        )
    }

    /// Aplica un plan ya preparado y mostrado al usuario.
    ///
    /// No vuelve a leer el archivo: así la restauración aplica exactamente el
    /// resultado que el usuario ha revisado (avisos y pérdida de historial
    /// incluidos). Sigue validando que el plan sea
    /// importable y guarda la copia automática antes de tocar SwiftData.
    @discardableResult
    static func restoreBackup(
        using plan: BackupImportPlan,
        context: ModelContext,
        safetyCopyDirectory overrideDirectory: URL? = nil,
        photoStorage: PhysicalProgressPhotoStorageService? = nil,
        deleteLinks: LinkCleaner = { (context: ModelContext) throws -> Void in
            try WorkoutSessionRoutineLinkStore.deleteAllLinks(in: context)
        }
    ) throws -> BackupImportResult {
        return try PhysicalProgressOperationCoordinator.shared.withExclusiveAccess {
            guard plan.report.canImport else {
                throw BackupError.validationFailed(plan.report)
            }

            // Copia automática previa: incluye siempre Evolución Física y todas
            // sus fotografías. Si no se puede completar y verificar, no se toca
            // nada. El lease cubre también la preparación, la aplicación y la
            // limpieza posteriores.
            try saveSafetyCopyUncoordinated(
                context: context,
                directory: overrideDirectory,
                photoStorage: photoStorage
            )

        // Fase de preparación: validar los bytes y escribir los archivos nuevos
        // en el directorio definitivo con nombres únicos. Todavía no se ha
        // modificado ninguna entidad ni se ha borrado ningún archivo antiguo.
        let preparation: PhysicalProgressRestorePreparation? = try preparePhysicalProgressRestore(
            physicalProgress: plan.backup.physicalProgress,
            context: context,
            storage: photoStorage
        )

        let importedRoutineIDs: [UUID]
        do {
            importedRoutineIDs = try applyBackup(
                plan,
                context: context,
                physicalProgress: preparation,
                deleteLinks: deleteLinks
            )
        } catch {
            // El rollback de SwiftData ya se ha hecho. Los archivos que se
            // habían preparado para esta restauración se retiran; los antiguos
            // nunca se tocaron.
            removePreparedPhysicalProgressFiles(preparation)
            throw error
        }

            let orphaned: [String] = cleanupReplacedPhysicalProgressFiles(
                preparation,
                context: context
            )

            return BackupImportResult(
                report: plan.report,
                importedRoutineIDs: importedRoutineIDs,
                importedPhotoCount: preparation?.importedPhotoCount ?? 0,
                importedPhysicalProgressEntryCount: preparation?.entries.count ?? 0,
                orphanedPhotoFileNames: orphaned
            )
        }
    }

    private static func readBackupData(from url: URL) throws -> Data {
        let hasAccess: Bool = url.startAccessingSecurityScopedResource()
        defer {
            if hasAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        // Se comprueba el tamaño antes de cargar el archivo en memoria: una
        // copia con fotografías puede ser grande y un archivo manipulado no
        // debe agotar la memoria del dispositivo.
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let fileSize = values.fileSize,
           fileSize > maximumBackupBytes {
            let issue: BackupIssue = BackupIssue(
                category: .incompatible,
                code: .tooLarge,
                message: "El archivo supera el tamaño máximo permitido para una copia de AppGym."
            )
            throw BackupError.validationFailed(BackupValidationReport(issues: [issue]))
        }

        do {
            return try Data(contentsOf: url)
        } catch {
            throw BackupError.readFailed
        }
    }

    // MARK: - Construcción del backup

    private struct BackupBuild {
        let backup: AppBackupData
        let issues: [BackupIssue]
    }

    // MARK: - Instantánea de Evolución Física

    private struct PhysicalProgressPhotoExportReference {
        let id: UUID
        let categoryRaw: String
        let fileName: String
        let addedAt: Date
    }

    private struct PhysicalProgressEntryExportSnapshot {
        let id: UUID
        let dayKey: Int
        let createdAt: Date
        let updatedAt: Date
        let notes: String
        let measurements: PhysicalProgressMeasurementsBackupDTO
        let photoReferences: [PhysicalProgressPhotoExportReference]

        func dto(photos: [PhysicalProgressPhotoBackupDTO]) -> PhysicalProgressEntryBackupDTO {
            return PhysicalProgressEntryBackupDTO(
                id: id,
                dayKey: dayKey,
                createdAt: createdAt,
                updatedAt: updatedAt,
                notes: notes,
                measurements: measurements,
                photos: photos
            )
        }
    }

    private struct PhysicalProgressValidatedPhoto: Sendable {
        let sha256: String
    }

    /// Comprueba que los bytes contienen una imagen que ImageIO puede abrir y
    /// decodificar en miniatura. No se fía de la extensión del archivo.
    private enum PhysicalProgressPhotoDataValidator {
        static func isDecodableImage(_ data: Data) -> Bool {
            guard !data.isEmpty,
                  let source: CGImageSource = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetCount(source) > 0 else {
                return false
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 64
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) != nil
        }
    }

    /// Construye una instantánea de valores de SwiftData. No se transfiere
    /// ninguna entidad ni contexto: la lectura se hace aquí y la vista solo
    /// recibe UUID, fechas, textos y números.
    private static func makePhysicalProgressExportSnapshot(
        context: ModelContext,
        includePhotos: Bool
    ) throws -> [PhysicalProgressEntryExportSnapshot] {
        let entries: [PhysicalProgressEntry]
        do {
            entries = try PhysicalProgressService.entries(in: context)
        } catch {
            throw BackupError.physicalProgressReadFailed
        }

        var entryIDs: Set<UUID> = []
        var dayKeys: Set<Int> = []
        var photoIDs: Set<UUID> = []
        var snapshots: [PhysicalProgressEntryExportSnapshot] = []
        snapshots.reserveCapacity(entries.count)

        for entry in entries {
            guard entry.day != nil,
                  entryIDs.insert(entry.id).inserted,
                  dayKeys.insert(entry.dayKey).inserted,
                  isValidMeasurements(entry.measurements) else {
                throw BackupError.physicalProgressReadFailed
            }

            var references: [PhysicalProgressPhotoExportReference] = []
            if includePhotos {
                for photo in entry.sortedPhotos {
                    guard photoIDs.insert(photo.id).inserted,
                          !photo.categoryRaw.isEmpty,
                          isSafePhotoFileName(photo.fileName) else {
                        throw BackupError.physicalProgressReadFailed
                    }
                    references.append(
                        PhysicalProgressPhotoExportReference(
                            id: photo.id,
                            categoryRaw: photo.categoryRaw,
                            fileName: photo.fileName,
                            addedAt: photo.addedAt
                        )
                    )
                }
            }

            snapshots.append(
                PhysicalProgressEntryExportSnapshot(
                    id: entry.id,
                    dayKey: entry.dayKey,
                    createdAt: entry.createdAt,
                    updatedAt: entry.updatedAt,
                    notes: entry.notes,
                    measurements: PhysicalProgressMeasurementsBackupDTO(entry.measurements),
                    photoReferences: references
                )
            )
        }
        return snapshots
    }

    private static func isValidMeasurements(_ measurements: PhysicalProgressMeasurements) -> Bool {
        let values: [Double?] = [
            measurements.weightKg,
            measurements.chestCm,
            measurements.waistCm,
            measurements.hipsCm,
            measurements.leftArmCm,
            measurements.rightArmCm,
            measurements.leftThighCm,
            measurements.rightThighCm,
            measurements.leftCalfCm,
            measurements.rightCalfCm
        ]
        return values.allSatisfy { (value: Double?) -> Bool in
            guard let value else { return true }
            return value.isFinite && value >= 0.0
        }
    }

    /// Nombre relativo simple y con extensión de imagen admitida. No se usa para
    /// escribir en disco, pero se rechaza cualquier ruta peligrosa que venga en
    /// la copia.
    private static func isSafePhotoFileName(_ fileName: String) -> Bool {
        let trimmed: String = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed == fileName,
              !trimmed.hasPrefix("."),
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains(".."),
              trimmed.rangeOfCharacter(from: .controlCharacters) == nil,
              URL(fileURLWithPath: trimmed).lastPathComponent == trimmed else {
            return false
        }
        let fileExtension: String = (trimmed as NSString).pathExtension.lowercased()
        return ["jpg", "jpeg", "png", "heic"].contains(fileExtension)
    }

    private static func validatePhotoData(
        _ data: Data,
        fileName: String
    ) throws -> PhysicalProgressValidatedPhoto {
        guard !data.isEmpty,
              data.count <= maximumPhysicalProgressPhotoBytes,
              isSafePhotoFileName(fileName),
              PhysicalProgressPhotoDataValidator.isDecodableImage(data) else {
            throw BackupError.physicalProgressPhotoReadFailed
        }
        return PhysicalProgressValidatedPhoto(sha256: sha256Hex(data))
    }

    private static func validatePhotoDataAsync(
        _ data: Data,
        fileName: String
    ) async throws -> PhysicalProgressValidatedPhoto {
        return try await Task.detached(priority: .userInitiated) {
            return try BackupManager.validatePhotoData(data, fileName: fileName)
        }.value
    }

    private static func resolvePhotoStorage(
        _ storage: PhysicalProgressPhotoStorageService?
    ) throws -> PhysicalProgressPhotoStorageService {
        if let storage {
            return storage
        }
        do {
            return try PhysicalProgressPhotoStorageService()
        } catch {
            throw BackupError.physicalProgressStorageUnavailable
        }
    }

    /// Hash SHA-256 en hexadecimal minúsculas. Se guarda en cada fotografía y
    /// se vuelve a calcular antes de restaurar.
    static func sha256Hex(_ data: Data) -> String {
        return SHA256.hash(data: data)
            .map { (byte: UInt8) -> String in String(format: "%02x", byte) }
            .joined()
    }

    private static func makeBackupData(
        context: ModelContext,
        exportDate: Date
    ) throws -> BackupBuild {
        let routines: [Routine] = try context.fetch(
            FetchDescriptor<Routine>(sortBy: [SortDescriptor(\Routine.sortOrder)])
        )
        let sessions: [WorkoutSession] = try context.fetch(
            FetchDescriptor<WorkoutSession>(sortBy: [SortDescriptor(\WorkoutSession.startDate)])
        )
        // Un fallo de lectura no puede producir una copia incompleta
        // aparentemente válida: se propaga y la exportación se detiene.
        let exercises: [Exercise] = try context.fetch(FetchDescriptor<Exercise>())
        let provenanceByID: [UUID: MuscleClassificationProvenance] = try MuscleProvenanceStore.flagsByExerciseID(in: context)
        let assistedPlans: [AssistedWeekPlan] = (try? context.fetch(FetchDescriptor<AssistedWeekPlan>())) ?? []
        let folders: [RoutineFolder] = (try? context.fetch(
            FetchDescriptor<RoutineFolder>(sortBy: [SortDescriptor(\RoutineFolder.sortOrder)])
        )) ?? []
        var issues: [BackupIssue] = []

        // La identidad rutina ↔ sesión se lee en una sola consulta y viaja con
        // cada sesión. La entidad puede no existir en una base de prueba con un
        // esquema anterior (mismo criterio que `RoutineFolder` y
        // `AssistedWeekPlan`), pero un fallo de lectura no se silencia: la copia
        // se genera sin identidad y con un aviso explícito en el informe.
        var links: [WorkoutSessionRoutineLink] = []
        do {
            links = try WorkoutSessionRoutineLinkStore.links(in: context)
        } catch {
            print("[Backup] No se pudieron leer las relaciones sesión-rutina: \(error)")
            issues.append(
                BackupIssue(
                    category: .warning,
                    code: .unreadableSessionRoutineLink,
                    message: "No se ha podido leer la relación entre las sesiones y sus rutinas. La copia se genera con el historial completo, pero sin esa identidad: no se inventa ninguna rutina."
                )
            )
        }
        let routineIDBySession: [UUID: UUID] = WorkoutSessionRoutineLinkStore.uniqueRoutineIDBySession(links)
        var exerciseSnapshotsByName: [String: ExerciseBackupDTO] = [:]
        var exerciseSnapshotsByID: [UUID: ExerciseBackupDTO] = [:]
        for exercise in exercises {
            let snapshot: ExerciseBackupDTO = makeExerciseDTO(
                exercise,
                provenance: provenanceByID[exercise.id] ?? .none
            )
            let nameKey: String = normalizedName(exercise.name)
            if exerciseSnapshotsByName[nameKey] != nil {
                issues.append(
                    BackupIssue(
                        category: .warning,
                        code: .ambiguousExerciseName,
                        message: "Hay varios ejercicios con el nombre «\(exercise.name)». Se conserva cada UUID, pero los registros históricos antiguos sin UUID de ejercicio no pueden resolver el nombre con certeza."
                    )
                )
            }
            exerciseSnapshotsByName[nameKey] = snapshot
            exerciseSnapshotsByID[exercise.id] = snapshot
        }

        // La pertenencia se exporta como `folderID` en cada rutina, aunque en
        // la base viva en la carpeta: el archivo sigue siendo plano y legible.
        var folderIDByRoutineID: [UUID: UUID] = [:]
        for folder in folders {
            for routineID in folder.routineIDs where folderIDByRoutineID[routineID] == nil {
                folderIDByRoutineID[routineID] = folder.id
            }
        }

        // Una sesión con dos rutinas distintas no se exporta con una de ellas
        // elegida al azar: se exporta sin identidad y con un aviso explícito.
        for sessionID in WorkoutSessionRoutineLinkStore.ambiguousSessionIDs(links).sorted(by: { (lhs: UUID, rhs: UUID) -> Bool in
            return lhs.uuidString < rhs.uuidString
        }) {
            issues.append(
                BackupIssue(
                    category: .warning,
                    code: .duplicateSessionRoutineLink,
                    message: "La sesión \(sessionID.uuidString) tiene más de una rutina asociada. Se exportará sin identidad de rutina en lugar de elegir una de ellas."
                )
            )
        }

        var routineDTOs: [RoutineBackupDTO] = []
        routineDTOs.reserveCapacity(routines.count)
        for routine in routines {
            routineDTOs.append(
                makeRoutineDTO(
                    routine,
                    folderID: folderIDByRoutineID[routine.id],
                    provenanceByID: provenanceByID,
                    issues: &issues
                )
            )
        }
        let sessionDTOs: [WorkoutSessionBackupDTO] = sessions.map { (session: WorkoutSession) -> WorkoutSessionBackupDTO in
            return makeSessionDTO(
                session,
                routineID: routineIDBySession[session.id],
                exerciseSnapshotsByName: exerciseSnapshotsByName,
                exerciseSnapshotsByID: exerciseSnapshotsByID
            )
        }
        let assistedDTOs: [AssistedWeekPlanBackupDTO] = assistedPlans.map { (plan: AssistedWeekPlan) -> AssistedWeekPlanBackupDTO in
            if !plan.daysData.isEmpty, decodePlanDays(plan.daysData) == nil {
                issues.append(
                    BackupIssue(
                        category: .warning,
                        code: .corruptAssistedPlan,
                        message: "El plan asistido «\(plan.id.uuidString)» tiene datos ilegibles. Se conservarán sus datos originales en la copia, pero no se puede interpretar en esta exportación.",
                        routineID: nil
                    )
                )
            }
            return AssistedWeekPlanBackupDTO(
                id: plan.id,
                createdAt: plan.createdAt,
                isActivePlan: plan.isActivePlan,
                days: plan.days,
                daysData: plan.daysData
            )
        }

        let backup: AppBackupData = AppBackupData(
            version: AppBackupData.currentVersion,
            exportDate: exportDate,
            routines: routineDTOs,
            sessions: sessionDTOs,
            settings: makeSettingsDTO(),
            assistedWeeks: assistedDTOs,
            folders: folders.map { (folder: RoutineFolder) -> RoutineFolderBackupDTO in
                return RoutineFolderBackupDTO(
                    id: folder.id,
                    name: folder.name,
                    sortOrder: folder.sortOrder
                )
            }
        )
        return BackupBuild(backup: backup, issues: issues)
    }

    private static func makeRoutineDTO(
        _ routine: Routine,
        folderID: UUID?,
        provenanceByID: [UUID: MuscleClassificationProvenance],
        issues: inout [BackupIssue]
    ) -> RoutineBackupDTO {
        let exercises: [RoutineExerciseBackupDTO] = routine.exercises
            .sorted { (lhs: RoutineExercise, rhs: RoutineExercise) -> Bool in
                return lhs.sortOrder < rhs.sortOrder
            }
            .map { (routineExercise: RoutineExercise) -> RoutineExerciseBackupDTO in
                let exercise: Exercise? = routineExercise.exercise
                if exercise == nil {
                    issues.append(
                        BackupIssue(
                            category: .warning,
                            code: .missingExerciseRelation,
                            message: "La rutina «\(routine.name)» tiene un enlace sin ejercicio (orden \(routineExercise.sortOrder)). Se conservará el enlace con sus series, repeticiones, descanso y notas, pero sin inventar un ejercicio.",
                            routineID: routine.id
                        )
                    )
                }
                return RoutineExerciseBackupDTO(
                    id: routineExercise.id,
                    sortOrder: routineExercise.sortOrder,
                    targetSets: routineExercise.defaultSets,
                    targetRepsMin: routineExercise.targetRepsMin,
                    targetRepsMax: routineExercise.targetRepsMax,
                    targetWeight: routineExercise.defaultWeight,
                    restSeconds: routineExercise.restSeconds,
                    notes: routineExercise.notes,
                    exercise: exercise.map { (value: Exercise) -> ExerciseBackupDTO in
                        return makeExerciseDTO(value, provenance: provenanceByID[value.id] ?? .none)
                    },
                    exerciseID: exercise?.id,
                    hasCustomRest: routineExercise.hasCustomRest
                )
            }

        return RoutineBackupDTO(
            id: routine.id,
            name: routine.name,
            isTemplate: routine.isTemplate,
            sortOrder: routine.sortOrder,
            source: routine.source.rawValue,
            exercises: exercises,
            isArchived: routine.isArchived,
            folderID: folderID
        )
    }

    private static func makeExerciseDTO(
        _ exercise: Exercise,
        provenance: MuscleClassificationProvenance
    ) -> ExerciseBackupDTO {
        var restSeconds: Int? = nil
        var restTargetBPM: Int? = nil

        switch exercise.defaultRestCondition {
        case .timer(let seconds):
            restSeconds = seconds
        case .bpmDrop(let targetBpm):
            restTargetBPM = targetBpm
        }

        return ExerciseBackupDTO(
            id: exercise.id,
            name: exercise.name,
            muscleGroupRaw: exercise.muscleGroupRaw,
            equipmentTypeRaw: exercise.equipmentTypeRaw,
            requiresStraps: exercise.requiresStraps,
            targetRepsMin: exercise.targetRepsMin,
            targetRepsMax: exercise.targetRepsMax,
            defaultRestSeconds: restSeconds,
            defaultRestTargetBPM: restTargetBPM,
            trackingModeRaw: exercise.trackingModeRaw,
            isCompound: exercise.isCompound,
            primaryMusclesRaw: exercise.primaryMusclesRaw,
            secondaryMusclesRaw: exercise.secondaryMusclesRaw,
            notes: exercise.notes,
            whyGoodExercise: exercise.whyGoodExercise,
            whyBadExercise: exercise.whyBadExercise,
            whenRecommended: exercise.whenRecommended,
            whenNotRecommended: exercise.whenNotRecommended,
            hasCustomRequiresStraps: exercise.hasCustomRequiresStraps,
            hasCustomEquipment: exercise.hasCustomEquipment,
            hasCustomRestCondition: exercise.hasCustomRestCondition,
            catalogPrimaryMusclesText: exercise.catalogPrimaryMusclesText,
            catalogSecondaryMusclesText: exercise.catalogSecondaryMusclesText,
            hasCustomPrimaryMuscles: provenance.hasCustomPrimary,
            hasCustomSecondaryMuscles: provenance.hasCustomSecondary
        )
    }

    private static func makeSessionDTO(
        _ session: WorkoutSession,
        routineID: UUID?,
        exerciseSnapshotsByName: [String: ExerciseBackupDTO],
        exerciseSnapshotsByID: [UUID: ExerciseBackupDTO]
    ) -> WorkoutSessionBackupDTO {
        // Las sesiones antiguas sin registros detallados se reconstruyen con el
        // mismo cálculo que usa la app al finalizar un entrenamiento.
        let storedRecords: [WorkoutExerciseRecord] = session.exerciseRecords
        let records: [WorkoutExerciseRecord] = storedRecords.isEmpty
            ? WorkoutMetricsCalculator.buildExerciseRecords(for: session)
            : storedRecords

        var setLogsByID: [UUID: WorkoutSetLog] = [:]
        for log in session.setsCompleted {
            setLogsByID[log.id] = log
        }

        let exercises: [WorkoutExerciseBackupDTO] = records.map { (record: WorkoutExerciseRecord) -> WorkoutExerciseBackupDTO in
            let sortedSets: [WorkoutSetRecord] = record.sets.sorted { (lhs: WorkoutSetRecord, rhs: WorkoutSetRecord) -> Bool in
                return lhs.setNumber < rhs.setNumber
            }
            let setSnapshots: [WorkoutSetBackupDTO] = sortedSets.map { (setRecord: WorkoutSetRecord) -> WorkoutSetBackupDTO in
                let log: WorkoutSetLog? = setLogsByID[setRecord.id]
                return WorkoutSetBackupDTO(
                    id: setRecord.id,
                    setNumber: setRecord.setNumber,
                    weight: setRecord.weight,
                    reps: setRecord.reps,
                    setCompletedTime: setRecord.setCompletedTime,
                    restDuration: setRecord.restDuration,
                    targetRepsMin: log?.targetRepsMin,
                    targetRepsMax: log?.targetRepsMax,
                    isCompleted: log?.isCompleted,
                    routineExerciseID: log?.routineExerciseID,
                    workoutStartDate: log?.workoutStartDate
                )
            }

            let snapshot: ExerciseBackupDTO? = record.exerciseID.flatMap { exerciseSnapshotsByID[$0] }
                ?? exerciseSnapshotsByName[normalizedName(record.exerciseName)]
            return WorkoutExerciseBackupDTO(
                id: record.id,
                exerciseName: record.exerciseName,
                exercise: snapshot,
                exerciseID: record.exerciseID ?? snapshot?.id,
                exerciseStartTime: record.exerciseStartTime,
                exerciseEndTime: record.exerciseEndTime,
                sets: setSnapshots
            )
        }

        let samples: [BPMSampleBackupDTO] = session.bpmSamples.map { (sample: BPMSample) -> BPMSampleBackupDTO in
            return BPMSampleBackupDTO(
                id: sample.id,
                timestamp: sample.timestamp,
                bpm: sample.bpm
            )
        }

        return WorkoutSessionBackupDTO(
            id: session.id,
            routineName: session.routineName,
            startDate: session.startDate,
            routineID: routineID,
            endDate: session.endDate,
            totalVolumeKg: session.totalVolumeKg,
            exercises: exercises,
            bpmSamples: samples
        )
    }

    private static func makeSettingsDTO() -> SettingsBackupDTO {
        return SettingsBackupDTO(
            isBigPictureMode: UserDefaults.standard.bool(forKey: UserSettingsManager.isBigPictureModeEnabledKey),
            multipowerBarWeight: UserSettingsManager.multipowerBarWeight,
            ezBarWeight: UserSettingsManager.ezBarWeight,
            standardBarWeight: UserSettingsManager.standardBarWeight,
            availablePlates: UserSettingsManager.availablePlates,
            hrMax: UserSettingsManager.hrMax,
            hrRest: UserSettingsManager.hrRest
        )
    }

    // MARK: - Validación de integridad

    private static func validate(
        _ backup: AppBackupData,
        currentExercises: [Exercise],
        currentSessionCount: Int
    ) -> BackupValidationReport {
        var issues: [BackupIssue] = []

        func add(
            _ category: BackupIssueCategory,
            _ code: BackupIssueCode,
            _ message: String,
            routineID: UUID? = nil,
            exerciseID: UUID? = nil
        ) {
            issues.append(
                BackupIssue(
                    category: category,
                    code: code,
                    message: message,
                    routineID: routineID,
                    exerciseID: exerciseID
                )
            )
        }

        if backup.version < 1 || backup.version > AppBackupData.currentVersion {
            add(
                .incompatible,
                .unsupportedVersion,
                "La versión del archivo (\(backup.version)) no es compatible con esta versión de AppGym."
            )
        }

        guard backup.routines.count <= 5_000, backup.sessions.count <= 50_000 else {
            add(.incompatible, .tooLarge, "El archivo contiene más rutinas o sesiones de las que AppGym puede importar de forma segura.")
            return BackupValidationReport(issues: issues)
        }

        let currentExerciseIDs: Set<UUID> = Set(currentExercises.map(\.id))
        let currentExercisesByName: [String: [Exercise]] = Dictionary(
            grouping: currentExercises,
            by: { (exercise: Exercise) -> String in normalizedName(exercise.name) }
        )

        // Carpetas: identidad única y nombre utilizable.
        var folderIDs: Set<UUID> = []
        for folder in backup.folders ?? [] {
            if !folderIDs.insert(folder.id).inserted {
                add(
                    .incompatible,
                    .duplicateFolderID,
                    "El UUID de carpeta \(folder.id.uuidString) aparece más de una vez en la copia."
                )
            }
            if folder.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                add(
                    .incompatible,
                    .missingFolderName,
                    "Hay una carpeta sin nombre en la copia de seguridad."
                )
            }
        }

        // Rutinas y enlaces.
        var routineByID: [UUID: RoutineBackupDTO] = [:]
        var allRoutineExerciseIDs: Set<UUID> = []
        var exerciseByID: [UUID: ExerciseBackupDTO] = [:]
        var routineExerciseSnapshotIDs: Set<UUID> = []

        func registerExerciseSnapshot(
            _ snapshot: ExerciseBackupDTO,
            id: UUID,
            routineID: UUID?,
            isRoutineSnapshot: Bool
        ) {
            // Un mismo ejercicio puede aparecer con el nombre histórico en
            // una sesión y con el nombre actual en una rutina. Eso no es un
            // UUID duplicado conflictivo: la identidad manda. Solo se bloquea
            // si dos rutinas distintas describen el mismo UUID de forma
            // incompatible.
            if isRoutineSnapshot {
                let hadRoutineSnapshot: Bool = routineExerciseSnapshotIDs.contains(id)
                if hadRoutineSnapshot,
                   let existing: ExerciseBackupDTO = exerciseByID[id],
                   existing != snapshot {
                    add(
                        .incompatible,
                        .duplicateExerciseIDWithDifferentContent,
                        "El UUID de ejercicio \(id.uuidString) aparece con datos distintos en dos rutinas de la copia. No se puede elegir una identidad de forma segura.",
                        routineID: routineID,
                        exerciseID: id
                    )
                }
                routineExerciseSnapshotIDs.insert(id)
                if !hadRoutineSnapshot || exerciseByID[id] == nil {
                    exerciseByID[id] = snapshot
                }
            } else if exerciseByID[id] == nil {
                exerciseByID[id] = snapshot
            }
        }

        func validateExerciseSnapshot(
            _ snapshot: ExerciseBackupDTO,
            routineID: UUID?
        ) {
            if snapshot.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                add(
                    .incompatible,
                    .missingExerciseName,
                    "Hay un ejercicio sin nombre en la copia de seguridad.",
                    routineID: routineID,
                    exerciseID: snapshot.id
                )
            }
            if snapshot.targetRepsMin < 0 || snapshot.targetRepsMax < snapshot.targetRepsMin {
                add(
                    .incompatible,
                    .invalidRepetitions,
                    "El ejercicio «\(snapshot.name)» tiene un rango de repeticiones inválido.",
                    routineID: routineID,
                    exerciseID: snapshot.id
                )
            }
            if let rest = snapshot.defaultRestSeconds, rest < 0 {
                add(
                    .incompatible,
                    .invalidRest,
                    "El ejercicio «\(snapshot.name)» tiene un descanso negativo.",
                    routineID: routineID,
                    exerciseID: snapshot.id
                )
            }
        }

        for routine in backup.routines {
            if routineByID[routine.id] != nil {
                add(
                    .incompatible,
                    .duplicateRoutineID,
                    "El UUID de rutina \(routine.id.uuidString) aparece más de una vez en la copia.",
                    routineID: routine.id
                )
                continue
            }
            routineByID[routine.id] = routine

            if routine.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                add(
                    .incompatible,
                    .missingRoutineName,
                    "Hay una rutina sin nombre en la copia de seguridad.",
                    routineID: routine.id
                )
            }
            if routine.exercises.count > 5_000 {
                add(
                    .incompatible,
                    .tooLarge,
                    "La rutina «\(routine.name)» contiene demasiados ejercicios.",
                    routineID: routine.id
                )
            }
            if let source = routine.source, RoutineSource(rawValue: source) == nil {
                add(
                    .warning,
                    .invalidRoutineSource,
                    "La rutina «\(routine.name)» tiene una procedencia desconocida; se restaurará como manual.",
                    routineID: routine.id
                )
            }
            if let folderID = routine.folderID, !folderIDs.contains(folderID) {
                add(
                    .warning,
                    .unknownRoutineFolder,
                    "La rutina «\(routine.name)» pertenece a una carpeta que no está en la copia; se restaurará en la lista principal.",
                    routineID: routine.id
                )
            }

            var sortOrders: Set<Int> = []
            for link in routine.exercises {
                if !allRoutineExerciseIDs.insert(link.id).inserted {
                    add(
                        .incompatible,
                        .duplicateRoutineExerciseID,
                        "El UUID de enlace \(link.id.uuidString) aparece más de una vez en la copia.",
                        routineID: routine.id
                    )
                }
                if link.targetSets < 0 {
                    add(
                        .incompatible,
                        .invalidTargetSets,
                        "La rutina «\(routine.name)» tiene un enlace con series negativas.",
                        routineID: routine.id
                    )
                } else if link.targetSets == 0 {
                    add(
                        .warning,
                        .invalidTargetSets,
                        "La rutina «\(routine.name)» tiene un enlace con cero series; se conservará tal cual.",
                        routineID: routine.id
                    )
                }
                if link.targetRepsMin < 0 || link.targetRepsMax < link.targetRepsMin {
                    add(
                        .incompatible,
                        .invalidRepetitions,
                        "La rutina «\(routine.name)» tiene un enlace con repeticiones inválidas.",
                        routineID: routine.id
                    )
                }
                if link.restSeconds < 0 {
                    add(
                        .incompatible,
                        .invalidRest,
                        "La rutina «\(routine.name)» tiene un enlace con descanso negativo.",
                        routineID: routine.id
                    )
                }
                if !link.targetWeight.isFinite || link.targetWeight < 0 {
                    add(
                        .incompatible,
                        .invalidWeight,
                        "La rutina «\(routine.name)» tiene un enlace con un peso no válido.",
                        routineID: routine.id
                    )
                }
                if !sortOrders.insert(link.sortOrder).inserted {
                    add(
                        .warning,
                        .invalidSortOrder,
                        "La rutina «\(routine.name)» tiene dos enlaces con el mismo orden (\(link.sortOrder)). Se conservará el orden guardado.",
                        routineID: routine.id
                    )
                }

                if let snapshot = link.exercise {
                    validateExerciseSnapshot(snapshot, routineID: routine.id)
                    if let declared = link.exerciseID,
                       let snapshotID = snapshot.id,
                       declared != snapshotID {
                        add(
                            .incompatible,
                            .invalidExerciseID,
                            "El enlace de la rutina «\(routine.name)» declara un UUID de ejercicio distinto al de su snapshot.",
                            routineID: routine.id,
                            exerciseID: declared
                        )
                    }
                }

                let effectiveExerciseID: UUID? = link.exerciseID ?? link.exercise?.id
                if let exerciseID = effectiveExerciseID {
                    if let snapshot = link.exercise {
                        registerExerciseSnapshot(
                            snapshot,
                            id: exerciseID,
                            routineID: routine.id,
                            isRoutineSnapshot: true
                        )
                    } else if !currentExerciseIDs.contains(exerciseID) {
                        add(
                            .incompatible,
                            .missingExerciseSnapshot,
                            "La rutina «\(routine.name)» referencia el ejercicio \(exerciseID.uuidString), que no existe en la copia ni en la base actual.",
                            routineID: routine.id,
                            exerciseID: exerciseID
                        )
                    }
                } else if link.exercise == nil {
                    add(
                        .warning,
                        .missingExerciseRelation,
                        "La rutina «\(routine.name)» contiene un enlace sin ejercicio. Se conservará el enlace con sus datos, sin inventar un ejercicio.",
                        routineID: routine.id
                    )
                } else {
                    add(
                        .warning,
                        .missingExerciseUUID,
                        "La rutina «\(routine.name)» contiene un ejercicio sin UUID (copia antigua). Se resolverá por nombre solo si hay una coincidencia única.",
                        routineID: routine.id
                    )
                }
            }
        }

        // Ejercicios sin UUID en copias antiguas: si el nombre es ambiguo, no se
        // puede elegir una identidad de forma segura.
        for routine in backup.routines {
            for link in routine.exercises where link.exerciseID == nil {
                guard let snapshot = link.exercise, snapshot.id == nil else { continue }
                let key: String = normalizedName(snapshot.name)
                if let matches = currentExercisesByName[key], matches.count > 1 {
                    add(
                        .conflict,
                        .ambiguousExerciseName,
                        "El ejercicio «\(snapshot.name)» de una copia antigua coincide con varios ejercicios actuales. No se puede resolver por nombre sin intervención.",
                        routineID: routine.id
                    )
                }
            }
        }

        // Planes asistidos. Solo cuentan las rutinas que existirán después de
        // aplicar la importación: exactamente las del archivo.
        let availableRoutineIDs: Set<UUID> = Set(routineByID.keys)
        var planIDs: Set<UUID> = []
        var activePlanCount: Int = 0

        for plan in backup.assistedWeeks ?? [] {
            if !planIDs.insert(plan.id).inserted {
                add(
                    .incompatible,
                    .duplicateAssistedPlanID,
                    "El UUID de plan asistido \(plan.id.uuidString) aparece más de una vez en la copia."
                )
            }
            if plan.isActivePlan {
                activePlanCount += 1
            }

            let resolvedDays: [AssistedWeekDayRecord]
            if let rawData = plan.daysData {
                if let decoded = decodePlanDays(rawData) {
                    resolvedDays = decoded
                    if !plan.days.isEmpty && plan.days != decoded {
                        add(
                            .warning,
                            .corruptAssistedPlan,
                            "El plan asistido \(plan.id.uuidString) contiene días distintos entre su representación y sus datos originales. Se usarán los datos originales."
                        )
                    }
                } else {
                    add(
                        .corrupt,
                        .corruptAssistedPlan,
                        "El plan asistido \(plan.id.uuidString) tiene datos ilegibles. No se convertirá en un plan vacío."
                    )
                    resolvedDays = plan.days
                }
            } else {
                resolvedDays = plan.days
            }

            if resolvedDays.count != AssistedWeekday.allCases.count {
                add(
                    .incompatible,
                    .incompleteAssistedPlan,
                    "El plan asistido \(plan.id.uuidString) debe tener exactamente 7 días y tiene \(resolvedDays.count)."
                )
            }

            var weekdays: Set<Int> = []
            for day in resolvedDays {
                guard day.weekdayIndex >= 0,
                      day.weekdayIndex < AssistedWeekday.allCases.count else {
                    add(
                        .incompatible,
                        .invalidAssistedPlanDay,
                        "El plan asistido \(plan.id.uuidString) contiene un día fuera de rango (\(day.weekdayIndex))."
                    )
                    continue
                }
                if !weekdays.insert(day.weekdayIndex).inserted {
                    add(
                        .incompatible,
                        .duplicateAssistedWeekday,
                        "El plan asistido \(plan.id.uuidString) contiene el día \(day.weekdayIndex) más de una vez."
                    )
                }

                if day.isRest {
                    if day.routineID != nil {
                        add(
                            .incompatible,
                            .invalidAssistedPlanDay,
                            "El plan asistido \(plan.id.uuidString) tiene un día de descanso con rutina asociada."
                        )
                    }
                } else {
                    guard let routineID = day.routineID else {
                        add(
                            .incompatible,
                            .invalidAssistedPlanDay,
                            "El plan asistido \(plan.id.uuidString) tiene un día de entrenamiento sin rutina."
                        )
                        continue
                    }
                    if !availableRoutineIDs.contains(routineID) {
                        add(
                            .incompatible,
                            .missingExerciseRelation,
                            "El plan asistido \(plan.id.uuidString) referencia la rutina \(routineID.uuidString), que no existe en la copia."
                        )
                    }
                    if day.routineName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        add(
                            .incompatible,
                            .invalidAssistedPlanDay,
                            "El plan asistido \(plan.id.uuidString) tiene un día de entrenamiento sin nombre de rutina."
                        )
                    }
                    if day.sessionIndex == nil {
                        add(
                            .incompatible,
                            .invalidAssistedPlanDay,
                            "El plan asistido \(plan.id.uuidString) tiene un día de entrenamiento sin índice de sesión."
                        )
                    }
                    if let sessionIndex = day.sessionIndex, sessionIndex < 0 {
                        add(
                            .incompatible,
                            .invalidAssistedPlanDay,
                            "El plan asistido \(plan.id.uuidString) tiene un índice de sesión negativo."
                        )
                    }
                    if !["", "A", "B", "C"].contains(day.variantSuffix) {
                        add(
                            .warning,
                            .invalidAssistedPlanDay,
                            "El plan asistido \(plan.id.uuidString) tiene una variante desconocida «\(day.variantSuffix)»; se conservará tal cual."
                        )
                    }
                }
            }

            let expectedWeekdays: Set<Int> = Set(AssistedWeekday.allCases.map(\.rawValue))
            if weekdays != expectedWeekdays {
                add(
                    .incompatible,
                    .incompleteAssistedPlan,
                    "El plan asistido \(plan.id.uuidString) no identifica exactamente los siete días esperados."
                )
            }
        }

        if activePlanCount > 1 {
            add(
                .conflict,
                .multipleActiveAssistedPlans,
                "La copia contiene más de un plan asistido activo. Debe existir como máximo uno para no dejar el estado ambiguo."
            )
        }

        // Historial de sesiones.
        if backup.sessions.isEmpty, currentSessionCount > 0 {
            add(
                .warning,
                .missingSessionHistory,
                "La copia no contiene sesiones de entrenamiento. La importación sustituirá el historial actual por vacío; la copia automática previa permitirá recuperarlo."
            )
        }
        var sessionIDs: Set<UUID> = []
        var recordIDs: Set<UUID> = []
        var setIDs: Set<UUID> = []
        for session in backup.sessions {
            if !sessionIDs.insert(session.id).inserted {
                // Un UUID de sesión repetido bloquearía también dos relaciones
                // distintas para la misma sesión: la identidad ya no sería
                // única y no se puede elegir una de forma segura.
                add(
                    .incompatible,
                    .duplicateSessionID,
                    "El UUID de sesión \(session.id.uuidString) aparece más de una vez en la copia."
                )
            }
            // La rutina de la sesión puede haber desaparecido del catálogo; la
            // identidad se conserva igualmente (no se pierde historial) y solo
            // se avisa de que hoy no existe.
            if let routineID = session.routineID, !availableRoutineIDs.contains(routineID) {
                add(
                    .warning,
                    .unknownSessionRoutineID,
                    "La sesión \(session.id.uuidString) está relacionada con la rutina \(routineID.uuidString), que no está en la copia. Se conservará la identidad tal cual, sin inventar una rutina."
                )
            }
            if let endDate = session.endDate, endDate < session.startDate {
                add(
                    .warning,
                    .invalidSessionData,
                    "La sesión \(session.id.uuidString) termina antes de empezar; se normalizará al importar."
                )
            }
            if !session.totalVolumeKg.isFinite || session.totalVolumeKg < 0 {
                add(
                    .warning,
                    .invalidSessionData,
                    "La sesión \(session.id.uuidString) tiene un volumen no válido; se normalizará al importar."
                )
            }
            if session.exercises.count > 5_000 {
                add(
                    .incompatible,
                    .tooLarge,
                    "La sesión \(session.id.uuidString) contiene demasiados ejercicios."
                )
            }

            for record in session.exercises {
                if !recordIDs.insert(record.id).inserted {
                    add(
                        .incompatible,
                        .duplicateSessionExerciseID,
                        "El UUID de registro de ejercicio \(record.id.uuidString) aparece más de una vez en la copia."
                    )
                }
                if let snapshot = record.exercise {
                    validateExerciseSnapshot(snapshot, routineID: nil)
                    if let declared = record.exerciseID,
                       let snapshotID = snapshot.id,
                       declared != snapshotID {
                        add(
                            .incompatible,
                            .invalidExerciseID,
                            "Un registro de sesión declara un UUID de ejercicio distinto al de su snapshot.",
                            exerciseID: declared
                        )
                    }
                }
                let effectiveExerciseID: UUID? = record.exerciseID ?? record.exercise?.id
                if let exerciseID = effectiveExerciseID, let snapshot = record.exercise {
                    registerExerciseSnapshot(
                        snapshot,
                        id: exerciseID,
                        routineID: nil,
                        isRoutineSnapshot: false
                    )
                } else if let exerciseID = effectiveExerciseID {
                    add(
                        .warning,
                        .missingExerciseSnapshot,
                        "Un registro histórico de la sesión \(session.id.uuidString) referencia el ejercicio \(exerciseID.uuidString) sin snapshot; se resolverá por UUID si existe en la base actual."
                    )
                } else if record.exercise != nil {
                    add(
                        .warning,
                        .missingExerciseUUID,
                        "Un registro histórico de la sesión \(session.id.uuidString) no conserva el UUID de su ejercicio (copia antigua); se resolverá por nombre solo si hay una coincidencia única."
                    )
                } else {
                    add(
                        .warning,
                        .missingExerciseRelation,
                        "Un registro histórico de la sesión \(session.id.uuidString) no tiene ejercicio; se conservará su nombre y sus series."
                    )
                }

                for set in record.sets {
                    if !setIDs.insert(set.id).inserted {
                        add(
                            .incompatible,
                            .duplicateSetID,
                            "El UUID de serie \(set.id.uuidString) aparece más de una vez en la copia."
                        )
                    }
                    if set.setNumber < 1 {
                        add(
                            .warning,
                            .invalidSessionData,
                            "Una serie de la sesión \(session.id.uuidString) tiene un número inválido."
                        )
                    }
                    if let targetMin = set.targetRepsMin, targetMin < 0 {
                        add(
                            .warning,
                            .invalidSessionData,
                            "Una serie de la sesión \(session.id.uuidString) tiene repeticiones objetivo negativas."
                        )
                    }
                    if let targetMin = set.targetRepsMin,
                       let targetMax = set.targetRepsMax,
                       targetMax < targetMin {
                        add(
                            .warning,
                            .invalidSessionData,
                            "Una serie de la sesión \(session.id.uuidString) tiene un rango de repeticiones objetivo invertido."
                        )
                    }
                    if !set.weight.isFinite || set.weight < 0 {
                        add(
                            .warning,
                            .invalidSessionData,
                            "Una serie de la sesión \(session.id.uuidString) tiene un peso no válido."
                        )
                    }
                    if set.reps < 0 {
                        add(
                            .warning,
                            .invalidSessionData,
                            "Una serie de la sesión \(session.id.uuidString) tiene repeticiones negativas."
                        )
                    }
                    if !set.restDuration.isFinite || set.restDuration < 0 {
                        add(
                            .warning,
                            .invalidSessionData,
                            "Una serie de la sesión \(session.id.uuidString) tiene un descanso no válido."
                        )
                    }
                }
            }

            for sample in session.bpmSamples where !sample.bpm.isFinite || sample.bpm < 0 {
                add(
                    .warning,
                    .invalidSessionData,
                    "Una muestra de BPM de la sesión \(session.id.uuidString) no es válida."
                )
            }
        }

        let settings: SettingsBackupDTO = backup.settings
        let numericSettings: [Double] = [
            settings.multipowerBarWeight,
            settings.ezBarWeight,
            settings.standardBarWeight ?? 0.0,
            settings.hrMax,
            settings.hrRest
        ]
        if numericSettings.contains(where: { (value: Double) -> Bool in !value.isFinite })
            || settings.availablePlates.contains(where: { (value: Double) -> Bool in !value.isFinite || value <= 0 }) {
            add(
                .warning,
                .invalidSettings,
                "La copia contiene ajustes numéricos no válidos; se aplicarán los valores admitidos por la app."
            )
        }

        issues.append(contentsOf: validatePhysicalProgress(backup.physicalProgress))
        return BackupValidationReport(issues: issues)
    }

    /// Valida la sección opcional de Evolución Física sin tocar SwiftData ni el
    /// almacenamiento. Los datos de imagen se comprueban con su hash, su tamaño
    /// y una decodificación real en miniatura.
    private static func validatePhysicalProgress(
        _ physicalProgress: PhysicalProgressBackupDTO?
    ) -> [BackupIssue] {
        guard let physicalProgress else { return [] }

        var issues: [BackupIssue] = []

        func add(_ category: BackupIssueCategory, _ code: BackupIssueCode, _ message: String) {
            issues.append(BackupIssue(category: category, code: code, message: message))
        }

        guard physicalProgress.entries.count <= 10_000 else {
            add(
                .incompatible,
                .invalidPhysicalProgressPhoto,
                "La copia contiene más registros de Evolución Física de los que AppGym puede restaurar de forma segura."
            )
            return issues
        }

        var entryIDs: Set<UUID> = []
        var dayKeys: Set<Int> = []
        var photoIDs: Set<UUID> = []
        var totalPhotoBytes: Int = 0
        var totalPhotos: Int = 0

        for entry in physicalProgress.entries {
            if !entryIDs.insert(entry.id).inserted {
                add(
                    .incompatible,
                    .duplicatePhysicalProgressEntryID,
                    "El UUID de registro diario \(entry.id.uuidString) aparece más de una vez en la copia."
                )
            }
            if !dayKeys.insert(entry.dayKey).inserted {
                add(
                    .incompatible,
                    .duplicatePhysicalProgressDay,
                    "El día \(entry.dayKey) aparece en más de un registro de Evolución Física. No se puede elegir uno de forma segura."
                )
            }
            if PhysicalProgressDay(key: entry.dayKey) == nil {
                add(
                    .incompatible,
                    .invalidPhysicalProgressDay,
                    "La copia contiene un registro con un día inválido (\(entry.dayKey))."
                )
            }
            if !isValidMeasurements(entry.measurements.measurements) {
                add(
                    .incompatible,
                    .invalidPhysicalProgressMeasurements,
                    "El registro del día \(entry.dayKey) contiene medidas no válidas. Deben ser números finitos no negativos."
                )
            }

            totalPhotos += entry.photos.count
            guard totalPhotos <= 50_000 else {
                add(
                    .incompatible,
                    .invalidPhysicalProgressPhoto,
                    "La copia contiene demasiadas fotografías de Evolución Física."
                )
                return issues
            }

            for photo in entry.photos {
                if !photoIDs.insert(photo.id).inserted {
                    add(
                        .incompatible,
                        .duplicatePhysicalProgressPhotoID,
                        "El UUID de fotografía \(photo.id.uuidString) aparece más de una vez en la copia."
                    )
                }
                if !isSafePhotoFileName(photo.fileName) {
                    add(
                        .corrupt,
                        .invalidPhysicalProgressPhoto,
                        "La copia contiene una fotografía con un nombre de archivo no seguro o con una extensión no admitida."
                    )
                    continue
                }
                if photo.categoryRaw.isEmpty {
                    add(
                        .incompatible,
                        .invalidPhysicalProgressPhoto,
                        "La copia contiene una fotografía sin categoría."
                    )
                }

                guard physicalProgress.includesPhotos else {
                    add(
                        .incompatible,
                        .physicalProgressPhotosNotIncluded,
                        "La copia declara que no incluye fotografías, pero contiene metadatos de imagen. No se puede restaurar sin archivos."
                    )
                    continue
                }

                guard !photo.data.isEmpty, photo.byteCount == photo.data.count else {
                    add(
                        .corrupt,
                        .invalidPhysicalProgressPhoto,
                        "La copia contiene una fotografía sin datos completos o con un tamaño incoherente."
                    )
                    continue
                }
                guard photo.data.count <= maximumPhysicalProgressPhotoBytes else {
                    add(
                        .incompatible,
                        .physicalProgressPhotoDataTooLarge,
                        "Una fotografía de la copia supera el tamaño máximo admitido."
                    )
                    continue
                }
                totalPhotoBytes += photo.data.count
                guard totalPhotoBytes <= maximumPhysicalProgressTotalPhotoBytes else {
                    add(
                        .incompatible,
                        .physicalProgressPhotoDataTooLarge,
                        "El conjunto de fotografías de la copia supera el tamaño máximo admitido."
                    )
                    return issues
                }
                guard photo.sha256.count == 64,
                      photo.sha256.allSatisfy({ (character: Character) -> Bool in character.isHexDigit }) else {
                    add(
                        .corrupt,
                        .physicalProgressPhotoHashMismatch,
                        "Una fotografía de la copia no tiene un hash de integridad válido."
                    )
                    continue
                }
                if photo.sha256.lowercased() != sha256Hex(photo.data) {
                    add(
                        .corrupt,
                        .physicalProgressPhotoHashMismatch,
                        "El contenido de una fotografía no coincide con su hash de integridad."
                    )
                }
                if !PhysicalProgressPhotoDataValidator.isDecodableImage(photo.data) {
                    add(
                        .corrupt,
                        .invalidPhysicalProgressPhoto,
                        "Una fotografía de la copia no se puede decodificar como imagen."
                    )
                }
            }
        }

        if !physicalProgress.includesPhotos && !physicalProgress.entries.isEmpty {
            add(
                .warning,
                .physicalProgressPhotosNotIncluded,
                "Esta copia no incluye fotografías de Evolución Física. Al restaurarla, los días conservarán sus medidas y notas, pero no se crearán imágenes."
            )
        }

        return issues
    }

    private static func decodePlanDays(_ data: Data) -> [AssistedWeekDayRecord]? {
        guard !data.isEmpty else { return nil }
        return try? JSONDecoder().decode([AssistedWeekDayRecord].self, from: data)
    }

    // MARK: - Restauración

    private struct PhysicalProgressRestorePreparation {
        let entries: [PhysicalProgressEntryBackupDTO]
        let newFileNameByPhotoID: [UUID: String]
        let newFileNames: [String]
        let oldFileNames: [String]
        let importedPhotoCount: Int
        let storage: PhysicalProgressPhotoStorageService?
    }

    /// Valida y escribe los archivos nuevos antes de tocar SwiftData. Los
    /// archivos antiguos no se borran aquí: solo se anotan sus nombres para
    /// retirarlos cuando la persistencia haya terminado correctamente.
    private static func preparePhysicalProgressRestore(
        physicalProgress: PhysicalProgressBackupDTO?,
        context: ModelContext,
        storage: PhysicalProgressPhotoStorageService?
    ) throws -> PhysicalProgressRestorePreparation? {
        guard let physicalProgress else { return nil }

        // Los stores de prueba con un esquema anterior no registran las tablas
        // físicas. Una sección vacía (por ejemplo, la copia automática de un
        // store antiguo) no tiene nada que preparar; una sección con datos no
        // se puede aplicar a ese esquema.
        guard storesPhysicalProgressModel(in: context) else {
            guard physicalProgress.entries.isEmpty else {
                throw BackupError.physicalProgressRestoreFailed
            }
            return nil
        }

        let blocking: [BackupIssue] = validatePhysicalProgress(physicalProgress)
            .filter { (issue: BackupIssue) -> Bool in issue.category.blocksImport }
        if !blocking.isEmpty {
            throw BackupError.validationFailed(BackupValidationReport(issues: blocking))
        }

        let currentEntries: [PhysicalProgressEntry]
        do {
            currentEntries = try PhysicalProgressService.entries(in: context)
        } catch {
            throw BackupError.physicalProgressReadFailed
        }
        let oldFileNames: [String] = Array(
            Set(currentEntries.flatMap { (entry: PhysicalProgressEntry) -> [String] in
                return entry.photos.map { (photo: PhysicalProgressPhoto) -> String in photo.fileName }
            })
        ).sorted()

        let photos: [PhysicalProgressPhotoBackupDTO] = physicalProgress.entries.flatMap {
            (entry: PhysicalProgressEntryBackupDTO) -> [PhysicalProgressPhotoBackupDTO] in
            return entry.photos
        }

        if !physicalProgress.includesPhotos && !photos.isEmpty {
            throw BackupError.physicalProgressRestoreFailed
        }

        let needsStorage: Bool = physicalProgress.includesPhotos || !oldFileNames.isEmpty
        let resolvedStorage: PhysicalProgressPhotoStorageService?
        if needsStorage {
            resolvedStorage = try resolvePhotoStorage(storage)
        } else {
            resolvedStorage = storage
        }

        if physicalProgress.includesPhotos {
            var totalBytes: Int = 0
            for photo in photos {
                guard photo.byteCount == photo.data.count else {
                    throw BackupError.physicalProgressRestoreFailed
                }
                totalBytes += photo.data.count
                guard totalBytes <= maximumPhysicalProgressTotalPhotoBytes else {
                    throw BackupError.physicalProgressTooLarge
                }
                let validated: PhysicalProgressValidatedPhoto = try validatePhotoData(
                    photo.data,
                    fileName: photo.fileName
                )
                guard validated.sha256 == photo.sha256.lowercased() else {
                    throw BackupError.physicalProgressRestoreFailed
                }
            }
        }

        var newFileNames: [String] = []
        var newFileNameByPhotoID: [UUID: String] = [:]
        if physicalProgress.includesPhotos {
            guard let resolvedStorage else {
                throw BackupError.physicalProgressStorageUnavailable
            }
            do {
                for photo in photos {
                    let fileExtension: String = (photo.fileName as NSString).pathExtension.lowercased()
                    let fileName: String = try resolvedStorage.saveUncoordinated(
                        data: photo.data,
                        fileExtension: fileExtension
                    )
                    newFileNames.append(fileName)
                    newFileNameByPhotoID[photo.id] = fileName
                }
            } catch {
                removePreparedPhysicalProgressFiles(
                    PhysicalProgressRestorePreparation(
                        entries: physicalProgress.entries,
                        newFileNameByPhotoID: newFileNameByPhotoID,
                        newFileNames: newFileNames,
                        oldFileNames: oldFileNames,
                        importedPhotoCount: newFileNames.count,
                        storage: resolvedStorage
                    )
                )
                throw BackupError.physicalProgressRestoreFailed
            }
        }

        return PhysicalProgressRestorePreparation(
            entries: physicalProgress.entries,
            newFileNameByPhotoID: newFileNameByPhotoID,
            newFileNames: newFileNames,
            oldFileNames: oldFileNames,
            importedPhotoCount: newFileNames.count,
            storage: resolvedStorage
        )
    }

    private static func removePreparedPhysicalProgressFiles(
        _ preparation: PhysicalProgressRestorePreparation?
    ) {
        guard let preparation, let storage = preparation.storage else { return }
        for fileName in preparation.newFileNames {
            do {
                _ = try storage.removeIfPresentUncoordinated(fileName: fileName)
            } catch {
                print("[Backup] No se pudo retirar el archivo preparado «\(fileName)»: \(error)")
            }
        }
    }

    /// Retira los archivos antiguos que ya no referencia ninguna fotografía
    /// restaurada. Se ejecuta **después** del guardado; un fallo aquí no invalida
    /// la restauración, solo deja archivos huérfanos identificables.
    private static func cleanupReplacedPhysicalProgressFiles(
        _ preparation: PhysicalProgressRestorePreparation?,
        context: ModelContext
    ) -> [String] {
        guard let preparation, !preparation.oldFileNames.isEmpty else { return [] }

        let remaining: [PhysicalProgressPhoto]
        do {
            remaining = try context.fetch(FetchDescriptor<PhysicalProgressPhoto>())
        } catch {
            print("[Backup] No se pudieron comprobar las fotografías restauradas: \(error)")
            return preparation.oldFileNames
        }
        let referenced: Set<String> = Set(remaining.map { (photo: PhysicalProgressPhoto) -> String in photo.fileName })
        guard let storage = preparation.storage else {
            return preparation.oldFileNames.filter { (name: String) -> Bool in !referenced.contains(name) }
        }

        var orphaned: [String] = []
        for fileName in preparation.oldFileNames where !referenced.contains(fileName) {
            do {
                _ = try storage.removeIfPresentUncoordinated(fileName: fileName)
            } catch {
                print("[Backup] No se pudo retirar el archivo antiguo «\(fileName)»: \(error)")
                orphaned.append(fileName)
            }
        }
        return orphaned
    }

    /// Reemplaza el contenido de la base de datos de forma atómica: no hay
    /// ningún `save()` intermedio entre el borrado y la reconstrucción, de modo
    /// que un fallo deshace todos los cambios pendientes con `rollback()` y deja
    /// intactos los datos que el usuario ya tenía.
    private static func applyBackup(
        _ plan: BackupImportPlan,
        context: ModelContext,
        physicalProgress: PhysicalProgressRestorePreparation?,
        deleteLinks: LinkCleaner
    ) throws -> [UUID] {
        let wasAutosaveEnabled: Bool = context.autosaveEnabled
        context.autosaveEnabled = false
        defer {
            context.autosaveEnabled = wasAutosaveEnabled
        }

        let importedRoutineIDs: [UUID]
        do {
            importedRoutineIDs = try replaceExistingData(
                with: plan.backup,
                context: context,
                physicalProgress: physicalProgress,
                deleteLinks: deleteLinks
            )
            try context.save()
        } catch {
            // Un fallo de limpieza de relaciones llega aquí como cualquier otro:
            // se deshace todo (sesiones, relaciones y rutinas siguen como
            // estaban) y la restauración se declara fallida.
            context.rollback()
            throw BackupError.restoreFailed
        }

        // Los ajustes se escriben solo cuando la importación ya está guardada,
        // para no dejar `UserDefaults` a medias si algo falla antes.
        applySettings(plan.backup.settings)

        // Las sesiones restauradas alimentan la racha y el widget semanal.
        let restoredSessions: [WorkoutSession] = (try? context.fetch(FetchDescriptor<WorkoutSession>())) ?? []
        WidgetStreakStore.recalculateAndSave(
            sessions: restoredSessions,
            weeklyGoal: UserSettingsManager.weeklyWorkoutGoal
        )

        return importedRoutineIDs
    }

    private static func replaceExistingData(
        with backup: AppBackupData,
        context: ModelContext,
        physicalProgress: PhysicalProgressRestorePreparation?,
        deleteLinks: LinkCleaner
    ) throws -> [UUID] {
        // `try?` para que una copia sobre una base sin el modelo de carpetas
        // (por ejemplo, un store de prueba con un esquema anterior) siga
        // restaurando rutinas y sesiones con normalidad.
        let existingFolders: [RoutineFolder] = (try? context.fetch(FetchDescriptor<RoutineFolder>())) ?? []
        for folder in existingFolders {
            context.delete(folder)
        }

        let assistedPlans: [AssistedWeekPlan] = try context.fetch(FetchDescriptor<AssistedWeekPlan>())
        for plan in assistedPlans {
            context.delete(plan)
        }

        // Las relaciones sesión ↔ rutina se sustituyen con el historial: una
        // fila que apunte a una sesión borrada sería una asociación huérfana.
        // El error de lectura se propaga: si no se puede limpiar la tabla, no
        // se sigue borrando sesiones y la restauración entera se deshace.
        try deleteLinks(context)

        let sessions: [WorkoutSession] = try context.fetch(FetchDescriptor<WorkoutSession>())
        for session in sessions {
            let logs: [WorkoutSetLog] = session.setsCompleted
            for log in logs {
                context.delete(log)
            }
            context.delete(session)
        }

        // Todas las rutinas actuales se sustituyen por las del archivo, sin
        // excepciones por UUID. El historial de sesiones se restaura aparte, a
        // partir de la copia, así que ninguna referencia queda colgando.
        let routines: [Routine] = try context.fetch(FetchDescriptor<Routine>())
        for routine in routines {
            context.delete(routine)
        }

        // Evolución Física solo se sustituye cuando la copia trae la sección.
        // Los backups antiguos (sin sección) conservan los registros actuales.
        // Las entidades y los archivos nuevos ya están preparados; los archivos
        // antiguos se retiran después del guardado, nunca antes del rollback.
        if let physicalProgress {
            let currentEntries: [PhysicalProgressEntry] = try context.fetch(
                FetchDescriptor<PhysicalProgressEntry>()
            )
            for entry in currentEntries {
                context.delete(entry)
            }

            for entryDTO in physicalProgress.entries {
                guard let day = PhysicalProgressDay(key: entryDTO.dayKey) else {
                    throw BackupError.restoreFailed
                }
                let entry: PhysicalProgressEntry = PhysicalProgressEntry(
                    id: entryDTO.id,
                    day: day,
                    createdAt: entryDTO.createdAt,
                    updatedAt: entryDTO.updatedAt,
                    notes: entryDTO.notes,
                    measurements: entryDTO.measurements.measurements
                )
                context.insert(entry)

                for photoDTO in entryDTO.photos {
                    guard let fileName: String = physicalProgress.newFileNameByPhotoID[photoDTO.id] else {
                        throw BackupError.restoreFailed
                    }
                    let photo: PhysicalProgressPhoto = PhysicalProgressPhoto(
                        id: photoDTO.id,
                        entry: entry,
                        category: .free,
                        fileName: fileName,
                        addedAt: photoDTO.addedAt
                    )
                    // Se conserva el valor serializado, incluida una categoría
                    // desconocida de una versión futura: no se aproxima a .free.
                    photo.categoryRaw = photoDTO.categoryRaw
                    context.insert(photo)
                }
            }
        }

        var exerciseLookup: ExerciseLookup = try ExerciseLookup(context: context)
        var importedRoutineIDs: [UUID] = []

        // Las carpetas se crean antes que las rutinas para poder asignar la
        // pertenencia en la misma transacción. Una referencia a una carpeta que
        // no está en el archivo se restaura sin carpeta.
        var foldersByID: [UUID: RoutineFolder] = [:]
        var routineIDsByFolder: [UUID: [UUID]] = [:]
        for folderDTO in backup.folders ?? [] {
            let folder: RoutineFolder = RoutineFolder(
                id: folderDTO.id,
                name: folderDTO.name,
                sortOrder: folderDTO.sortOrder
            )
            context.insert(folder)
            foldersByID[folder.id] = folder
        }

        for routineDTO in backup.routines {
            let routine: Routine = Routine(
                id: routineDTO.id,
                name: routineDTO.name,
                isTemplate: routineDTO.isTemplate,
                sortOrder: routineDTO.sortOrder,
                isArchived: routineDTO.isArchived ?? false,
                source: routineDTO.source.flatMap(RoutineSource.init(rawValue:)) ?? .manual
            )
            context.insert(routine)

            // Una referencia a una carpeta que no está en el archivo se
            // restaura sin carpeta (la validación ya lo avisa).
            if let folderID: UUID = routineDTO.folderID, foldersByID[folderID] != nil {
                routineIDsByFolder[folderID, default: []].append(routine.id)
            }
            importedRoutineIDs.append(routine.id)

            var routineExercises: [RoutineExercise] = []
            for exerciseDTO in routineDTO.exercises {
                let exerciseName: String = exerciseDTO.exercise?.name ?? ""
                let exercise: Exercise? = try exerciseLookup.resolve(
                    snapshot: exerciseDTO.exercise,
                    explicitID: exerciseDTO.exerciseID,
                    name: exerciseName,
                    context: context
                )

                let routineExercise: RoutineExercise = RoutineExercise(
                    id: exerciseDTO.id,
                    exercise: exercise,
                    defaultSets: exerciseDTO.targetSets,
                    targetRepsMin: exerciseDTO.targetRepsMin,
                    targetRepsMax: exerciseDTO.targetRepsMax,
                    sortOrder: exerciseDTO.sortOrder,
                    defaultWeight: exerciseDTO.targetWeight,
                    restSeconds: exerciseDTO.restSeconds,
                    notes: exerciseDTO.notes,
                    hasCustomRest: exerciseDTO.hasCustomRest ?? false
                )
                context.insert(routineExercise)
                routineExercises.append(routineExercise)
            }
            routine.exercises = routineExercises
        }

        // La pertenencia se reconstruye en la carpeta, en el orden en que las
        // rutinas aparecen en el archivo (ordenadas por `sortOrder`).
        for (folderID, routineIDs) in routineIDsByFolder {
            foldersByID[folderID]?.routineIDs = routineIDs
        }

        for sessionDTO in backup.sessions {
            try insertSession(sessionDTO, lookup: &exerciseLookup, context: context)
        }

        for weekDTO in backup.assistedWeeks ?? [] {
            let resolvedDays: [AssistedWeekDayRecord] = weekDTO.daysData.flatMap(decodePlanDays) ?? weekDTO.days
            let plan: AssistedWeekPlan = AssistedWeekPlan(
                id: weekDTO.id,
                createdAt: weekDTO.createdAt,
                isActivePlan: weekDTO.isActivePlan,
                days: resolvedDays
            )
            if let rawData = weekDTO.daysData, decodePlanDays(rawData) != nil {
                plan.daysData = rawData
            }
            context.insert(plan)
        }

        return importedRoutineIDs
    }

    /// Índice de ejercicios por UUID y por nombre. La identidad manda: el
    /// nombre solo se usa como respaldo controlado para copias antiguas sin
    /// UUID de ejercicio.
    private struct ExerciseLookup {
        var byID: [UUID: Exercise] = [:]
        var byName: [String: [Exercise]] = [:]

        init(context: ModelContext) throws {
            let existing: [Exercise] = try context.fetch(FetchDescriptor<Exercise>())
            for exercise in existing {
                byID[exercise.id] = exercise
                byName[BackupManager.normalizedName(exercise.name), default: []].append(exercise)
            }
        }

        /// - Throws: `MuscleProvenanceError` si no se puede aplicar la
        ///   procedencia del archivo. La restauración se detiene en lugar de
        ///   continuar con una protección desconocida.
        mutating func resolve(
            snapshot: ExerciseBackupDTO?,
            explicitID: UUID?,
            name: String,
            context: ModelContext
        ) throws -> Exercise? {
            let resolved: Exercise? = resolveFromStore(
                snapshot: snapshot,
                explicitID: explicitID,
                name: name,
                context: context
            )
            if let resolved = resolved, let snapshot = snapshot {
                try applyProvenance(from: snapshot, to: resolved, context: context)
            }
            return resolved
        }

        /// Restaura la procedencia de las listas musculares del archivo. Las
        /// copias anteriores no llevan estos campos: en ese caso no se toca la
        /// marca que ya tuviera el ejercicio.
        private mutating func applyProvenance(
            from snapshot: ExerciseBackupDTO,
            to exercise: Exercise,
            context: ModelContext
        ) throws {
            let primary: Bool? = snapshot.hasCustomPrimaryMuscles
            let secondary: Bool? = snapshot.hasCustomSecondaryMuscles
            guard primary != nil || secondary != nil else { return }

            var flags: MuscleClassificationProvenance = try MuscleProvenanceStore.flags(
                for: exercise.id,
                in: context
            )
            if let value = primary { flags.hasCustomPrimary = value }
            if let value = secondary { flags.hasCustomSecondary = value }
            try MuscleProvenanceStore.setFlags(flags, for: exercise.id, in: context)
        }

        private mutating func resolveFromStore(
            snapshot: ExerciseBackupDTO?,
            explicitID: UUID?,
            name: String,
            context: ModelContext
        ) -> Exercise? {
            if let id = explicitID ?? snapshot?.id {
                if let existing = byID[id] {
                    return existing
                }
                guard let snapshot else { return nil }
                return create(snapshot, id: id, context: context)
            }

            let key: String = BackupManager.normalizedName(name.isEmpty ? (snapshot?.name ?? "") : name)
            let matches: [Exercise] = byName[key] ?? []

            // Copia antigua sin UUID: solo se reutiliza una coincidencia única.
            if matches.count == 1 {
                return matches[0]
            }
            guard matches.isEmpty, let snapshot else { return nil }
            return create(snapshot, id: UUID(), context: context)
        }

        private mutating func create(
            _ snapshot: ExerciseBackupDTO,
            id: UUID,
            context: ModelContext
        ) -> Exercise {
            let exercise: Exercise = Exercise(
                id: id,
                name: snapshot.name,
                muscleGroup: MuscleGroup.fromStoredRawValue(snapshot.muscleGroupRaw),
                equipmentType: EquipmentType.fromStoredRawValue(snapshot.equipmentTypeRaw),
                requiresStraps: snapshot.requiresStraps,
                targetRepsMin: snapshot.targetRepsMin,
                targetRepsMax: snapshot.targetRepsMax,
                defaultRestCondition: snapshot.restCondition,
                trackingMode: ExerciseTrackingMode.fromStoredRawValue(snapshot.trackingModeRaw ?? "")
            )

            if let isCompound = snapshot.isCompound { exercise.isCompound = isCompound }
            if let primary = snapshot.primaryMusclesRaw { exercise.primaryMusclesRaw = primary }
            if let secondary = snapshot.secondaryMusclesRaw { exercise.secondaryMusclesRaw = secondary }
            if let text = snapshot.catalogPrimaryMusclesText { exercise.catalogPrimaryMusclesText = text }
            if let text = snapshot.catalogSecondaryMusclesText { exercise.catalogSecondaryMusclesText = text }
            if let notes = snapshot.notes { exercise.notes = notes }
            if let value = snapshot.whyGoodExercise { exercise.whyGoodExercise = value }
            if let value = snapshot.whyBadExercise { exercise.whyBadExercise = value }
            if let value = snapshot.whenRecommended { exercise.whenRecommended = value }
            if let value = snapshot.whenNotRecommended { exercise.whenNotRecommended = value }
            exercise.hasCustomRequiresStraps = snapshot.hasCustomRequiresStraps ?? false
            exercise.hasCustomEquipment = snapshot.hasCustomEquipment ?? false
            exercise.hasCustomRestCondition = snapshot.hasCustomRestCondition ?? false

            context.insert(exercise)
            byID[id] = exercise
            byName[BackupManager.normalizedName(exercise.name), default: []].append(exercise)
            return exercise
        }
    }

    private static func insertSession(
        _ dto: WorkoutSessionBackupDTO,
        lookup: inout ExerciseLookup,
        context: ModelContext
    ) throws {
        // Una fecha de fin anterior al inicio dejaría duraciones negativas en
        // las estadísticas: se normaliza al importar.
        let normalizedEndDate: Date? = dto.endDate.map { max($0, dto.startDate) }
        let session: WorkoutSession = WorkoutSession(
            id: dto.id,
            startDate: dto.startDate,
            endDate: normalizedEndDate,
            totalVolumeKg: max(0, dto.totalVolumeKg),
            routineName: dto.routineName
        )
        context.insert(session)

        // La copia conserva el UUID exacto de la rutina. Una copia anterior al
        // vínculo (sin el campo) se restaura sin relación, como siempre.
        if let routineID: UUID = dto.routineID {
            try WorkoutSessionRoutineLinkStore.record(
                sessionID: session.id,
                routineID: routineID,
                in: context
            )
        }

        var setLogs: [WorkoutSetLog] = []
        var records: [WorkoutExerciseRecord] = []

        for exerciseDTO in dto.exercises {
            let exercise: Exercise? = try lookup.resolve(
                snapshot: exerciseDTO.exercise,
                explicitID: exerciseDTO.exerciseID,
                name: exerciseDTO.exerciseName,
                context: context
            )

            var setRecords: [WorkoutSetRecord] = []
            for setDTO in exerciseDTO.sets {
                let log: WorkoutSetLog = WorkoutSetLog(
                    id: setDTO.id,
                    date: setDTO.setCompletedTime,
                    workoutStartDate: setDTO.workoutStartDate ?? dto.startDate,
                    weight: setDTO.weight,
                    reps: setDTO.reps,
                    targetRepsMin: setDTO.targetRepsMin ?? 8,
                    targetRepsMax: setDTO.targetRepsMax ?? 12,
                    isCompleted: setDTO.isCompleted ?? true,
                    routineExerciseID: setDTO.routineExerciseID,
                    setNumber: setDTO.setNumber,
                    exercise: exercise,
                    session: session
                )
                context.insert(log)
                setLogs.append(log)

                setRecords.append(
                    WorkoutSetRecord(
                        id: setDTO.id,
                        setNumber: setDTO.setNumber,
                        weight: setDTO.weight,
                        reps: setDTO.reps,
                        setCompletedTime: setDTO.setCompletedTime,
                        restDuration: setDTO.restDuration
                    )
                )
            }

            records.append(
                WorkoutExerciseRecord(
                    id: exerciseDTO.id,
                    // Si el UUID venía en la copia pero ya no existe el objeto,
                    // se conserva el identificador histórico en lugar de
                    // borrarlo silenciosamente.
                    exerciseID: exercise?.id ?? exerciseDTO.exerciseID,
                    exerciseName: exerciseDTO.exerciseName,
                    exerciseStartTime: exerciseDTO.exerciseStartTime,
                    exerciseEndTime: exerciseDTO.exerciseEndTime,
                    sets: setRecords
                )
            )
        }

        session.setsCompleted = setLogs
        session.exerciseRecords = records
        session.bpmSamples = dto.bpmSamples.map { (sample: BPMSampleBackupDTO) -> BPMSample in
            return BPMSample(
                id: sample.id,
                timestamp: sample.timestamp,
                bpm: sample.bpm
            )
        }
    }

    private static func applySettings(_ settings: SettingsBackupDTO) {
        let defaults: UserDefaults = UserDefaults.standard

        defaults.set(settings.isBigPictureMode, forKey: UserSettingsManager.isBigPictureModeEnabledKey)
        defaults.set(settings.multipowerBarWeight, forKey: UserSettingsManager.multipowerBarWeightKey)
        defaults.set(settings.ezBarWeight, forKey: UserSettingsManager.ezBarWeightKey)
        if let standardBarWeight = settings.standardBarWeight {
            defaults.set(
                UserSettingsManager.clampedBarWeight(standardBarWeight),
                forKey: UserSettingsManager.standardBarWeightKey
            )
        }
        defaults.set(
            UserSettingsManager.serializePlates(Set(settings.availablePlates)),
            forKey: UserSettingsManager.availablePlatesKey
        )
        defaults.set(settings.hrMax, forKey: UserSettingsManager.hrMaxBPMKey)
        defaults.set(settings.hrRest, forKey: UserSettingsManager.hrRestBPMKey)
    }

    // MARK: - Copia automática previa a la importación

    /// Copias automáticas que se conservan en disco.
    private static let maximumSafetyCopies: Int = 3

    /// Tamaño máximo aceptado para un archivo de importación. Las imágenes
    /// viajan en Base64 dentro del JSON, así que el límite debe cubrir una
    /// copia con fotografías. El límite por fotografía y el total evitan que un
    /// archivo manipulado agote la memoria del dispositivo.
    private static let maximumBackupBytes: Int = 512 * 1024 * 1024
    private static let maximumPhysicalProgressPhotoBytes: Int = 64 * 1024 * 1024
    private static let maximumPhysicalProgressTotalPhotoBytes: Int = 256 * 1024 * 1024

    /// Guarda en disco un JSON **completo** con los datos actuales antes de
    /// sobrescribirlos. Incluye siempre Evolución Física y todas sus
    /// fotografías: no hay una variante ligera para esta copia.
    ///
    /// La copia se escribe de forma atómica, se vuelve a leer con el mismo
    /// validador que usaría una importación normal y se comprueba que contiene
    /// exactamente las entradas y fotografías que existían al iniciar la
    /// operación. Solo entonces se conserva y se permite continuar. Si falla
    /// cualquier paso, se retira el archivo incompleto y `restoreBackup` no
    /// modifica SwiftData ni los archivos originales.
    static func saveSafetyCopy(
        context: ModelContext,
        directory overrideDirectory: URL? = nil,
        photoStorage: PhysicalProgressPhotoStorageService? = nil
    ) throws {
        try PhysicalProgressOperationCoordinator.shared.withExclusiveAccess {
            try saveSafetyCopyUncoordinated(
                context: context,
                directory: overrideDirectory,
                photoStorage: photoStorage
            )
        }
    }

    /// Variante interna para una restauración que ya posee el lease global. No
    /// debe llamarse sin coordinación.
    private static func saveSafetyCopyUncoordinated(
        context: ModelContext,
        directory overrideDirectory: URL? = nil,
        photoStorage: PhysicalProgressPhotoStorageService? = nil
    ) throws {
        var writtenURL: URL? = nil
        do {
            let date: Date = Date()
            // Los stores de prueba pueden usar un esquema anterior que no
            // registra las tablas de Evolución Física. En ese caso no hay
            // fotografías que conservar; un fallo de lectura real del esquema
            // actual sí se propaga.
            let expectedEntries: [PhysicalProgressEntry]
            if storesPhysicalProgressModel(in: context) {
                expectedEntries = try PhysicalProgressService.entries(in: context)
            } else {
                expectedEntries = []
            }
            let expectedEntryIDs: Set<UUID> = Set(expectedEntries.map { (entry: PhysicalProgressEntry) -> UUID in
                return entry.id
            })
            let expectedPhotoIDs: Set<UUID> = Set(expectedEntries.flatMap { (entry: PhysicalProgressEntry) -> [UUID] in
                return entry.photos.map { (photo: PhysicalProgressPhoto) -> UUID in photo.id }
            })

            let result: BackupExportResult
            if expectedEntries.isEmpty {
                // Aunque no haya registros, la copia automática declara de forma
                // explícita que el estado físico se ha inspeccionado y que no
                // contiene fotografías. Así nunca se confunde con un backup
                // antiguo que no sabía nada de Evolución Física.
                let build: BackupBuild = try makeBackupData(context: context, exportDate: date)
                var backup: AppBackupData = build.backup
                backup.physicalProgress = PhysicalProgressBackupDTO(
                    includesPhotos: true,
                    entries: []
                )
                result = try encodeBackup(
                    backup,
                    issues: build.issues,
                    includedPhotoCount: 0,
                    includesPhysicalProgressPhotos: true,
                    includedPhysicalProgressEntryCount: 0
                )
            } else {
                result = try createBackupIncludingPhysicalProgressUncoordinated(
                    context: context,
                    includePhotos: true,
                    storage: photoStorage
                )
            }

            let data: Data = result.document.data
            let stamp: String = makeDateFormatter("yyyy-MM-dd_HH-mm-ss-SSS").string(from: date)
            let uniqueSuffix: String = String(UUID().uuidString.prefix(6))
            let fileName: String = "AppGym_PreImport_\(stamp)_\(uniqueSuffix).json"

            let directory: URL = try safetyCopyDirectoryURL(override: overrideDirectory)
            let fileURL: URL = directory.appendingPathComponent(fileName)
            try data.write(to: fileURL, options: .atomic)
            writtenURL = fileURL

            try verifySafetyCopy(
                at: fileURL,
                context: context,
                expectedEntryIDs: expectedEntryIDs,
                expectedPhotoIDs: expectedPhotoIDs
            )
            pruneSafetyCopies(in: directory)
        } catch {
            if let writtenURL {
                do {
                    try FileManager.default.removeItem(at: writtenURL)
                } catch {
                    print("[Backup] No se pudo retirar la copia automática incompleta «\(writtenURL.lastPathComponent)»: \(error)")
                }
            }
            throw BackupError.safetyCopyFailed
        }
    }

    /// `true` si el contenedor registra las tablas de Evolución Física. Un
    /// store de prueba de un esquema anterior no las tiene; en ese caso no hay
    /// estado físico que conservar.
    private static func storesPhysicalProgressModel(in context: ModelContext) -> Bool {
        let name: String = String(describing: PhysicalProgressEntry.self)
        let registered: [String] = Array(context.container.schema.entitiesByName.keys)
        return registered.contains(name) || registered.contains { (candidate: String) -> Bool in
            return candidate.hasSuffix("." + name)
        }
    }

    /// Relee la copia recién escrita y comprueba que contiene exactamente el
    /// estado físico que se pretendía conservar. La decodificación, los hashes,
    /// los tamaños y las imágenes se validan con `prepareImport`, el mismo
    /// camino que usará la recuperación posterior.
    private static func verifySafetyCopy(
        at url: URL,
        context: ModelContext,
        expectedEntryIDs: Set<UUID>,
        expectedPhotoIDs: Set<UUID>
    ) throws {
        let plan: BackupImportPlan = try prepareImport(from: url, context: context)
        guard plan.report.canImport,
              let physical: PhysicalProgressBackupDTO = plan.backup.physicalProgress,
              physical.includesPhotos,
              physical.entries.count == expectedEntryIDs.count else {
            throw BackupError.safetyCopyFailed
        }

        let writtenEntryIDs: Set<UUID> = Set(physical.entries.map { (entry: PhysicalProgressEntryBackupDTO) -> UUID in
            return entry.id
        })
        let writtenPhotos: [PhysicalProgressPhotoBackupDTO] = physical.entries.flatMap {
            (entry: PhysicalProgressEntryBackupDTO) -> [PhysicalProgressPhotoBackupDTO] in
            return entry.photos
        }
        let writtenPhotoIDs: Set<UUID> = Set(writtenPhotos.map { (photo: PhysicalProgressPhotoBackupDTO) -> UUID in
            return photo.id
        })
        guard writtenEntryIDs == expectedEntryIDs,
              writtenPhotoIDs == expectedPhotoIDs,
              writtenPhotos.count == expectedPhotoIDs.count else {
            throw BackupError.safetyCopyFailed
        }
    }

    /// Copias automáticas disponibles, de la más reciente a la más antigua.
    static func availableSafetyCopies() -> [PreImportBackup] {
        let fileManager: FileManager = FileManager.default
        guard let directory: URL = try? safetyCopyDirectoryURL(override: nil),
              let contents: [URL] = try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
                options: .skipsHiddenFiles
              ) else {
            return []
        }

        let copies: [PreImportBackup] = contents
            .filter { (url: URL) -> Bool in
                return url.lastPathComponent.hasPrefix("AppGym_PreImport_")
            }
            .compactMap { (url: URL) -> PreImportBackup? in
                let values: URLResourceValues? = try? url.resourceValues(
                    forKeys: [.contentModificationDateKey, .fileSizeKey]
                )
                return PreImportBackup(
                    id: url.lastPathComponent,
                    url: url,
                    date: values?.contentModificationDate ?? Date.distantPast,
                    byteCount: values?.fileSize ?? 0
                )
            }

        return copies.sorted { (lhs: PreImportBackup, rhs: PreImportBackup) -> Bool in
            return lhs.date > rhs.date
        }
    }

    private static func safetyCopyDirectoryURL(override: URL?) throws -> URL {
        let fileManager: FileManager = FileManager.default
        if let override {
            try fileManager.createDirectory(at: override, withIntermediateDirectories: true)
            return override
        }

        guard let base: URL = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw BackupError.safetyCopyFailed
        }

        let directory: URL = base.appendingPathComponent("Backups", isDirectory: true)
        guard !fileManager.fileExists(atPath: directory.path) else {
            return directory
        }

        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw BackupError.safetyCopyFailed
        }
        return directory
    }

    /// Conserva solo las copias automáticas más recientes. El nombre incluye
    /// fecha con milisegundos y un sufijo único para no sobrescribir otra copia.
    private static func pruneSafetyCopies(in directory: URL) {
        let fileManager: FileManager = FileManager.default
        guard let contents: [URL] = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles
        ) else {
            return
        }

        let copies: [URL] = contents
            .filter { (url: URL) -> Bool in
                return url.lastPathComponent.hasPrefix("AppGym_PreImport_")
            }
            .sorted { (lhs: URL, rhs: URL) -> Bool in
                return lhs.lastPathComponent > rhs.lastPathComponent
            }

        for url in copies.dropFirst(maximumSafetyCopies) {
            try? fileManager.removeItem(at: url)
        }
    }

    // MARK: - Utilidades

    private static func makeDateFormatter(_ format: String) -> DateFormatter {
        let formatter: DateFormatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = format
        return formatter
    }

    private static func normalizedName(_ name: String) -> String {
        return name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder: JSONEncoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder: JSONDecoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
