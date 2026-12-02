import Foundation
import SwiftData
import Combine
import UIKit

// MARK: - Errores del editor

enum PhysicalProgressEntryEditorError: Error, Equatable, LocalizedError {
    case emptyRecord
    case storageUnavailable
    case emptyImage
    case missingEntry
    case operationInProgress

    var errorDescription: String? {
        switch self {
        case .emptyRecord:
            return "El registro no puede guardarse vacío. Añade al menos una fotografía, una medida o una nota."
        case .storageUnavailable:
            return "El almacenamiento privado de fotografías no está disponible. Puedes seguir usando medidas y notas."
        case .emptyImage:
            return "La imagen seleccionada no contiene datos válidos."
        case .missingEntry:
            return "No se ha encontrado el registro diario que se quiere modificar."
        case .operationInProgress:
            return "Ya hay una operación de guardado o de fotografía en curso. Espera a que termine antes de iniciar otra."
        }
    }
}

// MARK: - Editor de un registro diario

/// Estado de creación y edición de un registro diario.
///
/// La vista no inserta entidades ni llama a `modelContext.delete`: las altas,
/// las bajas de fotografías y los guardados pasan por `PhysicalProgressService`.
/// Las fotografías nuevas de un registro que aún no existe se mantienen como
/// borradores en memoria hasta que el usuario confirma; así seleccionar un día
/// no crea un registro vacío.
@MainActor
final class PhysicalProgressEntryEditorViewModel: ObservableObject {

    enum Mode {
        case create(PhysicalProgressDay)
        case edit(PhysicalProgressEntry)
    }

    struct PendingPhoto: Identifiable {
        let id: UUID
        let data: Data
        let fileExtension: String
        let category: PhysicalProgressPhotoCategory
        let image: UIImage?
    }

    let mode: Mode
    @Published var notes: String
    @Published var measurementDraft: PhysicalProgressMeasurementsDraft
    @Published private(set) var pendingPhotos: [PendingPhoto] = []
    @Published private(set) var operationState: PhysicalProgressOperationState = PhysicalProgressOperationState()

    init(mode: Mode) {
        self.mode = mode

        switch mode {
        case .create:
            notes = ""
            measurementDraft = PhysicalProgressMeasurementsDraft()
        case .edit(let entry):
            notes = entry.notes
            measurementDraft = PhysicalProgressMeasurementsDraft(measurements: entry.measurements)
        }
    }

    // MARK: Datos del modo

    var existingEntry: PhysicalProgressEntry? {
        switch mode {
        case .create:
            return nil
        case .edit(let entry):
            return entry
        }
    }

    var day: PhysicalProgressDay? {
        switch mode {
        case .create(let day):
            return day
        case .edit(let entry):
            return entry.day
        }
    }

    var isCreating: Bool {
        if case .create = mode {
            return true
        }
        return false
    }

    var existingPhotos: [PhysicalProgressPhoto] {
        return existingEntry?.sortedPhotos ?? []
    }

    var allPhotoCount: Int {
        return existingPhotos.count + pendingPhotos.count
    }

    // MARK: Contenido

