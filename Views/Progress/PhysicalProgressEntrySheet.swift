import SwiftUI

// MARK: - Hoja única del día

/// Presenta el detalle de un registro existente o el editor de creación.
///
/// La selección del día no crea nada. Si el día no tiene registro, el editor
/// mantiene las fotos como borradores hasta que el usuario pulsa guardar; si ya
/// existe, el detalle permite editarlo y añadir o eliminar fotografías.
struct PhysicalProgressDaySheet: View {
    let day: PhysicalProgressDay
    let storage: PhysicalProgressPhotoStorageService?
    let onChanged: () -> Void
    /// Cierre opcional distinto de `dismiss()`. La galería lo usa para volver a
    /// la fotografía que abrió el registro sin cerrar el visor a pantalla
    /// completa. En el calendario se omite y la hoja se cierra normalmente.
    let onRequestClose: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var currentEntry: PhysicalProgressEntry?
    @State private var isEditing: Bool
    @State private var didDeleteEntry: Bool = false

    init(
        day: PhysicalProgressDay,
        entry: PhysicalProgressEntry?,
        storage: PhysicalProgressPhotoStorageService?,
        onChanged: @escaping () -> Void,
        onRequestClose: (() -> Void)? = nil
    ) {
        self.day = day
        self.storage = storage
        self.onChanged = onChanged
        self.onRequestClose = onRequestClose
        _currentEntry = State(initialValue: entry)
        _isEditing = State(initialValue: entry == nil)
    }

    var body: some View {
        Group {
            if didDeleteEntry {
                // Mientras la hoja se cierra no se vuelve a construir el editor
                // de creación para un día cuyo registro ya no existe.
                Color.clear
            } else if let entry: PhysicalProgressEntry = currentEntry, !isEditing {
                PhysicalProgressEntryDetailView(
                    day: day,
                    entry: entry,
                    storage: storage,
                    onEdit: {
                        isEditing = true
                    },
                    onChanged: onChanged,
                    onDeleted: {
                        // El registro ya no existe: no se conserva ninguna
                        // referencia y la hoja se cierra tras refrescar la
                        // pantalla que la presentó.
                        didDeleteEntry = true
                        currentEntry = nil
                        onChanged()
                        dismiss()
                    },
                    onClose: {
                        if let onRequestClose {
                            onRequestClose()
                        } else {
                            dismiss()
                        }
                    }
                )
            } else {
                PhysicalProgressEntryEditorView(
                    mode: editorMode,
                    storage: storage,
                    onSaved: { (saved: PhysicalProgressEntry) in
                        currentEntry = saved
                        isEditing = false
                        onChanged()
                    },
                    onEntryDeleted: {
                        // Igual que el borrado completo desde el detalle: el
                        // editor vació el registro y este ya no existe, así que
                        // no se vuelve a construir nada para ese día.
                        didDeleteEntry = true
                        currentEntry = nil
                        onChanged()
                        dismiss()
                    },
                    onChanged: onChanged,
                    onCancel: {
                        if currentEntry == nil {
                            dismiss()
                        } else {
                            isEditing = false
                        }
                    }
                )
            }
        }
        .preferredColorScheme(.dark)
        .background(EndfieldPalette.bgPrimary)
    }

    private var editorMode: PhysicalProgressEntryEditorViewModel.Mode {
        return currentEntry.map { (entry: PhysicalProgressEntry) -> PhysicalProgressEntryEditorViewModel.Mode in
            return .edit(entry)
        } ?? .create(day)
    }
}
