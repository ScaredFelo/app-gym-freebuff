import SwiftUI
import SwiftData
import Foundation
import Combine

// MARK: - Selector horizontal de Progreso

/// Navegación entre RENDIMIENTO y EVOLUCIÓN FÍSICA sin crear una pestaña nueva.
///
/// El `TabView` paginado que la contiene permite cambiar también con gesto
/// horizontal; este selector es la indicación visual y la alternativa accesible.
struct ProgressSectionSwitcher: View {
    @Binding var selection: ProgressSection

    var body: some View {
        HStack(spacing: 5.0) {
            ForEach(ProgressSection.allCases) { (section: ProgressSection) in
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        selection = section
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 5.0) {
                        HStack(spacing: 5.0) {
                            Text(section.code)
                                .font(EndfieldFont.label(7.0, weight: .bold))
                                .tracking(0.8)
                                .foregroundStyle(
                                    selection == section
                                        ? EndfieldPalette.accentYellow
                                        : EndfieldPalette.textSecondary
                                )
                                .lineLimit(1)

                            Text(section.title)
                                .font(EndfieldFont.mono(9.5, weight: .bold))
                                .tracking(0.6)
                                .foregroundStyle(
                                    selection == section
                                        ? EndfieldPalette.textPrimary
                                        : EndfieldPalette.textSecondary
                                )
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                        }

                        Rectangle()
                            .fill(
                                selection == section
                                    ? EndfieldPalette.accentYellow
                                    : EndfieldPalette.borderSubtle
                            )
                            .frame(height: selection == section ? 2.0 : 1.0)
                    }
                    .padding(.horizontal, 9.0)
                    .padding(.vertical, 7.0)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        ChamferedRectangle(cut: EndfieldMetrics.cellCut)
                            .fill(
                                selection == section
                                    ? EndfieldPalette.accentYellow.opacity(0.08)
                                    : EndfieldPalette.bgPanel
                            )
                    )
                    .overlay {
                        ChamferedRectangle(cut: EndfieldMetrics.cellCut)
                            .stroke(
                                selection == section
                                    ? EndfieldPalette.accentYellow.opacity(0.55)
                                    : EndfieldPalette.borderSubtle,
                                lineWidth: 1.0
                            )
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == section ? .isSelected : [])
            }
        }
    }
}

// MARK: - Evolución Física

