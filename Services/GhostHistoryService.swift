import Foundation
import SwiftData

// MARK: - Referencias históricas (GHOST)

/// Marca histórica de una serie concreta de un ejercicio de catálogo.
///
/// Es un valor puro: no guarda referencias a objetos de SwiftData, así que se
/// puede comparar, cachear y comprobar en pruebas sin tocar la base de datos.
public struct GhostReference: Equatable, Hashable {
    /// Número de serie dentro de la sesión de referencia (1, 2, 3...).
    public let setNumber: Int
    public let weight: Double
    public let reps: Int
    /// Momento real en que se registró la serie de referencia.
    public let recordedAt: Date
    /// Sesión de la que procede la marca. Siempre es una sesión anterior y
    /// cerrada: nunca la sesión en curso.
    public let sessionID: UUID

    public init(
        setNumber: Int,
        weight: Double,
        reps: Int,
        recordedAt: Date,
        sessionID: UUID
    ) {
        self.setNumber = setNumber
        self.weight = weight
        self.reps = reps
        self.recordedAt = recordedAt
        self.sessionID = sessionID
    }
}

/// Copia en valor de un `WorkoutSetLog` con solo los campos que intervienen en
/// el cálculo del GHOST.
///
/// Permite separar la obtención de datos (una única consulta con SwiftData) del
/// cálculo puro, que se puede probar con datos sintéticos.
public struct GhostHistoryRecord: Equatable, Hashable {
    public let id: UUID
    public let exerciseID: UUID?
    public let sessionID: UUID?
    public let sessionEndDate: Date?
    public let setNumber: Int?
    public let weight: Double
    public let reps: Int
    public let isCompleted: Bool
    public let date: Date

    public init(
        id: UUID,
        exerciseID: UUID?,
        sessionID: UUID?,
        sessionEndDate: Date?,
        setNumber: Int?,
        weight: Double,
        reps: Int,
        isCompleted: Bool,
        date: Date
    ) {
        self.id = id
        self.exerciseID = exerciseID
        self.sessionID = sessionID
        self.sessionEndDate = sessionEndDate
        self.setNumber = setNumber
        self.weight = weight
        self.reps = reps
        self.isCompleted = isCompleted
        self.date = date
    }

    /// Instantánea de solo lectura del registro persistido. No lo modifica.
    public init(log: WorkoutSetLog) {
        self.init(
            id: log.id,
            exerciseID: log.exercise?.id,
            sessionID: log.session?.id,
            sessionEndDate: log.session?.endDate,
            setNumber: log.setNumber,
            weight: log.weight,
            reps: log.reps,
            isCompleted: log.isCompleted,
            date: log.date
        )
    }
}

// MARK: - Servicio

/// Criterio único del historial GHOST de AppGym.
///
/// ## Qué devuelve
///
/// Las referencias de las series de **la última sesión anterior válida** que
/// contenga el ejercicio, emparejadas por `setNumber`. Es decir: la serie 1 del
/// entrenamiento actual solo puede mirar la serie 1 de esa sesión; la serie 3
/// no tiene referencia si la sesión de referencia solo registró dos series.
///
/// ## Identidad
///
/// La búsqueda se hace por `Exercise.id` (ejercicio de catálogo). El
/// `RoutineExercise.id` identifica una aparición concreta dentro de una rutina y
/// **no** se usa como filtro: el mismo ejercicio en PUSH y en UPPER comparte
/// historial.
///
/// ## Política de registros antiguos (no destructiva)
///
/// | Campo histórico | Tratamiento |
/// |---|---|
/// | `routineExerciseID == nil` | Se acepta si el resto del registro es válido. |
/// | `routineExerciseID` de otra rutina | Se acepta si coincide `Exercise.id`. |
/// | `setNumber == nil` | No se asocia a ninguna serie (no se inventa el número), pero la sesión **sí** cuenta como candidata. |
/// | `session == nil` | Se excluye: no hay sesión válida que verificar. |
/// | `isCompleted == false` | Se excluye. |
/// | Sesión sin `endDate` | Se excluye como referencia. |
/// | Registro posterior al inicio actual | Se excluye. |
///
/// Los registros descartados como referencia **siguen intactos** en SwiftData:
/// esto es una lectura, nunca una migración ni un borrado.
public enum GhostHistoryService {

