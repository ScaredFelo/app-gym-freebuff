import SwiftUI
import SwiftData
import Foundation

// MARK: - Detalle de un registro diario

struct PhysicalProgressEntryDetailView: View {
    let day: PhysicalProgressDay
    let entry: PhysicalProgressEntry
    let storage: PhysicalProgressPhotoStorageService?
    let onEdit: () -> Void
    let onChanged: () -> Void
    let onDeleted: () -> Void
    let onClose: () -> Void

    @Environment(\.modelContext) private var modelContext
    @State private var showAddPhoto: Bool = false
    @State private var viewerSelection: PhysicalProgressPhotoSelection?
    @State private var pendingReplacementSelection: PhysicalProgressPhotoSelection?
    @State private var replacementSelection: PhysicalProgressPhotoSelection?
    @State private var photoPendingDeletion: PhysicalProgressPhoto?
    @State private var showDeleteEntryConfirmation: Bool = false
    @State private var notice: PhysicalProgressNotice?
    @State private var photoRevision: Int = 0
    @State private var operationState: PhysicalProgressOperationState = PhysicalProgressOperationState()

    private let photoColumns: [GridItem] = Array(
        repeating: GridItem(.flexible(), spacing: 5.0),
        count: 3
    )
    private let measurementColumns: [GridItem] = Array(
        repeating: GridItem(.flexible(), spacing: 6.0),
        count: 2
    )

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12.0) {
                HazardStripeBar(height: 5.0)
                header
                actionRow

                if entry.photos.isEmpty && entry.measurements.isEmpty && trimmedNote.isEmpty {
                    emptyContent
                }

                if !entry.photos.isEmpty {
                    photosSection
                        .id(photoRevision)
                }

                if !entry.measurements.isEmpty {
                    measurementsSection
                }

                if !trimmedNote.isEmpty {
                    noteSection
                }

                deleteEntryButton
            }
            .padding(.horizontal, 16.0)
            .padding(.vertical, 10.0)
        }
        .background(EndfieldPalette.bgPrimary)
        .sheet(isPresented: $showAddPhoto) {
            PhysicalProgressAddPhotoSheet { (data: Data, fileExtension: String, category: PhysicalProgressPhotoCategory) in
                addPhoto(data: data, fileExtension: fileExtension, category: category)
            }
            .presentationDetents([.medium, .large])
            .presentationBackground(EndfieldPalette.bgPrimary)
        }
        .fullScreenCover(
            item: $viewerSelection,
            onDismiss: {
                // La sustitución se presenta cuando el visor ya se ha cerrado:
                // así no compiten una hoja y una portada a pantalla completa.
                if let pending: PhysicalProgressPhotoSelection = pendingReplacementSelection {
                    pendingReplacementSelection = nil
                    replacementSelection = pending
                }
            }
        ) { (selection: PhysicalProgressPhotoSelection) in
            PhysicalProgressPhotoViewer(
                fileName: selection.photo.fileName,
                storage: storage,
                title: selection.photo.category?.title ?? "SIN CATEGORÍA",
                subtitle: "\(PhysicalProgressDisplay.shortDate(day)) // REGISTRO DIARIO",
                onReplace: {
                    pendingReplacementSelection = PhysicalProgressPhotoSelection(photo: selection.photo)
                    viewerSelection = nil
                }
            )
        }
        .sheet(item: $replacementSelection) { (selection: PhysicalProgressPhotoSelection) in
            PhysicalProgressReplacePhotoSheet(category: selection.photo.category) { (data: Data, fileExtension: String) in
                replace(selection.photo, data: data, fileExtension: fileExtension)
            }
            .presentationDetents([.medium, .large])
            .presentationBackground(EndfieldPalette.bgPrimary)
        }
        .confirmationDialog(
            "¿Eliminar fotografía?",
            isPresented: Binding(
                get: { photoPendingDeletion != nil },
                set: { isPresented in
                    if !isPresented { photoPendingDeletion = nil }
                }
            ),
            titleVisibility: .visible
        ) {
            Button("Eliminar", role: .destructive) {
                if let photo: PhysicalProgressPhoto = photoPendingDeletion {
                    delete(photo)
                }
                photoPendingDeletion = nil
            }
            Button("Cancelar", role: .cancel) {
                photoPendingDeletion = nil
            }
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

    // MARK: Cabecera y acciones

    private var header: some View {
        HStack(alignment: .top, spacing: 8.0) {
            VStack(alignment: .leading, spacing: 4.0) {
                Text("BIO.02 // REGISTRO DIARIO")
                    .font(EndfieldFont.label(9.0))
                    .tracking(1.0)
                    .foregroundStyle(EndfieldPalette.accentYellow)

                Text(PhysicalProgressDisplay.dayTitle(day))
                    .font(EndfieldFont.mono(10.0, weight: .semibold))
                    .foregroundStyle(EndfieldPalette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 6.0)

            Button {
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12.0, weight: .bold))
            }
            .buttonStyle(EndfieldSquareButtonStyle(size: 30.0))
            .disabled(operationState.isBusy)
            .opacity(operationState.isBusy ? 0.45 : 1.0)
            .accessibilityLabel("Cerrar")
        }
    }

    private var actionRow: some View {
        HStack(spacing: 7.0) {
            Button {
                onEdit()
            } label: {
                Text("EDITAR")
            }
            .buttonStyle(EndfieldSecondaryButtonStyle(fullWidth: false, compact: true, tint: EndfieldPalette.accentYellow))
            .disabled(operationState.isBusy)

            Button {
                showAddPhoto = true
            } label: {
                Text("AÑADIR FOTO")
            }
            .buttonStyle(EndfieldSecondaryButtonStyle(fullWidth: false, compact: true, tint: EndfieldPalette.accentCyan))
            .disabled(storage == nil || operationState.isBusy)

            if operationState.isBusy {
                HStack(spacing: 5.0) {
                    ProgressView()
                        .tint(EndfieldPalette.accentCyan)

                    Text(operationLabel)
                        .font(EndfieldFont.label(7.0))
                        .tracking(0.6)
                        .foregroundStyle(EndfieldPalette.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
            }

            Spacer(minLength: 0.0)
        }
    }

    // MARK: Fotografías

    private var photosSection: some View {
        TacticalPanel(code: "BIO.05", title: "Fotografías", contentPadding: 10.0) {
            VStack(alignment: .leading, spacing: 9.0) {
                ForEach(photoGroups) { (group: PhysicalProgressPhotoGroup) in
                    VStack(alignment: .leading, spacing: 5.0) {
                        Text(group.title)
                            .font(EndfieldFont.label(7.5, weight: .bold))
                            .tracking(0.7)
                            .foregroundStyle(group.category == nil ? EndfieldPalette.accentRed : EndfieldPalette.accentCyan)

                        LazyVGrid(columns: photoColumns, spacing: 5.0) {
                            ForEach(group.photos) { (photo: PhysicalProgressPhoto) in
                                detailPhotoCell(photo)
                            }
                        }
                    }
                }
            }
        }
    }

    private func detailPhotoCell(_ photo: PhysicalProgressPhoto) -> some View {
        ZStack(alignment: .topTrailing) {
            Button {
                viewerSelection = PhysicalProgressPhotoSelection(photo: photo)
            } label: {
                PhysicalProgressPhotoImage(
                    fileName: photo.fileName,
                    storage: storage,
                    maxPixelSize: 300.0,
                    contentMode: .fill
                )
                .frame(maxWidth: .infinity)
                .frame(height: 104.0)
                .clipped()
                .background(EndfieldPalette.bgElevated)
                .clipShape(ChamferedRectangle(cut: EndfieldMetrics.cellCut))
                .overlay {
                    ChamferedRectangle(cut: EndfieldMetrics.cellCut)
                        .stroke(EndfieldPalette.borderSubtle, lineWidth: 1.0)
                }
            }
            .buttonStyle(.plain)

            Button {
                requestDeletion(photo)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 9.0, weight: .bold))
            }
            .buttonStyle(EndfieldSquareButtonStyle(tint: EndfieldPalette.accentRed, size: 25.0, filled: true))
            .padding(4.0)
            .disabled(operationState.isBusy)
            .opacity(operationState.isBusy ? 0.45 : 1.0)
            .accessibilityLabel("Eliminar fotografía")
        }
    }

    // MARK: Medidas

    private var measurementsSection: some View {
        TacticalPanel(code: "BIO.06", title: "Medidas", contentPadding: 10.0) {
            LazyVGrid(columns: measurementColumns, spacing: 6.0) {
                ForEach(PhysicalProgressMeasurementField.allCases) { (field: PhysicalProgressMeasurementField) in
                    if let value: Double = entry.measurements[keyPath: field.keyPath] {
                        HStack(spacing: 5.0) {
                            Text(field.title)
                                .font(EndfieldFont.label(7.0))
                                .tracking(0.5)
                                .foregroundStyle(EndfieldPalette.textSecondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)

                            Spacer(minLength: 3.0)

                            Text("\(PhysicalProgressDisplay.measurement(value)) \(field.unit)")
                                .font(EndfieldFont.mono(10.0, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(EndfieldPalette.accentCyan)
                                .lineLimit(1)
                                .minimumScaleFactor(0.65)
                        }
                        .padding(.horizontal, 7.0)
                        .padding(.vertical, 7.0)
                        .background(EndfieldPalette.bgElevated)
                        .clipShape(ChamferedRectangle(cut: EndfieldMetrics.cellCut))
                        .overlay {
                            ChamferedRectangle(cut: EndfieldMetrics.cellCut)
                                .stroke(EndfieldPalette.borderSubtle, lineWidth: 1.0)
                        }
                    }
                }
            }
        }
    }

    // MARK: Nota

    private var noteSection: some View {
        TacticalPanel(code: "BIO.07", title: "Nota", contentPadding: 10.0) {
            Text(trimmedNote)
                .font(EndfieldFont.mono(9.0))
                .foregroundStyle(EndfieldPalette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var emptyContent: some View {
        TacticalPanel(code: "BIO.08", title: "Sin contenido", contentPadding: 10.0) {
            Text("Este registro no tiene fotografías, medidas ni nota. Puedes añadir contenido con EDITAR.")
                .font(EndfieldFont.mono(8.0))
                .foregroundStyle(EndfieldPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Eliminar el registro

    private var deleteEntryButton: some View {
        Button {
            showDeleteEntryConfirmation = true
        } label: {
            HStack(spacing: 6.0) {
                Image(systemName: "trash")
                    .font(.system(size: 10.0, weight: .bold))
                Text("ELIMINAR REGISTRO")
            }
        }
        .buttonStyle(
            EndfieldSecondaryButtonStyle(
                fullWidth: true,
                compact: true,
                tint: EndfieldPalette.accentRed
            )
        )
        .disabled(operationState.isBusy)
        .opacity(operationState.isBusy ? 0.45 : 1.0)
        .confirmationDialog(
            "Eliminar registro",
            isPresented: $showDeleteEntryConfirmation,
            titleVisibility: .visible
        ) {
            Button("Eliminar", role: .destructive) {
                deleteEntry()
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Se eliminarán las fotografías, medidas y notas de este día. Esta acción no se puede deshacer.")
        }
    }

    // MARK: Datos derivados

    private var trimmedNote: String {
        return entry.notes.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var photoGroups: [PhysicalProgressPhotoGroup] {
        var groups: [PhysicalProgressPhotoGroup] = []

        for category in PhysicalProgressPhotoCategory.allCases {
            let photos: [PhysicalProgressPhoto] = entry.photosOfCategory(category)
            if !photos.isEmpty {
                groups.append(
                    PhysicalProgressPhotoGroup(
                        category: category,
                        title: category.title,
                        photos: photos
                    )
                )
            }
        }

        let unknown: [PhysicalProgressPhoto] = entry.sortedPhotos.filter { (photo: PhysicalProgressPhoto) -> Bool in
            return photo.category == nil
        }
        if !unknown.isEmpty {
            groups.append(
                PhysicalProgressPhotoGroup(
                    category: nil,
                    title: "SIN CATEGORÍA",
                    photos: unknown
                )
            )
        }

        return groups
    }

    // MARK: Acciones

    /// Texto de la confirmación de baja de una fotografía. Si la baja deja el
    /// registro sin ningún contenido, el aviso lo dice: no hay ninguna
    /// restricción, solo información de lo que se va a eliminar.
    private var photoDeletionMessage: String {
        guard PhysicalProgressPhotoRemovalPolicy.removingAPhotoDeletesEntry(entry) else {
            return "La fotografía se eliminará del registro diario. Esta acción no se puede deshacer."
        }
        return "La fotografía se eliminará del registro diario. Como el registro no tendrá más fotografías, medidas ni nota, también se eliminará el registro del día. Esta acción no se puede deshacer."
    }

    private func requestDeletion(_ photo: PhysicalProgressPhoto) {
        guard !operationState.isBusy else { return }
        photoPendingDeletion = photo
    }

    private func addPhoto(
        data: Data,
        fileExtension: String,
        category: PhysicalProgressPhotoCategory
    ) {
        guard let storage else {
            notice = PhysicalProgressNotice(
                title: "Fotografías no disponibles",
                message: PhysicalProgressEntryEditorError.storageUnavailable.localizedDescription
            )
            return
        }

        guard operationState.begin(.addingPhoto) else {
            notice = PhysicalProgressNotice(
                title: "Operación en curso",
                message: PhysicalProgressEntryEditorError.operationInProgress.localizedDescription
            )
            return
        }

        Task { @MainActor in
            defer { operationState.finish(.addingPhoto) }
            do {
                _ = try await PhysicalProgressService.addPhotoAsync(
                    data: data,
                    fileExtension: fileExtension,
                    category: category,
                    to: entry,
                    storage: storage,
                    in: modelContext
                )
                photoRevision += 1
                onChanged()
            } catch {
                notice = PhysicalProgressNotice(
                    title: "No se pudo añadir la fotografía",
                    message: PhysicalProgressViewModel.message(for: error)
                )
            }
        }
    }

    private func replace(
        _ photo: PhysicalProgressPhoto,
        data: Data,
        fileExtension: String
    ) {
        guard let storage else {
            notice = PhysicalProgressNotice(
                title: "Fotografías no disponibles",
                message: PhysicalProgressEntryEditorError.storageUnavailable.localizedDescription
            )
            return
        }

        let photoID: UUID = photo.id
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
                    photo,
                    data: data,
                    fileExtension: fileExtension,
                    storage: storage,
                    in: modelContext
                )
                photoRevision += 1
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

    private func deleteEntry() {
        guard operationState.begin(.deletingEntry) else {
            notice = PhysicalProgressNotice(
                title: "Operación en curso",
                message: PhysicalProgressEntryEditorError.operationInProgress.localizedDescription
            )
            return
        }

        Task { @MainActor in
            defer { operationState.finish(.deletingEntry) }
            do {
                _ = try await PhysicalProgressService.deleteEntryAsync(
                    entry,
                    storage: storage,
                    in: modelContext
                )
                onDeleted()
            } catch {
                notice = PhysicalProgressNotice(
                    title: "No se pudo eliminar el registro",
                    message: PhysicalProgressViewModel.message(for: error)
                )
            }
        }
    }

    private func delete(_ photo: PhysicalProgressPhoto) {
        guard let storage else {
            notice = PhysicalProgressNotice(
                title: "Fotografías no disponibles",
                message: PhysicalProgressEntryEditorError.storageUnavailable.localizedDescription
            )
            return
        }

        let photoID: UUID = photo.id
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
                    photo,
                    in: modelContext,
                    storage: storage
                )

                // Si la baja dejó el registro sin contenido, el servicio lo
                // eliminó en el mismo guardado: se cierra el detalle como
                // cualquier otra baja completa.
                guard removal.deletedEntryID == nil else {
                    onDeleted()
                    return
                }

                photoRevision += 1
                onChanged()

                if removal.hasOrphanedFile {
                    notice = PhysicalProgressNotice(
                        title: "Fotografía eliminada",
                        message: "El metadato se eliminó, pero el archivo «\(removal.fileName)» no se pudo retirar del almacenamiento privado."
                    )
                }
            } catch {
                notice = PhysicalProgressNotice(
                    title: "No se pudo eliminar la fotografía",
                    message: PhysicalProgressViewModel.message(for: error)
                )
            }
        }
    }

    private var operationLabel: String {
        switch operationState.current {
        case .addingPhoto:
            return "AÑADIENDO FOTOGRAFÍA..."
        case .removingPhoto:
            return "ELIMINANDO FOTOGRAFÍA..."
        case .replacingPhoto:
            return "SUSTITUYENDO FOTOGRAFÍA..."
        case .deletingEntry:
            return "ELIMINANDO REGISTRO..."
        case .saving:
            return "GUARDANDO..."
        case .idle:
            return ""
        }
    }
}

// MARK: - Tipos compartidos de presentación

struct PhysicalProgressPhotoGroup: Identifiable {
    let category: PhysicalProgressPhotoCategory?
    let title: String
    let photos: [PhysicalProgressPhoto]

    var id: String {
        return category?.rawValue ?? "unknown"
    }
}

struct PhysicalProgressPhotoSelection: Identifiable {
    let id: UUID = UUID()
    let photo: PhysicalProgressPhoto
}

struct PhysicalProgressNotice: Identifiable {
    let id: UUID = UUID()
    let title: String
    let message: String
}
