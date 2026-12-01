import Foundation
import CoreGraphics

// MARK: - Volumen de un grupo muscular

/// Series completadas de un grupo muscular separadas por el papel que juega el
/// músculo en el ejercicio. Una serie secundaria cuenta como una serie completa
/// en su categoría: no hay ponderación de 0,5.
struct MuscleSetVolume: Equatable {
    var primarySets: Int = 0
    var secondarySets: Int = 0

    /// Longitud real de la barra: series objetivo + series secundarias.
    var totalSets: Int {
        return max(0, primarySets) + max(0, secondarySets)
    }

    static let zero: MuscleSetVolume = MuscleSetVolume()
}

// MARK: - Resumen semanal

/// Volumen del hombro repartido en las cuatro categorías de su fila en
/// Progreso. Es un único músculo: la suma de las cuatro es el volumen total del
/// hombro.
struct ShoulderDeltoidVolume: Equatable {
    /// Series de la porción clavicular.
    var anteriorSets: Int = 0
    /// Series de la porción acromial.
    var lateralSets: Int = 0
    /// Series de la porción espinal.
    var posteriorSets: Int = 0
    /// Series en las que el hombro participa como músculo secundario. Se
    /// registran bajo la identidad general porque no se asigna una porción
    /// artificial al trabajo secundario.
    var secondarySets: Int = 0

    var totalSets: Int {
        return max(0, anteriorSets)
            + max(0, lateralSets)
            + max(0, posteriorSets)
            + max(0, secondarySets)
    }

    var segments: [Int] {
        return [max(0, anteriorSets), max(0, lateralSets), max(0, posteriorSets), max(0, secondarySets)]
    }

    static let zero: ShoulderDeltoidVolume = ShoulderDeltoidVolume()
}

/// Foto de la semana analizada: series por grupo muscular y minutos de cardio.
/// El cardio se mide en minutos y nunca suma series.
struct WeeklyMuscleVolumeSummary: Equatable {
    var sets: [MuscleGroup: MuscleSetVolume] = [:]
    var cardioMinutes: Int = 0

    func volume(for group: MuscleGroup) -> MuscleSetVolume {
        return sets[group] ?? .zero
    }

    /// Volumen del hombro como músculo único: tres porciones principales y el
    /// trabajo secundario bajo la identidad general.
    var shoulderVolume: ShoulderDeltoidVolume {
        return ShoulderDeltoidVolume(
            anteriorSets: volume(for: .deltoidAnterior).primarySets,
            lateralSets: volume(for: .deltoidLateral).primarySets,
            posteriorSets: volume(for: .deltoidPosterior).primarySets,
            // El catálogo oficial nunca usa la identidad general como
            // principal, pero un ejercicio atípico sí podría: su trabajo se
            // suma aquí para no perder la serie ni contarla dos veces.
            secondarySets: volume(for: .shoulder).primarySets + volume(for: .shoulder).secondarySets
        )
    }

    /// Series de una fila de la gráfica. La fila de hombro suma sus cuatro
    /// categorías; el resto de filas mantiene objetivo + secundarias.
    func rowTotalSets(for group: MuscleGroup) -> Int {
        if group == .shoulder {
            return shoulderVolume.totalSets
        }
        return volume(for: group).totalSets
    }

    /// Escala compartida de las barras: el mayor volumen combinado de una fila
    /// de la semana. Para el hombro cuenta la suma de sus cuatro categorías.
    /// Cero cuando la semana no tiene ninguna serie completada. El cardio queda
    /// fuera porque se mide en minutos, no en series.
    var maxTotalSets: Int {
        var maximum: Int = 0
        for group in MuscleGroup.progressRows where group != .cardio {
            maximum = max(maximum, rowTotalSets(for: group))
        }
        return maximum
    }
}

// MARK: - Cálculo

