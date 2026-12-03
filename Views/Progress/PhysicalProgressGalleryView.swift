import SwiftUI

// MARK: - Galería masonry

/// Galería de las fotografías reales de Evolución Física.
///
/// Dos columnas independientes con alturas variables: la proporción de cada
/// celda sale de la miniatura ya decodificada, nunca del original completo. La
/// lista de elementos la construye el ViewModel desde los registros; no existe
/// una colección persistente paralela.
///
/// La carga se hace por páginas para no construir cientos de celdas a la vez.
/// Cada celda conserva su proporción y su miniatura mientras se desplaza.
struct PhysicalProgressGalleryView: View {
    let items: [PhysicalProgressGalleryItem]
    let storage: PhysicalProgressPhotoStorageService?
    let onSelect: (PhysicalProgressGalleryItem) -> Void

    /// Cuántas fotografías se construyen inicialmente. Al llegar al final se
    /// añaden más sin recargar la pantalla ni consultar SwiftData.
    @State private var visibleCount: Int = 30
    /// Columna estable de cada fotografía. Se conserva entre recargas para que
    /// eliminar o añadir una imagen no reflote todas las demás.
    @State private var columnAssignments: [UUID: Int] = [:]

    private static let pageSize: Int = 30

    var body: some View {
        Group {
            if items.isEmpty {
                emptyState
            } else {
                masonryContent
            }
        }
        .onAppear {
            refreshColumnAssignments()
        }
        .onChange(of: items.map { (item: PhysicalProgressGalleryItem) -> UUID in item.id }) { (_, _) in
            refreshColumnAssignments()
        }
    }

    // MARK: Disposición

    private var masonryContent: some View {
        let visibleItems: [PhysicalProgressGalleryItem] = Array(items.prefix(visibleCount))
        // Se calcula con el estado actual y, si hay una foto nueva, ya se le
        // asigna su columna en este mismo paso de layout. El estado se conserva
        // para las recargas siguientes.
        let effectiveAssignments: [UUID: Int] = PhysicalProgressMasonryPlanner.assignments(
            for: items,
            keeping: columnAssignments
        )
        let columns: [[PhysicalProgressGalleryItem]] = PhysicalProgressMasonryPlanner.columns(
            for: visibleItems,
            assignments: effectiveAssignments
        )

        return VStack(alignment: .leading, spacing: 0.0) {
            HStack(alignment: .top, spacing: PhysicalProgressMasonryMetrics.spacing) {
                ForEach(Array(columns.indices), id: \.self) { (index: Int) in
                    masonryColumn(columns[index])
                }
            }

            if visibleCount < items.count {
                loadMoreControl
            }
        }
    }

