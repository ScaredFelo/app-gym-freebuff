import SwiftUI
import SwiftData

/// Edición completa del ejercicio (mantener pulsado en la lista).
/// Permite ajustar los datos básicos, el tipo de movimiento, los straps, los
/// músculos implicados y los textos biomecánicos.
/// Rediseñada con la identidad "Endfield"; la lógica de guardado y la
/// precarga del análisis automático se mantienen sin cambios.
struct ExerciseSettingsView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    /// Solo identifica el registro y permite leer los valores iniciales con
    /// los que se precarga la inferencia del catálogo. Ninguna edición escribe
    /// en este objeto: todo ocurre en `draft`.
    private let exercise: Exercise
    /// Copia editable completa. El ejercicio persistido queda intacto hasta
    /// que el servicio confirme el guardado; cancelar solo descarta este valor.
    @State private var draft: ExerciseSettingsDraft
    /// Estado de la lectura de la procedencia del ejercicio abierto.
    ///
    /// EXERCISE EDITOR 01: la lectura se hace **una vez** al abrir la ficha y su
    /// resultado se guarda con su estado explícito (ausencia legítima de fila,
    /// lectura correcta, fallo de consulta o conflicto). Antes el resultado se
    /// volvía a leer desde este `@State` inmediatamente después de escribirlo:
    /// si SwiftUI no aplicaba esa escritura (por ejemplo al modificar estado
    /// durante la actualización de la vista en `onAppear`), una lectura
    /// correcta se presentaba como `AVS.00`. Ahora la decisión usa el valor
    /// devuelto por el lector, nunca una relectura del estado.
    @State private var provenanceState: ExerciseSettingsProvenanceLoadState = ExerciseSettingsProvenanceLoadState()
    /// Estado del guardado: evita ejecuciones simultáneas y permite mostrar el
    /// error sin cerrar la pantalla. Se construye con su inicializador real
    /// (`Phase.idle`); el tipo es una máquina de estados, no un enum, así que
    /// no existe un miembro `.idle` en `ExerciseSettingsSaveState`.
    @State private var saveState: ExerciseSettingsSaveState = ExerciseSettingsSaveState()
    /// `true` solo cuando la precarga de la inferencia se ha aplicado con una
    /// procedencia correctamente leída. Bloquea el guardado hasta entonces.
    @State private var didLoadValues: Bool = false

    init(exercise: Exercise) {
        self.exercise = exercise
        _draft = State(initialValue: ExerciseSettingsDraft(exercise: exercise))
    }

    var body: some View {
        NavigationStack {
            ZStack {
                TechnicalGridBackground()

                ScrollView {
                    LazyVStack(spacing: 14.0) {
                        // Solo un fallo real (lectura fallida o filas
                        // contradictorias) muestra AVS.00. Un estado `.idle`
                        // —todavía sin consultar— no es un error.
                        if let failure: String = provenanceState.failure {
                            provenanceUnavailablePanel(message: failure)
                        }

                        // Contenido editable. Se deshabilita entero mientras no
                        // haya una lectura correcta de la procedencia; el panel
                        // de AVS.00 y su botón REINTENTAR quedan fuera.
                        editableContent

                        Color.clear
                            .frame(height: 8.0)
                    }
                    .padding(.horizontal, 16.0)
                    .padding(.vertical, 16.0)
                }
                .scrollIndicators(.hidden)
            }
            .preferredColorScheme(.dark)
            .tint(EndfieldPalette.accentYellow)
            .navigationTitle("AJUSTAR EJERCICIO")
            .navigationBarTitleDisplayMode(.inline)
            .withKeyboardDismiss()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saveState.isSaving ? "GUARDANDO" : "LISTO") {
                        saveChanges()
                    }
                    .fontWeight(.bold)
                    .disabled(!canSave)
                }
            }
            .onAppear(perform: loadResolvedValues)
            // Un fallo de guardado deja la ficha abierta con el borrador
            // intacto: LISTO nunca cierra la pantalla antes de confirmar.
            .alert("No se ha podido guardar", isPresented: showsSaveError) {
                Button("REINTENTAR") { saveChanges() }
                Button("CANCELAR", role: .cancel) { saveState.dismissFailure() }
            } message: {
                Text(saveErrorMessage)
            }
        }
        .presentationDetents([.large])
    }

    // MARK: - Estado del guardado

    /// Permisos derivados del estado de procedencia: única fuente de verdad del
    /// bloqueo. `.idle`, `.loading` y `.failed` dejan la ficha en solo lectura;
    /// solo `.loaded` (con marcas o con ausencia legítima de fila) habilita la
    /// edición y el guardado.
    private var editorAccess: ExerciseSettingsEditorAccess {
        return ExerciseSettingsEditorAccess(state: provenanceState)
    }

    /// Formulario editable de la ficha.
    ///
    /// El `.disabled` se aplica a este grupo y no a la jerarquía completa para
    /// que REINTENTAR LECTURA siga disponible: el panel de AVS.00 vive fuera.
    /// Con el formulario bloqueado no puede haber ediciones que un reintento
    /// correcto sobrescriba al aplicar la clasificación resuelta.
    @ViewBuilder
    private var editableContent: some View {
        Group {
            identityPanel
            configurationPanel
            executionPanel
            musclesPanel
            biomechanicsPanel
            notesPanel

            if draft.requiresStraps {
                strapsPanel
            }
        }
        .disabled(!editorAccess.allowsEditing)
    }

    private var canSave: Bool {
        return didLoadValues && editorAccess.allowsSave && !saveState.isSaving
    }

    /// Visibilidad de la alerta ligada al estado: la alerta solo se cierra
    /// cuando el propio estado deja de ser `.failed` (CANCELAR o un reintento
    /// que ya ha terminado), nunca por un cambio de `isPresented` ajeno que
    /// borraría el mensaje del reintento fallido.
    private var showsSaveError: Binding<Bool> {
        return Binding(
            get: { return saveState.message != nil },
            set: { (_: Bool) in }
        )
    }

    private var saveErrorMessage: String {
        return saveState.message ?? "Vuelve a intentarlo."
    }

    /// Aviso explícito cuando la lectura de procedencia falla: no se precarga
    /// la inferencia para no mostrar músculos que el usuario había quitado.
    private func provenanceUnavailablePanel(message: String) -> some View {
        TacticalPanel(code: "AVS.00", title: "PROCEDENCIA NO DISPONIBLE", contentPadding: 12.0) {
            VStack(alignment: .leading, spacing: 8.0) {
                Text(message)
                    .font(EndfieldFont.mono(10.0, weight: .semibold))
                    .foregroundStyle(EndfieldPalette.accentRed)
                    .fixedSize(horizontal: false, vertical: true)

                Text("No se ha modificado nada. Se muestran los músculos guardados; reintenta la lectura para poder editar.")
                    .font(EndfieldFont.label(8.0))
                    .foregroundStyle(EndfieldPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button("REINTENTAR LECTURA") {
                    retryLoad()
                }
                .font(EndfieldFont.label(9.0, weight: .bold))
                .foregroundStyle(EndfieldPalette.accentYellow)
                .buttonStyle(.plain)
                // Depende del estado de procedencia, no del bloqueo del
                // formulario: es la salida del modo de solo lectura.
                .disabled(!editorAccess.allowsRetry)
            }
        }
    }

    // MARK: - Paneles

    private var identityPanel: some View {
        TacticalPanel(code: "EJ.01", title: "IDENTIFICACIÓN", contentPadding: 12.0) {
            VStack(alignment: .leading, spacing: 6.0) {
                Text("NOMBRE")
                    .font(EndfieldFont.label(8.0))
                    .tracking(1.2)
                    .foregroundStyle(EndfieldPalette.textSecondary)

                TextField("Nombre del ejercicio", text: $draft.name)
                    .tacticalField()
                    .accessibilityLabel("Nombre del ejercicio")
            }
        }
    }

    private var configurationPanel: some View {
        TacticalPanel(code: "CFG.02", title: "CONFIGURACIÓN", contentPadding: 12.0) {
            VStack(alignment: .leading, spacing: 10.0) {
                menuRow(
                    code: "MSC",
                    title: "Grupo muscular objetivo",
                    currentValue: draft.muscleGroup.rawValue
                ) {
                    // El hombro se elige por porción: la identidad general no
                    // es un objetivo, solo agrupa el músculo completo.
                    ForEach(MuscleGroup.primarySelectionCases) { group in
                        Button {
                            draft.selectMuscleGroup(group)
                        } label: {
                            if draft.muscleGroup == group {
                                Label(group.rawValue, systemImage: "checkmark")
                            } else {
                                Text(group.rawValue)
                            }
                        }
                    }
                }

                menuRow(
                    code: "EQP",
                    title: "Equipamiento",
                    currentValue: draft.equipmentType.rawValue
                ) {
                    ForEach(EquipmentType.allCases) { equipment in
                        Button {
                            equipmentBinding.wrappedValue = equipment
                        } label: {
                            if draft.equipmentType == equipment {
                                Label(equipment.rawValue, systemImage: "checkmark")
                            } else {
                                Text(equipment.rawValue)
                            }
                        }
                    }
                }

                tacticalRule

                HStack(spacing: 6.0) {
                    Text(draft.targetUnitLabel + " // OBJETIVO")
                        .font(EndfieldFont.label(8.0))
                        .tracking(1.2)
                        .foregroundStyle(EndfieldPalette.textSecondary)

                    Text(draft.targetRepsText)
                        .font(EndfieldFont.mono(12.0, weight: .heavy))
                        .monospacedDigit()
                        .foregroundStyle(EndfieldPalette.accentYellow)

                    Rectangle()
                        .fill(EndfieldPalette.borderSubtle)
                        .frame(height: 1.0)
                }

                TacticalStepperRow(
                    code: "MIN",
                    title: draft.trackingMode == .reps ? "Repeticiones mínimas" : "Valor mínimo",
                    value: $draft.targetRepsMin,
                    range: draft.targetRepsRange
                )
                .onChange(of: draft.targetRepsMin) { _, newValue in
                    if newValue > draft.targetRepsMax {
                        draft.targetRepsMax = newValue
                    }
                }

                TacticalStepperRow(
                    code: "MAX",
                    title: draft.trackingMode == .reps ? "Repeticiones máximas" : "Valor máximo",
                    value: $draft.targetRepsMax,
                    range: draft.targetRepsRange
                )
                .onChange(of: draft.targetRepsMax) { _, newValue in
                    if newValue < draft.targetRepsMin {
                        draft.targetRepsMin = newValue
                    }
                }
            }
        }
    }

    private var executionPanel: some View {
        TacticalPanel(code: "EJE.03", title: "EJECUCIÓN", contentPadding: 12.0) {
            VStack(alignment: .leading, spacing: 10.0) {
                Text("TIPO DE MOVIMIENTO")
                    .font(EndfieldFont.label(8.0))
                    .tracking(1.2)
                    .foregroundStyle(EndfieldPalette.textSecondary)

                HStack(spacing: 6.0) {
                    movementButton(title: "COMPLEJO", isSelected: draft.isCompound) {
                        draft.isCompound = true
                    }

                    movementButton(title: "AISLAMIENTO", isSelected: !draft.isCompound) {
                        draft.isCompound = false
                    }
                }
                .onChange(of: draft.isCompound) { _, _ in
                    draft.applyDefaultTargetRepsIfNeeded()
                }

                tacticalRule

                Button {
                    draft.requiresStraps.toggle()
                } label: {
                    HStack(spacing: 8.0) {
                        VStack(alignment: .leading, spacing: 2.0) {
                            Text("STR")
                                .font(EndfieldFont.label(8.0))
                                .tracking(1.2)
                                .foregroundStyle(EndfieldPalette.textSecondary)

                            Text("Requiere Straps")
                                .font(EndfieldFont.mono(11.0, weight: .semibold))
                                .foregroundStyle(EndfieldPalette.textPrimary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        }

                        Spacer(minLength: 6.0)

                        Text(draft.requiresStraps ? "ON" : "OFF")
                            .font(EndfieldFont.label(9.0))
                            .tracking(1.0)
                            .foregroundStyle(draft.requiresStraps ? EndfieldPalette.bgPrimary : EndfieldPalette.textSecondary)
                            .padding(.horizontal, 7.0)
                            .padding(.vertical, 4.0)
                            .background(draft.requiresStraps ? EndfieldPalette.accentYellow : EndfieldPalette.bgElevated)
                            .clipShape(ChamferedRectangle(cut: 3.0))
                            .overlay {
                                ChamferedRectangle(cut: 3.0)
                                    .stroke(EndfieldPalette.borderSubtle, lineWidth: 1.0)
                            }
                    }
                    .padding(.horizontal, 9.0)
                    .padding(.vertical, 7.0)
                    .background(EndfieldPalette.bgElevated)
                    .clipShape(ChamferedRectangle(cut: EndfieldMetrics.tightCut * 0.8))
                    .overlay {
                        ChamferedRectangle(cut: EndfieldMetrics.tightCut * 0.8)
                            .stroke(EndfieldPalette.borderSubtle, lineWidth: 1.0)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Requiere Straps")
                .accessibilityValue(draft.requiresStraps ? "Activado" : "Desactivado")
            }
        }
    }

    private var musclesPanel: some View {
        TacticalPanel(code: "MSC.04", title: "MÚSCULOS IMPLICADOS", contentPadding: 12.0) {
            VStack(alignment: .leading, spacing: 12.0) {
                MuscleSelectionGrid(
                    title: "Principales",
                    code: "PRI",
                    selection: $draft.primaryMuscles,
                    tint: EndfieldPalette.accentYellow,
                    groups: MuscleGroup.primarySelectionCases
                )

                MuscleSelectionGrid(
                    title: "Secundarios",
                    code: "SEC",
                    selection: $draft.secondaryMuscles,
                    tint: EndfieldPalette.accentCyan,
                    groups: MuscleGroup.secondarySelectionCases
                )
            }
        }
    }

    private var biomechanicsPanel: some View {
        TacticalPanel(code: "BIO.05", title: "ANÁLISIS BIOMECÁNICO", contentPadding: 12.0) {
            VStack(alignment: .leading, spacing: 12.0) {
                BiomechanicalTextEditor(
                    title: "Por qué es un buen ejercicio",
                    code: "A-01",
                    text: $draft.whyGoodExercise
                )
                BiomechanicalTextEditor(
                    title: "Por qué no es un buen ejercicio",
                    code: "A-02",
                    text: $draft.whyBadExercise
                )
                BiomechanicalTextEditor(
                    title: "Cuándo se recomienda",
                    code: "A-03",
                    text: $draft.whenRecommended
                )
                BiomechanicalTextEditor(
                    title: "Cuándo NO se recomienda",
                    code: "A-04",
                    text: $draft.whenNotRecommended
                )
            }
        }
    }

    private var notesPanel: some View {
        TacticalPanel(code: "NOTE.06", title: "NOTAS", contentPadding: 12.0) {
            TextField("Notas apuntadas del ejercicio", text: $draft.notes, axis: .vertical)
                .lineLimit(2...6)
                .tacticalField()
                .accessibilityLabel("Notas del ejercicio")
        }
    }

    private var strapsPanel: some View {
        HStack(spacing: 6.0) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(EndfieldFont.mono(9.0, weight: .bold))

            Text("RECOGER STRAPS")
                .font(EndfieldFont.label(9.0))
                .tracking(1.2)
        }
        .foregroundStyle(EndfieldPalette.accentRed)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10.0)
        .padding(.vertical, 8.0)
        .background(EndfieldPalette.bgPanel)
        .clipShape(ChamferedRectangle(cut: EndfieldMetrics.tightCut * 0.8))
        .overlay {
            ChamferedRectangle(cut: EndfieldMetrics.tightCut * 0.8)
                .stroke(EndfieldPalette.accentRed.opacity(0.55), lineWidth: 1.0)
        }
    }

    // MARK: - Piezas reutilizables

    private var tacticalRule: some View {
        Rectangle()
            .fill(EndfieldPalette.borderSubtle)
            .frame(height: 1.0)
    }

    private func movementButton(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(EndfieldFont.label(9.0))
                .tracking(1.0)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(isSelected ? EndfieldPalette.bgPrimary : EndfieldPalette.textSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8.0)
                .background(isSelected ? EndfieldPalette.accentYellow : EndfieldPalette.bgElevated)
                .clipShape(ChamferedRectangle(cut: 4.0))
                .overlay {
                    ChamferedRectangle(cut: 4.0)
                        .stroke(
                            isSelected ? EndfieldPalette.accentYellow : EndfieldPalette.borderSubtle,
                            lineWidth: 1.0
                        )
                }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? AccessibilityTraits.isSelected : AccessibilityTraits())
    }

    @ViewBuilder
    private func menuRow<MenuContent: View>(
        code: String,
        title: String,
        currentValue: String,
        @ViewBuilder menuContent: () -> MenuContent
    ) -> some View {
        HStack(spacing: 8.0) {
            VStack(alignment: .leading, spacing: 2.0) {
                Text(code)
                    .font(EndfieldFont.label(8.0))
                    .tracking(1.2)
                    .foregroundStyle(EndfieldPalette.textSecondary)

                Text(title)
                    .font(EndfieldFont.mono(11.0, weight: .semibold))
                    .foregroundStyle(EndfieldPalette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }

            Spacer(minLength: 6.0)

            Menu {
                menuContent()
            } label: {
                HStack(spacing: 5.0) {
                    Text(currentValue.uppercased())
                        .font(EndfieldFont.label(9.0))
                        .tracking(0.8)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)

                    Image(systemName: "chevron.down")
                        .font(EndfieldFont.label(7.0))
                }
                .foregroundStyle(EndfieldPalette.accentYellow)
                .padding(.horizontal, 8.0)
                .padding(.vertical, 6.0)
                .overlay {
                    ChamferedRectangle(cut: 4.0)
                        .stroke(EndfieldPalette.accentYellow.opacity(0.5), lineWidth: 1.0)
                }
            }
            .accessibilityLabel(title)
        }
        .padding(.horizontal, 9.0)
        .padding(.vertical, 7.0)
        .background(EndfieldPalette.bgElevated)
        .clipShape(ChamferedRectangle(cut: EndfieldMetrics.tightCut * 0.8))
        .overlay {
            ChamferedRectangle(cut: EndfieldMetrics.tightCut * 0.8)
                .stroke(EndfieldPalette.borderSubtle, lineWidth: 1.0)
        }
    }

    // MARK: - Bindings

    /// El equipamiento se elige en el borrador; marcar la elección como manual
    /// ocurre en el mismo sitio y tampoco toca el ejercicio persistido.
    private var equipmentBinding: Binding<EquipmentType> {
        Binding(
            get: { draft.equipmentType },
            set: { (equipment: EquipmentType) in
                draft.selectEquipment(equipment)
            }
        )
    }

    // MARK: - Datos derivados

    /// Precarga los valores del análisis automático cuando el ejercicio no
    /// tenía información biomecánica guardada.
    ///
    /// La procedencia se lee en lote y con errores explícitos. Si la lectura
    /// falla no se precarga la inferencia (mostraría músculos que el usuario
    /// había quitado) y el guardado queda bloqueado hasta reintentar.
    ///
    /// La precarga se escribe en el borrador: abrir la ficha nunca modifica el
    /// ejercicio persistido.
    private func loadResolvedValues() {
        guard !didLoadValues else { return }
        // Una sola consulta en vuelo: pulsar REINTENTAR varias veces seguidas
        // no lanza lecturas concurrentes ni repite la precarga.
        guard provenanceState.begin() else { return }

        // Se decide con el resultado devuelto por el lector, no releyendo el
        // `@State` que se acaba de escribir.
        let loaded: ExerciseSettingsProvenanceLoadState = ExerciseSettingsProvenanceLoader.load(
            for: draft.exerciseID,
            in: modelContext
        )
        provenanceState = loaded

        guard let flags: MuscleClassificationProvenance = loaded.flags else {
            // Se conserva lo guardado: no se precarga inferencia, no se
            // escribe nada y el borrador sigue intacto.
            didLoadValues = false
            return
        }

        didLoadValues = true

        let resolved: ResolvedExerciseInfo = ExerciseKnowledgeService.resolvedInfo(
            for: exercise,
            provenance: flags
        )
        draft.applyResolvedValues(resolved)
    }

    /// Reintenta la precarga después de un fallo de lectura de procedencia.
    ///
    /// Vuelve a consultar con la identidad real del ejercicio, actualiza el
    /// estado del editor si la lectura es correcta y, si vuelve a fallar,
    /// conserva los músculos guardados y el borrador actual. No crea ninguna
    /// entidad ni guarda cambios.
    private func retryLoad() {
        guard !provenanceState.isLoading else { return }
        didLoadValues = false
        loadResolvedValues()
    }

    /// Guarda la ficha.
    ///
    /// - El borrador es la única fuente de lo editado: el objeto `Exercise` de
    ///   la vista no se modifica ni antes ni después del guardado.
    /// - El guardado real ocurre en un contexto propio
    ///   (`ExerciseSettingsSaveService`). El contexto compartido de SwiftUI no
    ///   se guarda ni se descarta aquí, así que un error no puede destruir
    ///   cambios pendientes de otras pantallas.
    /// - La ficha solo se cierra cuando el guardado se ha confirmado. Al
    ///   cerrarse, la lista se refresca desde el store con su `@Query`; no se
    ///   copia a mano ningún valor al objeto compartido.
    private func saveChanges() {
        guard saveState.begin() else { return }

        guard didLoadValues, editorAccess.allowsSave else {
            saveState.fail("No se pudo leer la personalización muscular. Reintenta la lectura antes de guardar.")
            return
        }
        if let validationError: String = draft.validationError {
            saveState.fail(validationError)
            return
        }

        let snapshot: ExerciseSettingsSnapshot = draft.makeSnapshot()
        do {
            _ = try ExerciseSettingsSaveService.save(
                snapshot,
                for: draft.exerciseID,
                container: modelContext.container
            )
            saveState.succeed()
            dismiss()
        } catch {
            let message: String = (error as? ExerciseSettingsSaveError)?.description
                ?? "No se pudieron guardar los cambios. Vuelve a intentarlo."
            print("[Ajustes] No se pudo guardar «\(snapshot.name)»: \(error)")
            saveState.fail(message)
        }
    }
}

