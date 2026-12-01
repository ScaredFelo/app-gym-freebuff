import Foundation

// MARK: - Origen de una serie

/// De dónde sale una serie del historial.
///
/// Las dos fuentes viven en dominios de identidad distintos: un
/// `WorkoutSetLog` es el registro individual persistido y un `WorkoutSetRecord`
/// es la copia serializada al cerrar la sesión. La vista las presenta juntas,
/// pero el origen se conserva para no confundirlas ni inventar que un respaldo
/// serializado es un registro individual.
enum WorkoutHistorySetSource: Equatable {
    case log
    case serializedRecord
}

// MARK: - Diagnóstico de identidad

/// Una de las versiones en conflicto de una serie del historial.
///
/// Conserva el UUID persistido y los valores tal cual: no se inventa ninguna
/// identidad nueva para representar el conflicto.
struct WorkoutHistorySetVariant: Equatable {
    let id: UUID
    let weight: Double
    let reps: Int
    let setNumber: Int
    let completedAt: Date?
    let source: WorkoutHistorySetSource
    /// Nombre histórico del ejercicio del registro, si se conoce.
    let label: String
}

/// Conflicto o ambigüedad detectada al reconstruir una serie.
///
/// No sustituye a la serie: la acompaña para que la pantalla pueda mostrar que
/// la identidad no era inequívoca sin descartar ninguna versión.
struct WorkoutHistorySetConflict: Equatable {

    enum Kind: Equatable {
        /// Dos registros serializados comparten UUID con contenidos distintos.
        case sharedIdentity
        /// Varios logs encajan con la misma serie serializada dentro de la
        /// tolerancia temporal: no se elige ninguno.
        case ambiguousTemporalMatch(candidates: Int)
        /// Un único candidato temporal, pero con peso o repeticiones distintos.
        case divergentValues(candidates: Int)
    }

    var kind: Kind
    var variants: [WorkoutHistorySetVariant]

    init(kind: Kind, variants: [WorkoutHistorySetVariant]) {
        self.kind = kind
        self.variants = variants
    }

    /// Añade una versión sin repetir la misma identidad con el mismo contenido.
    mutating func add(_ variant: WorkoutHistorySetVariant) {
        let exists: Bool = variants.contains { (existing: WorkoutHistorySetVariant) -> Bool in
            return existing.id == variant.id
                && existing.setNumber == variant.setNumber
                && existing.reps == variant.reps
                && existing.weight == variant.weight
                && existing.completedAt == variant.completedAt
        }
        guard !exists else { return }
        variants.append(variant)
    }
}

// MARK: - Series de una sesión pasada

/// Una serie con los valores tal y como quedaron registrados en la sesión.
///
/// Es una copia de solo lectura: no retiene ni modifica el `WorkoutSetLog` ni
/// el `WorkoutSetRecord` del que procede.
struct WorkoutHistorySetDetail: Identifiable, Equatable {
    let id: UUID
    let setNumber: Int
    let reps: Int
    let weight: Double
    let isCompleted: Bool
    let completedAt: Date?
    /// Fuente real de la serie. Por defecto, el registro individual.
    let source: WorkoutHistorySetSource
    /// Conflicto o ambigüedad detectada. `nil` en el caso normal.
    var conflict: WorkoutHistorySetConflict?

    init(
        id: UUID,
        setNumber: Int,
        reps: Int,
        weight: Double,
        isCompleted: Bool,
        completedAt: Date?,
        source: WorkoutHistorySetSource = .log,
        conflict: WorkoutHistorySetConflict? = nil
    ) {
        self.id = id
        self.setNumber = setNumber
        self.reps = reps
        self.weight = weight
        self.isCompleted = isCompleted
        self.completedAt = completedAt
        self.source = source
        self.conflict = conflict
    }
}

// MARK: - Ejercicio de una sesión pasada

/// Un ejercicio de la sesión con sus series individuales, en el orden en que
/// se realizó.
struct WorkoutHistoryExerciseDetail: Identifiable, Equatable {
    let id: UUID

    /// Nombre registrado al terminar la sesión. Nunca se sustituye por el
    /// nombre actual del catálogo aunque el ejercicio se haya renombrado
    /// después.
    let name: String