/// Cálculo puro del volumen semanal que alimenta la gráfica de Progreso.
///
/// Reutiliza la fuente de verdad de la app para decidir qué músculos son
/// objetivo y cuáles secundarios (`ExerciseKnowledgeService`) y cuenta cada
/// serie completada una sola vez por músculo y categoría. No consulta ni
/// modifica SwiftData: recibe las sesiones ya cargadas por la vista.
enum WeeklyMuscleVolumeService {

    /// Ventana móvil de la gráfica: la misma de siete días que el mapa corporal.
    static let window: TimeInterval = ProgressActivityWindow.length

    /// - Parameters:
    ///   - sessions: sesiones ya cargadas por la vista.
    ///   - provenance: marcas de procedencia por `Exercise.id`. Es obligatoria:
    ///     omitirla haría que una lista vacía elegida a mano se leyera como una
    ///     lista sin clasificar y el músculo volvería a sumar volumen. Solo es
    ///     correcta una lista vacía cuando el cálculo se hace sobre datos sin
    ///     filas de procedencia (ejercicios nuevos no persistidos o fixtures de
    ///     prueba), y debe pasarse explícitamente.
    ///   - referenceDate: final de la ventana móvil de 7 días. Se inyecta
    ///     siempre: el servicio nunca lee el reloj del sistema.
    static func summary(
        sessions: [WorkoutSession],
        provenance: [UUID: MuscleClassificationProvenance],
        referenceDate: Date = Date()
    ) -> WeeklyMuscleVolumeSummary {
        // Ventana única del apartado: cada serie caduca siete días después de
        // su propia fecha, no al cambiar la semana del calendario.
        let activityWindow: ProgressActivityWindow = ProgressActivityWindow(referenceDate: referenceDate)
        var summary: WeeklyMuscleVolumeSummary = WeeklyMuscleVolumeSummary()
        // El perfil biomecánico de un ejercicio no cambia dentro del recorrido:
        // se resuelve una vez por ejercicio en lugar de una vez por serie.
        var resolvedCache: [UUID: ResolvedExerciseInfo] = [:]

        for session in sessions {
            // Solo las sesiones cerradas forman historial.
            guard session.isFinishedWorkout, let endDate: Date = session.endDate else { continue }
            // El cierre de la sesión se usa únicamente para el cardio que no
            // tiene series: el resto caduca serie a serie.
            let isSessionInWindow: Bool = activityWindow.contains(endDate)

            // Minutos de cardio de los bloques cronometrados de la sesión.
            var loggedCardioMinutes: Int = 0
            // Existencia de registros individuales, independientemente de su
            // estado: una sesión con logs nunca aporta su duración completa
            // como cardio, aunque ninguno esté completado. Así no se
            // contabiliza dos veces una actividad que ya tiene registros.
            let hasAnySessionLogs: Bool = !session.setsCompleted.isEmpty
            // Cada registro cuenta una sola vez, venga por la relación que venga.
            var countedLogIDs: Set<UUID> = Set<UUID>()

            for log in session.setsCompleted {
                guard log.isCompleted else { continue }
                guard countedLogIDs.insert(log.id).inserted else { continue }
                // Caducidad individual: la serie cuenta siete días exactos
                // desde su propia fecha de realización.
                guard activityWindow.contains(log.date) else { continue }
                guard let exercise: Exercise = log.exercise else { continue }

                let info: ResolvedExerciseInfo
                if let cached: ResolvedExerciseInfo = resolvedCache[exercise.id] {
                    info = cached
                } else {
                    let resolved: ResolvedExerciseInfo = ExerciseKnowledgeService.resolvedInfo(
                        for: exercise,
                        provenance: provenance[exercise.id] ?? .none
                    )
                    resolvedCache[exercise.id] = resolved
                    info = resolved
                }

                // El cardio no se mide en series: se suman los minutos
                // registrados por el cronómetro de cada bloque.
                if exercise.trackingMode == .minutes || info.primaryMuscles.contains(.cardio) {
                    loggedCardioMinutes += max(0, log.reps)
                    continue
                }

                // Una serie suma una unidad por músculo y categoría. El rol
                // principal manda: un músculo que aparezca en las dos listas
                // nunca se cuenta como objetivo y secundario a la vez.
                var countedPrimary: Set<MuscleGroup> = []
                for muscle in info.primaryMuscles {
                    guard countedPrimary.insert(muscle).inserted else { continue }
                    summary.sets[muscle, default: MuscleSetVolume()].primarySets += 1
                }

                // El hombro se registra una sola vez: si ya participa como
                // principal mediante una porción, no vuelve a sumar como
                // secundario. La comparación es por identidad anatómica, así
                // que no depende de nombres localizados.
                let primaryIdentities: Set<MuscleGroup> = Set(info.primaryMuscles.map { (muscle: MuscleGroup) -> MuscleGroup in
                    return muscle.anatomicalGroup
                })
                var countedSecondary: Set<MuscleGroup> = []
                for muscle in info.secondaryMuscles {
                    guard !primaryIdentities.contains(muscle.anatomicalGroup) else { continue }
                    guard countedSecondary.insert(muscle).inserted else { continue }
                    summary.sets[muscle, default: MuscleSetVolume()].secondarySets += 1
                }
            }

            // La pantalla de cardio guarda la sesión como un único bloque de
            // tiempo, sin series ni ejercicios asociados: sus minutos salen de
            // la duración del cronómetro.
            if loggedCardioMinutes > 0 {
                summary.cardioMinutes += loggedCardioMinutes
            } else if !hasAnySessionLogs && session.isCardioSession && isSessionInWindow {
                let duration: TimeInterval = max(0.0, endDate.timeIntervalSince(session.startDate))
                summary.cardioMinutes += max(0, Int((duration / 60.0).rounded()))
            }
        }

        return summary
    }
}

