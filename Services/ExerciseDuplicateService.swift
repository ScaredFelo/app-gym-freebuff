import Foundation
import SwiftData

// MARK: - Unificación de ejercicios duplicados

/// Detecta ejercicios que representan el mismo movimiento con distinto nombre
/// (lo habitual: uno en castellano y otro en inglés) y los unifica en un único
/// registro. Del grupo se conserva el que tiene historial de sesiones y el
/// resultado queda siempre con el nombre en castellano del catálogo.
///
/// Sólo se fusionan dos ejercicios cuando:
/// - sus nombres están en la tabla explícita del catálogo (`canonicalGroups`) y
///   apuntan al mismo nombre canónico, o
/// - sus nombres coinciden al normalizarlos (mayúsculas, acentos y espacios).
///
/// No hay traducciones automáticas ni comparaciones por palabras sueltas: un
/// nombre fuera de la tabla nunca se agrupa con otro distinto.
///
/// Antes de renombrar o eliminar nada se escribe una copia de seguridad en
/// disco con el detalle de los ejercicios afectados (series, rutinas y
/// registros de sesión) y un resumen legible de la fusión.
@MainActor
public enum ExerciseDuplicateService {

    /// Bandera de la unificación, para ejecutarla una sola vez por instalación.
    public static let mergeFlagKey: String = "didMergeDuplicateExercises_v2"
    /// Ruta de la última copia de seguridad escrita antes de unificar.
    public static let backupPathKey: String = "lastExerciseMergeBackupPath_v2"

    // MARK: Resultado de la unificación

    /// Lista muscular cuya personalización puede entrar en conflicto.
    public enum MuscleProvenanceList: String, Hashable, CaseIterable {
        case primary
        case secondary
    }

    /// Conflicto entre dos personalizaciones distintas del mismo grupo.
    ///
    /// Se devuelve sin tocar ninguno de los dos ejercicios: decidir cuál manda
    /// es una elección del usuario, no de la fusión automática.
    public struct DuplicateMergeConflict: Equatable {
        public let canonicalName: String
        public let keeperID: UUID
        public let keeperName: String
        public let duplicateIDs: [UUID]
        /// Nombres de los duplicados, en el mismo orden que `duplicateIDs`.
        /// La interfaz nunca muestra identificadores técnicos.
        public let duplicateNames: [String]
        /// Listas cuyas personalizaciones no coinciden.
        public let lists: Set<MuscleProvenanceList>

        public var isPrimaryConflict: Bool { lists.contains(.primary) }
        public var isSecondaryConflict: Bool { lists.contains(.secondary) }

        /// Texto para el usuario: qué dos ejercicios no se han fusionado y qué
        /// lista personalizada los diferencia. No decide cuál prevalece.
        public var userMessage: String {
            let duplicates: String = duplicateNames
                .map { (name: String) -> String in return "«\(name)»" }
                .joined(separator: ", ")
            let difference: String
            switch (isPrimaryConflict, isSecondaryConflict) {
            case (true, true):
                difference = "las clasificaciones principal y secundaria personalizadas son distintas"
            case (true, false):
                difference = "la clasificación principal personalizada es distinta"
            default:
                difference = "la clasificación secundaria personalizada es distinta"
            }
            return "«\(keeperName)» ↔ \(duplicates): \(difference)."
        }

        var descriptionForLog: String {
            let names: String = lists.map { (list: MuscleProvenanceList) -> String in
                return list.rawValue
            }.sorted().joined(separator: " y ")
            return "clasificación \(names) personalizada distinta entre el ejercicio conservado y \(duplicateIDs.count) duplicado(s)."
        }
    }

    /// Campo configurable de una aparición de rutina que puede representar una
    /// decisión del usuario. `sortOrder` queda fuera: es estructura, no
    /// configuración de entrenamiento.
    public enum RoutineConfigurationField: String, CaseIterable, Hashable {
        case defaultSets
        case targetReps
        case defaultWeight
        case restSeconds
        case notes
        case hasCustomRest
    }

    /// Valores configurables de una aparición, conservados para el aviso y el
    /// informe interno. Los identificadores no se muestran al usuario.
    public struct RoutineAppearanceConfiguration: Equatable {
        public let id: UUID
        public let exerciseID: UUID?
        public let exerciseName: String
        public let sortOrder: Int
        public let defaultSets: Int
        public let targetRepsMin: Int
        public let targetRepsMax: Int
        public let defaultWeight: Double
        public let restSeconds: Int
        public let notes: String
        public let hasCustomRest: Bool
    }

    /// Conflicto entre configuraciones de rutina que no se pueden fusionar sin
    /// perder una decisión del usuario.
    ///
    /// Se devuelve sin tocar ninguna aparición: la fusión del grupo se detiene
    /// y el usuario decide qué configuración conservar. El aviso usa nombres y
    /// valores; los UUID quedan para la resolución interna y el diagnóstico.
    public struct RoutineConfigurationConflict: Equatable {
        public let routineID: UUID
        public let routineName: String
        public let canonicalName: String
        public let keeperID: UUID
        public let keeperName: String
        public let target: RoutineAppearanceConfiguration
        public let removable: [RoutineAppearanceConfiguration]
        public let fields: Set<RoutineConfigurationField>

        public var duplicateIDs: [UUID] {
            return removable.compactMap { (item: RoutineAppearanceConfiguration) -> UUID? in
                return item.exerciseID
            }
        }

        public var duplicateNames: [String] {
            return removable.map { (item: RoutineAppearanceConfiguration) -> String in
                return item.exerciseName
            }
        }

        /// Texto para el usuario: rutina, ejercicio conservado, apariciones y
        /// valores que difieren. No muestra UUID técnicos.
        public var userMessage: String {
            let duplicates: String = duplicateNames
                .map { (name: String) -> String in return "«\(name)»" }
                .joined(separator: ", ")
            var details: [String] = []
            for field in RoutineConfigurationField.allCases where fields.contains(field) {
                switch field {
                case .defaultSets:
                    details.append("series objetivo \(target.defaultSets) frente a \(list(removable.map { (item: RoutineAppearanceConfiguration) -> String in return String(item.defaultSets) }))")
                case .targetReps:
                    details.append("repeticiones \(target.targetRepsMin)-\(target.targetRepsMax) frente a \(list(removable.map { (item: RoutineAppearanceConfiguration) -> String in return "\(item.targetRepsMin)-\(item.targetRepsMax)" }))")
                case .defaultWeight:
                    details.append("peso \(weight(target.defaultWeight)) kg frente a \(list(removable.map { (item: RoutineAppearanceConfiguration) -> String in return weight(item.defaultWeight) }))")
                case .restSeconds:
                    details.append("descanso \(target.restSeconds) s frente a \(list(removable.map { (item: RoutineAppearanceConfiguration) -> String in return String(item.restSeconds) }))")
                case .notes:
                    details.append("notas distintas")
                case .hasCustomRest:
                    details.append("marca de descanso personalizado distinta")
                }
            }
            return "«\(keeperName)» ↔ \(duplicates) en la rutina «\(routineName)»: las apariciones tienen \(details.joined(separator: "; "))."
        }

        private func list(_ values: [String]) -> String {
            return values.joined(separator: ", ")
        }

        private func weight(_ value: Double) -> String {
            return String(format: "%.1f", value)
        }
    }

    /// Resultado de una pasada de unificación.
    ///
    /// No es un éxito implícito: los conflictos se comunican para que una capa
    /// superior (o una futura interfaz) pueda resolverlos sin que la fusión
    /// haya elegido en silencio.
    public struct DuplicateMergeReport: Equatable {
        /// Grupos fusionados en esta pasada.
        public var mergedGroups: Int = 0
        /// Grupos que se han dejado intactos por conflicto muscular.
        public var conflicts: [DuplicateMergeConflict] = []
        /// Grupos que se han dejado intactos porque las configuraciones de sus
        /// apariciones de rutina son distintas.
        public var configurationConflicts: [RoutineConfigurationConflict] = []
        /// Motivo por el que la pasada no pudo completarse, si lo hubo.
        public var failure: String? = nil

        /// `true` si no queda nada pendiente por un conflicto o un fallo.
        public var isComplete: Bool {
            return conflicts.isEmpty && configurationConflicts.isEmpty && failure == nil
        }

        /// Aviso para la interfaz, o `nil` si no hay nada que contar (fusión
        /// completa o pasada ya realizada). Un éxito nunca genera aviso.
        public var notice: DuplicateMergeNotice? {
            return DuplicateMergeNotice(report: self)
        }
    }

    /// Aviso no bloqueante que resume lo que la unificación **no** ha podido
    /// hacer.
    ///
    /// Separa los dos motivos posibles: un fallo técnico (la operación se ha
    /// abortado sin eliminar nada) y un conflicto de clasificación muscular (el
    /// grupo se ha dejado intacto y necesita revisión manual). Nunca afirma que
    /// la fusión haya terminado cuando hay algo pendiente.
    public struct DuplicateMergeNotice: Identifiable, Equatable {
        public let id: UUID
        public let title: String
        public let message: String
        public let conflicts: [DuplicateMergeConflict]
        public let configurationConflicts: [RoutineConfigurationConflict]
        public let failure: String?

        public var hasConflicts: Bool {
            return !conflicts.isEmpty || !configurationConflicts.isEmpty
        }
        public var isFailure: Bool { failure != nil }

        init?(report: DuplicateMergeReport) {
            guard !report.conflicts.isEmpty
                || !report.configurationConflicts.isEmpty
                || report.failure != nil else { return nil }

            self.id = UUID()
            self.conflicts = report.conflicts
            self.configurationConflicts = report.configurationConflicts
            self.failure = report.failure

            var lines: [String] = []
            if report.failure != nil {
                self.title = "UNIFICACIÓN NO COMPLETADA"
                lines.append("No se ha podido completar la unificación automática de ejercicios duplicados. No se ha eliminado ningún ejercicio ni se ha perdido historial.")
            } else if !report.configurationConflicts.isEmpty {
                self.title = "CONFIGURACIÓN DE RUTINA SIN RESOLVER"
                lines.append("Hay apariciones de rutina que no se han fusionado porque sus configuraciones son diferentes. No se ha eliminado ninguna aparición ni se ha modificado su configuración.")
            } else {
                self.title = "DUPLICADOS SIN FUSIONAR"
                lines.append("Hay ejercicios duplicados que no se han fusionado porque su clasificación muscular personalizada es distinta. No se ha eliminado ningún ejercicio de esos grupos.")
            }

            if !report.conflicts.isEmpty {
                if !report.configurationConflicts.isEmpty || report.failure != nil {
                    lines.append("CLASIFICACIÓN MUSCULAR SIN RESOLVER")
                }
                for conflict in report.conflicts {
                    lines.append(conflict.userMessage)
                }
            }

            if !report.configurationConflicts.isEmpty {
                if !report.conflicts.isEmpty || report.failure != nil {
                    lines.append("CONFIGURACIÓN DE RUTINA SIN RESOLVER")
                }
                for conflict in report.configurationConflicts {
                    lines.append(conflict.userMessage)
                }
            }

            if !report.conflicts.isEmpty || !report.configurationConflicts.isEmpty {
                lines.append("Revisa los datos de los grupos implicados y vuelve a comprobar la unificación cuando quieras.")
            }

            self.message = lines.joined(separator: "\n\n")
        }
    }

    // MARK: Punto de entrada

