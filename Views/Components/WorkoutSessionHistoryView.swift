import SwiftUI

// MARK: - Historial detallado de una sesión

/// Detalle de un entrenamiento pasado: cabecera de la sesión y todas sus
/// series, ejercicio por ejercicio, en el orden en que se realizaron.
///
/// Solo lee: no crea, modifica ni reasigna ningún registro de SwiftData. Los
/// valores y el nombre del ejercicio son los que quedaron registrados en la
/// sesión, no los de la configuración actual del catálogo.
struct WorkoutSessionHistoryView: View {
    let session: WorkoutSession

    private var detail: WorkoutHistorySessionDetail {
        return WorkoutHistoryDetailBuilder.detail(for: session)
    }

    @ViewBuilder
    var body: some View {
        if detail.exercises.isEmpty {
            EmptyView()
        } else {
            TacticalPanel(code: "LOG.01", title: "Ejercicios y series", contentPadding: 12.0) {
                VStack(alignment: .leading, spacing: 10.0) {
                    header(detail)
                    sessionTimes(detail)

                    VStack(spacing: 8.0) {
                        ForEach(detail.exercises) { (exercise: WorkoutHistoryExerciseDetail) in
                            exerciseBlock(exercise)
                        }
                    }
                }
            }
        }
    }

    // MARK: Cabecera

