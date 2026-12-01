import Foundation
import SwiftData

// MARK: - Muestras de pulso

/// Muestra individual de frecuencia cardíaca asociada a la sesión.
/// Se persiste codificada dentro de `WorkoutSession` para mantener el modelo
/// retrocompatible con sesiones creadas antes de existir este campo.
public struct BPMSample: Codable, Hashable, Identifiable {
    public var id: UUID
    public var timestamp: Date
    public var bpm: Double

    public init(id: UUID = UUID(), timestamp: Date, bpm: Double) {
        self.id = id
        self.timestamp = timestamp
        self.bpm = bpm
    }
}

// MARK: - Registros detallados por ejercicio y serie

/// Marca temporal y carga de una serie completada.
public struct WorkoutSetRecord: Codable, Hashable, Identifiable {
    public var id: UUID
    public var setNumber: Int
    public var weight: Double
    public var reps: Int
    public var setCompletedTime: Date
    /// Descanso real hasta la siguiente serie completada (incluye el cambio de
    /// ejercicio). Cero en la última serie de la sesión.
    public var restDuration: TimeInterval

    public init(
        id: UUID = UUID(),
        setNumber: Int,
        weight: Double,
        reps: Int,
        setCompletedTime: Date,
        restDuration: TimeInterval
    ) {
        self.id = id
        self.setNumber = setNumber
        self.weight = weight
        self.reps = reps
        self.setCompletedTime = setCompletedTime
        self.restDuration = restDuration
    }
}

/// Bloque de ejecución de un ejercicio dentro de una sesión.
public struct WorkoutExerciseRecord: Codable, Hashable, Identifiable {
    public var id: UUID
    public var exerciseID: UUID?
    public var exerciseName: String
    public var exerciseStartTime: Date
    public var exerciseEndTime: Date
    public var sets: [WorkoutSetRecord]

    public init(
        id: UUID,
        exerciseID: UUID?,
        exerciseName: String,
        exerciseStartTime: Date,
        exerciseEndTime: Date,
        sets: [WorkoutSetRecord]
    ) {
        self.id = id
        self.exerciseID = exerciseID
        self.exerciseName = exerciseName
        self.exerciseStartTime = exerciseStartTime
        self.exerciseEndTime = exerciseEndTime
        self.sets = sets
    }
}

// MARK: - Sesión

@Model
public final class WorkoutSession {
    public var id: UUID
    public var startDate: Date
    public var endDate: Date?
    public var totalVolumeKg: Double
    /// Nombre de la rutina ejecutada. Se guarda para poder listar sesiones
    /// históricas desde el calendario sin depender de relaciones eliminadas.
    ///
    /// Es un dato **descriptivo**: no identifica la rutina. La identidad vive en
    /// `WorkoutSessionRoutineLink` (entidad independiente, esquema `V8`), que
    /// relaciona `WorkoutSession.id` con `Routine.id` mediante UUID. Este modelo
    /// conserva exactamente su forma histórica de V7 para que la migración
    /// V7 → V8 solo añada una tabla.
    public var routineName: String = ""

    /// Datos codificados de muestras de pulso. Opcional para que SwiftData
    /// pueda migrar sesiones antiguas sin registros.
    public var bpmSamplesData: Data? = nil
    /// Datos codificados de los registros detallados por ejercicio.
    public var exerciseRecordsData: Data? = nil

    @Relationship(deleteRule: .cascade, inverse: \WorkoutSetLog.session)
    public var setsCompleted: [WorkoutSetLog] = []

    /// Historial completo de pulsaciones de la sesión.
    ///
    /// La lectura de datos ilegibles devuelve una lista vacía para no romper la
    /// interfaz, y la escritura es **no destructiva**: si la codificación falla
    /// se conserva el valor anterior en lugar de dejar el campo a cero y perder
    /// el histórico ya guardado.
    @Transient
    public var bpmSamples: [BPMSample] {
        get {
            guard let bpmSamplesData, !bpmSamplesData.isEmpty else { return [] }
            do {
                return try JSONDecoder().decode([BPMSample].self, from: bpmSamplesData)
            } catch {
                print("[Persistence] Muestras de BPM ilegibles: \(error)")
                return []
            }
        }
        set {
            do {
                bpmSamplesData = try JSONEncoder().encode(newValue)
            } catch {
                print("[Persistence] No se pudieron codificar las muestras de BPM; se conservan las anteriores: \(error)")
            }
        }
    }

    /// Registros detallados de ejercicios y series con sus marcas temporales.
    /// Mismo criterio que `bpmSamples`: nunca se sobrescribe con datos vacíos.
    @Transient
    public var exerciseRecords: [WorkoutExerciseRecord] {
        get {
            guard let exerciseRecordsData, !exerciseRecordsData.isEmpty else { return [] }
            do {
                return try JSONDecoder().decode([WorkoutExerciseRecord].self, from: exerciseRecordsData)
            } catch {
                print("[Persistence] Registros de ejercicios ilegibles: \(error)")
                return []
            }
        }
        set {
            do {
                exerciseRecordsData = try JSONEncoder().encode(newValue)
            } catch {
                print("[Persistence] No se pudieron codificar los registros de ejercicios; se conservan los anteriores: \(error)")
            }
        }
    }

    public init(
        id: UUID = UUID(),
        startDate: Date = Date(),
        endDate: Date? = nil,
        totalVolumeKg: Double = 0.0,
        routineName: String = "",
        setsCompleted: [WorkoutSetLog] = []
    ) {
        self.id = id
        self.startDate = startDate
        self.endDate = endDate
        self.totalVolumeKg = totalVolumeKg
        self.routineName = routineName
        self.setsCompleted = setsCompleted
    }
}

