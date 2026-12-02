import SwiftUI

// MARK: - Calendario mensual de Evolución Física

/// Calendario mensual de 42 celdas con indicadores de fotografías y medidas.
///
/// No consulta datos: recibe los indicadores ya construidos por el ViewModel a
/// partir de una única lectura. La semana empieza en lunes y las fechas futuras
/// quedan deshabilitadas, aunque el mes se pueda consultar.
struct PhysicalProgressCalendarView: View {
    let month: PhysicalProgressMonth
    let today: PhysicalProgressDay?
    let indicators: [Int: PhysicalProgressDayIndicator]

    let isFuture: (PhysicalProgressDay) -> Bool
    let isToday: (PhysicalProgressDay) -> Bool
    let onSelect: (PhysicalProgressDay) -> Void
    let onPreviousMonth: () -> Void
    let onNextMonth: () -> Void
    let onToday: () -> Void

    private let weekdayTitles: [String] = ["L", "M", "X", "J", "V", "S", "D"]
    private let columns: [GridItem] = Array(
        repeating: GridItem(.flexible(), spacing: 3.0),
        count: 7
    )

    var body: some View {
        VStack(alignment: .leading, spacing: 9.0) {
            monthHeader
            weekdayHeader

            LazyVGrid(columns: columns, spacing: 3.0) {
                ForEach(0..<42, id: \.self) { (index: Int) in
                    if let day: PhysicalProgressDay = month.cells[index] {
                        dayCell(day)
                    } else {
                        Color.clear
                            .frame(height: 34.0)
                            .accessibilityHidden(true)
                    }
                }
            }

            if isEntireMonthInTheFuture {
                Text("NO SE PUEDEN REGISTRAR FECHAS FUTURAS")
                    .font(EndfieldFont.label(7.5))
                    .tracking(0.7)
                    .foregroundStyle(EndfieldPalette.accentRed.opacity(0.9))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }

            legend
        }
    }

    // MARK: Cabecera

