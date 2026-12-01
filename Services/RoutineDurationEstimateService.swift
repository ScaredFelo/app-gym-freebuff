import Foundation

// MARK: - Estimación de duración de una rutina

/// Tiempo que el usuario suele tardar en completar una rutina, calculado con
/// sus entrenamientos finalizados.
///
/// Es un resultado **de solo lectura**: no se persiste como si fuera un dato
/// entrenado, no se escribe en ninguna sesión y no se completa con valores
/// inventados cuando falta historial. La previsualización se limita a mostrar
/// lo que devuelve este tipo.
struct RoutineDurationEstimate: Equatable {

    /// Qué se puede afirmar con el historial disponible.
    enum Status: Equatable {
        /// No hay ningún entrenamiento finalizado y válido de esta rutina.
        case noHistory
        /// Un único entrenamiento válido: es una referencia, no una media.
        case singleSession
        /// Media aritmética de dos o más entrenamientos válidos.
        case average
        /// No se pudo leer el historial. No equivale a «sin historial».
        case unavailable
    }

    let status: Status
    /// Media (o única referencia) en segundos. `nil` cuando no hay datos.
    let averageSeconds: TimeInterval?
    /// Entrenamientos válidos usados en el cálculo.
    let sampleCount: Int

    static let noHistory: RoutineDurationEstimate = RoutineDurationEstimate(
        status: .noHistory,
        averageSeconds: nil,
        sampleCount: 0
    )

    static let unavailable: RoutineDurationEstimate = RoutineDurationEstimate(
        status: .unavailable,
        averageSeconds: nil,
        sampleCount: 0
    )

    var hasHistoricalData: Bool {
        return sampleCount > 0 && averageSeconds != nil
    }

    /// Tiempo legible: «42 min», «1 h 12 min», «2 h 15 min».
    var durationText: String? {
        guard let averageSeconds else { return nil }
        return Self.formattedDuration(averageSeconds)
    }

    /// El mismo tiempo para VoiceOver: «42 minutos», «1 hora y 12 minutos».
    var durationAccessibilityText: String? {
        guard let averageSeconds else { return nil }
        return Self.spokenDuration(averageSeconds)
    }

    /// De dónde sale la estimación. `nil` cuando no hay datos que citar.
    var sampleText: String? {
        switch status {
        case .noHistory, .unavailable:
            return nil
        case .singleSession:
            return "Basada en 1 entrenamiento anterior"
        case .average:
            return sampleCount == 1
                ? "Basada en 1 entrenamiento anterior"
                : "Basada en \(sampleCount) entrenamientos anteriores"
        }
    }

    // MARK: Formato

    /// El redondeo se aplica una sola vez, al mostrar: la media se calcula y se
    /// conserva en segundos para no acumular error entre pasos.
    static func formattedDuration(_ seconds: TimeInterval) -> String {
        let totalMinutes: Int = minutes(from: seconds)
        guard totalMinutes > 0 else { return "menos de 1 min" }

        let hours: Int = totalMinutes / 60
        let minutes: Int = totalMinutes % 60

        if hours == 0 {
            return "\(totalMinutes) min"
        }
        if minutes == 0 {
            return "\(hours) h"
        }
        return "\(hours) h \(minutes) min"
    }

    static func spokenDuration(_ seconds: TimeInterval) -> String {
        let totalMinutes: Int = minutes(from: seconds)
        guard totalMinutes > 0 else { return "menos de un minuto" }

        let hours: Int = totalMinutes / 60
        let minutes: Int = totalMinutes % 60
        let hoursText: String = hours == 1 ? "1 hora" : "\(hours) horas"
        let minutesText: String = minutes == 1 ? "1 minuto" : "\(minutes) minutos"

        if hours == 0 { return minutesText }
        if minutes == 0 { return hoursText }
        return "\(hoursText) y \(minutesText)"
    }

    private static func minutes(from seconds: TimeInterval) -> Int {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return Int((seconds / 60.0).rounded())
    }
}

// MARK: - Identidad de las sesiones históricas

