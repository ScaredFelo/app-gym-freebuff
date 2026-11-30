import SwiftUI

// MARK: - Gráfica horizontal de volumen semanal

/// Barras horizontales de series completadas por grupo muscular en los
/// últimos 7 días. Cada barra se divide en dos segmentos medidos con la misma
/// escala: amarillo para las series objetivo y azul para las secundarias.
/// Mantiene la estética táctica: barras finas, esquinas biseladas y contador
/// monospaciado.
struct WeeklyMuscleVolumeBarChart: View {
    let sessions: [WorkoutSession]

    private static let labelWidth: CGFloat = 118.0
    private static let barHeight: CGFloat = 22.0
    private static let barSpacing: CGFloat = 4.0
    /// Referencia semanal de cardio aerobio. La barra de cardio se mide contra
    /// este valor fijo (y no contra su propio total) para que cada sesión
    /// alargue la barra en lugar de quedar siempre llena.
    private static let cardioReferenceMinutes: Int = 150

    var body: some View {
        let items: [WeeklyMuscleVolumeItem] = computeItems()

        VStack(alignment: .leading, spacing: 8.0) {
            Text("VOLUMEN SEMANAL // SERIES Y MINUTOS DE CARDIO")
                .font(EndfieldFont.label(9.0, weight: .bold))
                .tracking(1.0)
                .foregroundStyle(EndfieldPalette.accentYellow)
                .lineLimit(1)
                .minimumScaleFactor(0.55)

            VStack(spacing: Self.barSpacing) {
                ForEach(items) { (item: WeeklyMuscleVolumeItem) in
                    WeeklyMuscleVolumeRow(
                        item: item,
                        labelWidth: Self.labelWidth,
                        barHeight: Self.barHeight
                    )
                }
            }
        }
    }

    // MARK: Cálculo

    /// Compone una fila por grupo muscular con las series objetivo y
    /// secundarias de la semana, y otra para los minutos de cardio. Devuelve
    /// siempre todos los grupos, incluidos los que van a 0.
    private func computeItems() -> [WeeklyMuscleVolumeItem] {
        let summary: WeeklyMuscleVolumeSummary = WeeklyMuscleVolumeService.summary(sessions: sessions)
        // Las series comparten una única escala; el cardio mantiene la suya en
        // minutos y no se mezcla con los contadores musculares.
        let minutesScale: Int = max(Self.cardioReferenceMinutes, summary.cardioMinutes)

        return MuscleGroup.allCases.map { (group: MuscleGroup) -> WeeklyMuscleVolumeItem in
            if group == .cardio {
                return WeeklyMuscleVolumeItem(
                    group: group,
                    primaryValue: summary.cardioMinutes,
                    secondaryValue: 0,
                    unitSuffix: " min",
                    scale: minutesScale
                )
            }

            let volume: MuscleSetVolume = summary.volume(for: group)
            return WeeklyMuscleVolumeItem(
                group: group,
                primaryValue: volume.primarySets,
                secondaryValue: volume.secondarySets,
                unitSuffix: "",
                scale: summary.maxTotalSets
            )
        }
    }
}

// MARK: - Modelo de fila

struct WeeklyMuscleVolumeItem: Identifiable {
    let group: MuscleGroup
    /// Series objetivo (segmento amarillo) o, en cardio, minutos acumulados.
    let primaryValue: Int
    /// Series secundarias (segmento azul). El cardio siempre es 0.
    let secondaryValue: Int
    /// Sufijo de la unidad cuando el valor no son series (` min`).
    let unitSuffix: String
    /// Escala compartida de la barra: el mayor volumen combinado de la semana.
    let scale: Int

    var id: String {
        return group.rawValue
    }

    var totalValue: Int {
        return max(0, primaryValue) + max(0, secondaryValue)
    }
}

// MARK: - Fila

struct WeeklyMuscleVolumeRow: View {
    let item: WeeklyMuscleVolumeItem
    let labelWidth: CGFloat
    let barHeight: CGFloat

    /// Azul de las series secundarias. Contrasta con el amarillo y con el
    /// fondo carbón de la pista sin tocar la paleta general.
    private static let secondarySegmentColor: Color = Color(
        red: 77.0 / 255.0,
        green: 141.0 / 255.0,
        blue: 255.0 / 255.0
    )