    /// Clasificación principal del ejercicio, cuando todavía se puede resolver.
    let muscleGroup: MuscleGroup?

    /// Unidad con la que se registraron las series. `nil` cuando el ejercicio
    /// ya no existe y la sesión solo conserva los registros serializados.
    let trackingMode: ExerciseTrackingMode?

    let sets: [WorkoutHistorySetDetail]
}

// MARK: - Historial completo

/// Historial completo y de solo lectura de una sesión pasada.
struct WorkoutHistorySessionDetail: Equatable {
    let routineName: String
    let startDate: Date
    let endDate: Date?
    let exercises: [WorkoutHistoryExerciseDetail]

    /// Duración real de la sesión, solo si la sesión se cerró.
    var duration: TimeInterval? {
        guard let endDate: Date else { return nil }
        return max(0.0, endDate.timeIntervalSince(startDate))
    }

    /// Número total de ejercicios distintos registrados.
    var exerciseCount: Int {
        return exercises.count
    }

    /// Series registradas, completadas o no.
    var setCount: Int {
        return exercises.reduce(0) { (total: Int, exercise: WorkoutHistoryExerciseDetail) -> Int in
            return total + exercise.sets.count
        }
    }

    /// Series completadas.
    var completedSetCount: Int {
        return exercises.reduce(0) { (total: Int, exercise: WorkoutHistoryExerciseDetail) -> Int in
            return total + exercise.sets.filter { (set: WorkoutHistorySetDetail) -> Bool in
                return set.isCompleted
            }.count
        }
    }

    /// Series con conflicto o ambigüedad de identidad detectados.
    var conflictingSetCount: Int {
        return exercises.reduce(0) { (total: Int, exercise: WorkoutHistoryExerciseDetail) -> Int in
            return total + exercise.sets.filter { (set: WorkoutHistorySetDetail) -> Bool in
                return set.conflict != nil
            }.count
        }
    }

    /// `true` si la sesión no registró ningún ejercicio (descanso o sesión
    /// vacía): la pantalla no inventa contenido.
    var isEmpty: Bool {
        return exercises.isEmpty
    }

    var displayRoutineName: String {
        let trimmed: String = routineName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Entrenamiento" : trimmed
    }
}

// MARK: - Presentación de los valores

/// Formato de los valores de una serie según el modo de seguimiento real del
/// ejercicio. No convierte repeticiones en kilos ni inventa un peso en los
/// ejercicios medidos en tiempo.
enum WorkoutHistoryValueFormat {

    /// Valor de la serie: repeticiones, mm:ss o minutos.
    static func valueText(reps: Int, trackingMode: ExerciseTrackingMode?) -> String {
        let value: Int = max(0, reps)

        guard let trackingMode: ExerciseTrackingMode else {
            return "\(value)"
        }

        switch trackingMode {
        case .reps:
            return "\(value)"
        case .seconds:
            return String(format: "%02d:%02d", value / 60, value % 60)
        case .minutes:
            return "\(value) min"
        }
    }

    /// Peso levantado. En los ejercicios medidos en tiempo no hay peso que
    /// mostrar, así que se deja un guion en lugar de un cero ficticio.
    static func weightText(weight: Double, trackingMode: ExerciseTrackingMode?) -> String {
        if let trackingMode: ExerciseTrackingMode, trackingMode.isTimeBased {
            return "—"
        }
        guard weight > 0 else { return "—" }

        let rounded: Double = (weight * 10.0).rounded() / 10.0
        if rounded == rounded.rounded() {
            return String(format: "%.0f kg", rounded)
        }
        return String(format: "%.1f kg", rounded)
    }

    /// Cabecera de la columna de valores.
    static func unitLabel(trackingMode: ExerciseTrackingMode?) -> String {
        guard let trackingMode: ExerciseTrackingMode else { return "VALOR" }

        switch trackingMode {
        case .reps:
            return "REPS"
        case .seconds:
            return "SEG"
        case .minutes:
            return "MIN"
        }
    }

    /// Estado de la serie.
    static func stateText(isCompleted: Bool) -> String {
        return isCompleted ? "OK" : "—"
    }
}

// MARK: - Construcción del historial