    private func header(_ detail: WorkoutHistorySessionDetail) -> some View {
        VStack(alignment: .leading, spacing: 6.0) {
            Text(detail.displayRoutineName.uppercased())
                .font(EndfieldFont.mono(13.0, weight: .heavy))
                .foregroundStyle(EndfieldPalette.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            Text(detail.startDate.formatted(date: .numeric, time: .omitted))
                .font(EndfieldFont.label(8.0))
                .tracking(1.0)
                .foregroundStyle(EndfieldPalette.accentCyan)

            HStack(spacing: 8.0) {
                summaryBox(
                    code: "EJ",
                    value: "\(detail.exerciseCount)"
                )

                summaryBox(
                    code: "SER",
                    value: "\(detail.completedSetCount)/\(detail.setCount)"
                )

                summaryBox(
                    code: "T+",
                    value: durationText(detail)
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sessionTimes(_ detail: WorkoutHistorySessionDetail) -> some View {
        HStack(spacing: 8.0) {
            Text("INICIO \(detail.startDate.formatted(date: .omitted, time: .shortened))")
                .font(EndfieldFont.label(7.5))
                .tracking(0.6)
                .foregroundStyle(EndfieldPalette.textSecondary)
                .fixedSize()

            if let endDate: Date = detail.endDate {
                Text("//")
                    .font(EndfieldFont.label(7.5))
                    .foregroundStyle(EndfieldPalette.textSecondary.opacity(0.5))
                    .fixedSize()

                Text("FIN \(endDate.formatted(date: .omitted, time: .shortened))")
                    .font(EndfieldFont.label(7.5))
                    .tracking(0.6)
                    .foregroundStyle(EndfieldPalette.textSecondary)
                    .fixedSize()
            }

            Spacer(minLength: 0.0)
        }
    }

    private func durationText(_ detail: WorkoutHistorySessionDetail) -> String {
        guard let duration: TimeInterval = detail.duration else { return "—" }
        return WorkoutMetricsCalculator.formatDuration(duration).uppercased()
    }

    private func summaryBox(code: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2.0) {
            Text(code)
                .font(EndfieldFont.label(7.0))
                .tracking(1.0)
                .foregroundStyle(EndfieldPalette.textSecondary)

            Text(value)
                .font(EndfieldFont.mono(12.0, weight: .heavy))
                .monospacedDigit()
                .foregroundStyle(EndfieldPalette.accentYellow)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 7.0)
        .padding(.vertical, 5.0)
        .background(EndfieldPalette.bgElevated)
        .clipShape(ChamferedRectangle(cut: EndfieldMetrics.cellCut))
        .overlay {
            ChamferedRectangle(cut: EndfieldMetrics.cellCut)
                .stroke(EndfieldPalette.borderSubtle, lineWidth: 1.0)
        }
    }

    // MARK: Ejercicio y sus series

    private func exerciseBlock(_ exercise: WorkoutHistoryExerciseDetail) -> some View {
        VStack(alignment: .leading, spacing: 6.0) {
            HStack(alignment: .firstTextBaseline, spacing: 6.0) {
                Text(exercise.name.uppercased())
                    .font(EndfieldFont.mono(11.0, weight: .bold))
                    .foregroundStyle(EndfieldPalette.textPrimary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)

                Spacer(minLength: 4.0)

                Text("\(exercise.sets.count) SERIES")
                    .font(EndfieldFont.label(7.5))
                    .tracking(0.6)
                    .foregroundStyle(EndfieldPalette.textSecondary)
                    .lineLimit(1)
                    .fixedSize()
            }

            if let muscleGroup: MuscleGroup = exercise.muscleGroup {
                Text(muscleGroup.shortName.uppercased())
                    .font(EndfieldFont.label(7.0))
                    .tracking(0.8)
                    .foregroundStyle(EndfieldPalette.accentCyan)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }

            columnHeader(exercise)
            seriesRows(exercise)
        }
        .padding(.horizontal, 9.0)
        .padding(.vertical, 8.0)
        .background(EndfieldPalette.bgElevated)
        .clipShape(ChamferedRectangle(cut: EndfieldMetrics.cellCut))
        .overlay {
            ChamferedRectangle(cut: EndfieldMetrics.cellCut)
                .stroke(EndfieldPalette.borderSubtle, lineWidth: 1.0)
        }
    }

    private func columnHeader(_ exercise: WorkoutHistoryExerciseDetail) -> some View {
        HStack(spacing: 6.0) {
            Text("SERIE")
                .frame(width: 34.0, alignment: .leading)

            Text(WorkoutHistoryValueFormat.unitLabel(trackingMode: exercise.trackingMode))
                .frame(maxWidth: .infinity, alignment: .trailing)

            Text("PESO")
                .frame(width: 62.0, alignment: .trailing)

            Text("OK")
                .frame(width: 22.0, alignment: .trailing)
        }
        .font(EndfieldFont.label(7.0))
        .tracking(0.8)
        .foregroundStyle(EndfieldPalette.textSecondary)
    }

    private func seriesRows(_ exercise: WorkoutHistoryExerciseDetail) -> some View {
        VStack(spacing: 3.0) {
            ForEach(exercise.sets) { (set: WorkoutHistorySetDetail) in
                VStack(alignment: .leading, spacing: 2.0) {
                    seriesRow(set, trackingMode: exercise.trackingMode)
                    if let conflict: WorkoutHistorySetConflict = set.conflict {
                        conflictRows(conflict, trackingMode: exercise.trackingMode)
                    }
                }
            }
        }
    }

    /// Diagnóstico visible de una identidad ambigua: enumera las versiones sin
    /// descartar ninguna y sin sustituir el UUID persistido.
    private func conflictRows(
        _ conflict: WorkoutHistorySetConflict,
        trackingMode: ExerciseTrackingMode?
    ) -> some View {
        VStack(alignment: .leading, spacing: 1.0) {
            Text(conflictTitle(conflict))
                .font(EndfieldFont.label(7.0))
                .tracking(0.6)
                .foregroundStyle(EndfieldPalette.accentYellow)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(Array(conflict.variants.enumerated()), id: \.offset) { item in
                Text(variantText(item.element, trackingMode: trackingMode))
                    .font(EndfieldFont.mono(8.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(EndfieldPalette.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .padding(.leading, 34.0)
    }

    private func conflictTitle(_ conflict: WorkoutHistorySetConflict) -> String {
        switch conflict.kind {
        case .sharedIdentity:
            return "CONFLICTO · MISMO UUID, VALORES DISTINTOS"
        case .ambiguousTemporalMatch(let candidates):
            return "AMBIGUO · \(candidates) COINCIDENCIAS"
        case .divergentValues(let candidates):
            return "DIVERGENTE · \(candidates) COINCIDENCIA"
        }
    }

    private func variantText(
        _ variant: WorkoutHistorySetVariant,
        trackingMode: ExerciseTrackingMode?
    ) -> String {
        let value: String = WorkoutHistoryValueFormat.valueText(reps: variant.reps, trackingMode: trackingMode)
        let weight: String = WorkoutHistoryValueFormat.weightText(weight: variant.weight, trackingMode: trackingMode)
        let origin: String = variant.label.isEmpty
            ? (variant.source == .serializedRecord ? "RESPALDO" : "REGISTRO")
            : variant.label.uppercased()
        return "\(origin) · \(value) · \(weight)"
    }

    private func seriesRow(
        _ set: WorkoutHistorySetDetail,
        trackingMode: ExerciseTrackingMode?
    ) -> some View {
        HStack(spacing: 6.0) {
            Text("\(set.setNumber)")
                .font(EndfieldFont.mono(11.0, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(EndfieldPalette.textSecondary)
                .frame(width: 34.0, alignment: .leading)

            Text(WorkoutHistoryValueFormat.valueText(reps: set.reps, trackingMode: trackingMode))
                .font(EndfieldFont.mono(12.0, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(EndfieldPalette.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, alignment: .trailing)

            Text(WorkoutHistoryValueFormat.weightText(weight: set.weight, trackingMode: trackingMode))
                .font(EndfieldFont.mono(11.0, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(EndfieldPalette.accentYellow)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: 62.0, alignment: .trailing)

            Text(set.conflict == nil
                ? WorkoutHistoryValueFormat.stateText(isCompleted: set.isCompleted)
                : "!")
                .font(EndfieldFont.mono(9.0, weight: .bold))
                .foregroundStyle(
                    set.conflict != nil
                        ? EndfieldPalette.accentYellow
                        : (set.isCompleted
                            ? EndfieldPalette.accentCyan
                            : EndfieldPalette.textSecondary.opacity(0.6))
                )
                .frame(width: 22.0, alignment: .trailing)
        }
        .padding(.vertical, 2.0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(set, trackingMode: trackingMode))
    }

    private func accessibilityText(
        _ set: WorkoutHistorySetDetail,
        trackingMode: ExerciseTrackingMode?
    ) -> String {
        let value: String = WorkoutHistoryValueFormat.valueText(reps: set.reps, trackingMode: trackingMode)
        let weight: String = WorkoutHistoryValueFormat.weightText(weight: set.weight, trackingMode: trackingMode)
        let state: String = set.isCompleted ? "completada" : "pendiente"
        let conflict: String = set.conflict == nil ? "" : ", con conflicto de identidad"
        return "Serie \(set.setNumber): \(value), \(weight), \(state)\(conflict)"
    }
}