    var hasNote: Bool {
        return !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var hasMeasurements: Bool {
        return !measurementDraft.isEmpty
    }

    /// El botón de guardado solo se habilita cuando hay algo que guardar. La
    /// validación de las medidas se hace al guardar para poder señalar el campo.
    var hasContent: Bool {
        return hasNote || hasMeasurements || allPhotoCount > 0
    }

    var canSave: Bool {
        return hasContent && !operationState.isBusy
    }

    var isSaving: Bool {
        return operationState.current == .saving
    }

    var isChangingPhoto: Bool {
        return operationState.isChangingPhoto
    }

    // MARK: Fotografías pendientes (solo creación)

    func stagePhoto(
        data: Data,
        fileExtension: String,
        category: PhysicalProgressPhotoCategory
    ) throws {
        guard !data.isEmpty else {
            throw PhysicalProgressEntryEditorError.emptyImage
        }

        let pending: PendingPhoto = PendingPhoto(
            id: UUID(),
            data: data,
            fileExtension: fileExtension,
            category: category,
            image: UIImage(data: data)
        )
        pendingPhotos.append(pending)
    }

    func setMeasurementValue(
        _ value: String,
        for field: PhysicalProgressMeasurementField
    ) {
        measurementDraft.setValue(value, for: field)
    }

    func removePendingPhoto(id: UUID) {
        pendingPhotos.removeAll { (photo: PendingPhoto) -> Bool in
            return photo.id == id
        }
    }

    // MARK: Fotografías de un registro existente

    @discardableResult
    func addPhoto(
        data: Data,
        fileExtension: String,
        category: PhysicalProgressPhotoCategory,
        storage: PhysicalProgressPhotoStorageService?,
        context: ModelContext
    ) async throws -> PhysicalProgressPhoto {
        guard let entry = existingEntry else {
            throw PhysicalProgressEntryEditorError.missingEntry
        }
        guard let storage else {
            throw PhysicalProgressEntryEditorError.storageUnavailable
        }
        guard !data.isEmpty else {
            throw PhysicalProgressEntryEditorError.emptyImage
        }

        guard operationState.begin(.addingPhoto) else {
            throw PhysicalProgressEntryEditorError.operationInProgress
        }
        defer { operationState.finish(.addingPhoto) }

        return try await PhysicalProgressService.addPhotoAsync(
            data: data,
            fileExtension: fileExtension,
            category: category,
            to: entry,
            storage: storage,
            in: context
        )
    }

    @discardableResult
    func removePhoto(
        _ photo: PhysicalProgressPhoto,
        storage: PhysicalProgressPhotoStorageService?,
        context: ModelContext
    ) async throws -> PhysicalProgressPhotoRemoval {
        guard let storage else {
            throw PhysicalProgressEntryEditorError.storageUnavailable
        }

        let photoID: UUID = photo.id
        guard operationState.begin(.removingPhoto(photoID)) else {
            throw PhysicalProgressEntryEditorError.operationInProgress
        }
        defer { operationState.finish(.removingPhoto(photoID)) }

        return try await PhysicalProgressService.removePhotoAsync(
            photo,
            in: context,
            storage: storage
        )
    }

    /// `true` si borrar la última fotografía dejaría el registro **persistido**
    /// sin ningún contenido. Se consulta el registro real y no el borrador: una
    /// nota o medida todavía no guardada no impide crear un registro vacío al
    /// eliminar la fotografía de forma inmediata. El prompt prohíbe el borrado
    /// completo del registro, así que se pide guardar antes una nota o medida.
    func deletingPhotoWouldLeaveEmptyRecord(_ photo: PhysicalProgressPhoto) -> Bool {
        guard let entry = existingEntry else { return false }
        let isLastPhoto: Bool = entry.photos.count <= 1
        let storedNote: String = entry.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return isLastPhoto && storedNote.isEmpty && entry.measurements.isEmpty
    }

    // MARK: Guardado

    /// Guarda el contenido editado y devuelve el registro real.
    ///
    /// En creación, elige entre `createEntry` y `createEntryWithPhotos`: el
    /// segundo escribe los archivos y los metadatos de forma compensada para
    /// que un fallo no deje un registro vacío. En edición, solo modifica nota y
    /// medidas; las fotografías se añaden y eliminan de inmediato con el
    /// servicio.
    @discardableResult
    func save(
        context: ModelContext,
        storage: PhysicalProgressPhotoStorageService?
    ) async throws -> PhysicalProgressEntry {
        guard hasContent else {
            throw PhysicalProgressEntryEditorError.emptyRecord
        }

        guard operationState.begin(.saving) else {
            throw PhysicalProgressEntryEditorError.operationInProgress
        }
        defer { operationState.finish(.saving) }

        let measurements: PhysicalProgressMeasurements = try measurementDraft.measurements()
        let trimmedNotes: String = notes.trimmingCharacters(in: .whitespacesAndNewlines)

        switch mode {
        case .create(let day):
            if pendingPhotos.isEmpty {
                return try PhysicalProgressService.createEntry(
                    for: day,
                    notes: trimmedNotes,
                    measurements: measurements,
                    in: context
                )
            }

            guard let storage else {
                throw PhysicalProgressEntryEditorError.storageUnavailable
            }

            let photos: [PhysicalProgressPendingPhoto] = pendingPhotos.map { (pending: PendingPhoto) -> PhysicalProgressPendingPhoto in
                return PhysicalProgressPendingPhoto(
                    data: pending.data,
                    fileExtension: pending.fileExtension,
                    category: pending.category
                )
            }

            return try await PhysicalProgressService.createEntryWithPhotosAsync(
                for: day,
                notes: trimmedNotes,
                measurements: measurements,
                photos: photos,
                storage: storage,
                in: context
            )

        case .edit(let entry):
            if entry.notes != trimmedNotes || entry.measurements != measurements {
                try PhysicalProgressService.setNotesAndMeasurements(
                    trimmedNotes,
                    measurements: measurements,
                    on: entry,
                    in: context
                )
            }
            return entry
        }
    }
}