/// Reconstruye lo que se hizo en una sesión pasada a partir de los registros
/// históricos reales.
///
/// **Fuentes y prioridad.** `WorkoutSetLog` es la fuente principal de las
/// series individuales. `WorkoutExerciseRecord`/`WorkoutSetRecord` aportan el
/// nombre histórico, la identidad de un ejercicio que ya no se puede resolver
/// y las series que no tienen registro individual. El respaldo se aplica
/// **ejercicio a ejercicio**, no solo cuando la sesión entera carece de logs:
/// un ejercicio sin logs no desaparece porque otro ejercicio de la misma
/// sesión sí los tenga.
///
/// **Identidad de agrupación.** En este orden: la aparición de rutina
/// (`routineExerciseID`), el ejercicio de catálogo (`Exercise.id`), el
/// `WorkoutExerciseRecord` que contiene la serie de forma inequívoca y, si no
/// existe ninguna de las anteriores, la propia serie. Nunca se usa una clave
/// compartida para todos los ejercicios sin identificar: dos registros sin
/// identidad permanecen en bloques separados en lugar de mezclarse.
///
/// **Series.** Cada serie se cuenta una sola vez. Se deduplica por
/// `WorkoutSetLog.id` y, cuando el identificador serializado pertenece a otro
/// dominio, por número de serie y misma marca de finalización. Nunca se
/// deduplica por peso y repeticiones: dos series distintas con los mismos
/// valores se conservan.
///
/// La construcción es de solo lectura: no crea, modifica ni guarda nada.
enum WorkoutHistoryDetailBuilder {

    /// Margen con el que se reconoce la misma serie por su instante de
    /// finalización cuando el UUID no es comparable entre las dos fuentes.
    /// Los registros serializados guardan el instante exacto del log, así que
    /// el margen solo absorbe diferencias de redondeo.
    private static let completionTolerance: TimeInterval = 2.0