    private var monthHeader: some View {
        VStack(spacing: 4.0) {
            HStack(spacing: 8.0) {
                Button {
                    onPreviousMonth()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11.0, weight: .bold))
                }
                .buttonStyle(EndfieldSquareButtonStyle(size: 28.0))
                .accessibilityLabel("Mes anterior")

                Spacer(minLength: 4.0)

                VStack(spacing: 2.0) {
                    Text(month.title)
                        .font(EndfieldFont.label(10.0, weight: .bold))
                        .tracking(1.0)
                        .foregroundStyle(EndfieldPalette.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)

                    Text("LUN — DOM")
                        .font(EndfieldFont.label(7.0))
                        .tracking(0.8)
                        .foregroundStyle(EndfieldPalette.textSecondary)
                }

                Spacer(minLength: 4.0)

                Button {
                    onNextMonth()
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11.0, weight: .bold))
                }
                .buttonStyle(EndfieldSquareButtonStyle(size: 28.0))
                .accessibilityLabel("Mes siguiente")
            }

            HStack {
                Spacer(minLength: 0.0)

                Button {
                    onToday()
                } label: {
                    Text("HOY")
                        .font(EndfieldFont.label(7.0, weight: .bold))
                        .tracking(0.6)
                }
                .buttonStyle(EndfieldSecondaryButtonStyle(fullWidth: false, compact: true, tint: EndfieldPalette.accentCyan))
                .disabled(today == nil)
                .accessibilityLabel("Ir al mes actual")
            }
        }
    }

    private var weekdayHeader: some View {
        LazyVGrid(columns: columns, spacing: 3.0) {
            ForEach(weekdayTitles, id: \.self) { (title: String) in
                Text(title)
                    .font(EndfieldFont.label(7.5, weight: .bold))
                    .tracking(0.5)
                    .foregroundStyle(EndfieldPalette.textSecondary)
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)
            }
        }
        .padding(.top, 3.0)
    }

    // MARK: Día

    private func dayCell(_ day: PhysicalProgressDay) -> some View {
        let indicator: PhysicalProgressDayIndicator = indicators[day.key] ?? .empty
        let future: Bool = isFuture(day)
        let todayFlag: Bool = isToday(day)

        return Button {
            onSelect(day)
        } label: {
            VStack(spacing: 2.0) {
                Text("\(day.day)")
                    .font(EndfieldFont.mono(11.0, weight: todayFlag ? .heavy : .semibold))
                    .monospacedDigit()
                    .foregroundStyle(
                        future
                            ? EndfieldPalette.textSecondary.opacity(0.45)
                            : (indicator.hasContent ? EndfieldPalette.textPrimary : EndfieldPalette.textSecondary)
                    )
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)

                Spacer(minLength: 0.0)

                indicatorBars(indicator)
                    .frame(height: 3.0)
            }
            .padding(.vertical, 4.0)
            .padding(.horizontal, 2.0)
            .frame(maxWidth: .infinity)
            .frame(height: 34.0)
            .background(
                ChamferedRectangle(cut: EndfieldMetrics.cellCut)
                    .fill(indicator.hasContent && !future ? EndfieldPalette.bgElevated : Color.clear)
            )
            .overlay {
                ChamferedRectangle(cut: EndfieldMetrics.cellCut)
                    .stroke(
                        dayBorderColor(today: todayFlag, future: future, indicator: indicator),
                        lineWidth: todayFlag ? 1.3 : 1.0
                    )
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(future)
        .opacity(future ? 0.72 : 1.0)
        .accessibilityLabel(accessibilityLabel(for: day, indicator: indicator, future: future))
        .accessibilityAddTraits(future ? [] : .isButton)
    }

    private func indicatorBars(_ indicator: PhysicalProgressDayIndicator) -> some View {
        HStack(spacing: 1.0) {
            if indicator.hasPhotos {
                Rectangle()
                    .fill(EndfieldPalette.accentYellow)
                    .frame(width: 7.0, height: 3.0)
            }
            if indicator.hasMeasurements {
                Rectangle()
                    .fill(EndfieldPalette.accentCyan)
                    .frame(width: 7.0, height: 3.0)
            }
            if !indicator.hasPhotos && !indicator.hasMeasurements && indicator.hasNote {
                Rectangle()
                    .fill(EndfieldPalette.textSecondary)
                    .frame(width: 7.0, height: 3.0)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func dayBorderColor(
        today: Bool,
        future: Bool,
        indicator: PhysicalProgressDayIndicator
    ) -> Color {
        if future {
            return EndfieldPalette.borderSubtle.opacity(0.5)
        }
        if today {
            return EndfieldPalette.textPrimary.opacity(0.8)
        }
        if indicator.hasContent {
            return EndfieldPalette.borderSubtle
        }
        return EndfieldPalette.borderSubtle.opacity(0.55)
    }

    private func accessibilityLabel(
        for day: PhysicalProgressDay,
        indicator: PhysicalProgressDayIndicator,
        future: Bool
    ) -> String {
        var parts: [String] = [PhysicalProgressDisplay.shortDate(day)]
        if future {
            parts.append("fecha futura, no seleccionable")
        } else if indicator.hasPhotos && indicator.hasMeasurements {
            parts.append("fotografías y medidas")
        } else if indicator.hasPhotos {
            parts.append("fotografías")
        } else if indicator.hasMeasurements {
            parts.append("medidas")
        } else if indicator.hasNote {
            parts.append("nota")
        } else {
            parts.append("sin registro")
        }
        if isToday(day) {
            parts.append("hoy")
        }
        return parts.joined(separator: ", ")
    }

    // MARK: Leyenda

    private var legend: some View {
        HStack(spacing: 11.0) {
            legendItem(color: EndfieldPalette.accentYellow, title: "FOTOS")
            legendItem(color: EndfieldPalette.accentCyan, title: "MEDIDAS")

            HStack(spacing: 3.0) {
                Rectangle()
                    .fill(EndfieldPalette.accentYellow)
                    .frame(width: 6.0, height: 3.0)
                Rectangle()
                    .fill(EndfieldPalette.accentCyan)
                    .frame(width: 6.0, height: 3.0)
                Text("AMBOS")
                    .font(EndfieldFont.label(7.0))
                    .tracking(0.6)
                    .foregroundStyle(EndfieldPalette.textSecondary)
            }

            HStack(spacing: 3.0) {
                Rectangle()
                    .fill(EndfieldPalette.textSecondary)
                    .frame(width: 6.0, height: 3.0)
                Text("NOTA")
                    .font(EndfieldFont.label(7.0))
                    .tracking(0.6)
                    .foregroundStyle(EndfieldPalette.textSecondary)
            }

            Spacer(minLength: 0.0)
        }
        .padding(.top, 2.0)
    }

    private func legendItem(color: Color, title: String) -> some View {
        HStack(spacing: 3.0) {
            Rectangle()
                .fill(color)
                .frame(width: 7.0, height: 3.0)
            Text(title)
                .font(EndfieldFont.label(7.0))
                .tracking(0.6)
                .foregroundStyle(EndfieldPalette.textSecondary)
        }
    }

    private var isEntireMonthInTheFuture: Bool {
        guard let today, let first = month.firstDay else { return false }
        return first.key > today.key
    }
}