// MARK: - Geometría de la barra

/// Anchuras de los dos segmentos de una fila, medidas con la misma escala.
///
/// `volumenTotal = objetivo + secundarias` y
/// `maxVolumen = el mayor volumen combinado de la semana`, así que cada
/// segmento es proporcional a su propio número sobre esa única referencia.
struct WeeklyMuscleVolumeBarWidths: Equatable {
    let primary: CGFloat
    let secondary: CGFloat

    var total: CGFloat {
        return primary + secondary
    }

    static let zero: WeeklyMuscleVolumeBarWidths = WeeklyMuscleVolumeBarWidths(primary: 0.0, secondary: 0.0)

    static func widths(
        available: CGFloat,
        primarySets: Int,
        secondarySets: Int,
        maxTotalSets: Int
    ) -> WeeklyMuscleVolumeBarWidths {
        guard available.isFinite else { return .zero }
        let usable: CGFloat = max(available, 0.0)
        // Sin escala no hay proporción posible: la pista queda vacía y nunca se
        // divide por cero.
        guard usable > 0.0, maxTotalSets > 0 else { return .zero }

        let scale: CGFloat = CGFloat(maxTotalSets)
        let primaryWidth: CGFloat = min(usable, usable * CGFloat(max(primarySets, 0)) / scale)
        let secondaryWidth: CGFloat = min(usable - primaryWidth, usable * CGFloat(max(secondarySets, 0)) / scale)

        return WeeklyMuscleVolumeBarWidths(
            primary: max(primaryWidth, 0.0),
            secondary: max(secondaryWidth, 0.0)
        )
    }
}

// MARK: - Posición de los números

/// Posición de cada número dentro de la fila. `inside` indica que el número va
/// dentro de su segmento (texto oscuro sobre el color). Cuando el segmento es
/// demasiado estrecho el número se dibuja justo a su lado, sobre la pista, sin
/// tocar la geometría de la barra.
struct WeeklyMuscleVolumeLabelPlacement: Equatable {
    var primaryOffset: CGFloat?
    var primaryInside: Bool = false
    var secondaryOffset: CGFloat?
    var secondaryInside: Bool = false