    /// Recorre el catálogo, agrupa los ejercicios que son el mismo movimiento y
    /// fusiona cada grupo conservando series, rutinas y sesiones históricas.
    ///
    /// La clasificación de cada grupo se resuelve **por lista** antes de tocar
    /// nada. Si el ejercicio que se conserva y un duplicado tienen
    /// personalizaciones distintas, el grupo se deja intacto y el conflicto se
    /// devuelve: una unión automática recuperaría músculos que el usuario quitó
    /// a mano.
    ///
    /// - Parameters:
    ///   - container: contenedor del que se crea el contexto **propio** de la
    ///     fusión. Nunca se usa el contexto compartido de la interfaz, así que
    ///     un error solo puede descartar lo que escribe esta operación.
    ///   - defaults: dominio de preferencias; las pruebas usan uno propio para
    ///     que el estado de la bandera sea determinista.
    ///   - overrideDirectory: carpeta de la copia previa. Las pruebas usan una
    ///     temporal; en la app es la carpeta de copias de seguridad.
    ///   - dataSource: lecturas y escrituras de la fusión. Se inyecta en las
    ///     pruebas para que un fallo de consulta o de guardado sea reproducible.
    /// - Returns: informe con los grupos fusionados, los conflictos que se han
    ///   dejado sin tocar y el fallo, si la operación no pudo completarse.
    @discardableResult
    static func mergeIfNeeded(
        container: ModelContainer,
        defaults: UserDefaults = .standard,
        backupDirectory overrideDirectory: URL? = nil,
        dataSource: MergeDataSource = .live
    ) -> DuplicateMergeReport {
        var report: DuplicateMergeReport = DuplicateMergeReport()

        guard !defaults.bool(forKey: mergeFlagKey) else { return report }

        // Contexto independiente del que usa la interfaz y del de arranque:
        // cualquier descarte se limita a lo escrito por esta fusión.
        let context: ModelContext = ModelContext(container)
        context.autosaveEnabled = false

        // 1. Catálogo, antes de decidir nada. Un fallo de consulta no puede
        //    convertirse en «no hay duplicados».
        let exercises: [Exercise]
        do {
            exercises = try dataSource.fetchExercises(context)
        } catch {
            context.rollback()
            report.failure = "No se pudo leer el catálogo de ejercicios: \(error)"
            print("Unificación de ejercicios cancelada: \(report.failure ?? "")")
            return report
        }

        let plans: [MergePlan] = makePlans(from: exercises)
        guard !plans.isEmpty else {
            defaults.set(true, forKey: mergeFlagKey)
            return report
        }

        // 2. Resto de lecturas críticas, todas antes de modificar nada. La
        //    copia de seguridad y la fusión usan esta misma instantánea: no hay
        //    una segunda consulta que pueda fallar y quedar ignorada.
        let snapshot: MergeSnapshot
        do {
            snapshot = MergeSnapshot(
                exercises: exercises,
                provenance: try dataSource.fetchProvenance(context),
                routines: try dataSource.fetchRoutines(context),
                sessions: try dataSource.fetchSessions(context),
                logs: try dataSource.fetchLogs(context)
            )
        } catch {
            context.rollback()
            report.failure = "No se pudieron leer las rutinas, las sesiones, los registros históricos o la procedencia muscular: \(error)"
            print("Unificación de ejercicios cancelada: \(report.failure ?? "")")
            return report
        }

        // 3. Resolución previa de todos los grupos: clasificación muscular y
        //    configuración de las apariciones de rutina. Ningún conflicto puede
        //    descubrirse a mitad de la fusión, cuando ya se habría escrito algo.
        var mergeable: [(plan: MergePlan, resolution: ResolvedMergeClassification)] = []
        var backupPlans: [MergePlan] = []
        var routineRewrites: [UUID: [RoutineRewrite]] = [:]
        do {
            for plan in plans {
                switch resolveClassification(
                    canonicalName: plan.canonicalName,
                    keeper: plan.keeper,
                    duplicates: plan.duplicates,
                    provenance: snapshot.provenance
                ) {
                case .conflict(let conflict):
                    report.conflicts.append(conflict)
                    print("[Unificación] Conflicto sin resolver en «\(conflict.keeperName)»: \(conflict.descriptionForLog)")
                case .resolved(let resolution):
                    // El plan de destinos se construye antes del backup. Una
                    // ambigüedad de destino detiene la pasada completa.
                    let planRewrites: [UUID: [RoutineRewrite]] = try planRoutineRewrites(
                        keeper: plan.keeper,
                        duplicates: plan.duplicates,
                        routines: snapshot.routines
                    )
                    let conflicts: [RoutineConfigurationConflict] = routineConfigurationConflicts(
                        plan: plan,
                        rewrites: planRewrites.values.flatMap { (items: [RoutineRewrite]) -> [RoutineRewrite] in
                            return items
                        }
                    )
                    // El backup incluye tanto los grupos que se fusionan como
                    // los bloqueados por configuración: en ambos casos hay que
                    // poder reconstruir el estado anterior.
                    backupPlans.append(plan)
                    if conflicts.isEmpty {
                        mergeable.append((plan, resolution))
                        for (duplicateID, rewrites) in planRewrites {
                            routineRewrites[duplicateID, default: []].append(contentsOf: rewrites)
                        }
                    } else {
                        report.configurationConflicts.append(contentsOf: conflicts)
                        for conflict in conflicts {
                            let fieldNames: String = conflict.fields
                                .map { (field: RoutineConfigurationField) -> String in return field.rawValue }
                                .sorted()
                                .joined(separator: ", ")
                            print("[Unificación] Conflicto de configuración en la rutina «\(conflict.routineName)» para «\(conflict.keeperName)»: \(fieldNames)")
                        }
                    }
                }
            }
        } catch {
            context.rollback()
            report.failure = "No se pudo planificar la reasignación de las apariciones de rutina: \(error). No se ha eliminado nada."
            print("Unificación de ejercicios cancelada: \(report.failure ?? "")")
            return report
        }

        // 3.b. Instantánea global de los registros históricos. Se construye una
        //      sola vez para toda la pasada: cada `WorkoutSetLog` entra por una
        //      única vía aunque lo alcancen varias relaciones, y sus dos
        //      referencias se resuelven de forma independiente antes de escribir
        //      nada. Una referencia que no se pueda resolver detiene la pasada.
        let logSnapshot: MergeLogSnapshot
        do {
            logSnapshot = try makeLogSnapshot(
                plans: backupPlans,
                mergeablePlans: mergeable.map { (item: (plan: MergePlan, resolution: ResolvedMergeClassification)) -> MergePlan in
                    return item.plan
                },
                mergeableRewrites: routineRewrites,
                snapshot: snapshot
            )
        } catch {
            context.rollback()
            report.failure = "No se pudieron resolver las referencias de los registros históricos: \(error). No se ha eliminado nada."
            print("Unificación de ejercicios cancelada: \(report.failure ?? "")")
            return report
        }

        // 4. Copia de seguridad obligatoria y completa (JSON). Incluye también
        //    los grupos bloqueados por configuración. Si no se puede construir,
        //    validar o escribir, no se toca ningún ejercicio.
        var backupPath: String? = nil
        if !backupPlans.isEmpty {
            do {
                let url: URL = try writeBackup(
                    for: backupPlans,
                    blockedKeeperIDs: Set(report.configurationConflicts.map { (conflict: RoutineConfigurationConflict) -> UUID in
                        return conflict.keeperID
                    }),
                    snapshot: snapshot,
                    logSnapshot: logSnapshot,
                    in: overrideDirectory,
                    dataSource: dataSource
                )
                backupPath = url.path
                defaults.set(url.path, forKey: backupPathKey)
                print("Copia de seguridad de la unificación: \(url.path)")
            } catch {
                context.rollback()
                report.failure = "No se pudo construir o guardar la copia de seguridad completa de la unificación: \(error)"
                print("Unificación de ejercicios cancelada: \(report.failure ?? "")")
                return report
            }
        }

        guard !mergeable.isEmpty else {
            // Sólo hay conflictos (musculares y/o de configuración). No se
            // escribe ninguna modificación y la bandera no se marca.
            return report
        }

        // 5. Aplicación y un único guardado. Si algo falla a mitad, el
        //    `rollback()` del contexto aislado descarta la fusión entera: nunca
        //    se persiste una fusión parcial declarada fallida.
        do {
            // Reasignación planificada de las dos referencias de cada registro
            // histórico. Se aplica antes de borrar cualquier fila: si algo
            // falla, el `rollback()` deja las referencias como estaban.
            try applyLogReferences(
                logSnapshot,
                exercises: snapshot.exercises,
                dataSource: dataSource
            )
            var deletedRoutineExerciseIDs: Set<UUID> = []
            for item in mergeable {
                let deleted: [UUID] = try apply(
                    item.plan,
                    resolution: item.resolution,
                    provenance: snapshot.provenance,
                    routineRewrites: routineRewrites,
                    sessions: snapshot.sessions,
                    logs: logSnapshot.logs,
                    context: context,
                    dataSource: dataSource
                )
                deletedRoutineExerciseIDs.formUnion(deleted)
                report.mergedGroups += 1
            }
            // Ningún registro histórico puede quedar apuntando a una aparición
            // que esta operación ha eliminado. Se comprueba antes del guardado:
            // un fallo aquí descarta la fusión completa.
            try verifyNoDanglingRoutineExerciseReferences(
                logs: logSnapshot.logs,
                deleted: deletedRoutineExerciseIDs
            )
            try dataSource.save(context)
            // Con conflictos pendientes la bandera no se marca: la pasada se
            // repite en el próximo arranque (sin escribir nada si siguen) para
            // poder resolverlos sin haber perdido datos.
            if report.conflicts.isEmpty && report.configurationConflicts.isEmpty {
                defaults.set(true, forKey: mergeFlagKey)
            }
        } catch {
            context.rollback()
            report.mergedGroups = 0
            report.failure = "No se pudieron unificar los ejercicios: \(error). No se ha eliminado nada."
            print("Error unificando ejercicios duplicados (la copia de seguridad está en \(backupPath ?? "no escrita")): \(error)")
        }

        return report
    }

    // MARK: Preparación de la fusión

    /// Datos leídos una sola vez antes de tocar nada.
    ///
    /// La copia de seguridad y la fusión usan exactamente esta instantánea. Una
    /// consulta fallida aborta la operación: una lista vacía solo es válida si
    /// la lectura terminó correctamente.
    struct MergeSnapshot {
        let exercises: [Exercise]
        let provenance: [UUID: MuscleClassificationProvenance]
        let routines: [Routine]
        let sessions: [WorkoutSession]
        /// Registros históricos completos. Se leen una sola vez y son la
        /// fuente de la reasignación de `routineExerciseID` y del backup.
        let logs: [WorkoutSetLog]
    }

    /// Acceso a datos de la fusión.
    ///
    /// Las pruebas sustituyen una operación por otra que lanza para comprobar
    /// que un fallo de lectura o de guardado aborta sin borrar nada.
    struct MergeDataSource {
        var fetchExercises: (ModelContext) throws -> [Exercise] = { (context: ModelContext) in
            return try context.fetch(FetchDescriptor<Exercise>())
        }
        var fetchProvenance: (ModelContext) throws -> [UUID: MuscleClassificationProvenance] = { (context: ModelContext) in
            return try MuscleProvenanceStore.flagsByExerciseID(in: context)
        }
        var fetchRoutines: (ModelContext) throws -> [Routine] = { (context: ModelContext) in
            return try context.fetch(FetchDescriptor<Routine>())
        }
        var fetchSessions: (ModelContext) throws -> [WorkoutSession] = { (context: ModelContext) in
            return try context.fetch(FetchDescriptor<WorkoutSession>())
        }
        /// Todos los `WorkoutSetLog`, no solo los de los ejercicios afectados:
        /// una referencia huérfana puede estar en un registro cuya relación de
        /// ejercicio no coincide con la aparición de rutina.
        var fetchLogs: (ModelContext) throws -> [WorkoutSetLog] = { (context: ModelContext) in
            return try context.fetch(FetchDescriptor<WorkoutSetLog>())
        }
        var writeProvenance: (ModelContext, UUID, MuscleClassificationProvenance) throws -> Void = { (context: ModelContext, exerciseID: UUID, flags: MuscleClassificationProvenance) in
            try MuscleProvenanceStore.setFlags(flags, for: exerciseID, in: context)
        }
        /// Reasigna la referencia histórica de un registro a la aparición de
        /// rutina que sobrevive. Se inyecta para simular un fallo de
        /// reasignación antes de borrar nada.
        var reassignRoutineExercise: (WorkoutSetLog, UUID) throws -> Void = { (log: WorkoutSetLog, routineExerciseID: UUID) in
            log.routineExerciseID = routineExerciseID
        }
        var save: (ModelContext) throws -> Void = { (context: ModelContext) in
            try context.save()
        }
        /// Construye el JSON completo del backup (codificación incluida). Se
        /// inyecta para simular un fallo de construcción del backup.
        var encodeBackup: (Backup) throws -> Data = { (backup: Backup) in
            return try ExerciseDuplicateService.encode(backup)
        }
        /// Escritura del JSON obligatorio. Se inyecta para simular un disco
        /// lleno o un directorio no escribible.
        var writeBackupFile: (Data, URL) throws -> Void = { (data: Data, url: URL) in
            try data.write(to: url, options: .atomic)
        }

        static let live = MergeDataSource()
    }

    // MARK: Instantánea global de registros históricos

    /// Instantánea **global** de los `WorkoutSetLog` alcanzados por la pasada.
    ///
    /// Un mismo registro puede recuperarse por tres vías distintas
    /// (`exercise.logs`, `WorkoutSetLog.exercise` y
    /// `WorkoutSetLog.routineExerciseID`). Se deduplica una sola vez para toda
    /// la operación, por su UUID real: la deduplicación local de cada ejercicio
    /// no podía evitar que un registro con referencias cruzadas entrara en el
    /// backup del conservado y en el del duplicado.
    ///
    /// Cada entrada conserva, además, el destino planificado de sus **dos**
    /// referencias. Son identidades distintas y se resuelven por separado; la
    /// ubicación elegida en el backup no modifica ninguna de las dos.
    struct MergeLogSnapshot {
        struct Entry {
            let log: WorkoutSetLog
            /// Ejercicio del grupo al que pertenece el registro cuando sus dos
            /// referencias son coherentes. `nil` = sección compartida.
            let ownerID: UUID?
            /// Destino de la relación `exercise`. Puede coincidir con el actual.
            let exerciseDestinationID: UUID?
            /// Destino de `routineExerciseID`. Puede coincidir con el actual.
            let routineExerciseDestinationID: UUID?
        }

        let entries: [Entry]

        var logs: [WorkoutSetLog] {
            return entries.map { (entry: Entry) -> WorkoutSetLog in return entry.log }
        }

    }

    /// Errores de la instantánea global que impiden continuar sin elegir en
    /// silencio qué referencia histórica se conserva.
    enum MergeLogError: Error, CustomStringConvertible {
        case incompatibleRepresentations(logID: UUID)
        case unresolvedRoutineExerciseReference(logID: UUID, routineExerciseID: UUID)
        case invalidRoutineDestination(logID: UUID, routineExerciseID: UUID)
        case unknownExerciseDestination(logID: UUID, exerciseID: UUID)
        case unattributableLog(logID: UUID)

        var description: String {
            switch self {
            case .incompatibleRepresentations(let logID):
                return "El registro histórico \(logID.uuidString) aparece con representaciones incompatibles: no se puede elegir una arbitrariamente."
            case .unresolvedRoutineExerciseReference(let logID, let routineExerciseID):
                return "El registro histórico \(logID.uuidString) apunta a la aparición inexistente \(routineExerciseID.uuidString)."
            case .invalidRoutineDestination(let logID, let routineExerciseID):
                return "El registro histórico \(logID.uuidString) no tiene un destino válido para su aparición \(routineExerciseID.uuidString)."
            case .unknownExerciseDestination(let logID, let exerciseID):
                return "El registro histórico \(logID.uuidString) no tiene un ejercicio de destino válido (\(exerciseID.uuidString))."
            case .unattributableLog(let logID):
                return "El registro histórico \(logID.uuidString) no tiene ejercicio ni aparición de rutina que permitan resolverlo."
            }
        }
    }

