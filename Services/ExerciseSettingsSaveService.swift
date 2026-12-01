import Foundation
import SwiftData

// MARK: - Instantánea de la ficha de ajustes

/// Valores que el usuario está editando en la ficha del ejercicio.
///
/// La vista los envía a `ExerciseSettingsSaveService`, que los aplica en un
/// contexto propio. Así la clasificación muscular y su procedencia se guardan
/// en la misma transacción y nunca se mezclan con los cambios pendientes del
/// contexto compartido de SwiftUI.
public struct ExerciseSettingsSnapshot: Equatable {
    public var name: String
    public var equipmentTypeRaw: String
    public var hasCustomEquipment: Bool
    public var requiresStraps: Bool
    public var hasCustomRequiresStraps: Bool
    public var targetRepsMin: Int
    public var targetRepsMax: Int
    public var isCompound: Bool
    /// Listas finales que el usuario ve en la ficha.
    public var primaryMuscles: [MuscleGroup]
    public var secondaryMuscles: [MuscleGroup]
    /// Listas con las que se abrió la ficha: distinguen una edición real de una
    /// pulsación de LISTO sin cambios.
    public var initialPrimaryMuscles: [MuscleGroup]
    public var initialSecondaryMuscles: [MuscleGroup]
    public var whyGoodExercise: String
    public var whyBadExercise: String
    public var whenRecommended: String
    public var whenNotRecommended: String
    public var notes: String

    public init(
        name: String,
        equipmentTypeRaw: String,
        hasCustomEquipment: Bool,
        requiresStraps: Bool,
        hasCustomRequiresStraps: Bool,
        targetRepsMin: Int,
        targetRepsMax: Int,
        isCompound: Bool,
        primaryMuscles: [MuscleGroup],
        secondaryMuscles: [MuscleGroup],
        initialPrimaryMuscles: [MuscleGroup],
        initialSecondaryMuscles: [MuscleGroup],
        whyGoodExercise: String,
        whyBadExercise: String,
        whenRecommended: String,
        whenNotRecommended: String,
        notes: String
    ) {
        self.name = name
        self.equipmentTypeRaw = equipmentTypeRaw
        self.hasCustomEquipment = hasCustomEquipment
        self.requiresStraps = requiresStraps
        self.hasCustomRequiresStraps = hasCustomRequiresStraps
        self.targetRepsMin = targetRepsMin
        self.targetRepsMax = targetRepsMax
        self.isCompound = isCompound
        self.primaryMuscles = primaryMuscles
        self.secondaryMuscles = secondaryMuscles
        self.initialPrimaryMuscles = initialPrimaryMuscles
        self.initialSecondaryMuscles = initialSecondaryMuscles
        self.whyGoodExercise = whyGoodExercise
        self.whyBadExercise = whyBadExercise
        self.whenRecommended = whenRecommended
        self.whenNotRecommended = whenNotRecommended
        self.notes = notes
    }
}

// MARK: - Borrador local de la ficha

/// Copia editable de todos los campos que la ficha permite cambiar.
///
/// Es un tipo de valor: la pantalla escribe aquí y el `Exercise` persistido no
/// se toca hasta que `ExerciseSettingsSaveService` confirma el guardado. Ni
/// LISTO ni CANCELAR necesitan deshacer nada en el contexto compartido, porque
/// nunca se ha escrito en él.
///
/// `initialPrimaryMuscles`, `initialSecondaryMuscles` e `initialRequiresStraps`
/// son la referencia con la que se calcula la procedencia: distinguen una
/// edición real de pulsar LISTO sin cambios. Se fijan al abrir la ficha y
/// cuando termina la precarga, no en cada pulsación.
public struct ExerciseSettingsDraft: Equatable {
    /// Identidad estable del ejercicio editado.
    public let exerciseID: UUID
    /// Unidad de registro del objetivo. La ficha no la edita, pero el rango de
    /// los controles y su etiqueta dependen de ella.
    public let trackingMode: ExerciseTrackingMode

