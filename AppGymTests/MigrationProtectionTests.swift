import XCTest
import Foundation
import SwiftData

@testable import AppGym

/// Pruebas de las migraciones reales del catálogo sobre un `ModelContainer` en
/// memoria: cálculo de procedencia, `v1`, `v2` y la secuencia de arranque.
///
/// Reglas que se comprueban (SHOULDER 01.3):
/// - ninguna migración sobrescribe una clasificación muscular elegida a mano,
///   incluida una lista vacía;
/// - una lista vacía elegida a mano sigue vacía después de v1 y v2;
/// - una codificación antigua ambigua sin procedencia demostrable conserva su
///   `raw` exactamente igual, sin normalizarlo;
/// - las migraciones usan un contexto propio: un guardado de la interfaz no
///   puede persistir una migración incompleta y `rollback()` no descarta
///   cambios ajenos;
/// - la v2 no se ejecuta si la v1 no ha quedado persistida.
final class MigrationProtectionTests: XCTestCase {

    // MARK: - Ayudas

    private struct SimulatedSaveError: Error {}

    private func makeContainer() throws -> ModelContainer {
        return try ModelContainer(
            for: Schema(versionedSchema: AppSchemaV7.self),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
    }

    /// Dominio propio de `UserDefaults` por prueba: el estado de las banderas
    /// es determinista y no depende de lo que haya ejecutado la app.
    private func makeDefaults() -> UserDefaults {
        let suiteName: String = "MigrationProtectionTests.\(UUID().uuidString)"
        guard let defaults: UserDefaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("No se pudo crear el dominio de preferencias de la prueba")
            return .standard
        }
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    /// Guarda los ejercicios desde un contexto propio, como hace el sembrado:
    /// las migraciones abren otro contexto y solo ven lo ya persistido.
    @MainActor
    private func seed(_ exercises: [Exercise], in container: ModelContainer) throws {
        let context: ModelContext = ModelContext(container)
        context.autosaveEnabled = false
        for exercise in exercises {
            context.insert(exercise)
        }
        try context.save()
    }

    /// Lee un ejercicio desde un contexto nuevo: comprueba lo que hay en el
    /// store, no lo que quedó en la memoria de un objeto concreto.
    @MainActor
    private func storedExercise(id: UUID, in container: ModelContainer) throws -> Exercise {
        let context: ModelContext = ModelContext(container)
        let exercises: [Exercise] = try context.fetch(FetchDescriptor<Exercise>())
        return try XCTUnwrap(exercises.first { (exercise: Exercise) -> Bool in
            return exercise.id == id
        })
    }

    @MainActor
    private func storedFlags(id: UUID, in container: ModelContainer) -> MuscleClassificationProvenance {
        do {
            return try MuscleProvenanceStore.flags(for: id, in: ModelContext(container))
        } catch {
            // Una lectura fallida no puede confundirse con «sin personalizar»:
            // la prueba falla en lugar de asumir `.none`.
            XCTFail("No se pudo leer la procedencia de \(id.uuidString): \(error)")
            return .none
        }
    }

    @MainActor
    private func runV1(
        on container: ModelContainer,
        defaults: UserDefaults,
        failingSave: Bool = false
    ) -> Bool {
        if failingSave {
            return ExerciseKnowledgeService.migrateExistingExercisesIfNeeded(
                container: container,
                defaults: defaults,
                save: { (_: ModelContext) in throw SimulatedSaveError() }
            )
        }
        return ExerciseKnowledgeService.migrateExistingExercisesIfNeeded(
            container: container,
            defaults: defaults
        )
    }

    @MainActor
    private func runV2(
        on container: ModelContainer,
        defaults: UserDefaults,
        failingSave: Bool = false
    ) -> Bool {
        if failingSave {
            return ExerciseKnowledgeService.migrateDeltoidSubdivisionsIfNeeded(
                container: container,
                defaults: defaults,
                save: { (_: ModelContext) in throw SimulatedSaveError() }
            )
        }
        return ExerciseKnowledgeService.migrateDeltoidSubdivisionsIfNeeded(
            container: container,
            defaults: defaults
        )
    }

    @MainActor
    private func runBackfill(
        on container: ModelContainer,
        defaults: UserDefaults,
        failingSave: Bool = false
    ) -> Bool {
        if failingSave {
            return ExerciseKnowledgeService.backfillMuscleProvenanceIfNeeded(
                container: container,
                defaults: defaults,
                save: { (_: ModelContext) in throw SimulatedSaveError() }
            )
        }
        return ExerciseKnowledgeService.backfillMuscleProvenanceIfNeeded(
            container: container,
            defaults: defaults
        )
    }

    /// Ejercicio oficial de aislamiento tal y como lo guardaba la versión
    /// anterior del catálogo: texto de procedencia correcto y codificación
    /// antigua del hombro.
    private func makeLegacyOfficialRow() -> Exercise {
        let exercise: Exercise = Exercise(
            name: "Elevaciones laterales en polea",
            muscleGroup: .shoulder,
            equipmentType: .cable,
            targetRepsMin: 8,
            targetRepsMax: 12,
            catalogPrimaryMusclesText: "Hombro lateral",
            catalogSecondaryMusclesText: "Espalda alta"
        )
        exercise.primaryMusclesRaw = "Deltoides anterior / lateral"
        exercise.secondaryMusclesRaw = "Espalda alta / Trapecio"
        return exercise
    }

    private func makePressBancaInclinado() -> Exercise {
        return Exercise(
            name: "Press banca inclinado en multipower",
            muscleGroup: .chest,
            equipmentType: .olympicBar,
            catalogPrimaryMusclesText: "Pecho",
            catalogSecondaryMusclesText: "Hombro anterior / lateral, Tríceps"
        )
    }

    // MARK: - V1 aislada

    @MainActor
    func testV1UpdatesUntouchedOfficialRowAndMigratesItsLegacyMuscles() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()

        let exercise: Exercise = makeLegacyOfficialRow()
        let identity: UUID = exercise.id
        try seed([exercise], in: container)

        XCTAssertTrue(runV1(on: container, defaults: defaults))

        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertEqual(stored.primaryMuscles, [.deltoidLateral])
        XCTAssertEqual(stored.muscleGroup, .deltoidLateral)
        XCTAssertEqual(stored.secondaryMuscles, [.upperBack])
        XCTAssertFalse(stored.isCompound)
        XCTAssertEqual(stored.targetRepsMin, 8)
        XCTAssertEqual(stored.targetRepsMax, 10)
        XCTAssertEqual(stored.id, identity)
        XCTAssertTrue(try XCTUnwrap(defaults.object(forKey: ExerciseKnowledgeService.migrationFlagKey) as? Bool))
    }