    static let empty: WeeklyMuscleVolumeLabelPlacement = WeeklyMuscleVolumeLabelPlacement()
}

/// Coloca los números de una fila sin alterar la proporcionalidad: un segmento
/// pequeño conserva su anchura real y su número se saca al lado.
enum WeeklyMuscleVolumeLabelLayout {

    /// Anchura media de un dígito en la fuente monoespaciada de la fila.
    static let glyphWidth: CGFloat = 6.6
    /// Relleno horizontal del número (dentro del segmento o en su etiqueta).
    static let horizontalPadding: CGFloat = 6.0
    /// Separación mínima entre el borde del segmento y un número exterior.
    static let gap: CGFloat = 4.0
    /// Margen interior del número cuando va dentro de su segmento.
    static let inset: CGFloat = 6.0

    static func labelWidth(for value: Int, unitSuffix: String = "") -> CGFloat {
        let text: String = "\(max(value, 0))\(unitSuffix)"
        return CGFloat(text.count) * glyphWidth + horizontalPadding
    }

    static func placement(
        available: CGFloat,
        widths: WeeklyMuscleVolumeBarWidths,
        primaryValue: Int,
        secondaryValue: Int,
        primaryUnitSuffix: String = ""
    ) -> WeeklyMuscleVolumeLabelPlacement {
        guard available.isFinite else { return .empty }
        let usable: CGFloat = max(available, 0.0)
        guard usable > 0.0, widths.total > 0.0 else { return .empty }

        var placement: WeeklyMuscleVolumeLabelPlacement = .empty

        if primaryValue > 0 {
            let width: CGFloat = labelWidth(for: primaryValue, unitSuffix: primaryUnitSuffix)
            let fitsInside: Bool = widths.primary >= width + inset
            let offset: CGFloat = fitsInside ? inset : widths.primary + gap
            placement.primaryOffset = clamp(offset, labelWidth: width, available: usable)
            placement.primaryInside = fitsInside
        }

        if secondaryValue > 0 {
            let width: CGFloat = labelWidth(for: secondaryValue)
            let fitsInside: Bool = widths.secondary >= width + inset
            var offset: CGFloat = fitsInside ? widths.primary + inset : widths.total + gap

            // Un número objetivo que no cabe en su segmento ocupa el hueco
            // justo después del amarillo: el azul no puede dibujarse encima.
            if let primaryOffset: CGFloat = placement.primaryOffset, !placement.primaryInside {
                let primaryWidth: CGFloat = labelWidth(for: primaryValue, unitSuffix: primaryUnitSuffix)
                offset = max(offset, primaryOffset + primaryWidth + gap)
            }

            let clampedOffset: CGFloat = clamp(offset, labelWidth: width, available: usable)
            let segmentEnd: CGFloat = widths.primary + widths.secondary
            placement.secondaryOffset = clampedOffset
            placement.secondaryInside = fitsInside && clampedOffset + width <= segmentEnd + 0.5
        }

        return placement
    }

    /// Mantiene el número dentro de la pista disponible sin tocar las anchuras.
    private static func clamp(_ offset: CGFloat, labelWidth: CGFloat, available: CGFloat) -> CGFloat {
        let limit: CGFloat = max(available - labelWidth, 0.0)
        return min(max(offset, 0.0), limit)
    }
}

// MARK: - Filas con varias categorías

/// Anchuras de una fila con varias categorías (la fila de hombro usa cuatro).
/// Todos los segmentos se miden con el mismo máximo global y la suma nunca
/// desborda la pista disponible.
struct WeeklyMuscleVolumeSegmentedWidths: Equatable {
    let segmentWidths: [CGFloat]

    var total: CGFloat {
        return segmentWidths.reduce(0.0) { (partial: CGFloat, width: CGFloat) -> CGFloat in
            return partial + max(width, 0.0)
        }
    }

    static let zero: WeeklyMuscleVolumeSegmentedWidths = WeeklyMuscleVolumeSegmentedWidths(segmentWidths: [])