    public var name: String
    public var muscleGroup: MuscleGroup
    public var equipmentType: EquipmentType
    public var hasCustomEquipment: Bool
    public var requiresStraps: Bool
    public var hasCustomRequiresStraps: Bool
    public var targetRepsMin: Int
    public var targetRepsMax: Int
    public var isCompound: Bool
    public var primaryMuscles: [MuscleGroup]
    public var secondaryMuscles: [MuscleGroup]
    public var whyGoodExercise: String
    public var whyBadExercise: String
    public var whenRecommended: String
    public var whenNotRecommended: String
    public var notes: String

    /// Valores mostrados al abrir la ficha: la referencia de la procedencia.
    public private(set) var initialRequiresStraps: Bool
    public private(set) var initialPrimaryMuscles: [MuscleGroup]
    public private(set) var initialSecondaryMuscles: [MuscleGroup]

    /// Copia los valores actuales del ejercicio sin retenerlo ni modificarlo.
    public init(exercise: Exercise) {
        self.exerciseID = exercise.id
        self.trackingMode = exercise.trackingMode
        self.name = exercise.name
        self.muscleGroup = exercise.muscleGroup
        self.equipmentType = exercise.equipmentType
        self.hasCustomEquipment = exercise.hasCustomEquipment
        self.requiresStraps = exercise.requiresStraps
        self.hasCustomRequiresStraps = exercise.hasCustomRequiresStraps
        self.targetRepsMin = exercise.targetRepsMin
        self.targetRepsMax = exercise.targetRepsMax
        self.isCompound = exercise.isCompound
        self.primaryMuscles = exercise.primaryMuscles
        self.secondaryMuscles = exercise.secondaryMuscles
        self.whyGoodExercise = exercise.whyGoodExercise
        self.whyBadExercise = exercise.whyBadExercise
        self.whenRecommended = exercise.whenRecommended
        self.whenNotRecommended = exercise.whenNotRecommended
        self.notes = exercise.notes
        self.initialRequiresStraps = exercise.requiresStraps
        self.initialPrimaryMuscles = exercise.primaryMuscles
        self.initialSecondaryMuscles = exercise.secondaryMuscles
    }

    // MARK: Presentación

    public var targetUnitLabel: String {
        return trackingMode.unitLabel
    }

    public var targetRepsText: String {
        return "\(targetRepsMin)-\(targetRepsMax)"
    }

    /// Rango que admiten los controles según la unidad de registro.
    public var targetRepsRange: ClosedRange<Int> {
        return trackingMode == .reps ? (1...50) : (1...300)
    }

    /// El rango actual es uno de los valores por defecto del catálogo.
    ///
    /// Se calcula sobre el propio borrador: al cambiar de tipo de movimiento
    /// todavía no se han aplicado los valores nuevos, así que la comprobación
    /// tiene que mirar los valores que el usuario ve, no los del ejercicio.
    public var hasDefaultTargetReps: Bool {
        if targetRepsMin == 6 && targetRepsMax == 8 { return true }
        if targetRepsMin == 8 && targetRepsMax == 10 { return true }
        if targetRepsMin == 8 && targetRepsMax == 12 { return true }
        return false
    }

    // MARK: Edición

    /// Elegir equipamiento a mano: las migraciones del catálogo no lo tocarán.
    public mutating func selectEquipment(_ equipment: EquipmentType) {
        equipmentType = equipment
        hasCustomEquipment = true
    }

    public mutating func selectMuscleGroup(_ group: MuscleGroup) {
        muscleGroup = group
    }

    /// Precarga la inferencia del análisis conservando lo que ya se haya
    /// editado y fijando la referencia de la procedencia.
    public mutating func applyResolvedValues(_ resolved: ResolvedExerciseInfo) {
        isCompound = resolved.isCompound
        requiresStraps = resolved.requiresStraps
        primaryMuscles = resolved.primaryMuscles
        secondaryMuscles = resolved.secondaryMuscles
        whyGoodExercise = resolved.whyGoodExercise
        whyBadExercise = resolved.whyBadExercise
        whenRecommended = resolved.whenRecommended
        whenNotRecommended = resolved.whenNotRecommended
        recordBaseline()
    }

