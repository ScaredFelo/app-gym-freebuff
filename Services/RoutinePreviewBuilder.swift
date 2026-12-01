import Foundation

// MARK: - Contenido de la previsualización

/// Un ejercicio de la hoja de ruta con su prescripción **guardada**.
///
/// `id` es el de la aparición (`RoutineExercise.id`), así que identifica la
/// planificación real. No se inventa ningún valor: si un dato no existe en la
/// rutina, la fila no lo muestra.
struct RoutinePreviewExerciseRow: Identifiable, Equatable {
    let id: UUID
    /// Posición dentro de la rutina, empezando en 1.
    let position: Int
    let name: String
    let sets: Int
    let repsText: String
    let restText: String
    let loadText: String?
    let notes: String?

    /// Lectura continua para VoiceOver: «Press banca. 3 series. 6–8
    /// repeticiones. 120 s de descanso. 60 kg».
    var accessibilityDescription: String {
        var parts: [String] = [
            name,
            sets == 1 ? "1 serie" : "\(sets) series",
            repsText,
            restText
        ]
        if let loadText {
            parts.append(loadText)
        }
        if let notes {
            parts.append(notes)
        }
        return parts.joined(separator: ". ")
    }
}

/// Todo lo que muestra la hoja de previsualización: cabecera, hoja de ruta y
/// estimación. Se construye a partir de la rutina y de sus sesiones
/// finalizadas, sin escribir nada.
struct RoutinePreviewContent: Equatable {
    let routineID: UUID
    let routineName: String
    let exercises: [RoutinePreviewExerciseRow]
    let estimate: RoutineDurationEstimate

    var exerciseCount: Int {
        return exercises.count
    }

    var totalSets: Int {
        return exercises.reduce(0) { (total: Int, row: RoutinePreviewExerciseRow) -> Int in
            return total + row.sets
        }
    }
}

// MARK: - Construcción

/// Construye el contenido de la previsualización sin tocar SwiftData.
///
/// El orden es el de planificación (`sortOrder`, con el UUID como desempate
/// estable), que es el que la app usa para ejecutar los ejercicios. Las series
/// reflejan la regla de inicio existente: los ejercicios continuos de cardio
/// (`minutes`) se registran como un único bloque; el resto usa `defaultSets`.
enum RoutinePreviewBuilder {

    static func content(
        for routine: Routine,
        sessions: [WorkoutSession],
        resolver: RoutineHistoryResolver,
        historyUnavailable: Bool = false
    ) -> RoutinePreviewContent {
        let ordered: [RoutineExercise] = routine.exercises
            .filter { (appearance: RoutineExercise) -> Bool in
                return appearance.exercise != nil
            }
            .sorted { (lhs: RoutineExercise, rhs: RoutineExercise) -> Bool in
                if lhs.sortOrder != rhs.sortOrder {
                    return lhs.sortOrder < rhs.sortOrder
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }

        var rows: [RoutinePreviewExerciseRow] = []
        for index in ordered.indices {
            rows.append(row(for: ordered[index], position: index + 1))
        }

        let estimate: RoutineDurationEstimate = historyUnavailable
            ? .unavailable
            : RoutineDurationEstimateService.estimate(
                for: routine,
                sessions: sessions,
                resolver: resolver
            )

        return RoutinePreviewContent(
            routineID: routine.id,
            routineName: routine.name,
            exercises: rows,
            estimate: estimate
        )
    }

    static func row(for appearance: RoutineExercise, position: Int) -> RoutinePreviewExerciseRow {
        let name: String = appearance.exercise?.name ?? ""
        let trimmedNotes: String = appearance.notes.trimmingCharacters(in: .whitespacesAndNewlines)

        return RoutinePreviewExerciseRow(
            id: appearance.id,
            position: position,
            name: name,
            sets: executedSetCount(for: appearance),
            repsText: repsText(for: appearance),
            restText: restText(for: appearance),
            loadText: loadText(for: appearance),
            notes: trimmedNotes.isEmpty ? nil : trimmedNotes
        )
    }

    /// Series que se van a ejecutar. Coincide con `ActiveWorkoutViewModel`: el
    /// cardio medido en minutos se registra como un único bloque continuo.
    static func executedSetCount(for appearance: RoutineExercise) -> Int {
        if appearance.exercise?.trackingMode == .minutes {
            return 1
        }
        return max(1, appearance.defaultSets)
    }

    /// Rango objetivo con su unidad, tal y como está guardado.
    static func repsText(for appearance: RoutineExercise) -> String {
        let mode: ExerciseTrackingMode = appearance.exercise?.trackingMode ?? .reps
        let lower: Int = min(appearance.targetRepsMin, appearance.targetRepsMax)
        let upper: Int = max(appearance.targetRepsMin, appearance.targetRepsMax)

        if mode == .reps {
            return lower == upper
                ? "\(lower) repeticiones"
                : "\(lower)–\(upper) repeticiones"
        }

        let unit: String = mode == .minutes ? "min" : "s"
        return lower == upper
            ? "\(lower) \(unit)"
            : "\(lower)–\(upper) \(unit)"
    }

    /// Descanso prescrito entre series. Un descanso de cero se describe como
    /// tal en lugar de inventar uno.
    static func restText(for appearance: RoutineExercise) -> String {
        guard appearance.restSeconds > 0 else { return "Sin descanso" }
        return "\(appearance.restSeconds) s de descanso"
    }

    /// Carga fijada en la rutina. Se omite cuando la rutina no la fija (peso 0)
    /// y en los ejercicios medidos en tiempo, donde no hay kilos que mostrar.
    static func loadText(for appearance: RoutineExercise) -> String? {
        guard let exercise: Exercise = appearance.exercise else { return nil }
        guard appearance.defaultWeight > 0 else { return nil }
        guard !exercise.trackingMode.isTimeBased else { return nil }

        return WorkoutHistoryValueFormat.weightText(
            weight: appearance.defaultWeight,
            trackingMode: exercise.trackingMode
        )
    }
}