    /// Valores observables de un registro, para comprobar que dos objetos con el
    /// mismo UUID representan realmente el mismo registro persistido.
    private struct LogFingerprint: Equatable {
        let exerciseID: UUID?
        let routineExerciseID: UUID?
        let date: Date
        let workoutStartDate: Date?
        let weight: Double
        let reps: Int
        let targetRepsMin: Int
        let targetRepsMax: Int
        let isCompleted: Bool
        let setNumber: Int?
        let sessionID: UUID?
    }

    private static func logFingerprint(_ log: WorkoutSetLog) -> LogFingerprint {
        return LogFingerprint(
            exerciseID: log.exercise?.id,
            routineExerciseID: log.routineExerciseID,
            date: log.date,
            workoutStartDate: log.workoutStartDate,
            weight: log.weight,
            reps: log.reps,
            targetRepsMin: log.targetRepsMin,
            targetRepsMax: log.targetRepsMax,
            isCompleted: log.isCompleted,
            setNumber: log.setNumber,
            sessionID: log.session?.id
        )
    }

    /// Construye la instantánea única de registros de la pasada y planifica sus
    /// dos referencias sin mutar nada.
    ///
    /// - Parameters:
    ///   - plans: todos los grupos cuya copia de seguridad se va a escribir,
    ///     incluidos los bloqueados por configuración.
    ///   - mergeablePlans: subconjunto que se va a fusionar de verdad. Solo sus
    ///     destinos pueden cambiar; un grupo bloqueado conserva sus referencias.
    ///   - mergeableRewrites: plan de apariciones ya validado de los grupos que
    ///     se fusionan.
    /// - Throws: `MergeLogError` si dos objetos con el mismo UUID no coinciden,
    ///   si una referencia que hay que reasignar no existe o si un registro
    ///   afectado no se puede resolver. En ese caso no se ha modificado nada.
    private static func makeLogSnapshot(
        plans: [MergePlan],
        mergeablePlans: [MergePlan],
        mergeableRewrites: [UUID: [RoutineRewrite]],
        snapshot: MergeSnapshot
    ) throws -> MergeLogSnapshot {
        let groupExerciseIDs: Set<UUID> = Set(plans.flatMap { (plan: MergePlan) -> [UUID] in
            return [plan.keeper.id] + plan.duplicates.map { (exercise: Exercise) -> UUID in return exercise.id }
        })
        let mergeableExerciseIDs: Set<UUID> = Set(mergeablePlans.flatMap { (plan: MergePlan) -> [UUID] in
            return [plan.keeper.id] + plan.duplicates.map { (exercise: Exercise) -> UUID in return exercise.id }
        })

        var duplicateDestinations: [UUID: UUID] = [:]
        for plan in mergeablePlans {
            for duplicate in plan.duplicates {
                duplicateDestinations[duplicate.id] = plan.keeper.id
            }
        }

        var knownAppearanceIDs: Set<UUID> = []
        var appearanceExercise: [UUID: UUID] = [:]
        var appearanceRoutine: [UUID: UUID] = [:]
        for routine in snapshot.routines {
            for item in routine.exercises {
                knownAppearanceIDs.insert(item.id)
                appearanceRoutine[item.id] = routine.id
                if let exerciseID: UUID = item.exercise?.id {
                    appearanceExercise[item.id] = exerciseID
                }
            }
        }

        // Apariciones que pertenecen a un ejercicio del ámbito de la pasada.
        var groupAppearanceIDs: Set<UUID> = []
        for (appearanceID, exerciseID) in appearanceExercise where groupExerciseIDs.contains(exerciseID) {
            groupAppearanceIDs.insert(appearanceID)
        }

        var removalDestinations: [UUID: UUID] = [:]
        for (_, rewrites) in mergeableRewrites {
            for rewrite in rewrites {
                for item in rewrite.removable {
                    removalDestinations[item.id] = rewrite.target.id
                }
            }
        }

        // Recuperación en lote: relaciones de cada ejercicio, relación directa
        // del registro y referencia a una aparición del ámbito. Una consulta
        // fallida ya ha abortado antes de llegar aquí.
        var candidates: [(log: WorkoutSetLog, containerID: UUID?)] = []
        for plan in plans {
            for exercise in [plan.keeper] + plan.duplicates {
                for log in exercise.logs {
                    candidates.append((log, exercise.id))
                }
            }
        }
        for log in snapshot.logs {
            if let exerciseID: UUID = log.exercise?.id, groupExerciseIDs.contains(exerciseID) {
                candidates.append((log, exerciseID))
            }
        }
        for log in snapshot.logs {
            if let reference: UUID = log.routineExerciseID, groupAppearanceIDs.contains(reference) {
                candidates.append((log, nil))
            }
        }

        // Deduplicación global por el UUID real del registro, no por grupo.
        var uniqueLogs: [WorkoutSetLog] = []
        var uniqueByID: [UUID: WorkoutSetLog] = [:]
        var containerByID: [UUID: UUID] = [:]
        for candidate in candidates {
            if let existing: WorkoutSetLog = uniqueByID[candidate.log.id] {
                if existing !== candidate.log {
                    // Dos objetos distintos con el mismo UUID solo se aceptan si
                    // representan exactamente el mismo registro persistido.
                    guard logFingerprint(existing) == logFingerprint(candidate.log) else {
                        throw MergeLogError.incompatibleRepresentations(logID: candidate.log.id)
                    }
                }
                if let containerID: UUID = candidate.containerID, containerByID[candidate.log.id] == nil {
                    containerByID[candidate.log.id] = containerID
                }
                continue
            }
            uniqueByID[candidate.log.id] = candidate.log
            uniqueLogs.append(candidate.log)
            if let containerID: UUID = candidate.containerID {
                containerByID[candidate.log.id] = containerID
            }
        }

        var entries: [MergeLogSnapshot.Entry] = []
        for log in uniqueLogs {
            let exerciseID: UUID? = log.exercise?.id
            let routineReference: UUID? = log.routineExerciseID
            let containerID: UUID? = containerByID[log.id]
            // Solo se exigen destinos cuando el grupo del que depende el
            // registro se va a modificar de verdad; un grupo bloqueado no toca
            // sus referencias y la copia conserva el valor original.
            let dependsOnMerge: Bool = (exerciseID.map { mergeableExerciseIDs.contains($0) } ?? false)
                || (containerID.map { mergeableExerciseIDs.contains($0) } ?? false)

            var routineOwnerID: UUID? = nil
            var routineDestination: UUID? = routineReference
            if let reference: UUID = routineReference {
                if knownAppearanceIDs.contains(reference) {
                    routineOwnerID = appearanceExercise[reference]
                    if let target: UUID = removalDestinations[reference] {
                        guard knownAppearanceIDs.contains(target),
                              appearanceRoutine[target] == appearanceRoutine[reference] else {
                            throw MergeLogError.invalidRoutineDestination(
                                logID: log.id,
                                routineExerciseID: reference
                            )
                        }
                        routineDestination = target
                    }
                } else if dependsOnMerge {
                    throw MergeLogError.unresolvedRoutineExerciseReference(
                        logID: log.id,
                        routineExerciseID: reference
                    )
                }
            }

            if exerciseID == nil && routineReference == nil && dependsOnMerge {
                throw MergeLogError.unattributableLog(logID: log.id)
            }

            var exerciseDestination: UUID? = exerciseID
            if let exerciseID: UUID, let keeperID: UUID = duplicateDestinations[exerciseID] {
                exerciseDestination = keeperID
            }

            // La atribución del backup exige que las dos referencias sean
            // coherentes. Una referencia ausente o cruzada no se convierte en
            // una asignación arbitraria: el registro va a la sección global.
            let ownerID: UUID?
            if let exerciseID: UUID,
               groupExerciseIDs.contains(exerciseID),
               routineReference == nil || routineOwnerID == exerciseID {
                ownerID = exerciseID
            } else {
                ownerID = nil
            }

            entries.append(MergeLogSnapshot.Entry(
                log: log,
                ownerID: ownerID,
                exerciseDestinationID: exerciseDestination,
                routineExerciseDestinationID: routineDestination
            ))
        }

        return MergeLogSnapshot(entries: entries)
    }

    /// Aplica el plan de referencias ya validado: la relación `exercise` y el
    /// identificador de aparición se actualizan de forma independiente y solo
    /// cuando su destino es distinto del actual.
    private static func applyLogReferences(
        _ logSnapshot: MergeLogSnapshot,
        exercises: [Exercise],
        dataSource: MergeDataSource
    ) throws {
        var exercisesByID: [UUID: Exercise] = [:]
        for exercise in exercises {
            exercisesByID[exercise.id] = exercise
        }

        for entry in logSnapshot.entries {
            let log: WorkoutSetLog = entry.log
            if let destinationID: UUID = entry.exerciseDestinationID,
               log.exercise?.id != destinationID {
                guard let destination: Exercise = exercisesByID[destinationID] else {
                    throw MergeLogError.unknownExerciseDestination(
                        logID: log.id,
                        exerciseID: destinationID
                    )
                }
                log.exercise = destination
            }
            if let destinationID: UUID = entry.routineExerciseDestinationID,
               log.routineExerciseID != destinationID {
                try dataSource.reassignRoutineExercise(log, destinationID)
            }
        }
    }

    // MARK: Planes de fusión

    private struct MergePlan {
        let canonicalName: String
        let keeper: Exercise
        let targetName: String
        let duplicates: [Exercise]
    }

    /// Agrupa por clave canónica y devuelve sólo los grupos que cambian algo:
    /// fusiones reales o renombrados a la forma canónica del catálogo.
    private static func makePlans(from exercises: [Exercise]) -> [MergePlan] {
        let groups: [String: [Exercise]] = Dictionary(grouping: exercises) { (exercise: Exercise) -> String in
            return canonicalKey(for: exercise.name)
        }

        var plans: [MergePlan] = []
        for key in groups.keys.sorted() {
            guard let group: [Exercise] = groups[key],
                  let keeper: Exercise = bestCandidate(in: group) else { continue }

            let targetName: String = displayName(for: keeper.name)
            let duplicates: [Exercise] = group.filter { (exercise: Exercise) -> Bool in
                return exercise !== keeper
            }

            guard !duplicates.isEmpty || keeper.name != targetName else { continue }

            plans.append(MergePlan(
                canonicalName: key,
                keeper: keeper,
                targetName: targetName,
                duplicates: duplicates
            ))
        }

        return plans
    }

    /// - Throws: `MuscleProvenanceError` si falla alguna escritura de las
    ///   marcas, `RoutineExerciseMergeError` si una rutina no tiene un destino
    ///   inequívoco, o el error del `dataSource`. El llamador descarta la
    ///   fusión completa con `rollback()` del contexto aislado.
    /// - Returns: los identificadores de las apariciones de rutina eliminadas,
    ///   para comprobar que ningún registro histórico sigue apuntando a ellas.
    private static func apply(
        _ plan: MergePlan,
        resolution: ResolvedMergeClassification,
        provenance: [UUID: MuscleClassificationProvenance],
        routineRewrites: [UUID: [RoutineRewrite]],
        sessions: [WorkoutSession],
        logs: [WorkoutSetLog],
        context: ModelContext,
        dataSource: MergeDataSource
    ) throws -> [UUID] {
        let keeper: Exercise = plan.keeper
        let keeperFlags: MuscleClassificationProvenance = provenance[keeper.id] ?? .none

        // El nombre en castellano se aplica antes de absorber el resto para que
        // los registros históricos de sesión se reescriban ya con ese nombre.
        if keeper.name != plan.targetName {
            keeper.name = plan.targetName
            ExerciseKnowledgeService.fillMissingKnowledge(for: keeper, provenance: keeperFlags)
        }

        // Clasificación resuelta **por lista**: una lista vacía personalizada se
        // escribe tal cual (el setter la guarda vacía) y nunca se rellena con la
        // del otro ejercicio. Si ninguna lista está personalizada no se toca
        // nada y sigue mandando la inferencia del catálogo.
        if let primary: [MuscleGroup] = resolution.primaryMuscles,
           primary != keeper.primaryMuscles {
            keeper.primaryMuscles = primary
        }
        if let secondary: [MuscleGroup] = resolution.secondaryMuscles,
           secondary != keeper.secondaryMuscles {
            keeper.secondaryMuscles = secondary
        }

        var deletedRoutineExerciseIDs: [UUID] = []
        for duplicate in plan.duplicates {
            // El borrado del duplicado es la última operación de su absorción.
            let deleted: [UUID] = try absorb(
                duplicate,
                into: keeper,
                rewrites: routineRewrites[duplicate.id] ?? [],
                sessions: sessions,
                logs: logs,
                context: context
            )
            deletedRoutineExerciseIDs.append(contentsOf: deleted)
        }

        // La marca final acompaña exactamente a la clasificación escrita.
        try dataSource.writeProvenance(context, keeper.id, resolution.provenance)
        for duplicate in plan.duplicates where duplicate.id != keeper.id {
            try dataSource.writeProvenance(context, duplicate.id, .none)
        }

        return deletedRoutineExerciseIDs
    }

    // MARK: Resolución de la clasificación

