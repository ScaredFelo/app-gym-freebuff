import Foundation
import SwiftData

@Model
public final class Exercise {
    public var id: UUID
    public var name: String
    public var muscleGroupRaw: String
    public var equipmentTypeRaw: String
    public var requiresStraps: Bool
    /// Unidad de registro del objetivo y de cada serie: repeticiones,
    /// segundos (isométricos) o minutos (cardio).
    public var trackingModeRaw: String = "reps"
    public var targetRepsMin: Int = 6
    public var targetRepsMax: Int = 8
    public var defaultRestConditionData: Data

    // MARK: - Conocimiento biomecánico (retrocompatible con datos antiguos)

    /// `true` = Complejo / Compuesto, `false` = Aislamiento.
    public var isCompound: Bool = true
    /// Músculos principales serializados para mantener la migración ligera.
    public var primaryMusclesRaw: String = ""
    /// Músculos secundarios serializados para mantener la migración ligera.
    public var secondaryMusclesRaw: String = ""
    /// Texto original del catálogo para los músculos principales. Conserva
    /// tokens sin equivalencia exacta (por ejemplo, «Serrato»).
    public var catalogPrimaryMusclesText: String = ""
    /// Texto original del catálogo para los músculos secundarios.
    public var catalogSecondaryMusclesText: String = ""
    public var whyGoodExercise: String = ""
    public var whyBadExercise: String = ""
    public var whenRecommended: String = ""
    public var whenNotRecommended: String = ""
    /// Notas libres del usuario sobre el ejercicio.
    public var notes: String = ""
    /// `true` cuando el usuario ha decidido manualmente el aviso de straps.
    public var hasCustomRequiresStraps: Bool = false
    /// `true` cuando el equipamiento lo eligió el usuario: las migraciones del
    /// catálogo no lo sobrescriben.
    public var hasCustomEquipment: Bool = false
    /// `true` cuando el descanso lo configuró el usuario.
    public var hasCustomRestCondition: Bool = false

    @Relationship(deleteRule: .cascade, inverse: \WorkoutSetLog.exercise)
    public var logs: [WorkoutSetLog] = []

    // MARK: - Regla global de repeticiones objetivo

    /// Rango objetivo de los ejercicios complejos.
    public static let compoundTargetReps: (min: Int, max: Int) = (min: 6, max: 8)
    /// Rango objetivo de los ejercicios de aislamiento.
    public static let isolationTargetReps: (min: Int, max: Int) = (min: 8, max: 10)

    public static func defaultTargetReps(for isCompound: Bool) -> (min: Int, max: Int) {
        return isCompound ? Exercise.compoundTargetReps : Exercise.isolationTargetReps
    }

    /// `true` si el rango guardado coincide con alguno de los valores por
    /// defecto (el actual o el antiguo `8-12`).
    public var hasDefaultTargetReps: Bool {
        if targetRepsMin == 6 && targetRepsMax == 8 {
            return true
        }
        if targetRepsMin == 8 && targetRepsMax == 10 {
            return true
        }
        if targetRepsMin == 8 && targetRepsMax == 12 {
            return true
        }
        return false
    }

    // MARK: - Propiedades derivadas

    @Transient
    public var muscleGroup: MuscleGroup {
        get { MuscleGroup.fromStoredRawValue(muscleGroupRaw) }
        set { muscleGroupRaw = newValue.rawValue }
    }

    @Transient
    public var equipmentType: EquipmentType {
        get { EquipmentType.fromStoredRawValue(equipmentTypeRaw) }
        set { equipmentTypeRaw = newValue.rawValue }
    }

    @Transient
    public var trackingMode: ExerciseTrackingMode {
        get { ExerciseTrackingMode.fromStoredRawValue(trackingModeRaw) }
        set { trackingModeRaw = newValue.rawValue }
    }

    /// Unidad que acompaña al rango objetivo (`REPS`, `SEG` o `MIN`).
    @Transient
    public var targetUnitLabel: String {
        return trackingMode.unitLabel
    }

    /// Rango objetivo ya formateado con su unidad, p. ej. `SEG: 30-60`.
    @Transient
    public var targetRangeLabel: String {
        return "\(targetUnitLabel): \(targetRepsText)"
    }

    /// Condición de descanso del ejercicio. La escritura es no destructiva: si
    /// la codificación falla se conserva el valor anterior y la lectura cae al
    /// descanso por defecto sin borrar el dato guardado.
    @Transient
    public var defaultRestCondition: RestCondition {
        get {
            guard !defaultRestConditionData.isEmpty else { return .timer(seconds: 90) }
            do {
                return try JSONDecoder().decode(RestCondition.self, from: defaultRestConditionData)
            } catch {
                print("[Persistence] Descanso del ejercicio ilegible: \(error)")
                return .timer(seconds: 90)
            }
        }
        set {
            do {
                defaultRestConditionData = try JSONEncoder().encode(newValue)
            } catch {
                print("[Persistence] No se pudo codificar el descanso; se conserva el anterior: \(error)")
            }
        }
    }