    static func detail(for session: WorkoutSession) -> WorkoutHistorySessionDetail {
        let records: [WorkoutExerciseRecord] = session.exerciseRecords.sorted {
            (lhs: WorkoutExerciseRecord, rhs: WorkoutExerciseRecord) -> Bool in
            if lhs.exerciseStartTime != rhs.exerciseStartTime {
                return lhs.exerciseStartTime < rhs.exerciseStartTime
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        let nameBySetID: [UUID: String] = historicalNameBySetID(records)
        let nameByAppearanceID: [UUID: String] = historicalNameByAppearanceID(records)

        let groups: [LogGroup] = logGroups(session: session, records: records)
        let recordGroupIndex: [UUID: Int] = link(records: records, groups: groups)

        var entries: [ExerciseEntry] = []
        var sequence: Int = 0

        for (index, group) in groups.enumerated() {
            let linkedRecords: [WorkoutExerciseRecord] = records.filter {
                (record: WorkoutExerciseRecord) -> Bool in
                return recordGroupIndex[record.id] == index
            }
            entries.append(
                exerciseEntry(
                    group: group,
                    records: linkedRecords,
                    nameBySetID: nameBySetID,
                    nameByAppearanceID: nameByAppearanceID,
                    sequence: sequence
                )
            )
            sequence += 1
        }

        // Ejercicios que solo existen en los registros serializados: sesiones
        // antiguas completas y ejercicios sin logs de una sesión mixta. Se
        // conservan tal cual, sin atribuirles un peso o un modo que no consten.
        for record in records where recordGroupIndex[record.id] == nil {
            entries.append(recordEntry(record, sequence: sequence))
            sequence += 1
        }

        entries.sort { (lhs: ExerciseEntry, rhs: ExerciseEntry) -> Bool in
            if lhs.orderDate != rhs.orderDate {
                return lhs.orderDate < rhs.orderDate
            }
            return lhs.sequence < rhs.sequence
        }

        return WorkoutHistorySessionDetail(
            routineName: session.routineName,
            startDate: session.startDate,
            endDate: session.endDate,
            exercises: entries.map { (entry: ExerciseEntry) -> WorkoutHistoryExerciseDetail in
                return entry.detail
            }
        )
    }

    // MARK: Agrupación de los registros individuales

    /// Bloque de ejecución reconstruido desde los `WorkoutSetLog`.
    private struct LogGroup {
        let appearanceID: UUID?
        let exerciseID: UUID?
        /// Registro serializado que contiene la serie de forma inequívoca.
        let recordID: UUID?
        var logs: [WorkoutSetLog]

        var firstDate: Date {
            return logs.map { (log: WorkoutSetLog) -> Date in log.date }.min() ?? .distantPast
        }

        var lastDate: Date {
            return logs.map { (log: WorkoutSetLog) -> Date in log.date }.max() ?? .distantPast
        }
    }

    /// Identidad de una serie sin relaciones: puede apoyarse en el registro
    /// serializado que la contiene, pero nunca en una clave común.
    private struct GroupIdentity {
        let key: String
        let exerciseID: UUID?
        let recordID: UUID?
    }

    private static func logGroups(
        session: WorkoutSession,
        records: [WorkoutExerciseRecord]
    ) -> [LogGroup] {
        let orderedLogs: [WorkoutSetLog] = session.setsCompleted.sorted {
            (lhs: WorkoutSetLog, rhs: WorkoutSetLog) -> Bool in
            if lhs.date != rhs.date {
                return lhs.date < rhs.date
            }
            return (lhs.setNumber ?? 0) < (rhs.setNumber ?? 0)
        }

        var groups: [LogGroup] = []
        var indexByKey: [String: Int] = [:]
        var seenLogIDs: Set<UUID> = Set<UUID>()

        for log in orderedLogs {
            // Una serie solo puede aparecer una vez, venga por la relación que
            // venga.
            guard seenLogIDs.insert(log.id).inserted else { continue }

            let identity: GroupIdentity = groupingIdentity(for: log, records: records)
            if let index: Int = indexByKey[identity.key] {
                groups[index].logs.append(log)
                continue
            }

            indexByKey[identity.key] = groups.count
            groups.append(
                LogGroup(
                    appearanceID: log.routineExerciseID,
                    exerciseID: identity.exerciseID,
                    recordID: identity.recordID,
                    logs: [log]
                )
            )
        }

        return groups
    }

    /// Identidad de agrupación de un registro individual.
    private static func groupingIdentity(
        for log: WorkoutSetLog,
        records: [WorkoutExerciseRecord]
    ) -> GroupIdentity {
        // 1. La aparición de rutina: dos bloques distintos del mismo ejercicio
        //    nunca se mezclan.
        if let appearanceID: UUID = log.routineExerciseID {
            return GroupIdentity(
                key: "appearance:" + appearanceID.uuidString,
                exerciseID: log.exercise?.id,
                recordID: nil
            )
        }

        // 2. El ejercicio de catálogo, sin sustituirlo por el nombre.
        if let exerciseID: UUID = log.exercise?.id {
            return GroupIdentity(
                key: "exercise:" + exerciseID.uuidString,
                exerciseID: exerciseID,
                recordID: nil
            )
        }

        // 3. El registro serializado que contiene la serie y solo uno: su
        //    identidad (y su ejercicio) son la única referencia estable.
        if let record: WorkoutExerciseRecord = unambiguousRecord(containing: log.date, in: records) {
            if let exerciseID: UUID = record.exerciseID {
                return GroupIdentity(
                    key: "exercise:" + exerciseID.uuidString,
                    exerciseID: exerciseID,
                    recordID: record.id
                )
            }
            return GroupIdentity(
                key: "record:" + record.id.uuidString,
                exerciseID: nil,
                recordID: record.id
            )
        }

        // 4. Sin ninguna referencia: la serie queda aislada. No se agrupa con
        //    otras series desconocidas ni se inventa un identificador.
        return GroupIdentity(
            key: "log:" + log.id.uuidString,
            exerciseID: nil,
            recordID: nil
        )
    }

    /// Registro serializado que contiene la fecha indicada. Solo se devuelve
    /// cuando la correspondencia es inequívoca.
    private static func unambiguousRecord(
        containing date: Date,
        in records: [WorkoutExerciseRecord]
    ) -> WorkoutExerciseRecord? {
        let matches: [WorkoutExerciseRecord] = records.filter {
            (record: WorkoutExerciseRecord) -> Bool in
            let start: Date = min(record.exerciseStartTime, record.exerciseEndTime)
            let end: Date = max(record.exerciseStartTime, record.exerciseEndTime)
            return date >= start && date <= end
        }
        return matches.count == 1 ? matches[0] : nil
    }

    // MARK: Correspondencia entre bloques y registros serializados

    /// Índice del bloque de logs al que pertenece cada registro serializado.
    /// Los registros sin correspondencia inequívoca no aparecen y se muestran
    /// como bloque propio.
    private static func link(
        records: [WorkoutExerciseRecord],
        groups: [LogGroup]
    ) -> [UUID: Int] {
        guard !records.isEmpty, !groups.isEmpty else { return [:] }

        let groupLogIDs: [Set<UUID>] = groups.map { (group: LogGroup) -> Set<UUID> in
            return Set(group.logs.map { (log: WorkoutSetLog) -> UUID in log.id })
        }

        var result: [UUID: Int] = [:]

        for record in records {
            let recordSetIDs: Set<UUID> = Set(record.sets.map { (set: WorkoutSetRecord) -> UUID in set.id })
            var bestScore: Int = 0
            var bestIndex: Int? = nil
            var ties: Int = 0

            for index in groups.indices {
                let score: Int = matchScore(
                    record: record,
                    recordSetIDs: recordSetIDs,
                    group: groups[index],
                    groupLogIDs: groupLogIDs[index]
                )
                guard score > 0 else { continue }

                if score > bestScore {
                    bestScore = score
                    bestIndex = index
                    ties = 0
                } else if score == bestScore {
                    ties += 1
                }
            }

            // Una correspondencia ambigua no se resuelve a la fuerza: el
            // registro se conserva como bloque propio en lugar de mezclarse
            // con otro ejercicio.
            guard bestScore > 0, ties == 0, let index: Int = bestIndex else { continue }
            result[record.id] = index
        }

        return result
    }

    /// Puntuación de la correspondencia entre un registro serializado y un
    /// bloque de logs. Cero significa que no hay correspondencia.
    private static func matchScore(
        record: WorkoutExerciseRecord,
        recordSetIDs: Set<UUID>,
        group: LogGroup,
        groupLogIDs: Set<UUID>
    ) -> Int {
        // Mismo dominio de identidad: alguna serie es literalmente la misma.
        if !recordSetIDs.isDisjoint(with: groupLogIDs) {
            return 5
        }
        // La serie resolvió su identidad a través de este registro.
        if let recordID: UUID = group.recordID, recordID == record.id {
            return 4
        }
        // El registro se construyó con la identidad de la aparición.
        if let appearanceID: UUID = group.appearanceID, appearanceID == record.id {
            return 4
        }

        let overlaps: Bool = windowsOverlap(group: group, record: record)

        if let groupExerciseID: UUID = group.exerciseID,
           let recordExerciseID: UUID = record.exerciseID,
           groupExerciseID == recordExerciseID {
            return overlaps ? 3 : 2
        }

        // El nombre histórico se usa solo cuando ninguna de las dos fuentes
        // tiene identificador y el bloque comparte franja horaria: dos
        // ejercicios con el mismo nombre nunca se unen por el nombre solo.
        guard group.exerciseID == nil, record.exerciseID == nil, overlaps else { return 0 }
        let groupName: String = historicalName(
            for: group.logs[0],
            nameBySetID: [UUID: String](),
            nameByAppearanceID: [UUID: String]()
        )
        guard !groupName.isEmpty else { return 0 }
        return normalizedName(groupName) == normalizedName(record.exerciseName) ? 2 : 0
    }

    private static func windowsOverlap(group: LogGroup, record: WorkoutExerciseRecord) -> Bool {
        let recordStart: Date = min(record.exerciseStartTime, record.exerciseEndTime)
        let recordEnd: Date = max(record.exerciseStartTime, record.exerciseEndTime)
        return group.firstDate <= recordEnd && recordStart <= group.lastDate
    }

    private static func normalizedName(_ name: String) -> String {
        return name
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "es_ES"))
            .split(whereSeparator: { (character: Character) -> Bool in
                return character.isWhitespace
            })
            .joined(separator: " ")
    }