    private struct ListCandidate {
        let isCustom: Bool
        let values: [MuscleGroup]
    }

    /// Clasificación combinada de un grupo de ejercicios duplicados.
    struct ResolvedMergeClassification: Equatable {
        /// Lista que debe escribirse en el ejercicio conservado. `nil` deja la
        /// que ya tiene: solo ocurre cuando ninguna lista está personalizada y
        /// manda la inferencia del catálogo.
        let primaryMuscles: [MuscleGroup]?
        let secondaryMuscles: [MuscleGroup]?
        let provenance: MuscleClassificationProvenance
    }

    enum MergeResolution: Equatable {
        case resolved(ResolvedMergeClassification)
        case conflict(DuplicateMergeConflict)
    }

    /// Decide, por lista y de forma independiente, qué clasificación sobrevive.
    ///
    /// - Sin ninguna lista personalizada: no se escribe clasificación y no se
    ///   marca nada (la inferencia del catálogo sigue mandando).
    /// - Una sola personalización, en el conservado o en un duplicado: manda
    ///   esa lista, incluida una lista vacía, y su marca se transfiere.
    /// - Varias personalizaciones con el mismo contenido: se conserva y se
    ///   mantiene la marca.
    /// - Varias personalizaciones con contenidos distintos: conflicto. Las
    ///   listas **no** se unen, porque una unión recuperaría músculos que el
    ///   usuario había eliminado.
    ///
    /// Primaria y secundaria se evalúan por separado: una personalización de la
    /// primaria nunca marca la secundaria, ni al contrario.
    static func resolveClassification(
        canonicalName: String,
        keeper: Exercise,
        duplicates: [Exercise],
        provenance: [UUID: MuscleClassificationProvenance]
    ) -> MergeResolution {
        let group: [Exercise] = [keeper] + duplicates

        let primary: ListResolution = resolveList(
            candidates: group.map { (exercise: Exercise) -> ListCandidate in
                return ListCandidate(
                    isCustom: provenance[exercise.id]?.hasCustomPrimary ?? false,
                    values: exercise.primaryMuscles
                )
            }
        )
        let secondary: ListResolution = resolveList(
            candidates: group.map { (exercise: Exercise) -> ListCandidate in
                return ListCandidate(
                    isCustom: provenance[exercise.id]?.hasCustomSecondary ?? false,
                    values: exercise.secondaryMuscles
                )
            }
        )

        var conflictingLists: Set<MuscleProvenanceList> = []
        if primary.hasConflict { conflictingLists.insert(.primary) }
        if secondary.hasConflict { conflictingLists.insert(.secondary) }

        if !conflictingLists.isEmpty {
            return .conflict(
                DuplicateMergeConflict(
                    canonicalName: canonicalName,
                    keeperID: keeper.id,
                    keeperName: keeper.name,
                    duplicateIDs: duplicates.map { (exercise: Exercise) -> UUID in
                        return exercise.id
                    },
                    duplicateNames: duplicates.map { (exercise: Exercise) -> String in
                        return exercise.name
                    },
                    lists: conflictingLists
                )
            )
        }

        return .resolved(
            ResolvedMergeClassification(
                primaryMuscles: primary.values,
                secondaryMuscles: secondary.values,
                provenance: MuscleClassificationProvenance(
                    hasCustomPrimary: primary.isCustom,
                    hasCustomSecondary: secondary.isCustom
                )
            )
        )
    }

    private struct ListResolution {
        /// `nil` cuando ninguna lista está personalizada o cuando hay conflicto.
        let values: [MuscleGroup]?
        let isCustom: Bool
        let hasConflict: Bool
    }

    /// Resultado de una sola lista: manda la única personalización que haya, o
    /// la personalización repetida. Dos contenidos distintos son un conflicto.
    private static func resolveList(candidates: [ListCandidate]) -> ListResolution {
        let customized: [ListCandidate] = candidates.filter { (candidate: ListCandidate) -> Bool in
            return candidate.isCustom
        }
        guard let reference: ListCandidate = customized.first else {
            return ListResolution(values: nil, isCustom: false, hasConflict: false)
        }

        let hasConflict: Bool = customized.contains { (candidate: ListCandidate) -> Bool in
            return candidate.values != reference.values
        }
        guard !hasConflict else {
            return ListResolution(values: nil, isCustom: false, hasConflict: true)
        }

        return ListResolution(values: reference.values, isCustom: true, hasConflict: false)
    }

    /// Gana el que más series registradas tiene; en empate, el que ya está con
    /// el nombre canónico y, si no, el primero por orden alfabético.
    private static func bestCandidate(in group: [Exercise]) -> Exercise? {
        return group.max { (lhs: Exercise, rhs: Exercise) -> Bool in
            let lhsScore: Int = score(for: lhs)
            let rhsScore: Int = score(for: rhs)
            if lhsScore != rhsScore {
                return lhsScore < rhsScore
            }
            return lhs.name > rhs.name
        }
    }

    private static func score(for exercise: Exercise) -> Int {
        let history: Int = exercise.logs.count
        let isCanonicalName: Bool = normalize(displayName(for: exercise.name)) == normalize(exercise.name)
        return history * 100 + (isCanonicalName ? 1 : 0)
    }

    /// Traslada historial, rutinas, notas y configuración del duplicado al
    /// ejercicio que se conserva y, **al final**, lo elimina.
    ///
    /// - Parameters:
    ///   - routines: rutinas ya leídas en la preparación; no se consulta de
    ///     nuevo, así que no puede fallar una lectura a mitad de la absorción.
    ///   - sessions: sesiones ya leídas en la preparación, por el mismo motivo.
    private static func absorb(
        _ duplicate: Exercise,
        into keeper: Exercise,
        rewrites: [RoutineRewrite],
        sessions: [WorkoutSession],
        logs: [WorkoutSetLog],
        context: ModelContext
    ) throws -> [UUID] {
        // 1. Series: la relación inversa las reasigna al ejercicio conservado.
        //    El plan global ya ha cambiado las que estaban planificadas; este
        //    recorrido es la red de seguridad para que el borrado en cascada
        //    del ejercicio duplicado no pueda arrastrar ningún registro.
        for log in duplicate.logs {
            log.exercise = keeper
        }
        duplicate.logs = []

        // 2. Rutinas y registros codificados de sesión, con los datos ya
        //    leídos en la preparación.
        let deletedRoutineExerciseIDs: [UUID] = try mergeRoutines(
            rewrites: rewrites,
            keeper: keeper,
            logs: logs,
            context: context
        )
        remapSessionRecords(from: duplicate, to: keeper, sessions: sessions)

        if keeper.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            keeper.notes = duplicate.notes
        }

        if duplicate.hasCustomRequiresStraps && !keeper.hasCustomRequiresStraps {
            keeper.hasCustomRequiresStraps = true
            keeper.requiresStraps = duplicate.requiresStraps
        }