@Model
public final class WorkoutSetLog {
    public var id: UUID
    public var date: Date
    public var workoutStartDate: Date?
    public var weight: Double
    public var reps: Int
    public var targetRepsMin: Int = 8
    public var targetRepsMax: Int = 12
    public var isCompleted: Bool
    public var routineExerciseID: UUID?
    public var setNumber: Int?

    public var exercise: Exercise?
    public var session: WorkoutSession?

    public init(
        id: UUID = UUID(),
        date: Date = Date(),
        workoutStartDate: Date? = nil,
        weight: Double = 0.0,
        reps: Int = 0,
        targetRepsMin: Int = 8,
        targetRepsMax: Int = 12,
        isCompleted: Bool = false,
        routineExerciseID: UUID? = nil,
        setNumber: Int? = nil,
        exercise: Exercise? = nil,
        session: WorkoutSession? = nil
    ) {
        self.id = id
        self.date = date
        self.workoutStartDate = workoutStartDate
        self.weight = weight
        self.reps = reps
        self.targetRepsMin = targetRepsMin
        self.targetRepsMax = targetRepsMax
        self.isCompleted = isCompleted
        self.routineExerciseID = routineExerciseID
        self.setNumber = setNumber
        self.exercise = exercise
        self.session = session
    }
}

// MARK: - Días de entrenamiento (Progreso)

/// Calendario único de la pestaña Progreso.
///
/// Se construye en cada acceso (`static var`, no `static let`) para que un
/// cambio de zona horaria o de configuración regional se refleje sin reiniciar
/// la app. Marcadores, claves de día, comparación y selección usan siempre la
/// misma instancia lógica, así que no pueden discrepar.
enum WorkoutDayCalendar {
    static var calendar: Calendar {
        var calendar: Calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "es_ES")
        calendar.firstWeekday = 2
        calendar.timeZone = .current
        return calendar
    }

    /// Inicio del día en el calendario compartido. Es la clave con la que se
    /// comparan dos fechas: dos instantes del mismo día producen el mismo valor
    /// y días distintos nunca lo comparten, sea cual sea la hora.
    static func dayKey(for date: Date) -> Date {
        return calendar.startOfDay(for: date)
    }
}

extension WorkoutSession {
    /// Solo las sesiones cerradas ofrecen estadísticas finales. Una sesión en
    /// curso (`endDate == nil`) no es historial y no debe comportarse como tal.
    var isFinishedWorkout: Bool {
        return endDate != nil
    }
}

/// Selección de un día del calendario de Progreso: la fecha pulsada y las
/// sesiones finalizadas de ese día, ya ordenadas por hora de inicio.
///
/// Conserva las instancias reales de `WorkoutSession`: abrir estadísticas no
/// copia ni recrea el modelo de SwiftData.
struct WorkoutDaySelection: Identifiable {
    /// Identidad nueva por selección. Pulsar el mismo día dos veces produce una
    /// presentación nueva y limpia, nunca una hoja reutilizada con estado viejo.
    let id: UUID = UUID()
    let day: Date
    let sessions: [WorkoutSession]

    /// Con una única sesión las estadísticas se abren directamente, sin lista
    /// intermedia.
    var singleSession: WorkoutSession? {
        return sessions.count == 1 ? sessions.first : nil
    }
}

/// Criterio único para decidir qué sesiones pertenecen a un día y qué días
/// llevan marcador.
///
/// El calendario, el inicio de día y la exigencia de `endDate` viven aquí para
/// que el marcador del calendario y la selección no puedan divergir: todo día
/// marcado tiene una acción coherente y ningún día sin estadísticas se marca.
enum WorkoutDayCatalog {
    /// Días que deben mostrar marcador: los que tienen alguna sesión finalizada.
    static func markedDays(from sessions: [WorkoutSession]) -> Set<Date> {
        // Un solo calendario para todo el recorrido: el calendario se pinta en
        // 241 páginas y crear una instancia por sesión no sería gratis.
        let calendar: Calendar = WorkoutDayCalendar.calendar
        var days: Set<Date> = Set<Date>()

        for session in sessions where session.isFinishedWorkout {
            days.insert(calendar.startOfDay(for: session.startDate))
        }

        return days
    }

    /// Sesiones finalizadas del día indicado, ordenadas por hora de inicio.
    static func finishedSessions(
        on day: Date,
        from sessions: [WorkoutSession]
    ) -> [WorkoutSession] {
        let calendar: Calendar = WorkoutDayCalendar.calendar
        let key: Date = calendar.startOfDay(for: day)

        return sessions
            .filter { (session: WorkoutSession) -> Bool in
                return session.isFinishedWorkout
                    && calendar.startOfDay(for: session.startDate) == key
            }
            .sorted { (lhs: WorkoutSession, rhs: WorkoutSession) -> Bool in
                return lhs.startDate < rhs.startDate
            }
    }

    /// Presentación que corresponde al pulsar un día. `nil` significa que ese
    /// día no tiene estadísticas que abrir, así que tampoco lleva marcador.
    static func selection(
        on day: Date,
        from sessions: [WorkoutSession]
    ) -> WorkoutDaySelection? {
        let finished: [WorkoutSession] = finishedSessions(on: day, from: sessions)
        guard !finished.isEmpty else { return nil }

        return WorkoutDaySelection(
            day: WorkoutDayCalendar.dayKey(for: day),
            sessions: finished
        )
    }
}