    // MARK: Bloques del historial

    private struct ExerciseEntry {
        let detail: WorkoutHistoryExerciseDetail
        let orderDate: Date
        let sequence: Int
    }

    private static func exerciseEntry(
        group: LogGroup,
        records: [WorkoutExerciseRecord],
        nameBySetID: [UUID: String],
        nameByAppearanceID: [UUID: String],
        sequence: Int
    ) -> ExerciseEntry {
        let first: WorkoutSetLog = group.logs[0]
        let name: String = historicalName(
            for: first,
            record: records.first,
            nameBySetID: nameBySetID,
            nameByAppearanceID: nameByAppearanceID
        )
        let exercise: Exercise? = group.logs.compactMap { (log: WorkoutSetLog) -> Exercise? in
            return log.exercise
        }.first

        // La identidad del bloque: la aparición de rutina, el ejercicio de
        // catálogo (aunque ya no exista como objeto), el registro serializado
        // que la recuperó o, en último caso, la propia serie.
        let identifier: UUID = group.appearanceID
            ?? exercise?.id
            ?? group.exerciseID
            ?? records.first?.id
            ?? first.id

        return ExerciseEntry(
            detail: WorkoutHistoryExerciseDetail(
                id: identifier,
                name: name,
                muscleGroup: exercise?.muscleGroup,
                trackingMode: exercise?.trackingMode,
                sets: mergedSets(logs: group.logs, records: records)
            ),
            orderDate: first.date,
            sequence: sequence
        )
    }