/// Índice en memoria de la identidad de las sesiones históricas.
///
/// Contiene las dos fuentes de atribución, ya leídas por el llamante:
///
/// 1. **Relación explícita** (`WorkoutSessionRoutineLink`): `sessionID →
///    routineID`. Es la fuente principal y la única que se escribe al iniciar
///    un entrenamiento desde una rutina.
/// 2. **Estructura del historial antiguo**: qué rutina contiene cada aparición
///    (`RoutineExercise`). Las series guardadas apuntan a una aparición por su
///    UUID. Si una aparición ya no existe, o pertenece a más de una rutina, no
///    se atribuye nada.
///
/// El nombre de la rutina (`routineName`) no participa: es descriptivo.
struct RoutineHistoryResolver: Equatable {
    private let routineIDsByAppearance: [UUID: Set<UUID>]
    private let routineIDsBySession: [UUID: Set<UUID>]

    init(routines: [Routine], links: [WorkoutSessionRoutineLink] = []) {
        var appearanceIndex: [UUID: Set<UUID>] = [:]
        for routine in routines {
            for appearance in routine.exercises {
                appearanceIndex[appearance.id, default: []].insert(routine.id)
            }
        }
        self.routineIDsByAppearance = appearanceIndex
        self.routineIDsBySession = WorkoutSessionRoutineLinkStore.routineIDsBySession(links)
    }

    /// Rutinas que contienen esa aparición. Vacío si no se puede resolver.
    func routineIDs(containing appearanceID: UUID) -> Set<UUID> {
        return routineIDsByAppearance[appearanceID] ?? []
    }

    /// Rutinas declaradas explícitamente por esa sesión. Más de una significa
    /// que el historial tiene relaciones contradictorias.
    func linkedRoutineIDs(for sessionID: UUID) -> Set<UUID> {
        return routineIDsBySession[sessionID] ?? []
    }
}

// MARK: - Atribución de una sesión

/// A qué rutina pertenece una sesión histórica, con la evidencia disponible.
enum RoutineSessionAttribution: Equatable {
    /// Pertenece a esa rutina con certeza.
    case routine(UUID)
    /// No hay evidencia utilizable (ni relación explícita ni estructura
    /// inequívoca). No se inventa una rutina.
    case unlinked
    /// La evidencia se contradice: dos relaciones distintas, o una relación
    /// explícita frente a series que apuntan a otra rutina. La sesión se excluye
    /// del cálculo en lugar de elegir una de las dos.
    case conflict
}

// MARK: - Cálculo

/// Calcula la duración habitual de una rutina a partir de sus entrenamientos.
///
/// Reglas:
/// - Solo sesiones **finalizadas** (`endDate != nil`).
/// - Duración real `endDate.timeIntervalSince(startDate)`, sin límites
///   artificiales y sin sustituir datos ausentes.
/// - Se descartan duraciones no finitas, negativas o iguales a cero.
/// - La sesión debe pertenecer con certeza a la rutina: por la relación
///   explícita y, en el historial antiguo, por la aparición de rutina de sus
///   series.
/// - La media es la suma de las duraciones válidas entre su número; se conserva
///   en segundos y no se redondea hasta el momento de mostrarla.
/// - Los conflictos de identidad excluyen la sesión: no se atribuye a ninguna
///   de las rutinas en disputa.
enum RoutineDurationEstimateService {

    /// Duraciones reales de las sesiones que pertenecen con certeza a la rutina.
    static func validDurations(
        for routine: Routine,
        sessions: [WorkoutSession],
        resolver: RoutineHistoryResolver
    ) -> [TimeInterval] {
        var durations: [TimeInterval] = []

        for session in sessions {
            guard belongs(session, to: routine, resolver: resolver) else { continue }
            guard let endDate: Date = session.endDate else { continue }

            let duration: TimeInterval = endDate.timeIntervalSince(session.startDate)
            guard duration.isFinite, duration > 0 else { continue }

            durations.append(duration)
        }

        return durations
    }

