import SwiftUI
import SwiftData

// MARK: - Gráfica horizontal de volumen semanal

/// Barras horizontales de series completadas por grupo muscular en los
/// últimos 7 días. Cada barra se divide en segmentos medidos con la misma
/// escala: amarillo para las series objetivo y azul para las secundarias.
///
/// El hombro es un único músculo con tres porciones, así que ocupa **una sola
/// fila** con cuatro categorías: deltoides anterior, lateral, posterior y el
/// trabajo general del hombro (secundario).
/// Mantiene la estética táctica: barras finas, esquinas biseladas y contador
/// monospaciado.
struct WeeklyMuscleVolumeBarChart: View {

    /// Sesiones ya cargadas por la vista de Progreso.
    let sessions: [WorkoutSession]
    /// Final de la ventana móvil de siete días. Es la misma referencia que usa
    /// el mapa corporal, así que las dos representaciones no pueden discrepar.
    let referenceDate: Date
    /// Marcas de procedencia persistidas. La gráfica tiene que respetar la
    /// clasificación efectiva: un secundario que el usuario eliminó a mano no
    /// puede seguir sumando volumen.
    ///
    /// `@Query` no expone el error de su lectura, así que la pantalla las carga
    /// con `ModelContext.fetch` (que lanza) en una sola consulta y las pasa a
    /// este componente: un fallo no puede leerse como «sin personalización».
    let provenance: MuscleProvenanceSnapshot

    private static let labelWidth: CGFloat = 118.0
    private static let barHeight: CGFloat = 22.0
    private static let barSpacing: CGFloat = 4.0
    /// Referencia semanal de cardio aerobio. La barra de cardio se mide contra
    /// este valor fijo (y no contra su propio total) para que cada sesión
    /// alargue la barra en lugar de quedar siempre llena.
    private static let cardioReferenceMinutes: Int = 150