    private static func recordEntry(_ record: WorkoutExerciseRecord, sequence: Int) -> ExerciseEntry {
        let sets: [WorkoutHistorySetDetail] = sortedRecordSets(record.sets).map {
            (set: WorkoutSetRecord) -> WorkoutHistorySetDetail in
            return WorkoutHistorySetDetail(
                id: set.id,
                setNumber: set.setNumber,
                reps: set.reps,
                weight: set.weight,
                isCompleted: true,
                completedAt: set.setCompletedTime,
                source: .serializedRecord
            )
        }

        return ExerciseEntry(
            detail: WorkoutHistoryExerciseDetail(
                id: record.id,
                name: record.exerciseName,
                muscleGroup: nil,
                trackingMode: nil,
                sets: sets
            ),
            orderDate: record.exerciseStartTime,
            sequence: sequence
        )
    }

    /// Series del bloque: los logs tal cual y, a continuación, las series que
    /// solo existen en el respaldo serializado. El orden final es el de
    /// ejecución real.
    private static func mergedSets(
        logs: [WorkoutSetLog],
        records: [WorkoutExerciseRecord]
    ) -> [WorkoutHistorySetDetail] {
        struct Entry {
            var detail: WorkoutHistorySetDetail
            let time: Date
            let sequence: Int
        }

        var entries: [Entry] = []
        // Índice de la entrada de cada log del grupo: la identidad de una serie
        // serializada se comprueba contra todo el grupo, no contra un registro.
        var logEntryIndexByID: [UUID: Int] = [:]

        for (index, log) in logs.enumerated() {
            logEntryIndexByID[log.id] = index
            entries.append(
                Entry(
                    detail: WorkoutHistorySetDetail(
                        id: log.id,
                        setNumber: log.setNumber ?? (index + 1),
                        reps: log.reps,
                        weight: log.weight,
                        isCompleted: log.isCompleted,
                        completedAt: log.date,
                        source: .log
                    ),
                    time: log.date,
                    sequence: index
                )
            )
        }

        var sequence: Int = logs.count
        // UUID de las series serializadas ya incorporadas en el grupo, vengan
        // del registro que vengan. Es el control global que impide añadir dos
        // veces la misma identidad serializada.
        var serializedEntryIndexByID: [UUID: Int] = [:]

        // Registra el conflicto sobre una serie ya incorporada sin duplicarla
        // y sin descartar ninguna versión.
        func attach(
            _ kind: WorkoutHistorySetConflict.Kind,
            variants: [WorkoutHistorySetVariant],
            to index: Int
        ) {
            if entries[index].detail.conflict == nil {
                entries[index].detail.conflict = WorkoutHistorySetConflict(kind: kind, variants: variants)
            } else {
                entries[index].detail.conflict?.kind = kind
                for variant in variants {
                    entries[index].detail.conflict?.add(variant)
                }
            }
        }

        for record in records {
            for set in sortedRecordSets(record.sets) {
                // 1. El mismo UUID serializado ya se incorporó desde otro
                //    registro del grupo.
                if let existingIndex: Int = serializedEntryIndexByID[set.id] {
                    // Mismo contenido: una única representación. Contenido
                    // distinto: conflicto explícito con todas las versiones.
                    guard !sameContent(entries[existingIndex].detail, set) else { continue }
                    attach(
                        .sharedIdentity,
                        variants: [
                            variant(of: entries[existingIndex].detail, label: ""),
                            variant(for: set, label: record.exerciseName)
                        ],
                        to: existingIndex
                    )
                    continue
                }

                // 2. La identidad manda: el UUID ya existe en los logs del
                //    grupo. No se añade otra representación; si los valores
                //    guardados difieren, se deja constancia del desvío.
                if let logIndex: Int = logEntryIndexByID[set.id] {
                    if !sameValues(logs[logIndex], set) {
                        attach(
                            .divergentValues(candidates: 1),
                            variants: [
                                variant(for: logs[logIndex], label: ""),
                                variant(for: set, label: record.exerciseName)
                            ],
                            to: logIndex
                        )
                    }
                    continue
                }

                var detail: WorkoutHistorySetDetail = WorkoutHistorySetDetail(
                    id: set.id,
                    setNumber: set.setNumber,
                    reps: set.reps,
                    weight: set.weight,
                    isCompleted: true,
                    completedAt: set.setCompletedTime,
                    source: .serializedRecord
                )

                // 3. Correspondencia temporal: solo sustituye a la identidad
                //    cuando hay un candidato único y los valores son
                //    coherentes. Con varios candidatos no se elige ninguno.
                switch temporalMatch(for: set, among: logs) {
                case .none:
                    break
                case .single(let logIndex):
                    guard !sameValues(logs[logIndex], set) else { continue }
                    detail.conflict = WorkoutHistorySetConflict(
                        kind: .divergentValues(candidates: 1),
                        variants: [
                            variant(for: logs[logIndex], label: ""),
                            variant(for: set, label: record.exerciseName)
                        ]
                    )
                case .ambiguous(let candidates):
                    detail.conflict = WorkoutHistorySetConflict(
                        kind: .ambiguousTemporalMatch(candidates: candidates.count),
                        variants: candidates.map { (index: Int) -> WorkoutHistorySetVariant in
                            return variant(for: logs[index], label: "")
                        }
                    )
                }

                entries.append(
                    Entry(detail: detail, time: set.setCompletedTime, sequence: sequence)
                )
                sequence += 1
                serializedEntryIndexByID[set.id] = entries.count - 1
            }
        }

        entries.sort { (lhs: Entry, rhs: Entry) -> Bool in
            if lhs.time != rhs.time {
                return lhs.time < rhs.time
            }
            return lhs.sequence < rhs.sequence
        }

                return entries.map { (entry: Entry) -> WorkoutHistorySetDetail in
            return entry.detail
        }
    }