// MARK: - Selección de músculos

/// Rejilla de chips para marcar músculos implicados.
struct MuscleSelectionGrid: View {
    let title: String
    let code: String
    @Binding var selection: [MuscleGroup]
    let tint: Color
    /// Valores que se pueden marcar. Las porciones del deltoides se eligen como
    /// principal; el hombro general, como secundario.
    var groups: [MuscleGroup] = MuscleGroup.allCases

    private let columns: [GridItem] = [
        GridItem(.adaptive(minimum: 104.0), spacing: 6.0)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8.0) {
            HStack(spacing: 6.0) {
                Text(code)
                    .font(EndfieldFont.label(8.0))
                    .tracking(1.2)
                    .foregroundStyle(tint)

                Text(title.uppercased())
                    .font(EndfieldFont.label(8.0))
                    .tracking(1.2)
                    .foregroundStyle(EndfieldPalette.textSecondary)

                Text("\(selection.count)")
                    .font(EndfieldFont.mono(9.0, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(EndfieldPalette.textSecondary)

                Rectangle()
                    .fill(EndfieldPalette.borderSubtle)
                    .frame(height: 1.0)
            }

            LazyVGrid(columns: columns, alignment: .leading, spacing: 6.0) {
                ForEach(groups) { (group: MuscleGroup) in
                    muscleChip(for: group)
                }
            }
        }
    }

    private func muscleChip(for group: MuscleGroup) -> some View {
        let isSelected: Bool = selection.contains(group)

        return Button {
            toggle(group)
        } label: {
            HStack(spacing: 4.0) {
                Text(group.shortName.uppercased())
                    .font(EndfieldFont.label(8.0))
                    .tracking(0.6)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 8.0, weight: .black))
                }
            }
            .foregroundStyle(isSelected ? EndfieldPalette.bgPrimary : EndfieldPalette.textPrimary.opacity(0.85))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6.0)
            .padding(.horizontal, 6.0)
            .background(isSelected ? tint : EndfieldPalette.bgElevated)
            .clipShape(ChamferedRectangle(cut: 3.0))
            .overlay {
                ChamferedRectangle(cut: 3.0)
                    .stroke(
                        isSelected ? tint : EndfieldPalette.borderSubtle,
                        lineWidth: 1.0
                    )
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? AccessibilityTraits.isSelected : AccessibilityTraits())
    }

    private func toggle(_ group: MuscleGroup) {
        if let index: Int = selection.firstIndex(of: group) {
            selection.remove(at: index)
        } else {
            selection.append(group)
        }
    }
}

// MARK: - Editor de texto biomecánico

/// Campo multilínea con título para los textos del análisis.
struct BiomechanicalTextEditor: View {
    let title: String
    let code: String
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5.0) {
            HStack(spacing: 6.0) {
                Text(code)
                    .font(EndfieldFont.label(8.0))
                    .tracking(1.0)
                    .foregroundStyle(EndfieldPalette.accentCyan)

                Text(title.uppercased())
                    .font(EndfieldFont.label(8.0))
                    .tracking(0.8)
                    .foregroundStyle(EndfieldPalette.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }

            TextField(title, text: $text, axis: .vertical)
                .lineLimit(2...5)
                .tacticalField()
                .accessibilityLabel(title)
        }
    }
}
