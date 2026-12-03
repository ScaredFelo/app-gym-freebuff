import SwiftUI
import SwiftData
import Foundation

// MARK: - Editor de un registro diario

struct PhysicalProgressEntryEditorView: View {
    let mode: PhysicalProgressEntryEditorViewModel.Mode
    let storage: PhysicalProgressPhotoStorageService?
    let onSaved: (PhysicalProgressEntry) -> Void
    /// El registro que se estaba editando se eliminó por quedarse sin
    /// fotografías, sin medidas y sin nota. La hoja que lo presenta tiene que
    /// cerrarse: ya no existe ninguna entidad que mostrar.
    let onEntryDeleted: () -> Void
    let onChanged: () -> Void
    let onCancel: () -> Void

    @Environment(\.modelContext) private var modelContext
    @StateObject private var viewModel: PhysicalProgressEntryEditorViewModel
    @State private var showAddPhoto: Bool = false
    @State private var viewerSelection: PhysicalProgressPhotoSelection?
    @State private var pendingReplacementSelection: PhysicalProgressPhotoSelection?
    @State private var replacementSelection: PhysicalProgressPhotoSelection?
    @State private var deletionTarget: PhysicalProgressDeletionTarget?
    @State private var showClearMeasurementsConfirmation: Bool = false
    @State private var notice: PhysicalProgressNotice?
    @State private var photoRevision: Int = 0

    private let photoColumns: [GridItem] = Array(
        repeating: GridItem(.flexible(), spacing: 5.0),
        count: 3
    )
    private let measurementColumns: [GridItem] = Array(
        repeating: GridItem(.flexible(), spacing: 6.0),
        count: 2
    )