    var body: some View {
        VStack(alignment: .leading, spacing: 8.0) {
            Text("VOLUMEN SEMANAL // SERIES Y MINUTOS DE CARDIO")
                .font(EndfieldFont.label(9.0, weight: .bold))
                .tracking(1.0)
                .foregroundStyle(EndfieldPalette.accentYellow)
                .lineLimit(1)
                .minimumScaleFactor(0.55)

            if let items: [WeeklyMuscleVolumeItem] = computeItems() {
                VStack(spacing: Self.barSpacing) {
                    ForEach(items) { (item: WeeklyMuscleVolumeItem) in
                        WeeklyMuscleVolumeRow(
                            item: item,
                            labelWidth: Self.labelWidth,
                            barHeight: Self.barHeight
                        )
                    }
                }
            } else {
                // Sin procedencia legible no se pinta volumen: contar los
                // músculos inferidos devolvería los que el usuario quitó.
                Text("VOLUMEN NO DISPONIBLE")
                    .font(EndfieldFont.mono(9.0, weight: .semibold))
                    .foregroundStyle(EndfieldPalette.accentRed)

                Text("No se pudo leer la personalización muscular, así que no se ha calculado el volumen para no contar músculos que quitaste a mano.")
                    .font(EndfieldFont.label(8.0))
                    .foregroundStyle(EndfieldPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Cálculo

    /// Compone una fila por grupo muscular y otra para los minutos de cardio.
    /// El hombro aparece una sola vez con sus cuatro categorías. Devuelve
    /// siempre todos los grupos, incluidos los que van a 0.
    private func computeItems() -> [WeeklyMuscleVolumeItem]? {
        // La procedencia es obligatoria en el cálculo: sin una lectura correcta
        // no hay volumen, en lugar de un volumen calculado como si no hubiera
        // personalizaciones.
        guard let provenanceMap: [UUID: MuscleClassificationProvenance] = provenance.map else {
            return nil
        }
        let summary: WeeklyMuscleVolumeSummary = WeeklyMuscleVolumeService.summary(
            sessions: sessions,
            provenance: provenanceMap,
            referenceDate: referenceDate
        )
        // Las series comparten una única escala; el cardio mantiene la suya en
        // minutos y no se mezcla con los contadores musculares.
        let minutesScale: Int = max(Self.cardioReferenceMinutes, summary.cardioMinutes)

        return MuscleGroup.progressRows.map { (group: MuscleGroup) -> WeeklyMuscleVolumeItem in
            if group == .cardio {
                return WeeklyMuscleVolumeItem(
                    group: group,
                    categories: [
                        WeeklyMuscleVolumeItemCategory(muscle: .cardio, role: .primary, value: summary.cardioMinutes)
                    ],
                    unitSuffix: " min",
                    scale: minutesScale
                )
            }

            if group == .shoulder {
                let shoulder: ShoulderDeltoidVolume = summary.shoulderVolume
                return WeeklyMuscleVolumeItem(
                    group: group,
                    categories: [
                        WeeklyMuscleVolumeItemCategory(
                            muscle: .deltoidAnterior,
                            role: .primary,
                            value: shoulder.anteriorSets
                        ),
                        WeeklyMuscleVolumeItemCategory(
                            muscle: .deltoidLateral,
                            role: .primary,
                            value: shoulder.lateralSets
                        ),
                        WeeklyMuscleVolumeItemCategory(
                            muscle: .deltoidPosterior,
                            role: .primary,
                            value: shoulder.posteriorSets
                        ),
                        WeeklyMuscleVolumeItemCategory(
                            muscle: .shoulder,
                            role: .secondary,
                            value: shoulder.secondarySets
                        )
                    ],
                    unitSuffix: "",
                    scale: summary.maxTotalSets
                )
            }

            let volume: MuscleSetVolume = summary.volume(for: group)
            return WeeklyMuscleVolumeItem(
                group: group,
                categories: [
                    WeeklyMuscleVolumeItemCategory(muscle: group, role: .primary, value: volume.primarySets),
                    WeeklyMuscleVolumeItemCategory(muscle: group, role: .secondary, value: volume.secondarySets)
                ],
                unitSuffix: "",
                scale: summary.maxTotalSets
            )
        }
    }
}

// MARK: - Modelo de fila

/// Una categoría de la fila: qué músculo o porción representa, con qué papel y
/// cuántas series cuenta.
struct WeeklyMuscleVolumeItemCategory: Equatable {
    enum Role: Equatable {
        case primary
        case secondary
    }

    let muscle: MuscleGroup
    let role: Role
    let value: Int
}

struct WeeklyMuscleVolumeItem: Identifiable {
    let group: MuscleGroup
    /// Categorías de la fila, en orden de dibujo. El hombro usa cuatro; el
    /// resto de grupos, dos (objetivo y secundarias).
    let categories: [WeeklyMuscleVolumeItemCategory]
    /// Sufijo de la unidad cuando el valor no son series (` min`).
    let unitSuffix: String
    /// Escala compartida de la barra: el mayor volumen combinado de la semana.
    let scale: Int

    var id: String {
        return group.rawValue
    }

    var values: [Int] {
        return categories.map { (category: WeeklyMuscleVolumeItemCategory) -> Int in
            return max(category.value, 0)
        }
    }

    var totalValue: Int {
        return values.reduce(0) { (partial: Int, value: Int) -> Int in
            return partial + value
        }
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
    /// Azul de la porción lateral del deltoides: más claro que el de las
    /// series secundarias para distinguirlo sobre el fondo oscuro.
    private static let lateralDeltoidColor: Color = Color(
        red: 64.0 / 255.0,
        green: 170.0 / 255.0,
        blue: 255.0 / 255.0
    )
    /// Morado de la porción posterior del deltoides.
    private static let posteriorDeltoidColor: Color = Color(
        red: 176.0 / 255.0,
        green: 120.0 / 255.0,
        blue: 255.0 / 255.0
    )
    /// Gris del trabajo general del hombro (series secundarias).
    private static let shoulderSecondaryColor: Color = Color(white: 0.62)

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

                if item.categories.count == 2 {
                    twoSegmentBar(available: available)
                } else {
                    segmentedBar(available: available)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: barHeight)
        }
    }

    // MARK: Dos segmentos (resto de grupos)

    @ViewBuilder
    private func twoSegmentBar(available: CGFloat) -> some View {
        let primaryValue: Int = item.categories[0].value
        let secondaryValue: Int = item.categories[1].value
        let widths: WeeklyMuscleVolumeBarWidths = WeeklyMuscleVolumeBarWidths.widths(
            available: available,
            primarySets: primaryValue,
            secondarySets: secondaryValue,
            maxTotalSets: item.scale
        )
        let placement: WeeklyMuscleVolumeLabelPlacement = WeeklyMuscleVolumeLabelLayout.placement(
            available: available,
            widths: widths,
            primaryValue: primaryValue,
            secondaryValue: secondaryValue,
            primaryUnitSuffix: item.unitSuffix
        )

        ZStack(alignment: .leading) {
            track

            if widths.total > 0.0 {
                HStack(spacing: 0.0) {
                    if widths.primary > 0.0 {
                        Rectangle()
                            .fill(segmentColor(for: item.categories[0]))
                            .frame(width: widths.primary)
                    }

                    if widths.secondary > 0.0 {
                        Rectangle()
                            .fill(segmentColor(for: item.categories[1]))
                            .frame(width: widths.secondary)
                    }
                }
                .frame(height: barHeight)
                .clipShape(ChamferedRectangle(cut: 2.0))
            }

            frameBorder

            twoSegmentLabels(placement: placement, primaryValue: primaryValue, secondaryValue: secondaryValue)
        }
    }

    @ViewBuilder
    private func twoSegmentLabels(
        placement: WeeklyMuscleVolumeLabelPlacement,
        primaryValue: Int,
        secondaryValue: Int
    ) -> some View {
        if item.totalValue <= 0 {
            // Semana sin volumen: pista vacía y el cero en el patrón de siempre.
            valueLabel(
                text: "\(primaryValue)\(item.unitSuffix)",
                offset: 8.0,
                tint: EndfieldPalette.textPrimary,
                isInside: false,
                drawsBackground: false
            )
        } else {
            if let offset: CGFloat = placement.primaryOffset {
                valueLabel(
                    text: "\(primaryValue)\(item.unitSuffix)",
                    offset: offset,
                    tint: segmentColor(for: item.categories[0]),
                    isInside: placement.primaryInside,
                    drawsBackground: !placement.primaryInside
                )
            }

            if let offset: CGFloat = placement.secondaryOffset {
                valueLabel(
                    text: "\(secondaryValue)",
                    offset: offset,
                    tint: segmentColor(for: item.categories[1]),
                    isInside: placement.secondaryInside,
                    drawsBackground: !placement.secondaryInside
                )
            }
        }
    }

    // MARK: Varias categorías (fila de hombro)

    @ViewBuilder
    private func segmentedBar(available: CGFloat) -> some View {
        let values: [Int] = item.values
        let widths: WeeklyMuscleVolumeSegmentedWidths = WeeklyMuscleVolumeSegmentedWidths.widths(
            available: available,
            values: values,
            maxTotalSets: item.scale
        )
        let labels: [WeeklyMuscleVolumeSegmentLabel] = WeeklyMuscleVolumeSegmentLabelLayout.labels(
            available: available,
            widths: widths.segmentWidths,
            values: values,
            unitSuffix: item.unitSuffix
        )

        ZStack(alignment: .leading) {
            track

            if widths.total > 0.0 {
                HStack(spacing: 0.0) {
                    ForEach(Array(widths.segmentWidths.indices), id: \.self) { (index: Int) in
                        Rectangle()
                            .fill(segmentColor(for: item.categories[index]))
                            .frame(width: widths.segmentWidths[index])
                    }
                }
                .frame(height: barHeight)
                .clipShape(ChamferedRectangle(cut: 2.0))
            }

            frameBorder

            if item.totalValue <= 0 {
                valueLabel(
                    text: "0",
                    offset: 8.0,
                    tint: EndfieldPalette.textPrimary,
                    isInside: false,
                    drawsBackground: false
                )
            } else {
                ForEach(labels, id: \.index) { (label: WeeklyMuscleVolumeSegmentLabel) in
                    valueLabel(
                        text: "\(item.categories[label.index].value)",
                        offset: label.offset,
                        tint: segmentColor(for: item.categories[label.index]),
                        isInside: label.isInside,
                        drawsBackground: !label.isInside
                    )
                }
            }
        }
    }

    // MARK: Piezas compartidas

    private var track: some View {
        ChamferedRectangle(cut: 2.0)
            .fill(EndfieldPalette.bgElevated)
    }

    private var frameBorder: some View {
        ChamferedRectangle(cut: 2.0)
            .stroke(EndfieldPalette.borderSubtle, lineWidth: 1.0)
    }

    /// Color de una categoría. Las porciones del deltoides tienen color propio;
    /// el trabajo general del hombro usa el gris de las series secundarias.
    private func segmentColor(for category: WeeklyMuscleVolumeItemCategory) -> Color {
        if category.role == .secondary {
            return category.muscle.isShoulder ? Self.shoulderSecondaryColor : Self.secondarySegmentColor
        }

        switch category.muscle {
        case .deltoidLateral:
            return Self.lateralDeltoidColor
        case .deltoidPosterior:
            return Self.posteriorDeltoidColor
        default:
            return EndfieldPalette.accentYellow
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