    /// Congela los valores mostrados como referencia de procedencia.
    public mutating func recordBaseline() {
        initialRequiresStraps = requiresStraps
        initialPrimaryMuscles = primaryMuscles
        initialSecondaryMuscles = secondaryMuscles
    }

    /// Si el rango actual es uno de los valores por defecto, al cambiar entre
    /// Complejo y Aislamiento se aplica el objetivo global 6-8 / 8-10.
    public mutating func applyDefaultTargetRepsIfNeeded() {
        guard trackingMode == .reps, hasDefaultTargetReps else { return }
        let range: (min: Int, max: Int) = Exercise.defaultTargetReps(for: isCompound)
        targetRepsMin = range.min
        targetRepsMax = range.max
    }

    // MARK: Validación e instantánea

    /// Motivo por el que el borrador no se puede guardar, si lo hay.
    public var validationError: String? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "El nombre del ejercicio no puede estar vacío."
        }
        if targetRepsMin < 1 || targetRepsMax < targetRepsMin {
            return "El rango de repeticiones no es válido. Revisa el mínimo y el máximo."
        }
        return nil
    }

    /// Instantánea completa que consume el servicio de guardado.
    ///
    /// Resuelve aquí, sin tocar SwiftData, las dos reglas de la ficha:
    /// - el grupo objetivo manda como primer músculo principal, salvo que el
    ///   hombro general se elija con una porción del deltoides ya marcada;
    /// - la lista secundaria se agrupa bajo la identidad general del hombro y
    ///   nunca repite un músculo principal.
    public func makeSnapshot() -> ExerciseSettingsSnapshot {
        var resolvedPrimary: [MuscleGroup] = primaryMuscles
        let keepsDeltoidPortion: Bool = muscleGroup == .shoulder
            && resolvedPrimary.contains { (muscle: MuscleGroup) -> Bool in
                return muscle.isDeltoidSubdivision
            }

        if let first: MuscleGroup = resolvedPrimary.first {
            if first != muscleGroup && !keepsDeltoidPortion {
                resolvedPrimary.removeAll { (muscle: MuscleGroup) -> Bool in
                    return muscle == muscleGroup
                }
                resolvedPrimary.insert(muscleGroup, at: 0)
            }
        } else {
            resolvedPrimary = [muscleGroup]
        }

        let normalizedSecondary: [MuscleGroup] = MuscleGroup.normalizedSecondaryList(
            secondaryMuscles,
            excluding: resolvedPrimary
        )

        return ExerciseSettingsSnapshot(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            equipmentTypeRaw: equipmentType.rawValue,
            hasCustomEquipment: hasCustomEquipment,
            requiresStraps: requiresStraps,
            hasCustomRequiresStraps: hasCustomRequiresStraps || requiresStraps != initialRequiresStraps,
            targetRepsMin: targetRepsMin,
            targetRepsMax: targetRepsMax,
            isCompound: isCompound,
            primaryMuscles: resolvedPrimary,
            secondaryMuscles: normalizedSecondary,
            initialPrimaryMuscles: initialPrimaryMuscles,
            initialSecondaryMuscles: initialSecondaryMuscles,
            whyGoodExercise: whyGoodExercise,
            whyBadExercise: whyBadExercise,
            whenRecommended: whenRecommended,
            whenNotRecommended: whenNotRecommended,
            notes: notes
        )
    }
}

/// Resultado de un guardado correcto: lo que quedó realmente persistido.
public struct ExerciseSettingsSaveResult: Equatable {
    public var primaryMuscles: [MuscleGroup]
    public var secondaryMuscles: [MuscleGroup]
    public var provenance: MuscleClassificationProvenance
}

/// Motivos por los que un guardado no se completa.
///
/// Todos dejan la base exactamente como estaba: la transacción es la única
/// fuente de verdad y no hay guardado parcial de clasificación ni de
/// procedencia.
public enum ExerciseSettingsSaveError: Error, CustomStringConvertible {
    /// El ejercicio ya no existe en la base de datos.
    case exerciseNotFound
    /// No se pudo leer la procedencia: decidir sin ella sobrescribiría una
    /// clasificación manual, así que no se escribe nada.
    case provenanceUnavailable(Error)
    /// SwiftData no pudo guardar la transacción completa.
    case persistenceFailed(Error)

