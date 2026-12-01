import SwiftUI

// MARK: - Mapa de músculos trabajados (Progreso)

/// Representación anatómica frontal y posterior de los músculos principales
/// trabajados en la ventana móvil de siete días.
///
/// Reutiliza la geometría de `FrontHumanSilhouetteView` y
/// `BackHumanSilhouetteView` (la misma de la ficha técnica) y el resolutor
/// `MuscleHighlightResolver`. Solo se iluminan músculos con trabajo **principal**
/// dentro de la ventana; un músculo secundario nunca enciende el cuerpo.
struct ProgressMuscleMapSection: View {

    /// Sesiones ya cargadas por la vista de Progreso.
    let sessions: [WorkoutSession]
    /// Marcas de procedencia musculares leídas una sola vez por la pantalla.
    let provenance: MuscleProvenanceSnapshot
    /// Referencia temporal compartida con la gráfica de volumen.
    let referenceDate: Date

    @State private var showsFrontView: Bool = true

    private var resolution: ProgressMuscleMapService.Result? {
        guard let provenanceMap: [UUID: MuscleClassificationProvenance] = provenance.map else {
            return nil
        }
        return ProgressMuscleMapService.result(
            sessions: sessions,
            provenance: provenanceMap,
            referenceDate: referenceDate
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10.0) {
            Text("MÚSCULOS TRABAJADOS // ÚLTIMOS 7 DÍAS")
                .font(EndfieldFont.label(9.0, weight: .bold))
                .tracking(1.0)
                .foregroundStyle(EndfieldPalette.accentYellow)
                .lineLimit(1)
                .minimumScaleFactor(0.55)

            if let resolution: ProgressMuscleMapService.Result = resolution {
                Text(periodText(window: resolution.window))
                    .font(EndfieldFont.label(7.5))
                    .tracking(0.6)
                    .foregroundStyle(EndfieldPalette.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)

                viewSelector

                silhouette(highlightedMuscles: resolution.highlightedMuscles)

                legend(highlightedMuscles: resolution.highlightedMuscles)
            } else {
                // Sin una lectura correcta de la procedencia no se puede
                // decidir la clasificación efectiva: no se ilumina nada antes
                // que arriesgar músculos que el usuario quitó a mano.
                Text("MAPA NO DISPONIBLE")
                    .font(EndfieldFont.mono(9.0, weight: .semibold))
                    .foregroundStyle(EndfieldPalette.accentRed)

                Text("No se pudo leer la personalización muscular, así que no se ha representado ningún músculo.")
                    .font(EndfieldFont.label(8.0))
                    .foregroundStyle(EndfieldPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Periodo

    private func periodText(window: ProgressActivityWindow) -> String {
        let style: Date.FormatStyle = Date.FormatStyle.dateTime
            .day(.twoDigits)
            .month(.twoDigits)
            .hour()
            .minute()

        return "\(window.start.formatted(style))  →  \(window.referenceDate.formatted(style))"
    }

    // MARK: Selector frontal / posterior

    private var viewSelector: some View {
        HStack(spacing: 2.0) {
            viewOption(title: "FRONTAL", isFront: true)
            viewOption(title: "POSTERIOR", isFront: false)
        }
        .padding(2.0)
        .background {
            Capsule()
                .fill(EndfieldPalette.bgElevated)
        }
        .overlay {
            Capsule()
                .stroke(EndfieldPalette.borderSubtle, lineWidth: 1.0)
        }
    }

    private func viewOption(title: String, isFront: Bool) -> some View {
        let isSelected: Bool = showsFrontView == isFront

        return Button {
            showsFrontView = isFront
        } label: {
            Text(title)
                .font(EndfieldFont.label(9.0, weight: .bold))
                .tracking(1.0)
                .foregroundStyle(isSelected ? EndfieldPalette.bgPrimary : EndfieldPalette.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6.0)
                .background {
                    Capsule()
                        .fill(isSelected ? EndfieldPalette.accentYellow : Color.clear)
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isFront ? "Vista frontal" : "Vista posterior")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: Silueta

    private func silhouette(highlightedMuscles: [MuscleGroup]) -> some View {
        let role: (MuscleGroup) -> MuscleHighlightRole =
            ProgressMuscleMapService.roleProvider(highlightedMuscles: highlightedMuscles)

        return ZStack {
            EndfieldPalette.bgPrimary.opacity(0.55)

            TechnicalGridOverlay(step: 12.0, lineColor: Color.white.opacity(0.05))

            Group {
                if showsFrontView {
                    FrontHumanSilhouetteView(role: role)
                } else {
                    BackHumanSilhouetteView(role: role)
                }
            }
            .frame(width: 120.0, height: 240.0)
        }
        // La silueta mantiene el tamaño exacto con el que se dibujó: no se
        // recorta ni se reescala, así que ninguna región se corta.
        .frame(maxWidth: .infinity)
        .frame(height: 240.0)
        .clipShape(ChamferedRectangle(cut: 6.0))
        .overlay {
            ChamferedRectangle(cut: 6.0)
                .stroke(EndfieldPalette.borderSubtle, lineWidth: 1.0)
        }
        .overlay {
            TacticalCornerCrosses(
                size: 5.0,
                inset: 3.0,
                tint: EndfieldPalette.accentCyan.opacity(0.45)
            )
        }
        .accessibilityLabel("Mapa de músculos trabajados, vista \(showsFrontView ? "frontal" : "posterior")")
    }

    // MARK: Leyenda

    private func legend(highlightedMuscles: [MuscleGroup]) -> some View {
        VStack(spacing: 6.0) {
            HStack(spacing: 14.0) {
                legendMark(color: MuscleHighlightRole.primary.legendColor, label: "TRABAJADO")
                legendMark(color: MuscleHighlightRole.inactive.legendColor, label: "SIN TRABAJO")
                Spacer(minLength: 0.0)
            }

            if highlightedMuscles.isEmpty {
                Text("SIN MÚSCULOS PRINCIPALES EN LOS ÚLTIMOS 7 DÍAS")
                    .font(EndfieldFont.label(8.0))
                    .tracking(0.8)
                    .foregroundStyle(EndfieldPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(muscleNames(highlightedMuscles))
                    .font(EndfieldFont.label(8.0))
                    .tracking(0.7)
                    .foregroundStyle(EndfieldPalette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func muscleNames(_ muscles: [MuscleGroup]) -> String {
        return muscles
            .map { (muscle: MuscleGroup) -> String in
                return muscle.shortName.uppercased()
            }
            .joined(separator: "  /  ")
    }

    private func legendMark(color: Color, label: String) -> some View {
        HStack(spacing: 5.0) {
            Rectangle()
                .fill(color)
                .frame(width: 6.0, height: 6.0)

            Text(label)
                .font(EndfieldFont.label(8.0))
                .tracking(1.0)
                .foregroundStyle(EndfieldPalette.textSecondary)
                .fixedSize()
        }
    }
}