    var body: some View {
        HStack(spacing: 8.0) {
            Text(item.group.shortName.uppercased())
                .font(EndfieldFont.label(11.0, weight: .semibold))
                .foregroundStyle(EndfieldPalette.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(width: labelWidth, alignment: .trailing)

            GeometryReader { (proxy: GeometryProxy) in
                let available: CGFloat = max(proxy.size.width, 0.0)
                let widths: WeeklyMuscleVolumeBarWidths = WeeklyMuscleVolumeBarWidths.widths(
                    available: available,
                    primarySets: item.primaryValue,
                    secondarySets: item.secondaryValue,
                    maxTotalSets: item.scale
                )
                let placement: WeeklyMuscleVolumeLabelPlacement = WeeklyMuscleVolumeLabelLayout.placement(
                    available: available,
                    widths: widths,
                    primaryValue: item.primaryValue,
                    secondaryValue: item.secondaryValue,
                    primaryUnitSuffix: item.unitSuffix
                )

                ZStack(alignment: .leading) {
                    ChamferedRectangle(cut: 2.0)
                        .fill(EndfieldPalette.bgElevated)

                    filledSegments(widths: widths)

                    ChamferedRectangle(cut: 2.0)
                        .stroke(EndfieldPalette.borderSubtle, lineWidth: 1.0)

                    valueLabels(placement: placement)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: barHeight)
        }
    }

    // MARK: Segmentos

    /// Amarillo y azul pegados, sin separación: la barra se recorta una sola
    /// vez con el bisel de la pista para que el empalme no deje hueco.
    @ViewBuilder
    private func filledSegments(widths: WeeklyMuscleVolumeBarWidths) -> some View {
        if widths.total > 0.0 {
            HStack(spacing: 0.0) {
                if widths.primary > 0.0 {
                    Rectangle()
                        .fill(EndfieldPalette.accentYellow)
                        .frame(width: widths.primary)
                }

                if widths.secondary > 0.0 {
                    Rectangle()
                        .fill(Self.secondarySegmentColor)
                        .frame(width: widths.secondary)
                }
            }
            .frame(height: barHeight)
            .clipShape(ChamferedRectangle(cut: 2.0))
        }
    }

    // MARK: Números

    @ViewBuilder
    private func valueLabels(placement: WeeklyMuscleVolumeLabelPlacement) -> some View {
        if item.totalValue <= 0 {
            // Semana sin volumen: pista vacía y el cero en el patrón de siempre.
            valueLabel(
                text: "\(item.primaryValue)\(item.unitSuffix)",
                offset: 8.0,
                tint: EndfieldPalette.textPrimary,
                isInside: false,
                drawsBackground: false
            )
        } else {
            if let offset: CGFloat = placement.primaryOffset {
                valueLabel(
                    text: "\(item.primaryValue)\(item.unitSuffix)",
                    offset: offset,
                    tint: EndfieldPalette.accentYellow,
                    isInside: placement.primaryInside,
                    drawsBackground: !placement.primaryInside
                )
            }

            if let offset: CGFloat = placement.secondaryOffset {
                valueLabel(
                    text: "\(item.secondaryValue)",
                    offset: offset,
                    tint: Self.secondarySegmentColor,
                    isInside: placement.secondaryInside,
                    drawsBackground: !placement.secondaryInside
                )
            }
        }
    }

    /// Un número dentro de su segmento se lee en negro, como hasta ahora. Si el
    /// segmento es demasiado estrecho el número sale al lado con una placa
    /// oscura, así sigue siendo legible sin agrandar la barra.
    private func valueLabel(
        text: String,
        offset: CGFloat,
        tint: Color,
        isInside: Bool,
        drawsBackground: Bool
    ) -> some View {
        Text(text)
            .font(EndfieldFont.mono(11.0, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(isInside ? EndfieldPalette.bgPrimary : tint)
            .fixedSize()
            .padding(.horizontal, drawsBackground ? 2.0 : 0.0)
            .background {
                if drawsBackground {
                    ChamferedRectangle(cut: 2.0)
                        .fill(EndfieldPalette.bgPrimary.opacity(0.82))
                }
            }
            .padding(.leading, offset)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