    static func widths(
        available: CGFloat,
        values: [Int],
        maxTotalSets: Int
    ) -> WeeklyMuscleVolumeSegmentedWidths {
        guard available.isFinite else { return .zero }
        let usable: CGFloat = max(available, 0.0)
        guard usable > 0.0, maxTotalSets > 0, !values.isEmpty else { return .zero }

        let scale: CGFloat = CGFloat(maxTotalSets)
        var remaining: CGFloat = usable
        var widths: [CGFloat] = []

        for value in values {
            let proportional: CGFloat = usable * CGFloat(max(value, 0)) / scale
            let width: CGFloat = max(min(proportional, remaining), 0.0)
            widths.append(width)
            remaining = max(remaining - width, 0.0)
        }

        return WeeklyMuscleVolumeSegmentedWidths(segmentWidths: widths)
    }
}

/// Posición de un número dentro de una fila segmentada.
struct WeeklyMuscleVolumeSegmentLabel: Equatable {
    let index: Int
    let offset: CGFloat
    let isInside: Bool
}

/// Coloca los números de una fila con varias categorías. Cada segmento conserva
/// su anchura real: si el número no cabe dentro, se dibuja justo después del
/// final de la barra sin solaparse con los anteriores.
enum WeeklyMuscleVolumeSegmentLabelLayout {

    static func labels(
        available: CGFloat,
        widths: [CGFloat],
        values: [Int],
        unitSuffix: String = ""
    ) -> [WeeklyMuscleVolumeSegmentLabel] {
        guard available.isFinite else { return [] }
        let usable: CGFloat = max(available, 0.0)
        guard usable > 0.0, !values.isEmpty, widths.count == values.count else { return [] }

        var segmentStarts: [CGFloat] = []
        var cursor: CGFloat = 0.0
        for width in widths {
            segmentStarts.append(cursor)
            cursor += max(width, 0.0)
        }

        var labels: [WeeklyMuscleVolumeSegmentLabel] = []
        var occupiedEnd: CGFloat = 0.0
        var hasOccupied: Bool = false

        for (index, value) in values.enumerated() where value > 0 {
            let suffix: String = index == 0 ? unitSuffix : ""
            let textWidth: CGFloat = WeeklyMuscleVolumeLabelLayout.labelWidth(for: value, unitSuffix: suffix)
            let segmentWidth: CGFloat = max(widths[index], 0.0)
            let segmentStart: CGFloat = segmentStarts[index]
            let segmentEnd: CGFloat = segmentStart + segmentWidth

            let fitsInside: Bool = segmentWidth >= textWidth + WeeklyMuscleVolumeLabelLayout.inset
            let freeForInside: Bool = !hasOccupied
                || segmentStart + WeeklyMuscleVolumeLabelLayout.inset
                    >= occupiedEnd + WeeklyMuscleVolumeLabelLayout.gap

            if fitsInside && freeForInside {
                let offset: CGFloat = segmentStart + WeeklyMuscleVolumeLabelLayout.inset
                labels.append(WeeklyMuscleVolumeSegmentLabel(index: index, offset: offset, isInside: true))
                occupiedEnd = offset + textWidth
                hasOccupied = true
                continue
            }

            var offset: CGFloat = segmentEnd + WeeklyMuscleVolumeLabelLayout.gap
            if hasOccupied {
                offset = max(offset, occupiedEnd + WeeklyMuscleVolumeLabelLayout.gap)
            }
            let limit: CGFloat = max(usable - textWidth, 0.0)
            let clamped: CGFloat = min(max(offset, 0.0), limit)
            let inside: Bool = fitsInside && clamped + textWidth <= segmentEnd + 0.5

            labels.append(WeeklyMuscleVolumeSegmentLabel(index: index, offset: clamped, isInside: inside))
            occupiedEnd = clamped + textWidth
            hasOccupied = true
        }

        return labels
    }
}