    // MARK: Correspondencia de series

    /// Resultado de buscar logs que puedan representar una serie serializada.
    /// La tolerancia temporal es solo un criterio auxiliar: distingue entre no
    /// tener candidatos, tener exactamente uno y tener varios.
    private enum TemporalMatch {
        case none
        case single(Int)
        case ambiguous([Int])
    }

    private static func temporalMatch(
        for set: WorkoutSetRecord,
        among logs: [WorkoutSetLog]
    ) -> TemporalMatch {
        var candidates: [Int] = []
        for (index, log) in logs.enumerated() {
            guard sameInstant(log.date, set.setCompletedTime) else { continue }
            let logSetNumber: Int = log.setNumber ?? (index + 1)
            guard logSetNumber == set.setNumber else { continue }
            candidates.append(index)
        }

        if candidates.isEmpty { return .none }
        if candidates.count == 1 { return .single(candidates[0]) }
        return .ambiguous(candidates)
    }

    private static func sameInstant(_ lhs: Date, _ rhs: Date) -> Bool {
        return abs(lhs.timeIntervalSince(rhs)) <= completionTolerance
    }

    private static func sameInstant(_ lhs: Date?, _ rhs: Date) -> Bool {
        guard let lhs: Date else { return false }
        return sameInstant(lhs, rhs)
    }