    init(
        mode: PhysicalProgressEntryEditorViewModel.Mode,
        storage: PhysicalProgressPhotoStorageService?,
        onSaved: @escaping (PhysicalProgressEntry) -> Void,
        onEntryDeleted: @escaping () -> Void,
        onChanged: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.mode = mode
        self.storage = storage
        self.onSaved = onSaved
        self.onEntryDeleted = onEntryDeleted
        self.onChanged = onChanged
        self.onCancel = onCancel
        _viewModel = StateObject(wrappedValue: PhysicalProgressEntryEditorViewModel(mode: mode))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12.0) {
                HazardStripeBar(height: 5.0)
                header
                photosSection
                    .id(photoRevision)
                measurementsSection
                noteSection

                if viewModel.isCreating && !viewModel.hasContent {
                    Text("AÑADE FOTOGRAFÍAS, MEDIDAS O UNA NOTA PARA PODER GUARDAR")
                        .font(EndfieldFont.label(7.5))
                        .tracking(0.6)
                        .foregroundStyle(EndfieldPalette.accentYellow.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button {
                    save()
                } label: {
                    HStack(spacing: 6.0) {
                        if viewModel.isSaving {
                            ProgressView()
                                .tint(EndfieldPalette.bgPrimary)
                        }
                        Text(viewModel.isCreating ? "CREAR REGISTRO" : "GUARDAR CAMBIOS")
                    }
                }
                .buttonStyle(EndfieldPrimaryButtonStyle())
                .disabled(!viewModel.canSave)
                .opacity(viewModel.canSave ? 1.0 : 0.45)
                .accessibilityHint(
                    viewModel.hasContent
                        ? "Guarda el contenido del registro"
                        : "Añade contenido antes de guardar"
                )
            }
            .padding(.horizontal, 16.0)
            .padding(.vertical, 10.0)
        }
        .background(EndfieldPalette.bgPrimary)
        .withKeyboardDismiss()
        .scrollDismissesKeyboard(.interactively)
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
                subtitle: viewModel.day.map { (day: PhysicalProgressDay) -> String in
                    return PhysicalProgressDisplay.shortDate(day)
                } ?? "",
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
                get: { deletionTarget != nil },
                set: { isPresented in
                    if !isPresented { deletionTarget = nil }
                }
            ),
            titleVisibility: .visible
        ) {
            Button("Eliminar", role: .destructive) {
                performDeletion()
            }
            Button("Cancelar", role: .cancel) {
                deletionTarget = nil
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

    // MARK: Cabecera

    private var header: some View {
        HStack(alignment: .top, spacing: 8.0) {
            VStack(alignment: .leading, spacing: 4.0) {
                Text(viewModel.isCreating ? "BIO.02 // NUEVO REGISTRO" : "BIO.02 // EDITAR REGISTRO")
                    .font(EndfieldFont.label(9.0))
                    .tracking(1.0)
                    .foregroundStyle(EndfieldPalette.accentYellow)

                Text(dayTitle)
                    .font(EndfieldFont.mono(10.0, weight: .semibold))
                    .foregroundStyle(EndfieldPalette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 6.0)

            Button {
                onCancel()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12.0, weight: .bold))
            }
            .buttonStyle(EndfieldSquareButtonStyle(size: 30.0))
            .disabled(viewModel.operationState.isBusy)
            .opacity(viewModel.operationState.isBusy ? 0.45 : 1.0)
            .accessibilityLabel("Cerrar")
        }
    }

    private var dayTitle: String {
        guard let day = viewModel.day else {
            return "FECHA NO DISPONIBLE"
        }
        return PhysicalProgressDisplay.dayTitle(day)
    }

    // MARK: Fotografías

    private var photosSection: some View {
        TacticalPanel(code: "BIO.05", title: "Fotografías", contentPadding: 10.0) {
            VStack(alignment: .leading, spacing: 9.0) {
                Button {
                    showAddPhoto = true
                } label: {
                    HStack(spacing: 5.0) {
                        if viewModel.isChangingPhoto {
                            ProgressView()
                                .tint(EndfieldPalette.accentCyan)
                        } else {
                            Image(systemName: "plus")
                        }
                        Text(viewModel.isChangingPhoto ? "PROCESANDO FOTOGRAFÍA..." : "AÑADIR FOTOGRAFÍA")
                    }
                }
                .buttonStyle(EndfieldSecondaryButtonStyle(fullWidth: true, compact: true, tint: EndfieldPalette.accentCyan))
                .disabled(storage == nil || viewModel.operationState.isBusy)

                if storage == nil {
                    Text("El almacenamiento de fotografías no está disponible. Puedes guardar medidas y notas.")
                        .font(EndfieldFont.mono(7.5))
                        .foregroundStyle(EndfieldPalette.accentRed)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if viewModel.allPhotoCount == 0 {
                    Text("SIN FOTOGRAFÍAS AÚN")
                        .font(EndfieldFont.label(7.5))
                        .tracking(0.7)
                        .foregroundStyle(EndfieldPalette.textSecondary)
                } else {
                    ForEach(PhysicalProgressPhotoCategory.allCases) { (category: PhysicalProgressPhotoCategory) in
                        let existing: [PhysicalProgressPhoto] = viewModel.existingEntry?.photosOfCategory(category) ?? []
                        let pending: [PhysicalProgressEntryEditorViewModel.PendingPhoto] = viewModel.pendingPhotos.filter {
                            (photo: PhysicalProgressEntryEditorViewModel.PendingPhoto) -> Bool in
                            return photo.category == category
                        }

                        if !existing.isEmpty || !pending.isEmpty {
                            photoGroup(title: category.title, existing: existing, pending: pending)
                        }
                    }

                    unknownPhotoGroup
                }
            }
        }
    }

    @ViewBuilder
    private var unknownPhotoGroup: some View {
        if !unknownExistingPhotos.isEmpty {
            photoGroup(title: "SIN CATEGORÍA", existing: unknownExistingPhotos, pending: [])
        }
    }

    private var unknownExistingPhotos: [PhysicalProgressPhoto] {
        return viewModel.existingPhotos.filter { (photo: PhysicalProgressPhoto) -> Bool in
            return photo.category == nil
        }
    }

    private func photoGroup(
        title: String,
        existing: [PhysicalProgressPhoto],
        pending: [PhysicalProgressEntryEditorViewModel.PendingPhoto]
    ) -> some View {
        VStack(alignment: .leading, spacing: 5.0) {
            Text(title)
                .font(EndfieldFont.label(7.5, weight: .bold))
                .tracking(0.7)
                .foregroundStyle(title == "SIN CATEGORÍA" ? EndfieldPalette.accentRed : EndfieldPalette.accentCyan)

            LazyVGrid(columns: photoColumns, spacing: 5.0) {
                ForEach(existing) { (photo: PhysicalProgressPhoto) in
                    existingPhotoCell(photo)
                }
                ForEach(pending) { (photo: PhysicalProgressEntryEditorViewModel.PendingPhoto) in
                    pendingPhotoCell(photo)
                }
            }
        }
    }

    private func existingPhotoCell(_ photo: PhysicalProgressPhoto) -> some View {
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
                requestExistingDeletion(photo)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 9.0, weight: .bold))
            }
            .buttonStyle(EndfieldSquareButtonStyle(tint: EndfieldPalette.accentRed, size: 25.0, filled: true))
            .padding(4.0)
            .disabled(viewModel.operationState.isBusy)
            .opacity(viewModel.operationState.isBusy ? 0.45 : 1.0)
            .accessibilityLabel("Eliminar fotografía")
        }
    }

    private func pendingPhotoCell(_ photo: PhysicalProgressEntryEditorViewModel.PendingPhoto) -> some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let image = photo.image {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    VStack(spacing: 4.0) {
                        Image(systemName: "photo")
                            .font(.system(size: 18.0, weight: .semibold))
                            .foregroundStyle(EndfieldPalette.textSecondary)
                        Text("SIN VISTA PREVIA")
                            .font(EndfieldFont.label(6.5))
                            .foregroundStyle(EndfieldPalette.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(EndfieldPalette.bgElevated)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 104.0)
            .clipped()
            .background(EndfieldPalette.bgElevated)
            .clipShape(ChamferedRectangle(cut: EndfieldMetrics.cellCut))
            .overlay {
                ChamferedRectangle(cut: EndfieldMetrics.cellCut)
                    .stroke(EndfieldPalette.accentYellow.opacity(0.45), lineWidth: 1.0)
            }

            Button {
                deletionTarget = .pending(photo.id)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 9.0, weight: .bold))
            }
            .buttonStyle(EndfieldSquareButtonStyle(tint: EndfieldPalette.accentRed, size: 25.0, filled: true))
            .padding(4.0)
            .disabled(viewModel.operationState.isBusy)
            .opacity(viewModel.operationState.isBusy ? 0.45 : 1.0)
            .accessibilityLabel("Quitar fotografía pendiente")
        }
    }

    // MARK: Medidas

    private var measurementsSection: some View {
        TacticalPanel(code: "BIO.06", title: "Medidas corporales", contentPadding: 10.0) {
            VStack(alignment: .leading, spacing: 7.0) {
                Text("TODOS LOS CAMPOS SON OPCIONALES · UN CAMPO VACÍO NO ES CERO")
                    .font(EndfieldFont.label(7.0))
                    .tracking(0.5)
                    .foregroundStyle(EndfieldPalette.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)

                LazyVGrid(columns: measurementColumns, spacing: 8.0) {
                    ForEach(PhysicalProgressMeasurementField.allCases) { (field: PhysicalProgressMeasurementField) in
                        measurementField(field)
                    }
                }

                if viewModel.canClearMeasurements {
                    Button {
                        showClearMeasurementsConfirmation = true
                    } label: {
                        HStack(spacing: 5.0) {
                            Image(systemName: "eraser")
                                .font(.system(size: 10.0, weight: .bold))
                            Text("BORRAR TODAS LAS MEDIDAS")
                        }
                    }
                    .buttonStyle(
                        EndfieldSecondaryButtonStyle(
                            fullWidth: true,
                            compact: true,
                            tint: EndfieldPalette.accentRed
                        )
                    )
                    .disabled(viewModel.operationState.isBusy)
                    .opacity(viewModel.operationState.isBusy ? 0.45 : 1.0)

                    Text("LAS MEDIDAS BORRADAS SE APLICAN AL GUARDAR")
                        .font(EndfieldFont.label(6.5))
                        .tracking(0.5)
                        .foregroundStyle(EndfieldPalette.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                }
            }
            .disabled(viewModel.isSaving)
            .confirmationDialog(
                "Borrar todas las medidas",
                isPresented: $showClearMeasurementsConfirmation,
                titleVisibility: .visible
            ) {
                Button("Borrar medidas", role: .destructive) {
                    viewModel.clearAllMeasurements()
                }
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text("Los diez campos quedarán vacíos. Las fotografías y la nota no cambian. El cambio se aplica al pulsar GUARDAR CAMBIOS.")
            }
        }
    }

    private func measurementField(_ field: PhysicalProgressMeasurementField) -> some View {
        VStack(alignment: .leading, spacing: 3.0) {
            Text(field.title)
                .font(EndfieldFont.label(7.0))
                .tracking(0.5)
                .foregroundStyle(EndfieldPalette.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)

            HStack(spacing: 4.0) {
                TextField(
                    "—",
                    text: Binding(
                        get: {
                            return viewModel.measurementDraft.value(for: field)
                        },
                        set: { (value: String) in
                            viewModel.setMeasurementValue(value, for: field)
                        }
                    )
                )
                .keyboardType(.decimalPad)
                .tacticalField(alignment: .trailing)
                .accessibilityLabel("\(field.title), \(field.unit)")

                if !viewModel.measurementDraft.value(for: field).isEmpty {
                    Button {
                        viewModel.clearMeasurement(field)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11.0, weight: .semibold))
                            .foregroundStyle(EndfieldPalette.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.operationState.isBusy)
                    .accessibilityLabel("Borrar \(field.title)")
                }

                Text(field.unit)
                    .font(EndfieldFont.label(7.0))
                    .foregroundStyle(EndfieldPalette.textSecondary)
                    .frame(width: 22.0, alignment: .leading)
            }
        }
    }

    // MARK: Nota

    private var noteSection: some View {
        TacticalPanel(code: "BIO.07", title: "Nota", contentPadding: 10.0) {
            TextField("Sin nota", text: $viewModel.notes, axis: .vertical)
                .lineLimit(3...6)
                .tacticalField()
                .disabled(viewModel.isSaving)
                .accessibilityLabel("Nota del registro")
        }
    }

    // MARK: Acciones

    private func addPhoto(
        data: Data,
        fileExtension: String,
        category: PhysicalProgressPhotoCategory
    ) {
        if viewModel.isCreating {
            do {
                try viewModel.stagePhoto(
                    data: data,
                    fileExtension: fileExtension,
                    category: category
                )
            } catch {
                notice = PhysicalProgressNotice(
                    title: "No se pudo añadir la fotografía",
                    message: PhysicalProgressViewModel.message(for: error)
                )
            }
            return
        }

        Task { @MainActor in
            do {
                _ = try await viewModel.addPhoto(
                    data: data,
                    fileExtension: fileExtension,
                    category: category,
                    storage: storage,
                    context: modelContext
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
        Task { @MainActor in
            do {
                let replacement: PhysicalProgressPhotoReplacement = try await viewModel.replacePhoto(
                    photo,
                    data: data,
                    fileExtension: fileExtension,
                    storage: storage,
                    context: modelContext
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

    /// Texto de la confirmación. Si la baja deja el registro sin ningún
    /// contenido, se avisa de que también se eliminará el registro del día; la
    /// operación nunca se bloquea.
    private var photoDeletionMessage: String {
        guard case .existing(let photo)? = deletionTarget,
              let owner: PhysicalProgressEntry = photo.entry ?? viewModel.existingEntry,
              PhysicalProgressPhotoRemovalPolicy.removingAPhotoDeletesEntry(owner) else {
            return "La fotografía se eliminará. Esta acción no se puede deshacer."
        }
        return "La fotografía se eliminará. Como el registro no tendrá más fotografías, medidas ni nota, también se eliminará el registro del día. Esta acción no se puede deshacer."
    }

    private func requestExistingDeletion(_ photo: PhysicalProgressPhoto) {
        guard !viewModel.operationState.isBusy else { return }
        deletionTarget = .existing(photo)
    }

    private func performDeletion() {
        guard let target = deletionTarget else { return }
        deletionTarget = nil

        switch target {
        case .existing(let photo):
            Task { @MainActor in
                do {
                    let removal: PhysicalProgressPhotoRemoval = try await viewModel.removePhoto(
                        photo,
                        storage: storage,
                        context: modelContext
                    )

                    // El servicio elimina el registro en el mismo guardado
                    // cuando la baja lo deja sin contenido.
                    guard removal.deletedEntryID == nil else {
                        onEntryDeleted()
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
        case .pending(let id):
            viewModel.removePendingPhoto(id: id)
        }
    }

    private func save() {
        guard !viewModel.operationState.isBusy else { return }
        Task { @MainActor in
            do {
                let result: PhysicalProgressEntryEditorSaveResult = try await viewModel.save(
                    context: modelContext,
                    storage: storage
                )
                switch result {
                case .saved(let entry):
                    onSaved(entry)
                case .deleted:
                    onEntryDeleted()
                }
            } catch {
                notice = PhysicalProgressNotice(
                    title: "No se pudo guardar el registro",
                    message: PhysicalProgressViewModel.message(for: error)
                )
            }
        }
    }
}

// MARK: - Selección de borrado

private enum PhysicalProgressDeletionTarget {
    case existing(PhysicalProgressPhoto)
    case pending(UUID)
}