    @MainActor
    func testV1PreservesCustomPrimaryAndStillUpdatesOtherFields() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()

        let exercise: Exercise = Exercise(
            name: "Elevaciones laterales en polea",
            muscleGroup: .deltoidAnterior,
            equipmentType: .cable,
            targetRepsMin: 8,
            targetRepsMax: 12,
            catalogPrimaryMusclesText: "Hombro lateral",
            catalogSecondaryMusclesText: "Espalda alta"
        )
        // Elección hecha con la interfaz nueva: el texto no es ambiguo.
        exercise.primaryMuscles = [.deltoidAnterior]
        exercise.secondaryMuscles = [.upperBack]
        exercise.requiresStraps = true
        let identity: UUID = exercise.id
        try seed([exercise], in: container)

        XCTAssertTrue(runV1(on: container, defaults: defaults))

        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertEqual(stored.primaryMuscles, [.deltoidAnterior])
        XCTAssertEqual(stored.muscleGroup, .deltoidAnterior)
        XCTAssertEqual(stored.secondaryMuscles, [.upperBack])

        // El resto de la migración sigue haciendo su trabajo legítimo.
        XCTAssertFalse(stored.isCompound)
        XCTAssertEqual(stored.targetRepsMin, 8)
        XCTAssertEqual(stored.targetRepsMax, 10)
        XCTAssertFalse(stored.requiresStraps)
        XCTAssertFalse(stored.whyGoodExercise.isEmpty)
        XCTAssertTrue(try XCTUnwrap(defaults.object(forKey: ExerciseKnowledgeService.migrationFlagKey) as? Bool))
    }

    @MainActor
    func testV1PreservesCustomSecondary() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()

        let exercise: Exercise = makePressBancaInclinado()
        exercise.primaryMuscles = [.chest]
        // El usuario quitó el hombro de los secundarios y añadió bíceps.
        exercise.secondaryMusclesRaw = "Bíceps"
        let identity: UUID = exercise.id
        try seed([exercise], in: container)

        XCTAssertTrue(runV1(on: container, defaults: defaults))

        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertEqual(stored.primaryMuscles, [.chest])
        XCTAssertEqual(stored.secondaryMuscles, [.biceps])
    }

    @MainActor
    func testV1PreservesBothManualClassifications() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()

        let exercise: Exercise = Exercise(
            name: "Elevaciones laterales en polea",
            muscleGroup: .deltoidPosterior,
            equipmentType: .cable,
            catalogPrimaryMusclesText: "Hombro lateral",
            catalogSecondaryMusclesText: "Espalda alta"
        )
        exercise.primaryMuscles = [.deltoidPosterior]
        exercise.secondaryMusclesRaw = "Antebrazos"
        let identity: UUID = exercise.id
        try seed([exercise], in: container)

        XCTAssertTrue(runV1(on: container, defaults: defaults))

        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertEqual(stored.primaryMuscles, [.deltoidPosterior])
        XCTAssertEqual(stored.muscleGroup, .deltoidPosterior)
        XCTAssertEqual(stored.secondaryMuscles, [.forearms])
    }

    @MainActor
    func testV1NeverReclassifiesACustomExercise() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()

        let exercise: Exercise = Exercise(
            name: "Ejercicio propio 42",
            muscleGroup: .deltoidPosterior,
            equipmentType: .dumbbell,
            targetRepsMin: 12,
            targetRepsMax: 15
        )
        exercise.primaryMuscles = [.deltoidPosterior]
        exercise.secondaryMusclesRaw = "Antebrazos"
        let identity: UUID = exercise.id
        try seed([exercise], in: container)

        XCTAssertTrue(runV1(on: container, defaults: defaults))

        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertEqual(stored.primaryMuscles, [.deltoidPosterior])
        XCTAssertEqual(stored.secondaryMuscles, [.forearms])
        // V1 sí ha rellenado el conocimiento que faltaba: no se ha desactivado.
        XCTAssertFalse(stored.whyGoodExercise.isEmpty)
        XCTAssertTrue(try XCTUnwrap(defaults.object(forKey: ExerciseKnowledgeService.migrationFlagKey) as? Bool))
    }

    @MainActor
    func testV1PreservesAnAmbiguousLegacyValueWithoutCatalogMetadata() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()

        // Nombre oficial pero sin el texto original del catálogo: la
        // procedencia es ambigua y manda el dato guardado (§5.1).
        let exercise: Exercise = Exercise(
            name: "Elevaciones laterales en máquina",
            muscleGroup: .shoulder,
            equipmentType: .selectorizedMachine
        )
        exercise.primaryMusclesRaw = "Deltoides anterior / lateral"
        let identity: UUID = exercise.id
        try seed([exercise], in: container)

        XCTAssertTrue(runV1(on: container, defaults: defaults))

        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertEqual(stored.primaryMuscles, [.deltoidAnterior])
        XCTAssertEqual(stored.primaryMusclesRaw, "Deltoides anterior / lateral")
        XCTAssertEqual(stored.muscleGroup, .shoulder)
    }

    @MainActor
    func testV1CompletesAnEmptyClassificationFromInference() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()

        let exercise: Exercise = Exercise(
            name: "Ejercicio propio 42",
            muscleGroup: .chest,
            equipmentType: .dumbbell
        )
        XCTAssertTrue(exercise.primaryMuscles.isEmpty)
        let identity: UUID = exercise.id
        try seed([exercise], in: container)

        XCTAssertTrue(runV1(on: container, defaults: defaults))

        // Sin procedencia declarada (la prueba no ejecuta el backfill) una
        // lista sin clasificar se completa: es la regla 3 de la reconciliación.
        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertEqual(stored.primaryMuscles, [.chest])
        XCTAssertEqual(stored.secondaryMuscles, [.shoulder, .triceps])
        XCTAssertEqual(stored.muscleGroup, .chest)
    }

    // MARK: - Ejecución consecutiva V1 + V2

    @MainActor
    func testConsecutiveV1AndV2KeepManualClassifications() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()

        let exercise: Exercise = Exercise(
            name: "Elevaciones laterales en polea",
            muscleGroup: .deltoidPosterior,
            equipmentType: .cable,
            catalogPrimaryMusclesText: "Hombro lateral",
            catalogSecondaryMusclesText: "Espalda alta"
        )
        exercise.primaryMuscles = [.deltoidPosterior]
        exercise.secondaryMusclesRaw = "Antebrazos"
        let identity: UUID = exercise.id
        try seed([exercise], in: container)

        XCTAssertTrue(runV1(on: container, defaults: defaults))
        XCTAssertTrue(runV2(on: container, defaults: defaults))

        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertEqual(stored.primaryMuscles, [.deltoidPosterior])
        XCTAssertEqual(stored.muscleGroup, .deltoidPosterior)
        XCTAssertEqual(stored.secondaryMuscles, [.forearms])
        XCTAssertEqual(stored.id, identity)

        let verify: ModelContext = ModelContext(container)
        XCTAssertEqual(try verify.fetchCount(FetchDescriptor<Exercise>()), 1)
        XCTAssertTrue(try XCTUnwrap(defaults.object(forKey: ExerciseKnowledgeService.migrationFlagKey) as? Bool))
        XCTAssertTrue(
            try XCTUnwrap(defaults.object(forKey: ExerciseKnowledgeService.deltoidSubdivisionMigrationFlagKey) as? Bool)
        )
    }

    @MainActor
    func testConsecutiveV1AndV2ReclassifyUntouchedOfficialRowExactlyOnce() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()

        let exercise: Exercise = makeLegacyOfficialRow()
        let identity: UUID = exercise.id
        try seed([exercise], in: container)

        XCTAssertTrue(runV1(on: container, defaults: defaults))
        XCTAssertEqual(try storedExercise(id: identity, in: container).primaryMuscles, [.deltoidLateral])

        XCTAssertTrue(runV2(on: container, defaults: defaults))

        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertEqual(stored.primaryMuscles, [.deltoidLateral])
        XCTAssertEqual(stored.primaryMusclesRaw, MuscleGroup.deltoidLateral.rawValue)
        XCTAssertEqual(stored.secondaryMuscles, [.upperBack])
        XCTAssertEqual(stored.id, identity)

        let verify: ModelContext = ModelContext(container)
        XCTAssertEqual(try verify.fetchCount(FetchDescriptor<Exercise>()), 1)
    }

    // MARK: - Banderas y reejecución

    @MainActor
    func testV2RunsAloneWhenV1IsAlreadyExecuted() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()
        defaults.set(true, forKey: ExerciseKnowledgeService.migrationFlagKey)

        let exercise: Exercise = makeLegacyOfficialRow()
        let identity: UUID = exercise.id
        try seed([exercise], in: container)

        XCTAssertTrue(runV1(on: container, defaults: defaults))
        // V1 no ha ejecutado nada: el rango antiguo sigue intacto.
        XCTAssertEqual(try storedExercise(id: identity, in: container).targetRepsMax, 12)

        XCTAssertTrue(runV2(on: container, defaults: defaults))

        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertEqual(stored.primaryMuscles, [.deltoidLateral])
        XCTAssertEqual(stored.secondaryMuscles, [.upperBack])
        XCTAssertEqual(stored.targetRepsMin, 8)
        XCTAssertEqual(stored.targetRepsMax, 12)
    }

    @MainActor
    func testV1ProtectsCustomMusclesWhenV2IsAlreadyExecuted() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()
        defaults.set(true, forKey: ExerciseKnowledgeService.deltoidSubdivisionMigrationFlagKey)

        let exercise: Exercise = Exercise(
            name: "Elevaciones laterales en polea",
            muscleGroup: .deltoidAnterior,
            equipmentType: .cable,
            targetRepsMin: 8,
            targetRepsMax: 12,
            catalogPrimaryMusclesText: "Hombro lateral",
            catalogSecondaryMusclesText: "Espalda alta"
        )
        exercise.primaryMuscles = [.deltoidAnterior]
        exercise.secondaryMuscles = [.upperBack]
        let identity: UUID = exercise.id
        try seed([exercise], in: container)

        XCTAssertTrue(runV1(on: container, defaults: defaults))
        XCTAssertTrue(runV2(on: container, defaults: defaults))

        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertEqual(stored.primaryMuscles, [.deltoidAnterior])
        XCTAssertEqual(stored.secondaryMuscles, [.upperBack])
        // V1 sí se ha ejecutado (rango y tipo de movimiento actualizados)…
        XCTAssertEqual(stored.targetRepsMin, 8)
        XCTAssertEqual(stored.targetRepsMax, 10)
        XCTAssertFalse(stored.isCompound)
        XCTAssertTrue(try XCTUnwrap(defaults.object(forKey: ExerciseKnowledgeService.migrationFlagKey) as? Bool))
    }

    @MainActor
    func testBothMigrationsAlreadyExecutedChangeNothing() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()
        defaults.set(true, forKey: ExerciseKnowledgeService.migrationFlagKey)
        defaults.set(true, forKey: ExerciseKnowledgeService.deltoidSubdivisionMigrationFlagKey)

        let exercise: Exercise = makeLegacyOfficialRow()
        let identity: UUID = exercise.id
        try seed([exercise], in: container)

        XCTAssertTrue(runV1(on: container, defaults: defaults))
        XCTAssertTrue(runV2(on: container, defaults: defaults))

        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertEqual(stored.primaryMusclesRaw, "Deltoides anterior / lateral")
        XCTAssertEqual(stored.secondaryMusclesRaw, "Espalda alta / Trapecio")
        XCTAssertEqual(stored.targetRepsMin, 8)
        XCTAssertEqual(stored.targetRepsMax, 12)
    }

    @MainActor
    func testV1DoesNotSetItsFlagWhenPersistenceFails() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()

        let exercise: Exercise = Exercise(
            name: "Elevaciones laterales en polea",
            muscleGroup: .deltoidAnterior,
            equipmentType: .cable,
            catalogPrimaryMusclesText: "Hombro lateral",
            catalogSecondaryMusclesText: "Espalda alta"
        )
        exercise.primaryMuscles = [.deltoidAnterior]
        let identity: UUID = exercise.id
        try seed([exercise], in: container)

        XCTAssertFalse(runV1(on: container, defaults: defaults, failingSave: true))

        XCTAssertNil(defaults.object(forKey: ExerciseKnowledgeService.migrationFlagKey))
        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertEqual(stored.primaryMuscles, [.deltoidAnterior])
        // Nada de la pasada fallida quedó a medias en el store.
        XCTAssertEqual(stored.targetRepsMax, 12)
    }

    @MainActor
    func testV2DoesNotSetItsFlagWhenPersistenceFails() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()

        let exercise: Exercise = makeLegacyOfficialRow()
        let identity: UUID = exercise.id
        try seed([exercise], in: container)

        XCTAssertFalse(runV2(on: container, defaults: defaults, failingSave: true))

        XCTAssertNil(defaults.object(forKey: ExerciseKnowledgeService.deltoidSubdivisionMigrationFlagKey))
        XCTAssertNil(defaults.object(forKey: ExerciseKnowledgeService.migrationFlagKey))
        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertEqual(stored.primaryMusclesRaw, "Deltoides anterior / lateral")
    }

    @MainActor
    func testMigrationRetriesAfterAPersistenceFailureAndCompletes() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()

        let exercise: Exercise = makeLegacyOfficialRow()
        let identity: UUID = exercise.id
        try seed([exercise], in: container)

        XCTAssertFalse(runV1(on: container, defaults: defaults, failingSave: true))
        XCTAssertNil(defaults.object(forKey: ExerciseKnowledgeService.migrationFlagKey))

        // El reintento vuelve a pasar por la misma reconciliación: el resultado
        // es determinista y la bandera solo se marca al persistir.
        XCTAssertTrue(runV1(on: container, defaults: defaults))
        XCTAssertTrue(try XCTUnwrap(defaults.object(forKey: ExerciseKnowledgeService.migrationFlagKey) as? Bool))
        XCTAssertEqual(try storedExercise(id: identity, in: container).primaryMuscles, [.deltoidLateral])

        XCTAssertTrue(runV2(on: container, defaults: defaults))
        XCTAssertTrue(
            try XCTUnwrap(defaults.object(forKey: ExerciseKnowledgeService.deltoidSubdivisionMigrationFlagKey) as? Bool)
        )
        XCTAssertEqual(try storedExercise(id: identity, in: container).primaryMuscles, [.deltoidLateral])

        let verify: ModelContext = ModelContext(container)
        XCTAssertEqual(try verify.fetchCount(FetchDescriptor<Exercise>()), 1)
    }

    // MARK: - Aislamiento de contextos

    @MainActor
    func testFailedMigrationsKeepUnrelatedPendingChanges() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()

        let exercise: Exercise = makeLegacyOfficialRow()
        let identity: UUID = exercise.id
        try seed([exercise], in: container)

        // Cambio del usuario pendiente de guardar en el contexto de la
        // interfaz: no pertenece a la migración.
        let uiContext: ModelContext = ModelContext(container)
        let pendingExercises: [Exercise] = try uiContext.fetch(FetchDescriptor<Exercise>())
        let pending: Exercise = try XCTUnwrap(pendingExercises.first { (candidate: Exercise) -> Bool in
            return candidate.id == identity
        })
        pending.notes = "borrador sin guardar"

        XCTAssertFalse(runV1(on: container, defaults: defaults, failingSave: true))
        XCTAssertEqual(pending.notes, "borrador sin guardar")
        XCTAssertNil(defaults.object(forKey: ExerciseKnowledgeService.migrationFlagKey))

        XCTAssertFalse(runV2(on: container, defaults: defaults, failingSave: true))
        XCTAssertEqual(pending.notes, "borrador sin guardar")
        XCTAssertNil(defaults.object(forKey: ExerciseKnowledgeService.deltoidSubdivisionMigrationFlagKey))

        // Un guardado posterior de la interfaz persiste solo su cambio: la
        // migración fallida no puede colarse en él.
        try uiContext.save()

        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertEqual(stored.notes, "borrador sin guardar")
        XCTAssertEqual(stored.primaryMusclesRaw, "Deltoides anterior / lateral")
        XCTAssertEqual(stored.secondaryMusclesRaw, "Espalda alta / Trapecio")
        XCTAssertEqual(stored.targetRepsMax, 12)
    }

    // MARK: - Identidad e historial

    @MainActor
    func testMigrationsPreserveIdentifiersAndWorkoutHistory() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()

        let exercise: Exercise = makeLegacyOfficialRow()

        let routineID: UUID = try XCTUnwrap(UUID(uuidString: "6F0E1A10-0001-4000-8000-000000000001"))
        let routine: Routine = Routine(id: routineID, name: "PUSH")

        let link: RoutineExercise = RoutineExercise(
            exercise: exercise,
            defaultSets: 4,
            targetRepsMin: 6,
            targetRepsMax: 8,
            sortOrder: 0,
            defaultWeight: 100.0,
            notes: "nota personal"
        )
        routine.exercises = [link]

        let workout: WorkoutSession = WorkoutSession(
            startDate: Date(timeIntervalSince1970: 1_700_000_000),
            endDate: Date(timeIntervalSince1970: 1_700_003_600),
            routineName: "PUSH"
        )
        let log: WorkoutSetLog = WorkoutSetLog(
            date: Date(timeIntervalSince1970: 1_700_001_000),
            weight: 12.5,
            reps: 10,
            isCompleted: true,
            setNumber: 1,
            exercise: exercise,
            session: workout
        )
        workout.setsCompleted = [log]

        let exerciseID: UUID = exercise.id
        let linkID: UUID = link.id
        let workoutID: UUID = workout.id
        let logID: UUID = log.id

        // Todo en un mismo contexto: SwiftData no admite relaciones entre
        // objetos de contextos distintos.
        let seedContext: ModelContext = ModelContext(container)
        seedContext.autosaveEnabled = false
        seedContext.insert(exercise)
        seedContext.insert(routine)
        seedContext.insert(link)
        seedContext.insert(workout)
        seedContext.insert(log)
        try seedContext.save()

        XCTAssertTrue(runV1(on: container, defaults: defaults))
        XCTAssertTrue(runV2(on: container, defaults: defaults))

        let verify: ModelContext = ModelContext(container)
        let stored: Exercise = try XCTUnwrap(try verify.fetch(FetchDescriptor<Exercise>()).first)
        XCTAssertEqual(stored.id, exerciseID)

        let storedLink: RoutineExercise = try XCTUnwrap(try verify.fetch(FetchDescriptor<RoutineExercise>()).first)
        XCTAssertEqual(storedLink.id, linkID)
        XCTAssertEqual(storedLink.exercise?.id, exerciseID)
        XCTAssertEqual(storedLink.defaultSets, 4)
        XCTAssertEqual(storedLink.defaultWeight, 100.0, accuracy: 0.0001)
        XCTAssertEqual(storedLink.notes, "nota personal")

        let storedRoutine: Routine = try XCTUnwrap(try verify.fetch(FetchDescriptor<Routine>()).first)
        XCTAssertEqual(storedRoutine.id, routineID)
        XCTAssertEqual(storedRoutine.exercises.map { $0.id }, [linkID])

        let storedWorkout: WorkoutSession = try XCTUnwrap(try verify.fetch(FetchDescriptor<WorkoutSession>()).first)
        XCTAssertEqual(storedWorkout.id, workoutID)
        XCTAssertEqual(storedWorkout.setsCompleted.map { $0.id }, [logID])

        let storedLog: WorkoutSetLog = try XCTUnwrap(try verify.fetch(FetchDescriptor<WorkoutSetLog>()).first)
        XCTAssertEqual(storedLog.id, logID)
        XCTAssertEqual(storedLog.exercise?.id, exerciseID)
        XCTAssertEqual(storedLog.weight, 12.5, accuracy: 0.0001)
        XCTAssertEqual(storedLog.reps, 10)
        XCTAssertTrue(storedLog.isCompleted)

        XCTAssertEqual(try verify.fetchCount(FetchDescriptor<Exercise>()), 1)
        XCTAssertEqual(try verify.fetchCount(FetchDescriptor<RoutineExercise>()), 1)
        XCTAssertEqual(try verify.fetchCount(FetchDescriptor<WorkoutSession>()), 1)
        XCTAssertEqual(try verify.fetchCount(FetchDescriptor<WorkoutSetLog>()), 1)
    }

    // MARK: - Backfill de procedencia

    @MainActor
    func testBackfillMarksCustomEmptySecondaryAgainstNonEmptyCatalog() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()

        let exercise: Exercise = makePressBancaInclinado()
        exercise.primaryMuscles = [.chest]
        // El usuario eliminó todos los secundarios con la versión anterior.
        exercise.secondaryMusclesRaw = ""
        let identity: UUID = exercise.id
        try seed([exercise], in: container)

        XCTAssertTrue(runBackfill(on: container, defaults: defaults))

        let flags: MuscleClassificationProvenance = storedFlags(id: identity, in: container)
        XCTAssertFalse(flags.hasCustomPrimary)
        XCTAssertTrue(flags.hasCustomSecondary)
        XCTAssertTrue(try XCTUnwrap(defaults.object(forKey: ExerciseKnowledgeService.muscleProvenanceFlagKey) as? Bool))
    }

    @MainActor
    func testBackfillLeavesCatalogMatchingListsUncustomized() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()

        // Fila oficial sin modificar: sus dos listas son las del catálogo.
        let exercise: Exercise = makePressBancaInclinado()
        exercise.primaryMuscles = [.chest]
        exercise.secondaryMuscles = [.shoulder, .triceps]
        let identity: UUID = exercise.id
        try seed([exercise], in: container)

        XCTAssertTrue(runBackfill(on: container, defaults: defaults))

        XCTAssertEqual(storedFlags(id: identity, in: container), .none)
        // Sin personalización no se escribe ninguna fila de procedencia.
        let verify: ModelContext = ModelContext(container)
        XCTAssertEqual(try verify.fetchCount(FetchDescriptor<ExerciseMuscleProvenance>()), 0)
    }

    @MainActor
    func testBackfillProtectsAnEmptyListWithoutCatalogMetadata() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()

        // Ejercicio propio, sin texto de catálogo y con los secundarios
        // borrados: no se puede demostrar que estuviera sin clasificar.
        let exercise: Exercise = Exercise(
            name: "Ejercicio propio 42",
            muscleGroup: .chest,
            equipmentType: .dumbbell
        )
        exercise.primaryMuscles = [.chest]
        exercise.secondaryMusclesRaw = ""
        let identity: UUID = exercise.id
        try seed([exercise], in: container)

        XCTAssertTrue(runBackfill(on: container, defaults: defaults))

        let flags: MuscleClassificationProvenance = storedFlags(id: identity, in: container)
        XCTAssertFalse(flags.hasCustomPrimary)
        XCTAssertTrue(flags.hasCustomSecondary)
    }

    @MainActor
    func testBackfillKeepsNonEmptyListsWithoutCatalogMetadataUnflagged() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()

        // Un ejercicio sin texto de catálogo no se marca por sus músculos no
        // vacíos: la política de reconciliación ya impide reescribirlos y
        // marcarlo congelaría la inferencia de todo el catálogo sembrado.
        let exercise: Exercise = Exercise(
            name: "Ejercicio propio 42",
            muscleGroup: .chest,
            equipmentType: .dumbbell
        )
        exercise.primaryMuscles = [.chest]
        exercise.secondaryMuscles = [.shoulder]
        let identity: UUID = exercise.id
        try seed([exercise], in: container)

        XCTAssertTrue(runBackfill(on: container, defaults: defaults))

        XCTAssertEqual(storedFlags(id: identity, in: container), .none)
    }

    // MARK: - Listas vacías personalizadas

    @MainActor
    func testCustomEmptySecondarySurvivesV1AndV2() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()

        let exercise: Exercise = makePressBancaInclinado()
        exercise.primaryMuscles = [.chest]
        exercise.secondaryMusclesRaw = ""
        let identity: UUID = exercise.id
        try seed([exercise], in: container)

        XCTAssertTrue(runBackfill(on: container, defaults: defaults))
        XCTAssertTrue(runV1(on: container, defaults: defaults))
        XCTAssertTrue(runV2(on: container, defaults: defaults))

        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertTrue(stored.secondaryMuscles.isEmpty)
        XCTAssertEqual(stored.secondaryMusclesRaw, "")
        XCTAssertEqual(stored.primaryMuscles, [.chest])
    }

    @MainActor
    func testCustomEmptyPrimaryIsNeverRefilled() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()

        let exercise: Exercise = makePressBancaInclinado()
        exercise.primaryMusclesRaw = ""
        exercise.secondaryMuscles = [.shoulder, .triceps]
        let identity: UUID = exercise.id
        try seed([exercise], in: container)

        XCTAssertTrue(runBackfill(on: container, defaults: defaults))
        XCTAssertTrue(runV1(on: container, defaults: defaults))
        XCTAssertTrue(runV2(on: container, defaults: defaults))

        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertTrue(stored.primaryMuscles.isEmpty)
        XCTAssertEqual(stored.primaryMusclesRaw, "")
        XCTAssertEqual(stored.secondaryMuscles, [.shoulder, .triceps])

        let flags: MuscleClassificationProvenance = storedFlags(id: identity, in: container)
        XCTAssertTrue(flags.hasCustomPrimary)
        XCTAssertFalse(flags.hasCustomSecondary)
    }

    @MainActor
    func testFullSequenceProtectsACustomEmptySecondary() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()

        let exercise: Exercise = makePressBancaInclinado()
        exercise.primaryMuscles = [.chest]
        exercise.secondaryMusclesRaw = ""
        let identity: UUID = exercise.id
        try seed([exercise], in: container)

        ExerciseKnowledgeService.runCatalogMigrationsIfNeeded(container: container, defaults: defaults)

        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertTrue(stored.secondaryMuscles.isEmpty)
        XCTAssertEqual(stored.secondaryMusclesRaw, "")
        XCTAssertTrue(try XCTUnwrap(defaults.object(forKey: ExerciseKnowledgeService.muscleProvenanceFlagKey) as? Bool))
        XCTAssertTrue(try XCTUnwrap(defaults.object(forKey: ExerciseKnowledgeService.migrationFlagKey) as? Bool))
        XCTAssertTrue(
            try XCTUnwrap(defaults.object(forKey: ExerciseKnowledgeService.deltoidSubdivisionMigrationFlagKey) as? Bool)
        )
    }

    // MARK: - Decisión de la interfaz

    @MainActor
    func testReadyWithoutChangesKeepsProvenance() {
        let exercise: Exercise = makePressBancaInclinado()
        let reference: ExerciseKnowledgeService.CatalogClassificationReference =
            ExerciseKnowledgeService.catalogClassificationReference(for: exercise)

        let flags: MuscleClassificationProvenance = ExerciseKnowledgeService.provenanceAfterEdit(
            previousPrimary: exercise.primaryMuscles,
            finalPrimary: exercise.primaryMuscles,
            previousSecondary: exercise.secondaryMuscles,
            finalSecondary: exercise.secondaryMuscles,
            current: .none,
            reference: reference
        )

        XCTAssertEqual(flags, .none)
    }

    @MainActor
    func testChangingOnlyThePrimaryListMarksOnlyPrimary() {
        let exercise: Exercise = makePressBancaInclinado()
        let reference: ExerciseKnowledgeService.CatalogClassificationReference =
            ExerciseKnowledgeService.catalogClassificationReference(for: exercise)

        let flags: MuscleClassificationProvenance = ExerciseKnowledgeService.provenanceAfterEdit(
            previousPrimary: exercise.primaryMuscles,
            finalPrimary: [.chest, .triceps],
            previousSecondary: exercise.secondaryMuscles,
            finalSecondary: exercise.secondaryMuscles,
            current: .none,
            reference: reference
        )

        XCTAssertTrue(flags.hasCustomPrimary)
        XCTAssertFalse(flags.hasCustomSecondary)
    }

    @MainActor
    func testEmptyingTheSecondaryListMarksItAsCustomized() {
        let exercise: Exercise = makePressBancaInclinado()
        exercise.secondaryMuscles = [.shoulder, .triceps]
        let reference: ExerciseKnowledgeService.CatalogClassificationReference =
            ExerciseKnowledgeService.catalogClassificationReference(for: exercise)

        let flags: MuscleClassificationProvenance = ExerciseKnowledgeService.provenanceAfterEdit(
            previousPrimary: exercise.primaryMuscles,
            finalPrimary: exercise.primaryMuscles,
            previousSecondary: exercise.secondaryMuscles,
            finalSecondary: [],
            current: .none,
            reference: reference
        )

        XCTAssertFalse(flags.hasCustomPrimary)
        XCTAssertTrue(flags.hasCustomSecondary)
    }

    @MainActor
    func testRestoringCatalogValuesClearsProvenance() {
        let exercise: Exercise = makePressBancaInclinado()
        let reference: ExerciseKnowledgeService.CatalogClassificationReference =
            ExerciseKnowledgeService.catalogClassificationReference(for: exercise)
        let catalogSecondary: [MuscleGroup] = reference.secondary ?? []

        // El usuario vuelve a elegir exactamente la clasificación del catálogo.
        let flags: MuscleClassificationProvenance = ExerciseKnowledgeService.provenanceAfterEdit(
            previousPrimary: [.chest, .triceps],
            finalPrimary: reference.primary ?? [.chest],
            previousSecondary: [],
            finalSecondary: catalogSecondary,
            current: MuscleClassificationProvenance(hasCustomPrimary: true, hasCustomSecondary: true),
            reference: reference
        )

        XCTAssertFalse(flags.hasCustomPrimary)
        XCTAssertFalse(flags.hasCustomSecondary)
        XCTAssertEqual(flags, .none)
    }

    @MainActor
    func testProvenanceStoreKeepsListsIndependent() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = makePressBancaInclinado()
        let identity: UUID = exercise.id
        try seed([exercise], in: container)

        let context: ModelContext = ModelContext(container)
        try MuscleProvenanceStore.setFlags(
            MuscleClassificationProvenance(hasCustomPrimary: true),
            for: identity,
            in: context
        )
        try context.save()

        var flags: MuscleClassificationProvenance = storedFlags(id: identity, in: container)
        XCTAssertTrue(flags.hasCustomPrimary)
        XCTAssertFalse(flags.hasCustomSecondary)

        let secondContext: ModelContext = ModelContext(container)
        try MuscleProvenanceStore.setFlags(
            MuscleClassificationProvenance(hasCustomSecondary: true),
            for: identity,
            in: secondContext
        )
        try secondContext.save()

        flags = storedFlags(id: identity, in: container)
        XCTAssertFalse(flags.hasCustomPrimary)
        XCTAssertTrue(flags.hasCustomSecondary)

        // Volver al catálogo elimina la fila: no queda basura.
        let resetContext: ModelContext = ModelContext(container)
        try MuscleProvenanceStore.setFlags(.none, for: identity, in: resetContext)
        try resetContext.save()

        XCTAssertEqual(storedFlags(id: identity, in: container), .none)
        let verify: ModelContext = ModelContext(container)
        XCTAssertEqual(try verify.fetchCount(FetchDescriptor<ExerciseMuscleProvenance>()), 0)
        // El ejercicio y su clasificación no se tocan al cambiar la marca.
        XCTAssertEqual(try storedExercise(id: identity, in: container).primaryMuscles, [.chest])
    }

    // MARK: - Secuencia de arranque

    @MainActor
    func testV2DoesNotRunWhenV1Fails() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()

        let exercise: Exercise = makeLegacyOfficialRow()
        let identity: UUID = exercise.id
        try seed([exercise], in: container)

        var saveCalls: Int = 0
        ExerciseKnowledgeService.runCatalogMigrationsIfNeeded(container: container, defaults: defaults) { (_: ModelContext) in
            saveCalls += 1
            // 1 = backfill de procedencia, 2 = v1.
            if saveCalls == 2 {
                throw SimulatedSaveError()
            }
        }

        // La v2 no llega a intentarse.
        XCTAssertEqual(saveCalls, 2)
        XCTAssertTrue(try XCTUnwrap(defaults.object(forKey: ExerciseKnowledgeService.muscleProvenanceFlagKey) as? Bool))
        XCTAssertNil(defaults.object(forKey: ExerciseKnowledgeService.migrationFlagKey))
        XCTAssertNil(defaults.object(forKey: ExerciseKnowledgeService.deltoidSubdivisionMigrationFlagKey))

        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertEqual(stored.targetRepsMax, 12)
        XCTAssertEqual(stored.primaryMusclesRaw, "Deltoides anterior / lateral")

        // El reintento recorre la cadena entera y termina las dos migraciones.
        ExerciseKnowledgeService.runCatalogMigrationsIfNeeded(container: container, defaults: defaults)
        XCTAssertTrue(try XCTUnwrap(defaults.object(forKey: ExerciseKnowledgeService.migrationFlagKey) as? Bool))
        XCTAssertTrue(
            try XCTUnwrap(defaults.object(forKey: ExerciseKnowledgeService.deltoidSubdivisionMigrationFlagKey) as? Bool)
        )
        XCTAssertEqual(try storedExercise(id: identity, in: container).primaryMuscles, [.deltoidLateral])
    }

    @MainActor
    func testSequenceCompletesAllMigrationsWhenSavesSucceed() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()

        let exercise: Exercise = makeLegacyOfficialRow()
        let identity: UUID = exercise.id
        try seed([exercise], in: container)

        ExerciseKnowledgeService.runCatalogMigrationsIfNeeded(container: container, defaults: defaults)

        XCTAssertTrue(try XCTUnwrap(defaults.object(forKey: ExerciseKnowledgeService.muscleProvenanceFlagKey) as? Bool))
        XCTAssertTrue(try XCTUnwrap(defaults.object(forKey: ExerciseKnowledgeService.migrationFlagKey) as? Bool))
        XCTAssertTrue(
            try XCTUnwrap(defaults.object(forKey: ExerciseKnowledgeService.deltoidSubdivisionMigrationFlagKey) as? Bool)
        )
        XCTAssertEqual(try storedExercise(id: identity, in: container).primaryMuscles, [.deltoidLateral])

        // Idempotente: con todas las banderas puestas no se guarda nada más.
        var saveCalls: Int = 0
        ExerciseKnowledgeService.runCatalogMigrationsIfNeeded(container: container, defaults: defaults) { (_: ModelContext) in
            saveCalls += 1
        }
        XCTAssertEqual(saveCalls, 0)
    }

    // MARK: - Valores raw ambiguos

    @MainActor
    func testAmbiguousLegacyValuesSurviveV1AndV2Unchanged() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()

        // Sin texto de catálogo no hay evidencia de qué porción eligió el
        // usuario: los dos `raw` deben quedar exactamente igual.
        let exercise: Exercise = Exercise(
            name: "Elevaciones laterales en máquina",
            muscleGroup: .shoulder,
            equipmentType: .selectorizedMachine
        )
        exercise.primaryMusclesRaw = "Deltoides anterior / lateral"
        exercise.secondaryMusclesRaw = "Deltoides anterior / lateral"
        let identity: UUID = exercise.id
        try seed([exercise], in: container)

        XCTAssertTrue(runBackfill(on: container, defaults: defaults))
        XCTAssertTrue(runV1(on: container, defaults: defaults))
        XCTAssertTrue(runV2(on: container, defaults: defaults))

        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertEqual(stored.primaryMusclesRaw, "Deltoides anterior / lateral")
        XCTAssertEqual(stored.secondaryMusclesRaw, "Deltoides anterior / lateral")
        // La lectura sigue siendo compatible aunque el `raw` no se toque.
        XCTAssertEqual(stored.primaryMuscles, [.deltoidAnterior])
        XCTAssertEqual(stored.muscleGroup, .shoulder)
    }

    @MainActor
    func testV2KeepsAnAmbiguousLegacyValueWhoseSignatureDoesNotMatch() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()

        // Texto de catálogo de la porción posterior: la firma histórica del
        // valor guardado no coincide, así que no se puede demostrar la
        // conversión y el `raw` se conserva.
        let exercise: Exercise = Exercise(
            name: "Face pull",
            muscleGroup: .shoulder,
            equipmentType: .cable,
            catalogPrimaryMusclesText: "Hombro posterior",
            catalogSecondaryMusclesText: "Espalda alta"
        )
        exercise.primaryMusclesRaw = "Deltoides anterior / lateral"
        let identity: UUID = exercise.id
        try seed([exercise], in: container)

        XCTAssertTrue(runV2(on: container, defaults: defaults))

        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertEqual(stored.primaryMusclesRaw, "Deltoides anterior / lateral")
        XCTAssertEqual(stored.primaryMuscles, [.deltoidAnterior])
    }

    // MARK: - Esquema y copias de seguridad

    @MainActor
    func testSchemaV7AddsOnlyTheProvenanceEntity() {
        XCTAssertEqual(AppSchemaV6.models.count, 7)
        XCTAssertEqual(AppSchemaV7.models.count, 8)
        XCTAssertTrue(AppSchemaV7.models.contains { (model: any PersistentModel.Type) -> Bool in
            return String(describing: model) == String(describing: ExerciseMuscleProvenance.self)
        })
        XCTAssertEqual(AppSchemaV7.versionIdentifier, Schema.Version(7, 0, 0))
        // El plan crece con cada versión que cambia la forma del esquema: una
        // etapa y un esquema por paso real (V1, V5, V6, V7, V8 y V9).
        XCTAssertEqual(AppMigrationPlan.schemas.count, 6)
        XCTAssertEqual(AppMigrationPlan.stages.count, 5)
    }

    func testOldBackupWithoutProvenanceStillDecodes() throws {
        let snapshot: ExerciseBackupDTO = ExerciseBackupDTO(
            name: "Press banca",
            muscleGroupRaw: "Pecho",
            equipmentTypeRaw: "Barra olímpica",
            requiresStraps: false,
            targetRepsMin: 6,
            targetRepsMax: 8,
            hasCustomPrimaryMuscles: true,
            hasCustomSecondaryMuscles: true
        )

        let encoded: Data = try JSONEncoder().encode(snapshot)
        var object: [String: Any] = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        object.removeValue(forKey: "hasCustomPrimaryMuscles")
        object.removeValue(forKey: "hasCustomSecondaryMuscles")

        let legacyData: Data = try JSONSerialization.data(withJSONObject: object)
        let decoded: ExerciseBackupDTO = try JSONDecoder().decode(ExerciseBackupDTO.self, from: legacyData)

        XCTAssertNil(decoded.hasCustomPrimaryMuscles)
        XCTAssertNil(decoded.hasCustomSecondaryMuscles)
        XCTAssertEqual(decoded.name, "Press banca")
    }
}