    public var description: String {
        switch self {
        case .exerciseNotFound:
            return "El ejercicio ya no existe en la base de datos. No se ha guardado nada."
        case .provenanceUnavailable:
            return "No se pudo leer la personalización muscular del ejercicio. No se ha guardado nada; vuelve a intentarlo."
        case .persistenceFailed:
            return "No se pudieron guardar los cambios del ejercicio. No se ha guardado nada; vuelve a intentarlo."
        }
    }
}

// MARK: - Estado del guardado

/// Estado del guardado de la ficha.
///
/// Es un tipo de valor para que la pantalla no pueda disparar dos guardados
/// del mismo borrador: `begin()` devuelve `false` mientras hay uno en curso y
/// deja el estado intacto. La vista usa exactamente esta máquina de estados.
public struct ExerciseSettingsSaveState: Equatable {
    public enum Phase: Equatable {
        case idle
        case saving
        case failed(String)
    }

    public private(set) var phase: Phase

    public init(phase: Phase = .idle) {
        self.phase = phase
    }

    public var isSaving: Bool {
        if case .saving = phase { return true }
        return false
    }

    public var message: String? {
        if case .failed(let text) = phase { return text }
        return nil
    }

    /// Marca el inicio de un guardado. Devuelve `false` si ya había uno en
    /// curso, sin modificar el estado.
    public mutating func begin() -> Bool {
        guard !isSaving else { return false }
        phase = .saving
        return true
    }

    public mutating func succeed() {
        phase = .idle
    }

    public mutating func fail(_ message: String) {
        phase = .failed(message)
    }

    /// Descarta el aviso de error sin tocar el borrador ni el ejercicio.
    public mutating func dismissFailure() {
        guard case .failed = phase else { return }
        phase = .idle
    }
}

// MARK: - Guardado transaccional

/// Guarda la ficha del ejercicio en un contexto propio.
///
/// Reglas:
/// - Nunca se usa `rollback()` sobre el contexto compartido de SwiftUI: los
///   cambios pendientes de otras pantallas no se descartan.
/// - La clasificación muscular y su marca de procedencia se escriben en la
///   misma transacción, así que no puede quedar una lista personalizada sin su
///   procedencia (ni una procedencia que no corresponda a la lista escrita).
/// - Si algo falla, el contexto aislado se descarta y el error se propaga; la
///   interfaz conserva el borrador y puede reintentar.
public enum ExerciseSettingsSaveService {

    /// Lectura de la procedencia dentro del contexto de la transacción.
    public typealias ProvenanceReader = (ModelContext, UUID) throws -> MuscleClassificationProvenance

    /// Aplica la instantánea y guarda clasificación y procedencia de forma
    /// atómica.
    ///
    /// - Parameters:
    ///   - snapshot: valores finales de la ficha.
    ///   - exerciseID: identidad estable del ejercicio; el ejercicio se vuelve a
    ///     leer dentro del contexto de la transacción.
    ///   - container: contenedor del que se crea el contexto aislado.
    ///   - readProvenance: lectura de la procedencia. Se inyecta en las pruebas
    ///     para simular un fallo de consulta.
    ///   - save: persistencia de la transacción. Se inyecta en las pruebas para
    ///     simular un fallo de guardado.
    /// - Returns: clasificación y procedencia persistidas.
    /// - Throws: `ExerciseSettingsSaveError` si no se puede completar. En ese
    ///   caso no se ha escrito nada.
    public static func save(
        _ snapshot: ExerciseSettingsSnapshot,
        for exerciseID: UUID,
        container: ModelContainer,
        readProvenance: ProvenanceReader? = nil,
        save: (ModelContext) throws -> Void = { (context: ModelContext) in try context.save() }
    ) throws -> ExerciseSettingsSaveResult {
        // Lector real por defecto: una fila del ejercicio en el contexto de la
        // transacción. Se inyecta en las pruebas para simular un fallo.
        let reader: ProvenanceReader = readProvenance ?? { (context: ModelContext, exerciseID: UUID) throws -> MuscleClassificationProvenance in
            return try MuscleProvenanceStore.flags(for: exerciseID, in: context)
        }
        // Contexto propio y sin autoguardado: `rollback()` solo puede descartar
        // lo que escribe esta operación.
        let context: ModelContext = ModelContext(container)
        context.autosaveEnabled = false

        let descriptor: FetchDescriptor<Exercise> = FetchDescriptor<Exercise>(
            predicate: #Predicate<Exercise> { exercise in
                exercise.id == exerciseID
            }
        )