    @Transient
    public var targetRepsText: String {
        "\(targetRepsMin)-\(targetRepsMax)"
    }

    /// Los músculos principales mantienen sincronizado el grupo muscular
    /// objetivo (el primero de la lista) con el que se filtran y agrupan los
    /// ejercicios en toda la app.
    ///
    /// La lista se normaliza al leer y al escribir: como máximo una porción del
    /// deltoides por ejercicio, para que una serie no se cuente dos veces. Los
    /// valores antiguos (`"Deltoides anterior / lateral"`) se traducen a la
    /// estructura nueva sin cambiar el identificador del ejercicio.
    @Transient
    public var primaryMuscles: [MuscleGroup] {
        get { MuscleGroup.normalizedPrimaryList(MuscleGroup.decodeList(primaryMusclesRaw)) }
        set {
            let normalized: [MuscleGroup] = MuscleGroup.normalizedPrimaryList(newValue)
            primaryMusclesRaw = MuscleGroup.encodeList(normalized)
            if let first: MuscleGroup = normalized.first {
                muscleGroupRaw = first.rawValue
            }
        }
    }

    /// Músculos secundarios. El hombro siempre se agrupa bajo su identidad
    /// general y se descarta lo que ya sea principal.
    @Transient
    public var secondaryMuscles: [MuscleGroup] {
        get {
            return MuscleGroup.normalizedSecondaryList(
                MuscleGroup.decodeList(secondaryMusclesRaw),
                excluding: primaryMuscles
            )
        }
        set {
            secondaryMusclesRaw = MuscleGroup.encodeList(
                MuscleGroup.normalizedSecondaryList(newValue, excluding: primaryMuscles)
            )
        }
    }

    public init(
        id: UUID = UUID(),
        name: String,
        muscleGroup: MuscleGroup,
        equipmentType: EquipmentType = .olympicBar,
        requiresStraps: Bool = false,
        targetRepsMin: Int? = nil,
        targetRepsMax: Int? = nil,
        defaultRestCondition: RestCondition = .timer(seconds: 90),
        isCompound: Bool = true,
        primaryMuscles: [MuscleGroup] = [],
        secondaryMuscles: [MuscleGroup] = [],
        whyGoodExercise: String = "",
        whyBadExercise: String = "",
        whenRecommended: String = "",
        whenNotRecommended: String = "",
        notes: String = "",
        hasCustomRequiresStraps: Bool = false,
        hasCustomEquipment: Bool = false,
        hasCustomRestCondition: Bool = false,
        trackingMode: ExerciseTrackingMode = .reps,
        catalogPrimaryMusclesText: String = "",
        catalogSecondaryMusclesText: String = ""
    ) {
        self.id = id
        self.name = name
        self.muscleGroupRaw = muscleGroup.rawValue
        self.equipmentTypeRaw = equipmentType.rawValue
        self.requiresStraps = requiresStraps

        let ruleRange: (min: Int, max: Int) = Exercise.defaultTargetReps(for: isCompound)
        let requestedMin: Int = targetRepsMin ?? ruleRange.min
        let requestedMax: Int = targetRepsMax ?? ruleRange.max
        let lower: Int = max(1, min(requestedMin, requestedMax))
        self.targetRepsMin = lower
        self.targetRepsMax = max(lower, requestedMax)

        self.defaultRestConditionData = (try? JSONEncoder().encode(defaultRestCondition)) ?? Data()
        self.isCompound = isCompound

        let normalizedPrimary: [MuscleGroup] = MuscleGroup.normalizedPrimaryList(primaryMuscles)
        self.primaryMusclesRaw = MuscleGroup.encodeList(normalizedPrimary)
        self.secondaryMusclesRaw = MuscleGroup.encodeList(
            MuscleGroup.normalizedSecondaryList(secondaryMuscles, excluding: normalizedPrimary)
        )
        self.whyGoodExercise = whyGoodExercise
        self.whyBadExercise = whyBadExercise
        self.whenRecommended = whenRecommended
        self.whenNotRecommended = whenNotRecommended
        self.notes = notes
        self.hasCustomRequiresStraps = hasCustomRequiresStraps
        self.hasCustomEquipment = hasCustomEquipment
        self.hasCustomRestCondition = hasCustomRestCondition
        self.trackingModeRaw = trackingMode.rawValue
        self.catalogPrimaryMusclesText = catalogPrimaryMusclesText
        self.catalogSecondaryMusclesText = catalogSecondaryMusclesText

        if let firstMuscle: MuscleGroup = normalizedPrimary.first {
            self.muscleGroupRaw = firstMuscle.rawValue
        }
    }
}
