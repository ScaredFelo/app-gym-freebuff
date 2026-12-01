import SwiftUI
import SwiftData
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Previsualización de rutina

/// Hoja que muestra la planificación completa de una rutina antes de empezar.
///
/// Es una vista **de solo lectura**: abrirla o cerrarla no crea sesiones, no
/// guarda nada y no modifica la rutina. Solo el botón «Iniciar entrenamiento»
/// delega en la pantalla de rutinas, que es la única que crea la sesión.
///
/// La cabecera y la estimación quedan fijas arriba, la hoja de ruta se desplaza
/// y los botones viven en un `safeAreaInset` inferior, así que el inicio sigue
/// accesible con listas largas y el contenido no cambia de márgenes.
struct RoutinePreviewSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel: RoutinePreviewViewModel
    @State private var didRequestStart: Bool = false

    private let isWorkoutActive: Bool
    private let onStart: () -> Void

    init(
        routine: Routine,
        context: ModelContext,
        routines: [Routine],
        isWorkoutActive: Bool,
        onStart: @escaping () -> Void
    ) {
        _viewModel = StateObject(
            wrappedValue: RoutinePreviewViewModel(
                routine: routine,
                context: context,
                routines: routines
            )
        )
        self.isWorkoutActive = isWorkoutActive
        self.onStart = onStart
    }

    private var content: RoutinePreviewContent {
        return viewModel.content
    }

    var body: some View {
        ZStack {
            TechnicalGridBackground()

            VStack(spacing: 0.0) {
                header

                Rectangle()
                    .fill(EndfieldPalette.borderSubtle)
                    .frame(height: 1.0)

                roadmap
            }
            .safeAreaInset(edge: .bottom, spacing: 0.0) {
                actionBar
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(EndfieldPalette.bgPrimary)
    }

    // MARK: Cabecera

    private var header: some View {
        VStack(alignment: .leading, spacing: 12.0) {
            HStack(spacing: 6.0) {
                Text("PLAN")
                    .font(EndfieldFont.mono(9.0, weight: .heavy))
                    .tracking(1.0)
                    .foregroundStyle(EndfieldPalette.accentYellow)
                    .padding(.horizontal, 4.0)
                    .padding(.vertical, 1.0)
                    .overlay {
                        ChamferedRectangle(cut: 3.0)
                            .stroke(EndfieldPalette.accentYellow.opacity(0.45), lineWidth: 1.0)
                    }
                    .fixedSize()

                Rectangle()
                    .fill(EndfieldPalette.borderSubtle)
                    .frame(height: 1.0)

                Text(exerciseCountText)
                    .font(EndfieldFont.label(8.0))
                    .tracking(0.8)
                    .monospacedDigit()
                    .foregroundStyle(EndfieldPalette.textSecondary)
                    .fixedSize()

                Text(setsCountText)
                    .font(EndfieldFont.label(8.0))
                    .tracking(0.8)
                    .monospacedDigit()
                    .foregroundStyle(EndfieldPalette.textSecondary)
                    .fixedSize()
            }

            Text(content.routineName.uppercased())
                .font(EndfieldFont.mono(20.0, weight: .heavy))
                .foregroundStyle(EndfieldPalette.textPrimary)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .fixedSize(horizontal: false, vertical: true)

            estimatePanel
        }
        .padding(.horizontal, 16.0)
        .padding(.top, 18.0)
        .padding(.bottom, 14.0)
    }

    private var exerciseCountText: String {
        return content.exerciseCount == 1 ? "1 EJERCICIO" : "\(content.exerciseCount) EJERCICIOS"
    }

    private var setsCountText: String {
        return content.totalSets == 1 ? "1 SERIE" : "\(content.totalSets) SERIES"
    }

    // MARK: Estimación

    private var estimatePanel: some View {
        VStack(alignment: .leading, spacing: 4.0) {
            Text("DURACIÓN HABITUAL")
                .font(EndfieldFont.label(8.0))
                .tracking(1.2)
                .foregroundStyle(EndfieldPalette.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            switch content.estimate.status {
            case .noHistory:
                Text("Todavía no hay suficientes entrenamientos")
                    .font(.system(.subheadline, design: .monospaced, weight: .bold))
                    .foregroundStyle(EndfieldPalette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                Text("La estimación aparecerá cuando completes esta rutina.")
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(EndfieldPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

            case .unavailable:
                Text("No se ha podido consultar el historial")
                    .font(.system(.subheadline, design: .monospaced, weight: .bold))
                    .foregroundStyle(EndfieldPalette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                Text("Vuelve a abrir la previsualización para intentarlo de nuevo.")
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(EndfieldPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

            case .singleSession, .average:
                Text(content.estimate.durationText ?? "—")
                    .font(EndfieldFont.mono(30.0, weight: .heavy))
                    .monospacedDigit()
                    .foregroundStyle(EndfieldPalette.accentYellow)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .accessibilityLabel(content.estimate.durationAccessibilityText ?? "")

                Text(content.estimate.sampleText ?? "")
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(EndfieldPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12.0)
        .padding(.vertical, 10.0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ChamferedRectangle(cut: EndfieldMetrics.tightCut * 0.8)
                .fill(EndfieldPalette.bgPanel)
        }
        .overlay {
            ChamferedRectangle(cut: EndfieldMetrics.tightCut * 0.8)
                .stroke(EndfieldPalette.borderSubtle, lineWidth: 1.0)
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: Hoja de ruta

    private var roadmap: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10.0) {
                EndfieldSectionHeader(code: "01", title: "Hoja de ruta")

                if content.exercises.isEmpty {
                    Text("Esta rutina no tiene ejercicios configurados.")
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(EndfieldPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6.0)
                } else {
                    ForEach(content.exercises) { (row: RoutinePreviewExerciseRow) in
                        RoutinePreviewRowView(row: row)
                    }
                }
            }
            .padding(.horizontal, 16.0)
            .padding(.top, 14.0)
            .padding(.bottom, 16.0)
        }
        .scrollDismissesKeyboard(.immediately)
    }

    // MARK: Acciones

    private var actionBar: some View {
        VStack(spacing: 8.0) {
            if isWorkoutActive {
                Text("Ya hay un entrenamiento activo. Termínalo o descártalo antes de empezar otro.")
                    .font(EndfieldFont.mono(9.0))
                    .foregroundStyle(EndfieldPalette.accentRed)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button(action: requestStart) {
                HStack(spacing: 8.0) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 11.0, weight: .bold))
                        .fixedSize()

                    Text("INICIAR ENTRENAMIENTO")
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .buttonStyle(EndfieldPrimaryButtonStyle())
            .disabled(isWorkoutActive || didRequestStart)
            .opacity(isWorkoutActive || didRequestStart ? 0.45 : 1.0)
            .accessibilityLabel("Iniciar entrenamiento con \(content.routineName)")
            .accessibilityHint("Cierra esta previsualización y abre la sesión con los ejercicios de la rutina.")

            Button("CERRAR") {
                dismiss()
            }
            .buttonStyle(EndfieldSecondaryButtonStyle())
            .accessibilityLabel("Cerrar la previsualización")
        }
        .padding(.horizontal, 16.0)
        .padding(.top, 10.0)
        .padding(.bottom, 8.0)
        .background(EndfieldPalette.bgPrimary)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(EndfieldPalette.borderSubtle)
                .frame(height: 1.0)
        }
    }

    /// Solo pide el inicio; la sesión la crea la pantalla de rutinas al cerrar
    /// la hoja, para no presentar dos pantallas modales a la vez.
    private func requestStart() {
        guard !didRequestStart, !isWorkoutActive else { return }
        didRequestStart = true

        #if canImport(UIKit)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        #endif

        onStart()
        dismiss()
    }
}

// MARK: - Fila de la hoja de ruta

private struct RoutinePreviewRowView: View {
    let row: RoutinePreviewExerciseRow

    var body: some View {
        HStack(alignment: .top, spacing: 10.0) {
            Text(String(format: "%02d", row.position))
                .font(EndfieldFont.mono(9.0, weight: .heavy))
                .monospacedDigit()
                .foregroundStyle(EndfieldPalette.accentCyan)
                .padding(.horizontal, 4.0)
                .padding(.vertical, 2.0)
                .overlay {
                    ChamferedRectangle(cut: 3.0)
                        .stroke(EndfieldPalette.accentCyan.opacity(0.45), lineWidth: 1.0)
                }
                .fixedSize()

            VStack(alignment: .leading, spacing: 5.0) {
                Text(row.name)
                    .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                    .foregroundStyle(EndfieldPalette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(prescriptionText)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(EndfieldPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(loadAndRestText)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(EndfieldPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let notes: String = row.notes {
                    Text(notes)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(EndfieldPalette.textSecondary.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 0.0)
        }
        .padding(11.0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ChamferedRectangle(cut: EndfieldMetrics.tightCut * 0.8)
                .fill(EndfieldPalette.bgPanel)
        }
        .overlay {
            ChamferedRectangle(cut: EndfieldMetrics.tightCut * 0.8)
                .stroke(EndfieldPalette.borderSubtle, lineWidth: 1.0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityDescription)
    }

    private var prescriptionText: String {
        let setsText: String = row.sets == 1 ? "1 serie" : "\(row.sets) series"
        return "\(setsText) · \(row.repsText)"
    }

    private var loadAndRestText: String {
        guard let loadText: String = row.loadText else { return row.restText }
        return "\(row.restText) · \(loadText)"
    }
}