        let matches: [Exercise]
        do {
            matches = try context.fetch(descriptor)
        } catch {
            throw ExerciseSettingsSaveError.persistenceFailed(error)
        }
        guard let exercise: Exercise = matches.first else {
            throw ExerciseSettingsSaveError.exerciseNotFound
        }

        do {
            let currentProvenance: MuscleClassificationProvenance
            do {
                currentProvenance = try reader(context, exerciseID)
            } catch {
                throw ExerciseSettingsSaveError.provenanceUnavailable(error)
            }

            // La marca se decide con la referencia del catálogo y con lo que hay
            // persistido, no con el estado de la vista: la lista y su
            // procedencia salen de la misma transacción.
            let reference: ExerciseKnowledgeService.CatalogClassificationReference =
                ExerciseKnowledgeService.catalogClassificationReference(for: exercise)
            let provenance: MuscleClassificationProvenance = ExerciseKnowledgeService.provenanceAfterEdit(
                previousPrimary: snapshot.initialPrimaryMuscles,
                finalPrimary: snapshot.primaryMuscles,
                previousSecondary: snapshot.initialSecondaryMuscles,
                finalSecondary: snapshot.secondaryMuscles,
                current: currentProvenance,
                reference: reference
            )

            apply(snapshot, to: exercise)
            try MuscleProvenanceStore.setFlags(provenance, for: exerciseID, in: context)

            do {
                try save(context)
            } catch {
                throw ExerciseSettingsSaveError.persistenceFailed(error)
            }

            return ExerciseSettingsSaveResult(
                primaryMuscles: exercise.primaryMuscles,
                secondaryMuscles: exercise.secondaryMuscles,
                provenance: provenance
            )
        } catch {
            // Contexto aislado: el contexto compartido de SwiftUI y sus cambios
            // pendientes no se tocan.
            context.rollback()
            throw error
        }
    }

    /// Escribe la instantánea en el ejercicio del contexto de la transacción.
    ///
    /// Las listas solo se reescriben cuando cambian: pulsar LISTO sin tocar
    /// nada no convierte una clasificación del catálogo en personalizada.
    private static func apply(_ snapshot: ExerciseSettingsSnapshot, to exercise: Exercise) {
        exercise.name = snapshot.name
        exercise.equipmentTypeRaw = snapshot.equipmentTypeRaw
        if snapshot.hasCustomEquipment {
            exercise.hasCustomEquipment = true
        }
        if snapshot.hasCustomRequiresStraps {
            exercise.hasCustomRequiresStraps = true
        }
        exercise.requiresStraps = snapshot.requiresStraps
        exercise.targetRepsMin = snapshot.targetRepsMin
        exercise.targetRepsMax = snapshot.targetRepsMax
        exercise.isCompound = snapshot.isCompound

        // Primero la principal (sincroniza el grupo objetivo) y después la
        // secundaria, que excluye lo que ya sea principal.
        if exercise.primaryMuscles != snapshot.primaryMuscles {
            exercise.primaryMuscles = snapshot.primaryMuscles
        }
        if exercise.secondaryMuscles != snapshot.secondaryMuscles {
            exercise.secondaryMuscles = snapshot.secondaryMuscles
        }

        exercise.whyGoodExercise = snapshot.whyGoodExercise
        exercise.whyBadExercise = snapshot.whyBadExercise
        exercise.whenRecommended = snapshot.whenRecommended
        exercise.whenNotRecommended = snapshot.whenNotRecommended
        exercise.notes = snapshot.notes
    }
}