struct PhysicalProgressView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase

    /// Indica si Evolución Física es la página visible. Al volver a ella se
    /// refresca el día aunque la escena no haya cambiado de fase.
    let isActive: Bool

    @StateObject private var viewModel: PhysicalProgressViewModel
    @State private var daySelection: PhysicalProgressDaySelection?
    @State private var gallerySelection: PhysicalProgressGalleryItem?
    @State private var showFutureAlert: Bool = false
    @State private var conflictMessage: String?

    init(isActive: Bool) {
        self.isActive = isActive
        _viewModel = StateObject(wrappedValue: PhysicalProgressViewModel())
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12.0) {
                switch viewModel.loadState {
                case .idle, .loading:
                    loadingContent
                case .failed(let message):
                    errorContent(message)
                case .loaded:
                    loadedContent
                }
            }
            .padding(.horizontal, 16.0)
            .padding(.vertical, 14.0)
        }
        .task {
            viewModel.configure(context: modelContext)
            viewModel.refreshToday()
        }
        .onAppear {
            // Cubre también el regreso a esta sección desde RENDIMIENTO.
            viewModel.refreshToday()
        }
        .onChange(of: isActive) { (_, active: Bool) in
            if active {
                viewModel.refreshToday()
            }
        }
        .onChange(of: scenePhase) { (_, newPhase: ScenePhase) in
            if newPhase == .active {
                viewModel.refreshToday()
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
                .receive(on: RunLoop.main)
        ) { (_: Notification) in
            viewModel.refreshToday()
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)
                .receive(on: RunLoop.main)
        ) { (_: Notification) in
            viewModel.refreshToday()
        }
        .refreshable {
            viewModel.reload()
        }
        .sheet(item: $daySelection) { (selection: PhysicalProgressDaySelection) in
            PhysicalProgressDaySheet(
                day: selection.day,
                entry: selection.entry,
                storage: viewModel.storage,
                onChanged: {
                    viewModel.reload()
                }
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
            .presentationBackground(EndfieldPalette.bgPrimary)
        }
        .fullScreenCover(item: $gallerySelection) { (item: PhysicalProgressGalleryItem) in
            PhysicalProgressGalleryViewer(
                item: item,
                storage: viewModel.storage,
                onChanged: {
                    viewModel.reload()
                }
            )
        }
        .alert("Fecha no disponible", isPresented: $showFutureAlert) {
            Button("Entendido", role: .cancel) {}
        } message: {
            Text("No se pueden registrar ni seleccionar fechas futuras. Elige hoy o un día anterior.")
        }
        .alert(
            "Registro no disponible",
            isPresented: Binding(
                get: { conflictMessage != nil },
                set: { isPresented in
                    if !isPresented { conflictMessage = nil }
                }
            )
        ) {
            Button("Entendido", role: .cancel) {
                conflictMessage = nil
            }
        } message: {
            Text(conflictMessage ?? "")
        }
    }

    // MARK: Estados

    private var loadingContent: some View {
        TacticalPanel(code: "BIO.01", title: "Evolución física", contentPadding: 16.0) {
            HStack(spacing: 8.0) {
                ProgressView()
                    .tint(EndfieldPalette.accentCyan)

                Text("LEYENDO REGISTROS...")
                    .font(EndfieldFont.label(8.0))
                    .tracking(0.8)
                    .foregroundStyle(EndfieldPalette.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 10.0)
        }
    }

    private func errorContent(_ message: String) -> some View {
        TacticalPanel(code: "BIO.ERR", title: "Error de lectura", accentBorder: true, contentPadding: 14.0) {
            VStack(alignment: .leading, spacing: 9.0) {
                Text(message)
                    .font(EndfieldFont.mono(9.0))
                    .foregroundStyle(EndfieldPalette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                Text("No se ha interpretado el fallo como una lista vacía.")
                    .font(EndfieldFont.mono(8.0))
                    .foregroundStyle(EndfieldPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    viewModel.reload()
                } label: {
                    Text("REINTENTAR")
                }
                .buttonStyle(EndfieldSecondaryButtonStyle(fullWidth: false, compact: true, tint: EndfieldPalette.accentCyan))
            }
        }
    }

    private var loadedContent: some View {
        VStack(spacing: 12.0) {
            if let storageErrorMessage: String = viewModel.storageErrorMessage {
                storageNotice(storageErrorMessage)
            }

            TacticalPanel(code: "BIO.01", title: "Calendario", contentPadding: 12.0) {
                PhysicalProgressCalendarView(
                    month: viewModel.month,
                    today: viewModel.today,
                    indicators: viewModel.indicators,
                    isFuture: { (day: PhysicalProgressDay) -> Bool in
                        viewModel.isFuture(day)
                    },
                    isToday: { (day: PhysicalProgressDay) -> Bool in
                        viewModel.isToday(day)
                    },
                    onSelect: { (day: PhysicalProgressDay) in
                        select(day)
                    },
                    onPreviousMonth: {
                        viewModel.shiftMonth(by: -1)
                    },
                    onNextMonth: {
                        viewModel.shiftMonth(by: 1)
                    },
                    onToday: {
                        viewModel.showCurrentMonth()
                    }
                )
            }

            if !viewModel.hasRecords() {
                emptyState
            }

            TacticalPanel(code: "BIO.03", title: "Galería", contentPadding: 10.0) {
                PhysicalProgressGalleryView(
                    items: viewModel.galleryItems,
                    storage: viewModel.storage,
                    onSelect: { (item: PhysicalProgressGalleryItem) in
                        gallerySelection = item
                    }
                )
            }
        }
    }

    private var emptyState: some View {
        TacticalPanel(code: "BIO.02", title: "Sin registros", contentPadding: 12.0) {
            VStack(alignment: .leading, spacing: 6.0) {
                Text("TODAVÍA NO HAY REGISTROS")
                    .font(EndfieldFont.label(8.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(EndfieldPalette.textSecondary)

                Text("Toca hoy o un día pasado del calendario para crear el primero. No se crea nada hasta que añadas contenido y confirmes.")
                    .font(EndfieldFont.mono(8.0))
                    .foregroundStyle(EndfieldPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func storageNotice(_ message: String) -> some View {
        TacticalPanel(code: "BIO.ERR", title: "Fotografías no disponibles", accentBorder: true, contentPadding: 10.0) {
            Text(message)
                .font(EndfieldFont.mono(8.0))
                .foregroundStyle(EndfieldPalette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Selección de día

    /// Abre el registro existente o el editor de creación. No crea ni guarda
    /// nada al seleccionar. Un fallo de conflicto se muestra en lugar de elegir
    /// una fila arbitrariamente.
    private func select(_ day: PhysicalProgressDay) {
        guard !viewModel.isFuture(day) else {
            showFutureAlert = true
            return
        }

        let conflicts: Int = viewModel.conflictingEntryCount(for: day)
        if conflicts > 0 {
            conflictMessage = "Hay \(conflicts) registros para el día \(PhysicalProgressDisplay.shortDate(day)). No se abre ninguno de forma arbitraria; revisa los datos."
            return
        }

        daySelection = PhysicalProgressDaySelection(
            day: day,
            entry: viewModel.entry(for: day)
        )
    }
}

// MARK: - Identidad de la hoja de un día

struct PhysicalProgressDaySelection: Identifiable {
    let id: UUID = UUID()
    let day: PhysicalProgressDay
    let entry: PhysicalProgressEntry?
}

// MARK: - Visor de galería y registro

/// Un único `fullScreenCover` para la fotografía y su registro: el cambio de
/// contenido es un estado interno, no una hoja encadenada al cierre de otra.
struct PhysicalProgressGalleryViewer: View {
    let item: PhysicalProgressGalleryItem
    let storage: PhysicalProgressPhotoStorageService?
    let onChanged: () -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var showsEntry: Bool = false
    @State private var isReplacing: Bool = false
    @State private var showDeletePhotoConfirmation: Bool = false
    @State private var currentFileName: String
    @State private var notice: PhysicalProgressNotice?
    @State private var operationState: PhysicalProgressOperationState = PhysicalProgressOperationState()

    init(
        item: PhysicalProgressGalleryItem,
        storage: PhysicalProgressPhotoStorageService?,
        onChanged: @escaping () -> Void
    ) {
        self.item = item
        self.storage = storage
        self.onChanged = onChanged
        _currentFileName = State(initialValue: item.fileName)
    }

    var body: some View {
        Group {
            if showsEntry {
                PhysicalProgressDaySheet(
                    day: item.day,
                    entry: item.entry,
                    storage: storage,
                    onChanged: onChanged,
                    onRequestClose: {
                        // Al volver del registro, la fotografía puede haberse
                        // sustituido o eliminado dentro del detalle. Se
                        // refresca el nombre real antes de mostrar el visor.
                        if item.photo.isDeleted {
                            onChanged()
                            dismiss()
                            return
                        }
                        currentFileName = item.photo.fileName
                        showsEntry = false
                    }
                )
            } else {
                PhysicalProgressPhotoViewer(
                    fileName: currentFileName,
                    storage: storage,
                    title: item.category?.title ?? "SIN CATEGORÍA",
                    subtitle: "\(PhysicalProgressDisplay.shortDate(item.day)) // REGISTRO DIARIO",
                    onOpenEntry: {
                        guard PhysicalProgressGalleryNavigation.isEntryAvailable(for: item) else {
                            notice = PhysicalProgressNotice(
                                title: "Registro no disponible",
                                message: "El registro diario de esta fotografía ya no existe. La galería se actualizará."
                            )
                            onChanged()
                            return
                        }
                        showsEntry = true
                    },
                    onReplace: {
                        isReplacing = true
                    },
                    onDelete: {
                        showDeletePhotoConfirmation = true
                    }
                )
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $isReplacing) {
            PhysicalProgressReplacePhotoSheet(category: item.category) { (data: Data, fileExtension: String) in
                replace(data: data, fileExtension: fileExtension)
            }
            .presentationDetents([.medium, .large])
            .presentationBackground(EndfieldPalette.bgPrimary)
        }
        .confirmationDialog(
            "¿Eliminar fotografía?",
            isPresented: $showDeletePhotoConfirmation,
            titleVisibility: .visible
        ) {
            Button("Eliminar", role: .destructive) {
                deletePhoto()
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text(photoDeletionMessage)
        }
        .alert(item: $notice) { (notice: PhysicalProgressNotice) in
            return Alert(
                title: Text(notice.title),
                message: Text(notice.message),
                dismissButton: .default(Text("Entendido"))
            )
        }
    }

    /// Texto de la confirmación. Si la baja deja el registro sin ningún
    /// contenido, se avisa de que también se eliminará el registro del día.
    private var photoDeletionMessage: String {
        guard PhysicalProgressPhotoRemovalPolicy.removingAPhotoDeletesEntry(item.entry) else {
            return "La fotografía se eliminará del registro diario. Esta acción no se puede deshacer."
        }
        return "La fotografía se eliminará del registro diario. Como el registro no tendrá más fotografías, medidas ni nota, también se eliminará el registro del día. Esta acción no se puede deshacer."
    }

    /// Elimina la fotografía visible con el servicio de Evolución Física. La
    /// baja nunca se bloquea: si era la última del día y no quedan medidas ni
    /// nota, el mismo guardado elimina también el registro vacío. Un archivo
    /// huérfano se registra, pero la fotografía ya no se presenta como
    /// existente.
    private func deletePhoto() {
        guard !item.entry.isDeleted else {
            notice = PhysicalProgressNotice(
                title: "Registro no disponible",
                message: "El registro diario de esta fotografía ya no existe. La galería se actualizará."
            )
            onChanged()
            return
        }

        guard let storage else {
            notice = PhysicalProgressNotice(
                title: "Fotografías no disponibles",
                message: PhysicalProgressEntryEditorError.storageUnavailable.localizedDescription
            )
            return
        }

        let photoID: UUID = item.photo.id
        guard operationState.begin(.removingPhoto(photoID)) else {
            notice = PhysicalProgressNotice(
                title: "Operación en curso",
                message: PhysicalProgressEntryEditorError.operationInProgress.localizedDescription
            )
            return
        }

        Task { @MainActor in
            defer { operationState.finish(.removingPhoto(photoID)) }
            do {
                let removal: PhysicalProgressPhotoRemoval = try await PhysicalProgressService.removePhotoAsync(
                    item.photo,
                    in: modelContext,
                    storage: storage
                )
                if removal.hasOrphanedFile {
                    print("[Evolución Física] La fotografía \(photoID.uuidString) se eliminó, pero su archivo «\(removal.fileName)» no: \(removal.fileRemovalFailure ?? "sin detalle")")
                }
                onChanged()
                dismiss()
            } catch {
                notice = PhysicalProgressNotice(
                    title: "No se pudo eliminar la fotografía",
                    message: PhysicalProgressViewModel.message(for: error)
                )
            }
        }
    }

    private func replace(data: Data, fileExtension: String) {
        guard let storage else {
            notice = PhysicalProgressNotice(
                title: "Fotografías no disponibles",
                message: PhysicalProgressEntryEditorError.storageUnavailable.localizedDescription
            )
            return
        }

        let photoID: UUID = item.photo.id
        guard operationState.begin(.replacingPhoto(photoID)) else {
            notice = PhysicalProgressNotice(
                title: "Operación en curso",
                message: PhysicalProgressEntryEditorError.operationInProgress.localizedDescription
            )
            return
        }

        Task { @MainActor in
            defer { operationState.finish(.replacingPhoto(photoID)) }
            do {
                let replacement: PhysicalProgressPhotoReplacement = try await PhysicalProgressService.replacePhotoAsync(
                    item.photo,
                    data: data,
                    fileExtension: fileExtension,
                    storage: storage,
                    in: modelContext
                )
                currentFileName = replacement.newFileName
                onChanged()

                if replacement.hasOrphanedFile {
                    notice = PhysicalProgressNotice(
                        title: "Fotografía sustituida",
                        message: "La nueva imagen ya está guardada, pero el archivo anterior «\(replacement.previousFileName)» no se pudo retirar del almacenamiento privado."
                    )
                }
            } catch {
                notice = PhysicalProgressNotice(
                    title: "No se pudo sustituir la fotografía",
                    message: PhysicalProgressViewModel.message(for: error)
                )
            }
        }
    }
}