    /// Peso y repeticiones. Solo comprueba la coherencia de una correspondencia
    /// ya demostrada por la identidad o por un candidato temporal único; nunca
    /// se usa para deduplicar por sí solo.
    private static func sameValues(_ lhs: WorkoutSetLog, _ rhs: WorkoutSetRecord) -> Bool {
        return lhs.reps == rhs.reps && abs(lhs.weight - rhs.weight) < 0.0001
    }

    private static func sameContent(_ detail: WorkoutHistorySetDetail, _ set: WorkoutSetRecord) -> Bool {
        guard detail.reps == set.reps,
              abs(detail.weight - set.weight) < 0.0001,
              detail.setNumber == set.setNumber else {
            return false
        }
        return sameInstant(detail.completedAt, set.setCompletedTime)
    }

    private static func variant(for log: WorkoutSetLog, label: String) -> WorkoutHistorySetVariant {
        return WorkoutHistorySetVariant(
            id: log.id,
            weight: log.weight,
            reps: log.reps,
            setNumber: log.setNumber ?? 0,
            completedAt: log.date,
            source: .log,
            label: label
        )
    }

    private static func variant(for set: WorkoutSetRecord, label: String) -> WorkoutHistorySetVariant {
        return WorkoutHistorySetVariant(
            id: set.id,
            weight: set.weight,
            reps: set.reps,
            setNumber: set.setNumber,
            completedAt: set.setCompletedTime,
            source: .serializedRecord,
            label: label
        )
    }

    private static func variant(of detail: WorkoutHistorySetDetail, label: String) -> WorkoutHistorySetVariant {
        return WorkoutHistorySetVariant(
            id: detail.id,
            weight: detail.weight,
            reps: detail.reps,
            setNumber: detail.setNumber,
            completedAt: detail.completedAt,
            source: detail.source,
            label: label
        )
    }

    private static func sortedRecordSets(_ sets: [WorkoutSetRecord]) -> [WorkoutSetRecord] {
        return sets.sorted { (lhs: WorkoutSetRecord, rhs: WorkoutSetRecord) -> Bool in
            if lhs.setCompletedTime != rhs.setCompletedTime {
                return lhs.setCompletedTime < rhs.setCompletedTime
            }
            return lhs.setNumber < rhs.setNumber
        }
    }

    // MARK: Nombre histórico

    /// Nombre histórico del ejercicio. Se prefiere el que se guardó en la
    /// sesión; el nombre actual del catálogo solo se usa cuando la sesión no
    /// conserva ningún registro serializado.
    private static func historicalName(
        for log: WorkoutSetLog,
        record: WorkoutExerciseRecord? = nil,
        nameBySetID: [UUID: String],
        nameByAppearanceID: [UUID: String]
    ) -> String {
        if let name: String = nameBySetID[log.id], !name.isEmpty {
            return name
        }
        if let appearanceID: UUID = log.routineExerciseID,
           let name: String = nameByAppearanceID[appearanceID],
           !name.isEmpty {
            return name
        }
        if let name: String = record?.exerciseName, !name.isEmpty {
            return name
        }
        if let name: String = log.exercise?.name, !name.isEmpty {
            return name
        }
        return "Ejercicio"
    }

    private static func historicalNameBySetID(_ records: [WorkoutExerciseRecord]) -> [UUID: String] {
        var names: [UUID: String] = [:]
        for record in records {
            for set in record.sets where !record.exerciseName.isEmpty {
                names[set.id] = record.exerciseName
            }
        }
        return names
    }

    private static func historicalNameByAppearanceID(_ records: [WorkoutExerciseRecord]) -> [UUID: String] {
        var names: [UUID: String] = [:]
        for record in records where !record.exerciseName.isEmpty {
            names[record.id] = record.exerciseName
        }
        return names
    }
}