    private func masonryColumn(_ columnItems: [PhysicalProgressGalleryItem]) -> some View {
        LazyVStack(spacing: PhysicalProgressMasonryMetrics.spacing) {
            ForEach(columnItems) { (item: PhysicalProgressGalleryItem) in
                PhysicalProgressMasonryCell(
                    item: item,
                    storage: storage,
                    onSelect: {
                        onSelect(item)
                    }
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
    }

    private var loadMoreControl: some View {
        Button {
            loadMore()
        } label: {
            HStack(spacing: 6.0) {
                Image(systemName: "arrow.down.to.line")
                    .font(.system(size: 9.0, weight: .bold))

                Text("CARGAR MÁS FOTOGRAFÍAS")
                    .font(EndfieldFont.label(8.0))
                    .tracking(0.7)

                Spacer(minLength: 4.0)

                Text("\(items.count - visibleCount)")
                    .font(EndfieldFont.mono(8.0, weight: .bold))
                    .monospacedDigit()
            }
        }
        .buttonStyle(
            EndfieldSecondaryButtonStyle(
                fullWidth: true,
                compact: true,
                tint: EndfieldPalette.accentCyan
            )
        )
        .padding(.top, 8.0)
        .onAppear {
            loadMore()
        }
        .accessibilityHint("Muestra las siguientes fotografías de la galería")
    }

    private func loadMore() {
        guard visibleCount < items.count else { return }
        visibleCount = min(items.count, visibleCount + Self.pageSize)
    }

    private func refreshColumnAssignments() {
        let updated: [UUID: Int] = PhysicalProgressMasonryPlanner.assignments(
            for: items,
            keeping: columnAssignments
        )
        guard updated != columnAssignments else { return }
        columnAssignments = updated
    }

    // MARK: Estado vacío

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

            Text("Las fotografías de tus registros diarios aparecerán aquí en dos columnas, las más recientes primero.")
                .font(EndfieldFont.mono(8.0))
                .foregroundStyle(EndfieldPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4.0)
    }
}

// MARK: - Celda masonry

/// Celda de una fotografía. La imagen se ajusta a la proporción real y el pie
/// con la fecha y la categoría queda fuera de la imagen, para no taparla.
private struct PhysicalProgressMasonryCell: View {
    let item: PhysicalProgressGalleryItem
    let storage: PhysicalProgressPhotoStorageService?
    let onSelect: () -> Void

    @State private var aspectRatio: CGFloat

    init(
        item: PhysicalProgressGalleryItem,
        storage: PhysicalProgressPhotoStorageService?,
        onSelect: @escaping () -> Void
    ) {
        self.item = item
        self.storage = storage
        self.onSelect = onSelect

        let cached: CGFloat? = PhysicalProgressImageLoader.cachedAspectRatio(fileName: item.fileName)
        let initial: CGFloat = cached.map { (ratio: CGFloat) -> CGFloat in
            return PhysicalProgressMasonryMetrics.clampedAspectRatio(ratio)
        } ?? PhysicalProgressMasonryMetrics.defaultAspectRatio
        _aspectRatio = State(initialValue: initial)
    }

    var body: some View {
        Button {
            onSelect()
        } label: {
            VStack(alignment: .leading, spacing: 0.0) {
                PhysicalProgressPhotoImage(
                    fileName: item.fileName,
                    storage: storage,
                    maxPixelSize: 480.0,
                    contentMode: .fit,
                    onImageSize: { (size: CGSize) in
                        updateAspectRatio(size)
                    }
                )
                .aspectRatio(aspectRatio, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .background(EndfieldPalette.bgElevated)

                footer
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "Fotografía \(PhysicalProgressGalleryCategoryStyle.title(item.category)) del \(PhysicalProgressDisplay.shortDate(item.day))"
        )
        .accessibilityHint("Abre la fotografía y permite ver el registro del día")
    }

    private var footer: some View {
        HStack(spacing: 4.0) {
            Text(PhysicalProgressDisplay.shortDate(item.day))
                .font(EndfieldFont.mono(7.5, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(EndfieldPalette.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)

            Spacer(minLength: 2.0)

            Text(PhysicalProgressGalleryCategoryStyle.title(item.category))
                .font(EndfieldFont.label(6.5))
                .tracking(0.3)
                .foregroundStyle(PhysicalProgressGalleryCategoryStyle.color(item.category))
                .lineLimit(1)
                .minimumScaleFactor(0.55)
        }
        .padding(.horizontal, 6.0)
        .padding(.vertical, 5.0)
        .background(EndfieldPalette.bgPanel)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(EndfieldPalette.borderSubtle)
                .frame(height: 1.0)
        }
    }

    private func updateAspectRatio(_ size: CGSize) {
        let ratio: CGFloat = PhysicalProgressMasonryMetrics.normalizedAspectRatio(
            width: size.width,
            height: size.height
        )
        guard abs(ratio - aspectRatio) > 0.001 else { return }
        aspectRatio = ratio
    }
}

// MARK: - Estilo de categoría

private enum PhysicalProgressGalleryCategoryStyle {
    static func title(_ category: PhysicalProgressPhotoCategory?) -> String {
        return category?.title ?? "SIN CATEGORÍA"
    }

    static func color(_ category: PhysicalProgressPhotoCategory?) -> Color {
        return category == nil ? EndfieldPalette.accentRed : EndfieldPalette.accentCyan
    }
}