        // 3. La fila de procedencia del duplicado la resuelve `apply`: se escribe
        //    la marca combinada en el que se conserva y se elimina la del otro.
        //    El borrado es lo último: si algo anterior fallara, el contexto
        //    aislado se descarta y el duplicado sigue con todo su historial.
        context.delete(duplicate)
        return deletedRoutineExerciseIDs
    }

    /// Errores que impiden completar una fusión sin elegir en silencio qué
    /// aparición de una rutina se conserva.
    enum RoutineExerciseMergeError: Error, CustomStringConvertible {
        /// La rutina ya tiene más de una aparición del ejercicio conservado.
        case ambiguousKeeper(routineName: String, count: Int)
        /// Varias apariciones duplicadas comparten el orden mínimo y no hay
        /// una regla inequívoca para elegir la que sobrevive.
        case ambiguousDuplicateSurvivor(routineName: String, sortOrder: Int, count: Int)
        /// Algún registro histórico seguiría apuntando a una aparición
        /// eliminada.
        case danglingReference(routineExerciseID: UUID, remaining: Int)

        var description: String {
            switch self {
            case .ambiguousKeeper(let routineName, let count):
                return "La rutina «\(routineName)» tiene \(count) apariciones del ejercicio conservado: no se puede elegir un único destino."
            case .ambiguousDuplicateSurvivor(let routineName, let sortOrder, let count):
                return "La rutina «\(routineName)» tiene \(count) apariciones duplicadas con orden \(sortOrder): no se puede elegir cuál conservar."
            case .danglingReference(let routineExerciseID, let remaining):
                return "\(remaining) registro(s) histórico(s) siguen apuntando a la aparición eliminada \(routineExerciseID.uuidString)."
            }
        }
    }

    /// Una rutina concreta y las apariciones que hay que reasignar en ella.
    ///
    /// Reglas, por rutina y para **todos** los duplicados del mismo grupo:
    /// - si ya existe **una** aparición del conservado, es el destino y las
    ///   apariciones duplicadas se eliminan después de reasignar sus registros;
    /// - si solo existen apariciones duplicadas, la de menor `sortOrder` de la
    ///   rutina conserva su `RoutineExercise.id` y pasa a apuntar al
    ///   conservado; las demás reasignan sus registros a ella y se eliminan;
    /// - si hay más de una aparición del conservado, o varias duplicadas
    ///   comparten el orden mínimo, no hay un destino inequívoco y la fusión
    ///   se detiene sin borrar nada.
    ///
    /// Planificar los duplicados juntos evita que una rutina acabe con dos
    /// apariciones del conservado cuando contiene duplicados distintos del
    /// mismo grupo.
    ///
    /// Nunca se crea un `RoutineExercise`: la identidad de la aparición que
    /// sobrevive es la que ya existía, así que los registros históricos que la
    /// usaban siguen siendo válidos.
    private struct RoutineRewrite {
        let routine: Routine
        let target: RoutineExercise
        let removable: [RoutineExercise]
    }

    /// Construye, sin mutar nada, el plan de apariciones de una fusión.
    ///
    /// Es la única implementación de las reglas de destino: la validación
    /// previa al backup y la aplicación usan el mismo resultado, así que no
    /// pueden discrepar.
    private static func planRoutineRewrites(
        keeper: Exercise,
        duplicates: [Exercise],
        routines: [Routine]
    ) throws -> [UUID: [RoutineRewrite]] {
        let duplicateIDs: Set<UUID> = Set(duplicates.map { (exercise: Exercise) -> UUID in
            return exercise.id
        })
        var result: [UUID: [RoutineRewrite]] = [:]

        for routine in routines {
            let keeperLinks: [RoutineExercise] = routine.exercises.filter { (item: RoutineExercise) -> Bool in
                return item.exercise?.id == keeper.id
            }

            // Todas las apariciones de cualquier duplicado del grupo, sin
            // repetir una misma fila si los datos vinieran corruptos.
            var seenLinkIDs: Set<UUID> = []
            let duplicateLinks: [(duplicateID: UUID, link: RoutineExercise)] = routine.exercises
                .filter { (item: RoutineExercise) -> Bool in
                    guard let exerciseID: UUID = item.exercise?.id else { return false }
                    return duplicateIDs.contains(exerciseID)
                }
                .filter { (item: RoutineExercise) -> Bool in
                    return seenLinkIDs.insert(item.id).inserted
                }
                .compactMap { (item: RoutineExercise) -> (duplicateID: UUID, link: RoutineExercise)? in
                    guard let exerciseID: UUID = item.exercise?.id else { return nil }
                    return (exerciseID, item)
                }
                .sorted { (lhs: (duplicateID: UUID, link: RoutineExercise), rhs: (duplicateID: UUID, link: RoutineExercise)) -> Bool in
                    if lhs.link.sortOrder != rhs.link.sortOrder {
                        return lhs.link.sortOrder < rhs.link.sortOrder
                    }
                    return lhs.link.id.uuidString < rhs.link.id.uuidString
                }

            guard !duplicateLinks.isEmpty else { continue }

            let target: RoutineExercise
            if keeperLinks.count > 1 {
                throw RoutineExerciseMergeError.ambiguousKeeper(
                    routineName: routine.name,
                    count: keeperLinks.count
                )
            } else if let existing: RoutineExercise = keeperLinks.first {
                // Caso A: el destino ya existe; las duplicadas solo aportan sus
                // registros y su configuración se descarta con la fila.
                target = existing
            } else {
                // Caso B/C: no hay aparición del conservado. La primera
                // duplicada de la rutina conserva su identidad y cambiará de
                // ejercicio; el resto se reasigna a ella.
                guard let survivor: (duplicateID: UUID, link: RoutineExercise) = duplicateLinks.first else { continue }
                if duplicateLinks.count > 1,
                   duplicateLinks[1].link.sortOrder == survivor.link.sortOrder {
                    throw RoutineExerciseMergeError.ambiguousDuplicateSurvivor(
                        routineName: routine.name,
                        sortOrder: survivor.link.sortOrder,
                        count: duplicateLinks.filter { (item: (duplicateID: UUID, link: RoutineExercise)) -> Bool in
                            return item.link.sortOrder == survivor.link.sortOrder
                        }.count
                    )
                }
                target = survivor.link
            }

            for duplicate in duplicates {
                let links: [RoutineExercise] = duplicateLinks
                    .filter { (item: (duplicateID: UUID, link: RoutineExercise)) -> Bool in
                        return item.duplicateID == duplicate.id
                    }
                    .map { (item: (duplicateID: UUID, link: RoutineExercise)) -> RoutineExercise in
                        return item.link
                    }
                let removable: [RoutineExercise] = links.filter { (item: RoutineExercise) -> Bool in
                    return item.id != target.id
                }
                // El dueño del destino también necesita una entrada aunque no
                // tenga filas que borrar: es quien cambia su relación al
                // ejercicio conservado.
                let ownsTarget: Bool = target.exercise?.id == duplicate.id
                guard ownsTarget || !removable.isEmpty else { continue }
                result[duplicate.id, default: []].append(RoutineRewrite(
                    routine: routine,
                    target: target,
                    removable: removable
                ))
            }
        }

        return result
    }

    /// Diferencias de configuración que pueden representar decisiones del
    /// usuario. `sortOrder` se excluye a propósito: es la posición estructural
    /// de la aparición y se resuelve con las reglas de destino existentes.
    private static func configurationDifferences(
        target: RoutineExercise,
        other: RoutineExercise
    ) -> Set<RoutineConfigurationField> {
        var fields: Set<RoutineConfigurationField> = []
        if target.defaultSets != other.defaultSets {
            fields.insert(.defaultSets)
        }
        if target.targetRepsMin != other.targetRepsMin
            || target.targetRepsMax != other.targetRepsMax {
            fields.insert(.targetReps)
        }
        if target.defaultWeight != other.defaultWeight {
            fields.insert(.defaultWeight)
        }
        if target.restSeconds != other.restSeconds {
            fields.insert(.restSeconds)
        }
        if target.notes != other.notes {
            fields.insert(.notes)
        }
        if target.hasCustomRest != other.hasCustomRest {
            fields.insert(.hasCustomRest)
        }
        return fields
    }

    private static func configurationSnapshot(of item: RoutineExercise) -> RoutineAppearanceConfiguration {
        return RoutineAppearanceConfiguration(
            id: item.id,
            exerciseID: item.exercise?.id,
            exerciseName: item.exercise?.name ?? "Ejercicio sin nombre",
            sortOrder: item.sortOrder,
            defaultSets: item.defaultSets,
            targetRepsMin: item.targetRepsMin,
            targetRepsMax: item.targetRepsMax,
            defaultWeight: item.defaultWeight,
            restSeconds: item.restSeconds,
            notes: item.notes,
            hasCustomRest: item.hasCustomRest
        )
    }

    /// Detecta configuraciones incompatibles en las apariciones que el plan
    /// eliminaría. No muta nada: un conflicto bloquea el grupo completo y deja
    /// intactas todas las apariciones.
    ///
    /// No se presupone que un valor igual a un default sea una elección manual:
    /// sin una marca de procedencia por campo, cualquier diferencia observable
    /// se trata como potencial decisión del usuario. El comportamiento
    /// conservador es detener la fusión y pedir revisión.
    private static func routineConfigurationConflicts(
        plan: MergePlan,
        rewrites: [RoutineRewrite]
    ) -> [RoutineConfigurationConflict] {
        var routineOrder: [UUID] = []
        var routineByID: [UUID: Routine] = [:]
        var targetByID: [UUID: RoutineExercise] = [:]
        var removableByID: [UUID: [RoutineExercise]] = [:]
        var fieldsByID: [UUID: Set<RoutineConfigurationField>] = [:]
        var seenRemovableIDs: Set<UUID> = []

        for rewrite in rewrites {
            for item in rewrite.removable {
                guard seenRemovableIDs.insert(item.id).inserted else { continue }
                let fields: Set<RoutineConfigurationField> = configurationDifferences(
                    target: rewrite.target,
                    other: item
                )
                guard !fields.isEmpty else { continue }

                let routineID: UUID = rewrite.routine.id
                if routineByID[routineID] == nil {
                    routineOrder.append(routineID)
                    routineByID[routineID] = rewrite.routine
                    targetByID[routineID] = rewrite.target
                    removableByID[routineID] = []
                    fieldsByID[routineID] = []
                }
                removableByID[routineID, default: []].append(item)
                fieldsByID[routineID, default: []].formUnion(fields)
            }
        }

        return routineOrder.compactMap { (routineID: UUID) -> RoutineConfigurationConflict? in
            guard let routine: Routine = routineByID[routineID],
                  let target: RoutineExercise = targetByID[routineID],
                  let removable: [RoutineExercise] = removableByID[routineID],
                  let fields: Set<RoutineConfigurationField> = fieldsByID[routineID] else {
                return nil
            }
            return RoutineConfigurationConflict(
                routineID: routine.id,
                routineName: routine.name,
                canonicalName: plan.canonicalName,
                keeperID: plan.keeper.id,
                keeperName: plan.keeper.name,
                target: configurationSnapshot(of: target),
                removable: removable.map { (item: RoutineExercise) -> RoutineAppearanceConfiguration in
                    return configurationSnapshot(of: item)
                },
                fields: fields
            )
        }
    }

    /// Elimina las apariciones sobrantes del plan ya validado. Las referencias
    /// históricas se han migrado antes, en la instantánea global; aquí solo se
    /// comprueba que ninguna sigue apuntando a la aparición que se borra. Los
    /// UUID de los registros no cambian.
    ///
    /// - Returns: los identificadores de las apariciones eliminadas, para
    ///   comprobar al final que ningún registro sigue apuntando a ellas.
    private static func mergeRoutines(
        rewrites: [RoutineRewrite],
        keeper: Exercise,
        logs: [WorkoutSetLog],
        context: ModelContext
    ) throws -> [UUID] {
        var deletedIDs: [UUID] = []

        for rewrite in rewrites {
            // Caso B/C: la aparición que sobrevive cambia de ejercicio sin
            // cambiar de identidad. En el caso A ya apunta al conservado.
            rewrite.target.exercise = keeper

            for item in rewrite.removable {
                // La reasignación de `routineExerciseID` ya la ha aplicado el
                // plan global de registros sobre la instantánea completa. Aquí
                // solo se comprueba que no quede ninguna referencia antes de
                // borrar la aparición.
                let remaining: Int = logs.filter { (log: WorkoutSetLog) -> Bool in
                    return log.routineExerciseID == item.id
                }.count
                guard remaining == 0 else {
                    throw RoutineExerciseMergeError.danglingReference(
                        routineExerciseID: item.id,
                        remaining: remaining
                    )
                }

                rewrite.routine.exercises.removeAll { (candidate: RoutineExercise) -> Bool in
                    return candidate === item
                }
                context.delete(item)
                deletedIDs.append(item.id)
            }
        }

        return deletedIDs
    }

    /// Comprueba, antes del guardado, que ninguna referencia histórica apunta a
    /// una aparición eliminada por esta fusión.
    private static func verifyNoDanglingRoutineExerciseReferences(
        logs: [WorkoutSetLog],
        deleted: Set<UUID>
    ) throws {
        guard !deleted.isEmpty else { return }

        for log in logs {
            guard let reference: UUID = log.routineExerciseID,
                  deleted.contains(reference) else { continue }
            let remaining: Int = logs.filter { (candidate: WorkoutSetLog) -> Bool in
                return candidate.routineExerciseID == reference
            }.count
            throw RoutineExerciseMergeError.danglingReference(
                routineExerciseID: reference,
                remaining: remaining
            )
        }
    }

    /// Los registros codificados de las sesiones guardan identificador y nombre
    /// del ejercicio: se reapuntan para que el historial no se quede huérfano.
    private static func remapSessionRecords(
        from duplicate: Exercise,
        to keeper: Exercise,
        sessions: [WorkoutSession]
    ) {
        let duplicateKey: String = canonicalKey(for: duplicate.name)

        for session in sessions {
            var records: [WorkoutExerciseRecord] = session.exerciseRecords
            guard !records.isEmpty else { continue }

            var didChange: Bool = false
            for index in records.indices {
                let record: WorkoutExerciseRecord = records[index]
                let matchesIdentifier: Bool = record.exerciseID == duplicate.id
                // El nombre solo decide cuando el registro no tiene identidad.
                // Un registro con otro UUID válido no se reescribe por nombre.
                let matchesName: Bool = record.exerciseID == nil
                    && canonicalKey(for: record.exerciseName) == duplicateKey
                guard matchesIdentifier || matchesName else { continue }

                records[index].exerciseID = keeper.id
                records[index].exerciseName = keeper.name
                didChange = true
            }

            if didChange {
                session.exerciseRecords = records
            }
        }
    }

    // MARK: Copia de seguridad

    /// Copia completa del estado anterior a la fusión.
    ///
    /// Los campos nuevos son opcionales para que una copia escrita por una
    /// versión anterior (sin `version`, sin identidad de aparición y sin series
    /// históricas) siga decodificándose. Un campo ausente significa «la copia
    /// no lo guardaba», nunca un valor inventado.
    struct Backup: Codable {
        /// Versión del formato. `nil` antes de 01.4.3, 3 en 01.4.3, 4 en 01.4.4
        /// y 5 desde 01.4.5, que añade la sección global de registros
        /// compartidos. Las copias 3 y 4 se siguen leyendo: los campos nuevos
        /// son opcionales.
        let version: Int?
        let generatedAt: Date
        let reason: String
        let totalGroups: Int
        let totalRemoved: Int
        let totalLogsMoved: Int
        let summary: [String]
        /// Rutinas afectadas con todas sus apariciones, para reconstruir su
        /// estado exacto. `nil` en copias antiguas.
        let routines: [BackupRoutine]?
        /// Registros históricos que no se pueden atribuir a un único ejercicio
        /// del grupo (referencias cruzadas o ausentes). Se guardan una sola vez
        /// en esta sección global, nunca replicados en varios grupos. `nil` en
        /// copias anteriores a 01.4.5 y cuando no hay ninguno.
        let sharedLogs: [BackupLog]?
        let groups: [BackupGroup]
    }

    struct BackupGroup: Codable {
        let canonicalName: String
        let keptName: String
        let finalName: String
        let kept: BackupExercise
        let removed: [BackupExercise]
        /// `true` si el grupo no se fusiona por un conflicto de configuración
        /// de rutina. Opcional para leer copias anteriores.
        let configurationConflict: Bool?
        /// Registros de sesión antiguos sin `exerciseID` cuyo nombre coincide
        /// con más de una aparición del grupo. Se conservan una sola vez aquí,
        /// sin atribuirlos arbitrariamente a ninguna de ellas.
        let sharedSessionRecords: [BackupSessionRecord]?
    }

    struct BackupExercise: Codable {
        let id: UUID
        let name: String
        let muscleGroup: String
        let equipment: String
        let requiresStraps: Bool
        let hasCustomRequiresStraps: Bool
        let isCompound: Bool
        let targetReps: String
        let targetRepsMin: Int?
        let targetRepsMax: Int?
        let trackingMode: String?
        let defaultRestCondition: RestCondition?
        let primaryMuscles: [String]
        let secondaryMuscles: [String]
        let primaryMusclesRaw: String?
        let secondaryMusclesRaw: String?
        let catalogPrimaryMusclesText: String?
        let catalogSecondaryMusclesText: String?
        /// Marcas de procedencia por lista. Una lista personalizada vacía se
        /// distingue de una lista sin personalizar por estas banderas.
        let hasCustomPrimaryMuscles: Bool?
        let hasCustomSecondaryMuscles: Bool?
        let hasCustomEquipment: Bool?
        let hasCustomRestCondition: Bool?
        let notes: String
        /// Textos de catálogo del ejercicio. La fusión no los modifica, pero
        /// forman parte del estado anterior y deben poder recuperarse. Son
        /// opcionales para seguir leyendo copias antiguas.
        let whyGoodExercise: String?
        let whyBadExercise: String?
        let whenRecommended: String?
        let whenNotRecommended: String?
        let logs: [BackupLog]
        let routines: [BackupRoutineEntry]
        let sessionRecords: [BackupSessionRecord]
    }

    struct BackupLog: Codable, Equatable {
        let id: UUID
        let exerciseID: UUID?
        /// Aparición de rutina a la que apunta el registro histórico.
        let routineExerciseID: UUID?
        let date: Date
        let workoutStartDate: Date?
        let weight: Double
        let reps: Int
        let targetRepsMin: Int?
        let targetRepsMax: Int?
        let setNumber: Int?
        let isCompleted: Bool
        let sessionID: UUID?
    }

    struct BackupRoutineEntry: Codable {
        /// Identidad de la aparición dentro de la rutina.
        let routineExerciseID: UUID?
        let exerciseID: UUID?
        let routineID: UUID
        let routineName: String
        let defaultSets: Int
        let targetRepsMin: Int
        let targetRepsMax: Int
        let sortOrder: Int
        let defaultWeight: Double
        let restSeconds: Int?
        let notes: String?
        let hasCustomRest: Bool?
    }

    /// Rutina completa con todas sus apariciones, no solo las afectadas.
    struct BackupRoutine: Codable {
        let id: UUID
        let name: String
        let sortOrder: Int
        let isTemplate: Bool
        let isArchived: Bool
        let source: String
        let entries: [BackupRoutineEntry]
    }

    struct BackupSessionRecord: Codable {
        let sessionID: UUID
        let startDate: Date
        let endDate: Date?
        let routineName: String?
        let totalVolumeKg: Double?
        let recordID: UUID
        let exerciseID: UUID?
        let exerciseName: String
        let exerciseStartTime: Date?
        let exerciseEndTime: Date?
        /// Número de series. Se conserva para leer copias del formato anterior.
        let sets: Int
        /// Series completas del registro histórico.
        let setRecords: [BackupSetRecord]?
    }

    struct BackupSetRecord: Codable {
        let id: UUID
        let setNumber: Int
        let weight: Double
        let reps: Int
        let setCompletedTime: Date
        let restDuration: TimeInterval
    }

    /// Construye la copia de seguridad completa desde la instantánea ya leída y
    /// escribe el JSON obligatorio.
    ///
    /// - Throws: si el backup no se puede construir, codificar o escribir. En
    ///   ese caso la fusión no ha comenzado: no se ha modificado ni eliminado
    ///   ningún ejercicio.
    private static func writeBackup(
        for plans: [MergePlan],
        blockedKeeperIDs: Set<UUID>,
        snapshot: MergeSnapshot,
        logSnapshot: MergeLogSnapshot,
        in overrideDirectory: URL? = nil,
        dataSource: MergeDataSource
    ) throws -> URL {
        let backup: Backup = try makeBackup(
            for: plans,
            blockedKeeperIDs: blockedKeeperIDs,
            snapshot: snapshot,
            logSnapshot: logSnapshot
        )
        let data: Data = try dataSource.encodeBackup(backup)

        guard let directory: URL = overrideDirectory ?? backupDirectory() else {
            throw MergeBackupError.directoryUnavailable
        }

        let fileStamp: String = "\(timestamp())-\(String(UUID().uuidString.prefix(4)))"
        let jsonURL: URL = directory.appendingPathComponent("Ejercicios-unificados-\(fileStamp).json")
        let textURL: URL = directory.appendingPathComponent("Ejercicios-unificados-\(fileStamp).txt")

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // El JSON es la copia completa y obligatoria: si esta escritura falla,
        // el error aborta la fusión sin tocar ningún ejercicio.
        try dataSource.writeBackupFile(data, jsonURL)
        // El TXT es solo un resumen auxiliar del JSON ya escrito: su fallo no
        // deja la copia incompleta ni puede presentarse como copia completa.
        _ = try? summaryText(for: backup).write(to: textURL, atomically: true, encoding: String.Encoding.utf8)
        pruneCopies(in: directory)
        return jsonURL
    }

    /// Motivo por el que no se puede escribir la copia obligatoria.
    enum MergeBackupError: Error {
        case directoryUnavailable
    }

    /// El backup construido no representa exactamente una vez cada registro
    /// histórico. Se lanza antes de codificar o escribir: nunca se genera un
    /// JSON aparentemente válido con registros duplicados o perdidos.
    enum BackupIntegrityError: Error, CustomStringConvertible {
        case duplicateSessionRecord(recordID: UUID)
        case duplicateSetRecord(setID: UUID)
        case recordAssignedToWrongExercise(recordID: UUID, assignedTo: UUID, actual: UUID)
        case sharedRecordHasExerciseID(recordID: UUID, exerciseID: UUID)
        case missingSessionRecord(recordID: UUID)
        case unexpectedSessionRecord(recordID: UUID)
        case missingSession(sessionID: UUID)
        case unexpectedSession(sessionID: UUID)
        case duplicateLog(logID: UUID)
        case logRepresentationMismatch(logID: UUID)
        case missingLog(logID: UUID)
        case unexpectedLog(logID: UUID)
        case logInWrongSection(logID: UUID)
        case logAssignedToWrongExercise(logID: UUID, assignedTo: UUID, actual: UUID)

        var description: String {
            switch self {
            case .duplicateSessionRecord(let recordID):
                return "El registro de sesión \(recordID.uuidString) aparece más de una vez en el backup."
            case .duplicateSetRecord(let setID):
                return "La serie histórica \(setID.uuidString) aparece más de una vez en el backup."
            case .recordAssignedToWrongExercise(let recordID, let assignedTo, let actual):
                return "El registro \(recordID.uuidString) pertenece al ejercicio \(actual.uuidString) pero se ha asignado a \(assignedTo.uuidString)."
            case .sharedRecordHasExerciseID(let recordID, let exerciseID):
                return "El registro compartido \(recordID.uuidString) conserva un exerciseID (\(exerciseID.uuidString)) y no debería estar en la sección compartida."
            case .missingSessionRecord(let recordID):
                return "Falta en el backup el registro de sesión \(recordID.uuidString)."
            case .unexpectedSessionRecord(let recordID):
                return "El backup contiene un registro de sesión no afectado: \(recordID.uuidString)."
            case .missingSession(let sessionID):
                return "Falta en el backup la sesión afectada \(sessionID.uuidString)."
            case .unexpectedSession(let sessionID):
                return "El backup contiene una sesión no afectada: \(sessionID.uuidString)."
            case .duplicateLog(let logID):
                return "El registro histórico \(logID.uuidString) aparece más de una vez en el backup."
            case .logRepresentationMismatch(let logID):
                return "El registro histórico \(logID.uuidString) no conserva sus referencias y valores originales en el backup."
            case .missingLog(let logID):
                return "Falta en el backup el registro histórico afectado \(logID.uuidString)."
            case .unexpectedLog(let logID):
                return "El backup contiene un registro histórico no afectado: \(logID.uuidString)."
            case .logInWrongSection(let logID):
                return "El registro histórico \(logID.uuidString) está en una sección del backup que no le corresponde."
            case .logAssignedToWrongExercise(let logID, let assignedTo, let actual):
                return "El registro histórico \(logID.uuidString) pertenece al ejercicio \(actual.uuidString) pero se ha guardado bajo \(assignedTo.uuidString)."
            }
        }
    }

    /// Atribución inequívoca de los registros serializados de una sesión a las
    /// apariciones del grupo de fusión.
    ///
    /// Regla: un `exerciseID` válido manda siempre; el nombre solo se usa para
    /// registros antiguos sin identificador. Si el nombre coincide con varias
    /// apariciones del grupo, el registro va a la sección compartida una única
    /// vez y no se atribuye a ninguna.
    private struct SessionRecordAttribution {
        let byExercise: [UUID: [BackupSessionRecord]]
        let shared: [BackupSessionRecord]
        let candidateRecordIDs: Set<UUID>
        let sessionIDs: Set<UUID>
    }

    private static func attributeSessionRecords(
        exercises: [Exercise],
        sessions: [WorkoutSession]
    ) -> SessionRecordAttribution {
        let groupIDs: Set<UUID> = Set(exercises.map { (exercise: Exercise) -> UUID in
            return exercise.id
        })
        let groupKeys: Set<String> = Set(exercises.map { (exercise: Exercise) -> String in
            return canonicalKey(for: exercise.name)
        })

        var byExercise: [UUID: [BackupSessionRecord]] = [:]
        var shared: [BackupSessionRecord] = []
        var candidateRecordIDs: Set<UUID> = []
        var sessionIDs: Set<UUID> = []

        for session in sessions {
            for record in session.exerciseRecords {
                var targetID: UUID? = nil
                var isShared: Bool = false

                if let exerciseID: UUID = record.exerciseID {
                    // El UUID tiene prioridad absoluta: un registro identificado
                    // no se atribuye por nombre a otro ejercicio.
                    guard groupIDs.contains(exerciseID) else { continue }
                    targetID = exerciseID
                } else {
                    let key: String = canonicalKey(for: record.exerciseName)
                    guard groupKeys.contains(key) else { continue }
                    let matches: [Exercise] = exercises.filter { (exercise: Exercise) -> Bool in
                        return canonicalKey(for: exercise.name) == key
                    }
                    if matches.count == 1 {
                        targetID = matches[0].id
                    } else {
                        isShared = true
                    }
                }

                let backupRecord: BackupSessionRecord = backupSessionRecord(
                    session: session,
                    record: record
                )
                candidateRecordIDs.insert(record.id)
                sessionIDs.insert(session.id)

                if let targetID {
                    byExercise[targetID, default: []].append(backupRecord)
                } else if isShared {
                    shared.append(backupRecord)
                }
            }
        }

        return SessionRecordAttribution(
            byExercise: byExercise,
            shared: shared,
            candidateRecordIDs: candidateRecordIDs,
            sessionIDs: sessionIDs
        )
    }

    private static func backupSessionRecord(
        session: WorkoutSession,
        record: WorkoutExerciseRecord
    ) -> BackupSessionRecord {
        return BackupSessionRecord(
            sessionID: session.id,
            startDate: session.startDate,
            endDate: session.endDate,
            routineName: session.routineName,
            totalVolumeKg: session.totalVolumeKg,
            recordID: record.id,
            exerciseID: record.exerciseID,
            exerciseName: record.exerciseName,
            exerciseStartTime: record.exerciseStartTime,
            exerciseEndTime: record.exerciseEndTime,
            sets: record.sets.count,
            setRecords: record.sets.map { (set: WorkoutSetRecord) -> BackupSetRecord in
                return BackupSetRecord(
                    id: set.id,
                    setNumber: set.setNumber,
                    weight: set.weight,
                    reps: set.reps,
                    setCompletedTime: set.setCompletedTime,
                    restDuration: set.restDuration
                )
            }
        )
    }

    /// Comprueba que el backup representa exactamente una vez cada registro
    /// afectado y cada serie, y que ninguna sesión afectada falta.
    private static func validateBackup(
        _ backup: Backup,
        plans: [MergePlan],
        logSnapshot: MergeLogSnapshot,
        snapshot: MergeSnapshot
    ) throws {
        var expectedRecordIDs: Set<UUID> = []
        var expectedSessionIDs: Set<UUID> = []
        for plan in plans {
            let attribution: SessionRecordAttribution = attributeSessionRecords(
                exercises: [plan.keeper] + plan.duplicates,
                sessions: snapshot.sessions
            )
            expectedRecordIDs.formUnion(attribution.candidateRecordIDs)
            expectedSessionIDs.formUnion(attribution.sessionIDs)
        }

        var seenRecordIDs: Set<UUID> = []
        var seenSetIDs: Set<UUID> = []
        var actualRecordIDs: Set<UUID> = []
        var actualSessionIDs: Set<UUID> = []

        for group in backup.groups {
            try validateBackupRecords(
                group.kept.sessionRecords,
                assignedTo: group.kept.id,
                seenRecordIDs: &seenRecordIDs,
                seenSetIDs: &seenSetIDs,
                actualRecordIDs: &actualRecordIDs,
                actualSessionIDs: &actualSessionIDs
            )
            for removed in group.removed {
                try validateBackupRecords(
                    removed.sessionRecords,
                    assignedTo: removed.id,
                    seenRecordIDs: &seenRecordIDs,
                    seenSetIDs: &seenSetIDs,
                    actualRecordIDs: &actualRecordIDs,
                    actualSessionIDs: &actualSessionIDs
                )
            }
            try validateBackupRecords(
                group.sharedSessionRecords ?? [],
                assignedTo: nil,
                seenRecordIDs: &seenRecordIDs,
                seenSetIDs: &seenSetIDs,
                actualRecordIDs: &actualRecordIDs,
                actualSessionIDs: &actualSessionIDs
            )
        }

        if let missing: UUID = expectedRecordIDs.subtracting(actualRecordIDs).first {
            throw BackupIntegrityError.missingSessionRecord(recordID: missing)
        }
        if let extra: UUID = actualRecordIDs.subtracting(expectedRecordIDs).first {
            throw BackupIntegrityError.unexpectedSessionRecord(recordID: extra)
        }
        if let missing: UUID = expectedSessionIDs.subtracting(actualSessionIDs).first {
            throw BackupIntegrityError.missingSession(sessionID: missing)
        }
        if let extra: UUID = actualSessionIDs.subtracting(expectedSessionIDs).first {
            throw BackupIntegrityError.unexpectedSession(sessionID: extra)
        }

        // Registros históricos: cada uno exactamente una vez en toda la copia,
        // con sus referencias originales y en la sección que le corresponde.
        var expectedLogs: [UUID: BackupLog] = [:]
        var expectedOwners: [UUID: UUID] = [:]
        var sharedLogIDs: Set<UUID> = []
        for entry in logSnapshot.entries {
            expectedLogs[entry.log.id] = backupLog(entry.log)
            if let ownerID: UUID = entry.ownerID {
                expectedOwners[entry.log.id] = ownerID
            } else {
                sharedLogIDs.insert(entry.log.id)
            }
        }

        var actualOwnedLogs: [UUID: [BackupLog]] = [:]
        var actualOwners: [UUID: UUID] = [:]
        for group in backup.groups {
            actualOwnedLogs[group.kept.id, default: []].append(contentsOf: group.kept.logs)
            for log in group.kept.logs {
                actualOwners[log.id] = group.kept.id
            }
            for removed in group.removed {
                actualOwnedLogs[removed.id, default: []].append(contentsOf: removed.logs)
                for log in removed.logs {
                    actualOwners[log.id] = removed.id
                }
            }
        }

        try validateBackupLogs(
            owned: actualOwnedLogs,
            shared: backup.sharedLogs ?? [],
            expected: expectedLogs,
            sharedIDs: sharedLogIDs
        )

        for (logID, ownerID) in actualOwners {
            guard let expectedOwner: UUID = expectedOwners[logID] else { continue }
            guard expectedOwner == ownerID else {
                throw BackupIntegrityError.logAssignedToWrongExercise(
                    logID: logID,
                    assignedTo: ownerID,
                    actual: expectedOwner
                )
            }
        }
    }

    /// Valida la unicidad global de los `BackupLog` de una copia y la
    /// conservación exacta de sus referencias originales.
    ///
    /// Es la única comprobación de unicidad de registros históricos: la usa el
    /// backup real y también las pruebas, que pueden construir una copia
    /// incoherente a propósito para demostrar que se rechaza.
    static func validateBackupLogs(
        owned: [UUID: [BackupLog]],
        shared: [BackupLog],
        expected: [UUID: BackupLog],
        sharedIDs: Set<UUID>
    ) throws {
        var seen: Set<UUID> = []
        var actual: Set<UUID> = []

        func check(_ logs: [BackupLog], isShared: Bool) throws {
            for log in logs {
                guard seen.insert(log.id).inserted else {
                    throw BackupIntegrityError.duplicateLog(logID: log.id)
                }
                actual.insert(log.id)
                guard let original: BackupLog = expected[log.id] else {
                    throw BackupIntegrityError.unexpectedLog(logID: log.id)
                }
                guard log == original else {
                    throw BackupIntegrityError.logRepresentationMismatch(logID: log.id)
                }
                guard sharedIDs.contains(log.id) == isShared else {
                    throw BackupIntegrityError.logInWrongSection(logID: log.id)
                }
            }
        }

        for key in owned.keys.sorted(by: { (lhs: UUID, rhs: UUID) -> Bool in
            return lhs.uuidString < rhs.uuidString
        }) {
            try check(owned[key] ?? [], isShared: false)
        }
        try check(shared, isShared: true)

        if let missing: UUID = expected.keys.first(where: { (logID: UUID) -> Bool in
            return !actual.contains(logID)
        }) {
            throw BackupIntegrityError.missingLog(logID: missing)
        }
    }

    private static func validateBackupRecords(
        _ records: [BackupSessionRecord],
        assignedTo: UUID?,
        seenRecordIDs: inout Set<UUID>,
        seenSetIDs: inout Set<UUID>,
        actualRecordIDs: inout Set<UUID>,
        actualSessionIDs: inout Set<UUID>
    ) throws {
        for record in records {
            guard seenRecordIDs.insert(record.recordID).inserted else {
                throw BackupIntegrityError.duplicateSessionRecord(recordID: record.recordID)
            }
            actualRecordIDs.insert(record.recordID)
            actualSessionIDs.insert(record.sessionID)

            if let assignedTo {
                if let actual: UUID = record.exerciseID, actual != assignedTo {
                    throw BackupIntegrityError.recordAssignedToWrongExercise(
                        recordID: record.recordID,
                        assignedTo: assignedTo,
                        actual: actual
                    )
                }
            } else if let actual: UUID = record.exerciseID {
                throw BackupIntegrityError.sharedRecordHasExerciseID(
                    recordID: record.recordID,
                    exerciseID: actual
                )
            }

            for set in record.setRecords ?? [] {
                guard seenSetIDs.insert(set.id).inserted else {
                    throw BackupIntegrityError.duplicateSetRecord(setID: set.id)
                }
            }
        }
    }

    /// Payload completo del backup, construido sin consultar SwiftData de nuevo:
    /// usa las rutinas y sesiones de la instantánea de preparación.
    private static func makeBackup(
        for plans: [MergePlan],
        blockedKeeperIDs: Set<UUID>,
        snapshot: MergeSnapshot,
        logSnapshot: MergeLogSnapshot
    ) throws -> Backup {
        var groups: [BackupGroup] = []
        var summary: [String] = []
        var totalRemoved: Int = 0
        var totalLogsMoved: Int = 0

        // Cada registro afectado se guarda en una sola ubicación: bajo su
        // ejercicio cuando las dos referencias son coherentes y, si no, en la
        // sección compartida global.
        var ownedBackupLogs: [UUID: [BackupLog]] = [:]
        var sharedBackupLogs: [BackupLog] = []
        for entry in logSnapshot.entries {
            let item: BackupLog = backupLog(entry.log)
            if let ownerID: UUID = entry.ownerID {
                ownedBackupLogs[ownerID, default: []].append(item)
            } else {
                sharedBackupLogs.append(item)
            }
        }

        for plan in plans {
            let groupExercises: [Exercise] = [plan.keeper] + plan.duplicates
            let attribution: SessionRecordAttribution = attributeSessionRecords(
                exercises: groupExercises,
                sessions: snapshot.sessions
            )
            let keptFlags: MuscleClassificationProvenance = snapshot.provenance[plan.keeper.id] ?? .none
            let keptSnapshot: BackupExercise = Self.snapshot(
                of: plan.keeper,
                provenance: keptFlags,
                routines: snapshot.routines,
                logs: ownedBackupLogs[plan.keeper.id] ?? [],
                sessionRecords: attribution.byExercise[plan.keeper.id] ?? []
            )
            let removedSnapshots: [BackupExercise] = plan.duplicates.map { (exercise: Exercise) -> BackupExercise in
                let flags: MuscleClassificationProvenance = snapshot.provenance[exercise.id] ?? .none
                return Self.snapshot(
                    of: exercise,
                    provenance: flags,
                    routines: snapshot.routines,
                    logs: ownedBackupLogs[exercise.id] ?? [],
                    sessionRecords: attribution.byExercise[exercise.id] ?? []
                )
            }
            let movedLogs: Int = removedSnapshots.reduce(0) { (partial: Int, item: BackupExercise) -> Int in
                return partial + item.logs.count
            }
            let isBlocked: Bool = blockedKeeperIDs.contains(plan.keeper.id)

            groups.append(BackupGroup(
                canonicalName: plan.canonicalName,
                keptName: keptSnapshot.name,
                finalName: plan.targetName,
                kept: keptSnapshot,
                removed: removedSnapshots,
                configurationConflict: isBlocked ? true : nil,
                sharedSessionRecords: attribution.shared.isEmpty ? nil : attribution.shared
            ))

            if plan.duplicates.isEmpty {
                summary.append("Renombrado «\(keptSnapshot.name)» → «\(plan.targetName)» (sin duplicados).")
            } else if isBlocked {
                let removedNames: String = removedSnapshots
                    .map { (item: BackupExercise) -> String in return "«\(item.name)»" }
                    .joined(separator: ", ")
                summary.append("«\(plan.targetName)»: configuración de rutina sin resolver; no se fusiona. Se conservan «\(keptSnapshot.name)» y \(removedNames) con todas sus apariciones.")
            } else {
                let removedNames: String = removedSnapshots
                    .map { (item: BackupExercise) -> String in return "«\(item.name)»" }
                    .joined(separator: ", ")
                totalRemoved += removedSnapshots.count
                totalLogsMoved += movedLogs
                summary.append("«\(plan.targetName)»: se conserva «\(keptSnapshot.name)» con \(keptSnapshot.logs.count) series y se absorbe \(removedNames) (\(movedLogs) series).")
            }
        }

        // Todas las rutinas tocadas por la operación, con todas sus
        // apariciones: el backup debe permitir reconstruir la rutina entera.
        let affectedExerciseIDs: Set<UUID> = Set(plans.flatMap { (plan: MergePlan) -> [UUID] in
            return [plan.keeper.id] + plan.duplicates.map { (exercise: Exercise) -> UUID in
                return exercise.id
            }
        })
        let affectedRoutines: [BackupRoutine] = snapshot.routines
            .filter { (routine: Routine) -> Bool in
                return routine.exercises.contains { (item: RoutineExercise) -> Bool in
                    guard let exerciseID: UUID = item.exercise?.id else { return false }
                    return affectedExerciseIDs.contains(exerciseID)
                }
            }
            .sorted { (lhs: Routine, rhs: Routine) -> Bool in
                if lhs.sortOrder != rhs.sortOrder {
                    return lhs.sortOrder < rhs.sortOrder
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            .map { (routine: Routine) -> BackupRoutine in
                return backupRoutine(routine)
            }

        let backup: Backup = Backup(
            version: 5,
            generatedAt: Date(),
            reason: "Unificación de ejercicios duplicados: sólo nombres de la tabla explícita del catálogo o el mismo nombre normalizado.",
            totalGroups: groups.count,
            totalRemoved: totalRemoved,
            totalLogsMoved: totalLogsMoved,
            summary: summary,
            routines: affectedRoutines,
            sharedLogs: sharedBackupLogs.isEmpty ? nil : sharedBackupLogs,
            groups: groups
        )
        try validateBackup(
            backup,
            plans: plans,
            logSnapshot: logSnapshot,
            snapshot: snapshot
        )
        return backup
    }

    /// Codificación del backup. Se inyecta en `MergeDataSource` para poder
    /// simular un fallo de construcción antes de escribir nada en disco.
    ///
    /// `nonisolated` a propósito: `MergeDataSource` es un tipo anidado y no
    /// hereda el `@MainActor` del servicio, así que su codificación de backup
    /// se ejecuta fuera del actor principal. Codificar un `Backup` (solo tipos
    /// de valor `Codable`, sin objetos de SwiftData) no necesita el hilo
    /// principal y así una copia grande no lo bloquea. Los errores de
    /// `JSONEncoder` se siguen propagando con `try`: nunca se devuelve un JSON
    /// aparentemente válido cuando la codificación falla.
    nonisolated static func encode(_ backup: Backup) throws -> Data {
        let encoder: JSONEncoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(backup)
    }

    /// Decodificación con el mismo formato de fechas que la escritura.
    ///
    /// Sirve para validar una copia antes de restaurarla y para comprobar que
    /// los formatos anteriores siguen siendo legibles: los campos nuevos son
    /// opcionales y quedan a `nil` cuando la copia no los contiene.
    static func decode(_ data: Data) throws -> Backup {
        let decoder: JSONDecoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Backup.self, from: data)
    }

    private static func backupDirectory() -> URL? {
        let fileManager: FileManager = FileManager.default
        guard let base: URL = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return base
            .appendingPathComponent("AppGym", isDirectory: true)
            .appendingPathComponent("CopiasEjercicios", isDirectory: true)
    }

    /// Conserva las copias más recientes de la unificación. Cada ejecución deja
    /// un JSON y un TXT, así que se mantienen los 10 archivos últimos (5 tandas).
    private static func pruneCopies(in directory: URL) {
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
                return url.lastPathComponent.hasPrefix("Ejercicios-unificados-")
            }
            .sorted { (lhs: URL, rhs: URL) -> Bool in
                return lhs.lastPathComponent > rhs.lastPathComponent
            }

        for url in copies.dropFirst(10) {
            try? fileManager.removeItem(at: url)
        }
    }

    private static func timestamp() -> String {
        let formatter: DateFormatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH-mm-ss"
        return formatter.string(from: Date())
    }

    private static func summaryText(for backup: Backup) -> String {
        let isoFormatter: ISO8601DateFormatter = ISO8601DateFormatter()
        var lines: [String] = []
        lines.append("AppGym · copia de seguridad de la unificación de ejercicios")
        lines.append("Generada: \(isoFormatter.string(from: backup.generatedAt))")
        lines.append("Grupos afectados: \(backup.totalGroups)")
        lines.append("Ejercicios eliminados: \(backup.totalRemoved)")
        lines.append("Series trasladadas: \(backup.totalLogsMoved)")
        lines.append("Registros compartidos: \(backup.sharedLogs?.count ?? 0)")
        lines.append("Rutinas afectadas: \(backup.routines?.count ?? 0)")
        lines.append("")
        lines.append("Detalle:")
        for line in backup.summary {
            lines.append("- \(line)")
        }
        lines.append("")
        lines.append("El JSON junto a este archivo contiene las series, las rutinas, los registros de sesión de cada ejercicio afectado y los registros compartidos que no pudieron atribuirse a una sola aparición.")
        return lines.joined(separator: "\n")
    }

    /// Instantánea completa de un ejercicio afectado.
    ///
    /// Los registros llegan ya atribuidos por la instantánea global: sus dos
    /// referencias se han resuelto una sola vez para toda la pasada y aquí no
    /// se vuelve a consultar ninguna relación, así que un registro cruzado no
    /// puede acabar en dos ejercicios.
    private static func snapshot(
        of exercise: Exercise,
        provenance: MuscleClassificationProvenance,
        routines: [Routine],
        logs: [BackupLog],
        sessionRecords: [BackupSessionRecord]
    ) -> BackupExercise {
        var routineEntries: [BackupRoutineEntry] = []
        for routine in routines {
            for item in routine.exercises where item.exercise?.id == exercise.id {
                routineEntries.append(backupEntry(item, in: routine))
            }
        }

        return BackupExercise(
            id: exercise.id,
            name: exercise.name,
            muscleGroup: exercise.muscleGroupRaw,
            equipment: exercise.equipmentTypeRaw,
            requiresStraps: exercise.requiresStraps,
            hasCustomRequiresStraps: exercise.hasCustomRequiresStraps,
            isCompound: exercise.isCompound,
            targetReps: exercise.targetRepsText,
            targetRepsMin: exercise.targetRepsMin,
            targetRepsMax: exercise.targetRepsMax,
            trackingMode: exercise.trackingModeRaw,
            defaultRestCondition: exercise.defaultRestCondition,
            primaryMuscles: exercise.primaryMuscles.map { (muscle: MuscleGroup) -> String in return muscle.rawValue },
            secondaryMuscles: exercise.secondaryMuscles.map { (muscle: MuscleGroup) -> String in return muscle.rawValue },
            primaryMusclesRaw: exercise.primaryMusclesRaw,
            secondaryMusclesRaw: exercise.secondaryMusclesRaw,
            catalogPrimaryMusclesText: exercise.catalogPrimaryMusclesText,
            catalogSecondaryMusclesText: exercise.catalogSecondaryMusclesText,
            hasCustomPrimaryMuscles: provenance.hasCustomPrimary,
            hasCustomSecondaryMuscles: provenance.hasCustomSecondary,
            hasCustomEquipment: exercise.hasCustomEquipment,
            hasCustomRestCondition: exercise.hasCustomRestCondition,
            notes: exercise.notes,
            whyGoodExercise: exercise.whyGoodExercise,
            whyBadExercise: exercise.whyBadExercise,
            whenRecommended: exercise.whenRecommended,
            whenNotRecommended: exercise.whenNotRecommended,
            logs: logs,
            routines: routineEntries,
            sessionRecords: sessionRecords
        )
    }

    private static func backupEntry(_ item: RoutineExercise, in routine: Routine) -> BackupRoutineEntry {
        return BackupRoutineEntry(
            routineExerciseID: item.id,
            exerciseID: item.exercise?.id,
            routineID: routine.id,
            routineName: routine.name,
            defaultSets: item.defaultSets,
            targetRepsMin: item.targetRepsMin,
            targetRepsMax: item.targetRepsMax,
            sortOrder: item.sortOrder,
            defaultWeight: item.defaultWeight,
            restSeconds: item.restSeconds,
            notes: item.notes,
            hasCustomRest: item.hasCustomRest
        )
    }

    private static func backupRoutine(_ routine: Routine) -> BackupRoutine {
        let entries: [BackupRoutineEntry] = routine.exercises
            .sorted { (lhs: RoutineExercise, rhs: RoutineExercise) -> Bool in
                if lhs.sortOrder != rhs.sortOrder {
                    return lhs.sortOrder < rhs.sortOrder
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            .map { (item: RoutineExercise) -> BackupRoutineEntry in
                return backupEntry(item, in: routine)
            }
        return BackupRoutine(
            id: routine.id,
            name: routine.name,
            sortOrder: routine.sortOrder,
            isTemplate: routine.isTemplate,
            isArchived: routine.isArchived,
            source: routine.source.rawValue,
            entries: entries
        )
    }

    private static func backupLog(_ log: WorkoutSetLog) -> BackupLog {
        return BackupLog(
            id: log.id,
            exerciseID: log.exercise?.id,
            routineExerciseID: log.routineExerciseID,
            date: log.date,
            workoutStartDate: log.workoutStartDate,
            weight: log.weight,
            reps: log.reps,
            targetRepsMin: log.targetRepsMin,
            targetRepsMax: log.targetRepsMax,
            setNumber: log.setNumber,
            isCompleted: log.isCompleted,
            sessionID: log.session?.id
        )
    }

    // MARK: Clave canónica

    /// Clave del movimiento: el nombre canónico del catálogo cuando el nombre
    /// aparece en la tabla explícita y, si no, el propio nombre normalizado.
    /// Dos nombres distintos nunca comparten clave por traducción.
    public static func canonicalKey(for name: String) -> String {
        let normalizedName: String = normalize(name)
        return aliasIndex[normalizedName] ?? normalizedName
    }

    /// Nombre en castellano del catálogo para un nombre conocido, si existe.
    public static func canonicalName(for name: String) -> String? {
        return aliasIndex[normalize(name)]
    }

    private static func displayName(for name: String) -> String {
        return aliasIndex[normalize(name)] ?? name
    }

    // MARK: Normalización

    private static func normalize(_ text: String) -> String {
        let folded: String = ExerciseRules.comparisonKey(text)
        let collapsed: String = folded
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { (part: String) -> Bool in return !part.isEmpty }
            .joined(separator: " ")
        return collapsed
    }

    // MARK: Tabla de nombres canónicos

    /// Nombre en castellano de cada ejercicio del catálogo con sus alias
    /// (variantes en castellano y nombres en inglés habituales). Es la única
    /// fuente de equivalencias: lo que no esté aquí sólo casa consigo mismo.
    private static let canonicalGroups: [String: [String]] = [
        "Press banca plano": [
            "press banca", "press de banca", "press plano", "bench press",
            "flat bench press", "barbell bench press", "press banca con barra"
        ],
        "Press banca inclinado": [
            "press inclinado", "incline press", "incline bench press", "incline bench",
            "press banca superior", "press inclinado con barra"
        ],
        "Press declinado": [
            "press banca declinado", "decline press", "decline bench press"
        ],
        "Fondos en paralelas": [
            "fondos", "dips", "chest dips", "fondos en paralela", "parallel dips", "fondos en barra"
        ],
        "Aperturas con mancuernas": [
            "aperturas con mancuerna", "dumbbell fly", "dumbbell flyes", "aperturas planas",
            "fly con mancuernas", "aperturas"
        ],
        "Aperturas en máquina": [
            "pec deck", "pec-deck", "contractor", "mariposa", "butterfly",
            "aperturas en maquina", "machine fly"
        ],
        "Cruces de polea sentado": [
            "cruces de polea", "seated cable fly", "cable fly sentado", "crossover",
            "aperturas en polea sentado", "cable crossover"
        ],
        "Dominadas": [
            "dominada", "pull up", "pull-up", "pullup", "chin up", "chin-up",
            "tracciones en barra", "dominadas pronas"
        ],
        "Jalon al pecho": [
            "jalon al pecho", "jalon pecho", "lat pulldown", "pulldown", "jalon al frente"
        ],
        "Remo libre": [
            "remo con barra", "barbell row", "remo barra", "bent over row",
            "remo inclinado con barra"
        ],
        "Remo T-bar": [
            "remo t bar", "t-bar row", "t bar row", "remo en t"
        ],
        "Pullover en polea alta": [
            "pullover", "pullover en polea", "cable pullover", "pull over"
        ],
        "Remo en maquina": [
            "remo maquina", "remo sentado", "seated row", "machine row",
            "remo con pecho apoyado", "remo apoyado"
        ],
        "Remo Pendlay": [
            "pendlay row", "remo pendlay", "pendlay"
        ],
        "Remo al menton": [
            "remo al menton", "upright row"
        ],
        "Encogimientos con barra": [
            "encogimientos", "shrug", "barbell shrug", "encogimiento de hombros", "shrugs"
        ],
        "Peso muerto convencional": [
            "peso muerto", "deadlift", "conventional deadlift", "peso muerto clasico"
        ],
        "Hiperextensiones": [
            "hiperextension", "hyperextension", "back extension", "extension lumbar",
            "banco romano", "extension de espalda"
        ],
        "Press militar": [
            "press de hombros", "press hombro", "shoulder press", "overhead press",
            "military press", "press de hombro"
        ],
        "Press Arnold": [
            "arnold press", "press arnold"
        ],
        "Press de hombros en maquina": [
            "press hombros en maquina", "machine shoulder press",
            "press en maquina de hombros", "press militar en maquina"
        ],
        "Elevaciones laterales mancuerna": [
            "elevaciones laterales", "elevacion lateral", "elevaciones laterales con mancuernas",
            "lateral raise", "lateral raises", "vuelos laterales",
            "elevaciones laterales con mancuerna"
        ],
        "Elevaciones laterales en polea": [
            "elevacion lateral en polea", "elevaciones laterales polea", "cable lateral raise",
            "lateral raise cable"
        ],
        "Elevaciones laterales en máquina": [
            "elevaciones laterales maquina", "elevacion lateral en maquina",
            "machine lateral raise", "lateral raise machine"
        ],
        "Elevaciones frontales": [
            "elevacion frontal", "front raise", "front raises", "elevaciones frontales con mancuernas"
        ],
        "Jalón a la cara": [
            "jalon a la cara", "face pull", "face pulls", "tiron a la cara", "face pull en polea"
        ],
        "Pajaros con mancuernas": [
            "pajaros", "reverse fly", "rear delt fly", "aperturas inversas con mancuernas",
            "dumbbell reverse fly", "pajaros con mancuerna"
        ],
        "Aperturas inversas en maquina": [
            "aperturas inversas", "aperturas inversas maquina", "reverse pec deck",
            "rear delt machine", "machine reverse fly"
        ],
        "Aperturas inversas en polea": [
            "isololateral reverse fly", "aperturas inversas polea", "reverse fly en polea",
            "cable reverse fly", "reverse fly polea"
        ],
        "Curl en mancuerna": [
            "curl con mancuernas", "curl con mancuerna", "curl mancuerna", "dumbbell curl",
            "curl biceps con mancuernas", "curl alterno con mancuernas"
        ],
        "Curl con barra EZ": [
            "curl con barra", "curl ez", "ez bar curl", "barbell curl",
            "curl de biceps con barra", "curl barra"
        ],
        "Curl predicador": [
            "preacher curl", "curl scott", "curl en banco scott"
        ],
        "Curl en polea": [
            "curl polea", "cable curl", "curl en polea baja", "curl biceps en polea"
        ],
        "Curl araña": [
            "spider curl", "curl arana", "curl en banco inclinado prono"
        ],
        "Extensión de tríceps en polea": [
            "triceps pushdowns", "triceps pushdown", "pushdown", "extension de triceps",
            "extension de triceps en polea", "triceps en polea", "cable pushdown",
            "extension triceps polea"
        ],
        "Press cerrado": [
            "close grip bench press", "close grip press", "press banca cerrado",
            "press de banca cerrado", "press cerrado al pecho"
        ],
        "Press frances": [
            "press frances", "skull crusher", "skullcrusher", "press frances con barra",
            "extension de triceps tumbado"
        ],
        "Extensión de tríceps sobre la cabeza": [
            "extension tras nuca", "extension sobre la cabeza", "overhead extension",
            "overhead triceps extension", "triceps sobre cabeza",
            "extension tras nuca con mancuerna", "extension de triceps sobre la cabeza",
            "extension de triceps por encima de la cabeza", "extension de triceps sobre cabeza"
        ],
        "Curl de muneca": [
            "curl de muneca", "wrist curl", "curl muneca", "curl de munecas"
        ],
        "Curl invertido": [
            "reverse curl", "curl inverso", "curl con barra invertido"
        ],
        "Crunch en polea": [
            "crunch polea", "cable crunch", "abdominales en polea", "crunch con polea"
        ],
        "Elevacion de piernas colgado": [
            "elevacion de piernas", "hanging leg raise", "leg raise",
            "elevacion de piernas en barra", "elevaciones de piernas colgado"
        ],
        "Sentadilla libre": [
            "sentadilla", "squat", "back squat", "barbell squat",
            "sentadilla con barra", "sentadilla trasera"
        ],
        "Bulgaras": [
            "bulgaras", "bulgara", "split squat", "sentadilla bulgara",
            "bulgarian split squat", "zancada bulgara"
        ],
        "Prensa de piernas": [
            "prensa", "leg press", "prensa 45", "prensa inclinada"
        ],
        "Sentadilla en máquina": [
            "sentadilla hack", "hack squat", "hack", "sentadilla hack machine",
            "sentadilla maquina", "sentadilla guiada", "sentadilla en multipower"
        ],
        "Zancadas": [
            "zancada", "lunge", "lunges", "zancadas con mancuernas"
        ],
        "Extension de quadriceps": [
            "extension de quadriceps", "leg extension", "extension de piernas",
            "extension de cuadriceps en maquina"
        ],
        "Peso muerto rumano (RDL)": [
            "peso muerto rumano", "rdl", "romanian deadlift", "stiff leg deadlift",
            "peso muerto piernas rigidas"
        ],
        "Flexion de pierna estirado": [
            "curl femoral tumbado", "leg curl tumbado", "lying leg curl",
            "curl femoral estirado", "femoral tumbado"
        ],
        "Flexion de pierna sentado": [
            "curl femoral sentado", "seated leg curl", "femoral sentado", "leg curl sentado"
        ],
        "Hip thrust con barra": [
            "hip thrust", "empuje de cadera", "barbell hip thrust", "puente de gluteo con barra"
        ],
        "Patada de gluteo en polea": [
            "patada de gluteo", "glute kickback", "patada gluteo polea", "kickback de gluteo"
        ],
        "Abduccion en maquina": [
            "abduccion de cadera", "abductor en maquina", "hip abduction",
            "abduccion cadera maquina", "abductores"
        ],
        "Aduccion de cadera en maquina": [
            "aduccion de cadera", "hip adduction", "aductores en maquina", "aduccion en maquina"
        ],
        "Elevacion talones sentado": [
            "elevacion de talones sentado", "gemelos sentado", "seated calf raise",
            "elevacion de gemelos sentado"
        ],
        "Elevacion de talones de pie": [
            "elevacion de talones", "gemelos de pie", "standing calf raise",
            "elevacion de gemelos", "calf raise"
        ],
        // Cardio: los alias son nombres completos de máquina, nunca "remo"
        // suelto, para no fundir el ergómetro con los remos de espalda.
        "Bicicleta estática": [
            "bicicleta", "bici", "bici estatica", "bicicleta fija", "spinning",
            "exercise bike", "static bike", "bicicleta de spinning"
        ],
        "Cinta de correr": [
            "cinta", "treadmill", "cinta de caminar", "correr en cinta", "cinta andadora"
        ],
        "Subir escaleras": [
            "escaleras", "escalador", "maquina de escaleras", "stairmaster",
            "stair master", "stepmill", "stair climber"
        ],
        "Máquina de remar": [
            "maquina de remo", "remo ergometro", "ergometro", "remo indoor",
            "rowing machine", "rower"
        ],
        // Core isométrico: "plancha" a secas es la frontal, la lateral se
        // resuelve por su propio nombre.
        "Plancha frontal": [
            "plancha", "plancha abdominal", "plancha isometrica", "front plank", "plank"
        ],
        "Plancha lateral": [
            "planchas laterales", "side plank"
        ],
        "Hollow hold": [
            "hollow", "hollow body", "hollow body hold"
        ],
        "Dead bug": [
            "deadbug", "dead-bug", "bicho muerto"
        ],
        "Bird dog": [
            "birddog", "perro pajaro"
        ]
    ]

    /// Índice nombre normalizado → nombre canónico en castellano.
    private static let aliasIndex: [String: String] = {
        var index: [String: String] = [:]

        for canonical in canonicalGroups.keys.sorted() {
            index[normalize(canonical)] = canonical
        }

        for canonical in canonicalGroups.keys.sorted() {
            for alias in canonicalGroups[canonical] ?? [] {
                let key: String = normalize(alias)
                if index[key] == nil {
                    index[key] = canonical
                }
            }
        }

        // Los nombres canónicos siempre mandan sobre cualquier alias.
        for canonical in canonicalGroups.keys.sorted() {
            index[normalize(canonical)] = canonical
        }

        return index
    }()
}