    /// Referencias de un ejercicio a partir de las instantáneas del historial.
    ///
    /// - Parameters:
    ///   - exerciseID: ejercicio de catálogo (`Exercise.id`).
    ///   - records: historial completo (o suficientemente amplio) en valores.
    ///   - currentSessionID: sesión en curso, que nunca es su propia referencia.
    ///   - currentStartDate: inicio del entrenamiento actual. Una sesión solo es
    ///     elegible si terminó antes o en ese instante, y cada registro solo si
    ///     se completó antes.
    /// - Returns: referencias ordenadas por `setNumber`, sin huecos rellenados.
    public static func references(
        forExerciseID exerciseID: UUID,
        records: [GhostHistoryRecord],
        currentSessionID: UUID,
        currentStartDate: Date
    ) -> [GhostReference] {
        let exerciseRecords: [GhostHistoryRecord] = records.filter { (record: GhostHistoryRecord) -> Bool in
            return record.exerciseID == exerciseID
        }
        return references(
            for: exerciseRecords,
            currentSessionID: currentSessionID,
            currentStartDate: currentStartDate
        )
    }

    /// Variante interna que trabaja solo con los registros del ejercicio.
    ///
    /// El orden es deliberado: primero se decide **qué sesión** es la última
    /// válida y solo después se asocian sus series. Así una sesión reciente
    /// cuyos registros no tienen `setNumber` sigue prevaleciendo y deja las
    /// series sin ghost, en lugar de retroceder a una sesión más antigua.
    private static func references(
        for records: [GhostHistoryRecord],
        currentSessionID: UUID,
        currentStartDate: Date
    ) -> [GhostReference] {
        var sessions: [UUID: [GhostHistoryRecord]] = [:]

        for record in records {
            guard record.isCompleted else { continue }
            guard let sessionID: UUID = record.sessionID, sessionID != currentSessionID else { continue }
            guard let endDate: Date = record.sessionEndDate, endDate <= currentStartDate else { continue }
            guard record.date < currentStartDate else { continue }

            sessions[sessionID, default: []].append(record)
        }

        guard let winner: [GhostHistoryRecord] = mostRecentSession(in: sessions) else { return [] }

        // Una única referencia por número de serie. Si un mismo `setNumber`
        // aparece repetido, se conserva el registro más tardío (y, a igualdad
        // de fecha, el identificador menor para que la elección sea
        // determinista). Nunca se toman series de otras sesiones.
        var bySetNumber: [Int: GhostHistoryRecord] = [:]
        for record in winner {
            guard let setNumber: Int = record.setNumber, setNumber > 0 else { continue }
            guard let existing: GhostHistoryRecord = bySetNumber[setNumber] else {
                bySetNumber[setNumber] = record
                continue
            }
            if record.date > existing.date
                || (record.date == existing.date && record.id.uuidString < existing.id.uuidString) {
                bySetNumber[setNumber] = record
            }
        }

        return bySetNumber.values
            .compactMap { (record: GhostHistoryRecord) -> GhostReference? in
                guard let setNumber: Int = record.setNumber,
                      let sessionID: UUID = record.sessionID else { return nil }
                return GhostReference(
                    setNumber: setNumber,
                    weight: record.weight,
                    reps: record.reps,
                    recordedAt: record.date,
                    sessionID: sessionID
                )
            }
            .sorted { (lhs: GhostReference, rhs: GhostReference) -> Bool in
                return lhs.setNumber < rhs.setNumber
            }
    }

    /// Tabla de referencias indexada por número de serie.
    public static func table(from references: [GhostReference]) -> [Int: GhostReference] {
        var table: [Int: GhostReference] = [:]
        for reference in references {
            table[reference.setNumber] = reference
        }
        return table
    }

