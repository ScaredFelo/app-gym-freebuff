import SwiftUI

// MARK: - Galería de fotografías

/// Cuadrícula de las fotografías reales de Evolución Física.
///
/// Las miniaturas se cargan de forma diferida y decodificada a un tamaño
/// reducido; no se cargan todos los originales a la vez. La lista de elementos
/// la construye el ViewModel desde los registros, no desde una colección
/// persistente paralela.
struct PhysicalProgressGalleryView: View {
    let items: [PhysicalProgressGalleryItem]
    let storage: PhysicalProgressPhotoStorageService?
    let onSelect: (PhysicalProgressGalleryItem) -> Void

    private let columns: [GridItem] = Array(
        repeating: GridItem(.flexible(), spacing: 5.0),
        count: 3
    )

    var body: some View {
        Group {
            if items.isEmpty {
                emptyState
            } else {
                LazyVGrid(columns: columns, spacing: 5.0) {
                    ForEach(items) { (item: PhysicalProgressGalleryItem) in
                        galleryCell(item)
                    }
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 7.0) {
            HStack(spacing: 7.0) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 17.0, weight: .semibold))
                    .foregroundStyle(EndfieldPalette.textSecondary)

                Text("SIN FOTOGRAFÍAS")
                    .font(EndfieldFont.label(9.0))
                    .tracking(0.8)
                    .foregroundStyle(EndfieldPalette.textSecondary)
            }

            Text("Las fotografías que añadas a tus registros diarios aparecerán aquí, las más recientes primero.")
                .font(EndfieldFont.mono(8.0))
                .foregroundStyle(EndfieldPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4.0)
    }

    private func galleryCell(_ item: PhysicalProgressGalleryItem) -> some View {
        Button {
            onSelect(item)
        } label: {
            ZStack(alignment: .bottomLeading) {
                PhysicalProgressPhotoImage(
                    fileName: item.fileName,
                    storage: storage,
                    maxPixelSize: 300.0,
                    contentMode: .fill
                )
                .frame(maxWidth: .infinity)
                .frame(height: 122.0)
                .clipped()

                VStack(alignment: .leading, spacing: 2.0) {
                    Text(PhysicalProgressDisplay.shortDate(item.day))
                        .font(EndfieldFont.mono(7.5, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(EndfieldPalette.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)

                    Text(categoryTitle(item.category))
                        .font(EndfieldFont.label(6.5))
                        .tracking(0.4)
                        .foregroundStyle(categoryColor(item.category))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                .padding(.horizontal, 5.0)
                .padding(.vertical, 4.0)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.black.opacity(0.78))
            }
            .background(EndfieldPalette.bgElevated)
            .clipShape(ChamferedRectangle(cut: EndfieldMetrics.cellCut))
            .overlay {
                ChamferedRectangle(cut: EndfieldMetrics.cellCut)
                    .stroke(EndfieldPalette.borderSubtle, lineWidth: 1.0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            "Fotografía \(categoryTitle(item.category)) del \(PhysicalProgressDisplay.shortDate(item.day))"
        )
    }

    private func categoryTitle(_ category: PhysicalProgressPhotoCategory?) -> String {
        return category?.title ?? "SIN CATEGORÍA"
    }

    private func categoryColor(_ category: PhysicalProgressPhotoCategory?) -> Color {
        return category == nil ? EndfieldPalette.accentRed : EndfieldPalette.accentCyan
    }
}