    /// Media de las duraciones válidas, con el número de entrenamientos usados.
    static func estimate(
        for routine: Routine,
        sessions: [WorkoutSession],
        resolver: RoutineHistoryResolver
    ) -> RoutineDurationEstimate {
        let durations: [TimeInterval] = validDurations(
            for: routine,
            sessions: sessions,
            resolver: resolver
        )
        guard let first: TimeInterval = durations.first else { return .noHistory }

        guard durations.count > 1 else {
            return RoutineDurationEstimate(
                status: .singleSession,
                averageSeconds: first,
                sampleCount: 1
            )
        }

        let total: TimeInterval = durations.reduce(0.0) { (sum: TimeInterval, duration: TimeInterval) -> TimeInterval in
            return sum + duration
        }
        return RoutineDurationEstimate(
            status: .average,
            averageSeconds: total / TimeInterval(durations.count),
            sampleCount: durations.count
        )
    }

    /// Atribución estricta de una sesión histórica a una rutina.
    ///
    /// Orden de prioridad:
    ///
    /// 1. **Relación explícita** (`WorkoutSessionRoutineLink`). Es la identidad
    ///    que guarda el inicio desde una rutina.
    ///    - Dos relaciones distintas para la misma sesión son un conflicto.
    ///    - Si además las series resuelven a **otra** rutina, también es un
    ///      conflicto: la relación no se ignora para atribuir la sesión por la
    ///      otra vía de forma silenciosa.
    ///    - Una relación con una rutina que ya no existe no se sustituye por la
    ///      estructura: la identidad escrita manda y no se atribuye a ninguna
    ///      rutina actual.
    /// 2. **Historial antiguo sin relación**: solo se acepta cuando **todas** las
    ///    series con aparición de rutina resuelven de forma inequívoca a la
    ///    misma rutina.
    /// 3. Nunca se atribuye por nombre ni una sesión sin identidad alguna.
    static func attribution(
        of session: WorkoutSession,
        resolver: RoutineHistoryResolver
    ) -> RoutineSessionAttribution {
        let linked: Set<UUID> = resolver.linkedRoutineIDs(for: session.id)
        guard linked.count <= 1 else { return .conflict }

        let structural: StructuralOwner = structuralOwner(of: session, resolver: resolver)

        if let explicit: UUID = linked.first {
            if case .routine(let owner) = structural, owner != explicit {
                return .conflict
            }
            return .routine(explicit)
        }

        switch structural {
        case .routine(let owner):
            return .routine(owner)
        case .none, .ambiguous:
            return .unlinked
        }
    }

    /// Qué rutina deducen las series del historial antiguo.
    ///
    /// `.ambiguous` cubre tanto una aparición compartida por varias rutinas
    /// como series que apuntan a rutinas diferentes: en ambos casos no se puede
    /// demostrar una única identidad.
    private enum StructuralOwner {
        case none
        case ambiguous
        case routine(UUID)
    }

    private static func structuralOwner(
        of session: WorkoutSession,
        resolver: RoutineHistoryResolver
    ) -> StructuralOwner {
        let appearances: Set<UUID> = Set(session.setsCompleted.compactMap { (log: WorkoutSetLog) -> UUID? in
            return log.routineExerciseID
        })
        guard !appearances.isEmpty else { return .none }

        var ownerID: UUID? = nil
        for appearanceID in appearances {
            let owners: Set<UUID> = resolver.routineIDs(containing: appearanceID)
            guard owners.count == 1, let resolved: UUID = owners.first else { return .ambiguous }

            if let currentOwner: UUID = ownerID, currentOwner != resolved { return .ambiguous }
            ownerID = resolved
        }

        guard let ownerID else { return .ambiguous }
        return .routine(ownerID)
    }

    /// `true` solo cuando la sesión pertenece con certeza a la rutina indicada.
    static func belongs(
        _ session: WorkoutSession,
        to routine: Routine,
        resolver: RoutineHistoryResolver
    ) -> Bool {
        return attribution(of: session, resolver: resolver) == .routine(routine.id)
    }
}