    /// Instantáneas de todo el historial con **una sola** consulta.
    ///
    /// Propaga el error de SwiftData en lugar de convertirlo en un historial
    /// vacío: «no hay historial» y «no se pudo leer el historial» son estados
    /// distintos y el llamador debe poder distinguirlos.
    public static func records(in modelContext: ModelContext) throws -> [GhostHistoryRecord] {
        let descriptor = FetchDescriptor<WorkoutSetLog>()
        let logs: [WorkoutSetLog] = try modelContext.fetch(descriptor)
        return logs.map { (log: WorkoutSetLog) -> GhostHistoryRecord in
            return GhostHistoryRecord(log: log)
        }
    }

    /// Referencias de todos los ejercicios con historial, agrupadas por
    /// `Exercise.id` y por número de serie.
    ///
    /// Una única consulta sirve para toda la rutina y el historial se agrupa por
    /// ejercicio en una sola pasada; después cada ejercicio se resuelve sobre su
    /// propio grupo (sin volver a recorrer el historial completo).
    ///
    /// Propaga el error de lectura: el ViewModel no debe confundir un fallo con
    /// «no hay historial».
    public static func referenceTables(
        in modelContext: ModelContext,
        currentSessionID: UUID,
        currentStartDate: Date
    ) throws -> [UUID: [Int: GhostReference]] {
        let history: [GhostHistoryRecord] = try records(in: modelContext)

        var grouped: [UUID: [GhostHistoryRecord]] = [:]
        for record in history {
            guard let exerciseID: UUID = record.exerciseID else { continue }
            grouped[exerciseID, default: []].append(record)
        }

        var tables: [UUID: [Int: GhostReference]] = [:]
        for (exerciseID, exerciseRecords) in grouped {
            tables[exerciseID] = table(from: references(
                for: exerciseRecords,
                currentSessionID: currentSessionID,
                currentStartDate: currentStartDate
            ))
        }
        return tables
    }

    // MARK: - Selección de sesión

    /// Sesión elegible más reciente.
    ///
    /// Se ordena por `endDate` (fin real del entrenamiento) y, a igualdad de
    /// fecha de fin, por la marca más tardía de sus registros y por el UUID de la
    /// sesión. El resultado no depende del orden del fetch ni de la fecha del
    /// último `WorkoutSetLog` de otras sesiones.
    private static func mostRecentSession(
        in sessions: [UUID: [GhostHistoryRecord]]
    ) -> [GhostHistoryRecord]? {
        struct Candidate {
            let sessionID: UUID
            let logs: [GhostHistoryRecord]
            let endDate: Date
            let lastMark: Date
        }

        func isCandidate(_ candidate: Candidate, newerThan current: Candidate) -> Bool {
            if candidate.endDate != current.endDate {
                return candidate.endDate > current.endDate
            }
            if candidate.lastMark != current.lastMark {
                return candidate.lastMark > current.lastMark
            }
            return candidate.sessionID.uuidString < current.sessionID.uuidString
        }

        var winner: Candidate?
        for (sessionID, logs) in sessions {
            guard let endDate: Date = logs.compactMap({ (record: GhostHistoryRecord) -> Date? in
                return record.sessionEndDate
            }).max() else { continue }

            let candidate: Candidate = Candidate(
                sessionID: sessionID,
                logs: logs,
                endDate: endDate,
                lastMark: logs.map { (record: GhostHistoryRecord) -> Date in
                    return record.date
                }.max() ?? .distantPast
            )

            if let current: Candidate = winner {
                if isCandidate(candidate, newerThan: current) {
                    winner = candidate
                }
            } else {
                winner = candidate
            }
        }

        return winner?.logs
    }
}

// MARK: - Formato compartido

/// Texto de una marca (histórica o de la sesión actual).
///
/// Vive junto al servicio para que el modo normal y Big Picture no puedan
/// formatear el mismo dato de dos maneras distintas.
public enum GhostMark {
    public static func text(weight: Double, reps: Int, mode: ExerciseTrackingMode) -> String {
        switch mode {
        case .reps:
            return "\(UserSettingsManager.formatted(weight)) kg × \(reps)"
        case .seconds:
            return "\(reps) s"
        case .minutes:
            return "\(reps) min"
        }
    }

    public static func text(for reference: GhostReference, mode: ExerciseTrackingMode) -> String {
        return text(weight: reference.weight, reps: reference.reps, mode: mode)
    }
}
