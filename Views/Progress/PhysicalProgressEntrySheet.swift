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

    @Environment(\.dismiss) private var dismiss
    @State private var currentEntry: PhysicalProgressEntry?
    @State private var isEditing: Bool

    init(
        day: PhysicalProgressDay,
        entry: PhysicalProgressEntry?,
        storage: PhysicalProgressPhotoStorageService?,
        onChanged: @escaping () -> Void
    ) {
        self.day = day
        self.storage = storage
        self.onChanged = onChanged
        _currentEntry = State(initialValue: entry)
        _isEditing = State(initialValue: entry == nil)
    }

    var body: some View {
        Group {
            if let entry: PhysicalProgressEntry = currentEntry, !isEditing {
                PhysicalProgressEntryDetailView(
                    day: day,
                    entry: entry,
                    storage: storage,
                    onEdit: {
                        isEditing = true
                    },
                    onChanged: onChanged,
                    onClose: {
                        dismiss()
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
