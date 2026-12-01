import XCTest
import Foundation
import SwiftData

@testable import AppGym

/// Regresiones de SHOULDER 01.4.1.
///
/// Cubre las cuatro garantías de la fase:
/// - la fusión de duplicados conserva la clasificación personalizada de cada
///   lista (incluidas las listas vacías) y un conflicto entre dos
///   personalizaciones distintas no se resuelve en silencio;
/// - el guardado de la ficha del ejercicio es transaccional en un contexto
///   aislado y no descarta cambios pendientes de otras pantallas;
/// - el volumen semanal exige procedencia explícita;
/// - las lecturas de procedencia distinguen «sin filas» de «no se pudo leer».
///
/// Validación estática: este archivo se ha revisado, pero en el entorno de
/// trabajo (Windows sin Xcode) no se ha compilado ni ejecutado.
@MainActor
final class ExerciseDuplicateProvenanceTests: XCTestCase {

    // MARK: - Simulaciones de fallo

    private struct SimulatedReadError: Error {}
    private struct SimulatedSaveError: Error {}

    // MARK: - Andamiaje

    private func makeContainer() throws -> ModelContainer {
        let schema: Schema = Schema(versionedSchema: AppSchemaV7.self)
        let configuration: ModelConfiguration = ModelConfiguration(isStoredInMemoryOnly: true)
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    private func makeContext(_ container: ModelContainer) -> ModelContext {
        let context: ModelContext = ModelContext(container)
        context.autosaveEnabled = false
        return context
    }

    private func makeDefaults() -> UserDefaults {
        let suiteName: String = "ExerciseDuplicateProvenanceTests.\(UUID().uuidString)"
        let defaults: UserDefaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url: URL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExerciseDuplicateProvenance-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func allExercises(in container: ModelContainer) throws -> [Exercise] {
        let context: ModelContext = makeContext(container)
        let descriptor: FetchDescriptor<Exercise> = FetchDescriptor<Exercise>()
        return try context.fetch(descriptor)
    }

    private func exercise(id: UUID, in container: ModelContainer) throws -> Exercise? {
        return try allExercises(in: container).first { (candidate: Exercise) -> Bool in
            return candidate.id == id
        }
    }

    private func exists(_ id: UUID, in container: ModelContainer) throws -> Bool {
        return try exercise(id: id, in: container) != nil
    }

    private func storedFlags(for id: UUID, in container: ModelContainer) throws -> MuscleClassificationProvenance {
        return try MuscleProvenanceStore.flags(for: id, in: makeContext(container))
    }

    private func seed(
        _ exercises: [Exercise],
        provenance: [UUID: MuscleClassificationProvenance] = [:],
        in container: ModelContainer
    ) throws {
        let context: ModelContext = makeContext(container)
        for exercise in exercises {
            context.insert(exercise)
        }
        for (exerciseID, flags) in provenance {
            try MuscleProvenanceStore.setFlags(flags, for: exerciseID, in: context)
        }
        try context.save()
    }

    /// Dos nombres que el catálogo reconoce como el mismo movimiento: «Press
    /// banca» manda sobre «Bench press» cuando no hay historial que desempate.
    private func pressBanca(primary: [MuscleGroup], secondary: [MuscleGroup]) -> Exercise {
        return Exercise(
            name: "Press banca",
            muscleGroup: primary.first ?? .chest,
            primaryMuscles: primary,
            secondaryMuscles: secondary,
            catalogPrimaryMusclesText: "Pecho",
            catalogSecondaryMusclesText: "Hombro anterior / lateral, Tríceps"
        )
    }

    private func benchPress(primary: [MuscleGroup], secondary: [MuscleGroup]) -> Exercise {
        return Exercise(
            name: "Bench press",
            muscleGroup: primary.first ?? .chest,
            primaryMuscles: primary,
            secondaryMuscles: secondary,
            catalogPrimaryMusclesText: "Pecho",
            catalogSecondaryMusclesText: "Hombro anterior / lateral, Tríceps"
        )
    }

    private func merge(
        container: ModelContainer,
        defaults: UserDefaults,
        directory: URL
    ) -> ExerciseDuplicateService.DuplicateMergeReport {
        return ExerciseDuplicateService.mergeIfNeeded(
            container: container,
            defaults: defaults,
            backupDirectory: directory
        )
    }

    // MARK: - A. Fusión y procedencia

    func testA1KeeperCustomizationWinsOverDuplicate() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let keeper: Exercise = pressBanca(primary: [.chest], secondary: [.triceps])
        let duplicate: Exercise = benchPress(primary: [.chest], secondary: [.shoulder, .triceps])
        let keeperID: UUID = keeper.id
        let duplicateID: UUID = duplicate.id
        try seed(
            [keeper, duplicate],
            provenance: [keeperID: MuscleClassificationProvenance(hasCustomSecondary: true)],
            in: container
        )

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )

        XCTAssertEqual(report.mergedGroups, 1)
        XCTAssertTrue(report.conflicts.isEmpty)
        XCTAssertNil(report.failure)
        XCTAssertEqual(try allExercises(in: container).count, 1)
        XCTAssertFalse(try exists(duplicateID, in: container))

        let stored: Exercise = try XCTUnwrap(exercise(id: keeperID, in: container))
        XCTAssertEqual(stored.primaryMuscles, [.chest])
        XCTAssertEqual(stored.secondaryMuscles, [.triceps])
        let flags: MuscleClassificationProvenance = try storedFlags(for: keeperID, in: container)
        XCTAssertTrue(flags.hasCustomSecondary)
        XCTAssertFalse(flags.hasCustomPrimary)
    }

    func testA2DuplicateCustomPrimaryTransfersToKeeper() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let keeper: Exercise = pressBanca(primary: [.chest], secondary: [.shoulder, .triceps])
        let duplicate: Exercise = benchPress(primary: [.upperBack], secondary: [.shoulder, .triceps])
        let keeperID: UUID = keeper.id
        let duplicateID: UUID = duplicate.id
        try seed(
            [keeper, duplicate],
            provenance: [duplicateID: MuscleClassificationProvenance(hasCustomPrimary: true)],
            in: container
        )

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )

        XCTAssertEqual(report.mergedGroups, 1)
        XCTAssertTrue(report.conflicts.isEmpty)
        XCTAssertNil(report.failure)

        let stored: Exercise = try XCTUnwrap(exercise(id: keeperID, in: container))
        XCTAssertEqual(stored.primaryMuscles, [.upperBack])
        XCTAssertEqual(stored.muscleGroup, .upperBack)
        // La secundaria no se marca solo porque la primaria esté personalizada.
        XCTAssertEqual(stored.secondaryMuscles, [.shoulder, .triceps])
        let flags: MuscleClassificationProvenance = try storedFlags(for: keeperID, in: container)
        XCTAssertTrue(flags.hasCustomPrimary)
        XCTAssertFalse(flags.hasCustomSecondary)
    }

    func testA3DuplicateCustomEmptySecondaryIsNotRefilled() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let keeper: Exercise = pressBanca(primary: [.chest], secondary: [.shoulder, .triceps])
        let duplicate: Exercise = benchPress(primary: [.chest], secondary: [])
        let keeperID: UUID = keeper.id
        let duplicateID: UUID = duplicate.id
        try seed(
            [keeper, duplicate],
            provenance: [duplicateID: MuscleClassificationProvenance(hasCustomSecondary: true)],
            in: container
        )

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )

        XCTAssertEqual(report.mergedGroups, 1)
        XCTAssertTrue(report.conflicts.isEmpty)

        let stored: Exercise = try XCTUnwrap(exercise(id: keeperID, in: container))
        // La lista vacía personalizada se transfiere tal cual: no se rellena
        // con los secundarios del ejercicio conservado.
        XCTAssertEqual(stored.secondaryMuscles, [])
        XCTAssertEqual(stored.primaryMuscles, [.chest])
        let flags: MuscleClassificationProvenance = try storedFlags(for: keeperID, in: container)
        XCTAssertTrue(flags.hasCustomSecondary)
        XCTAssertFalse(flags.hasCustomPrimary)
    }

    func testA4DuplicateCustomEmptyPrimaryIsNotRefilled() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let keeper: Exercise = pressBanca(primary: [.chest], secondary: [.triceps])
        let duplicate: Exercise = benchPress(primary: [], secondary: [.triceps])
        let keeperID: UUID = keeper.id
        let duplicateID: UUID = duplicate.id
        try seed(
            [keeper, duplicate],
            provenance: [duplicateID: MuscleClassificationProvenance(hasCustomPrimary: true)],
            in: container
        )

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )

        XCTAssertEqual(report.mergedGroups, 1)
        XCTAssertTrue(report.conflicts.isEmpty)

        let stored: Exercise = try XCTUnwrap(exercise(id: keeperID, in: container))
        XCTAssertEqual(stored.primaryMuscles, [])
        // El grupo objetivo no se pierde aunque la lista primaria esté vacía.
        XCTAssertEqual(stored.muscleGroup, .chest)
        let flags: MuscleClassificationProvenance = try storedFlags(for: keeperID, in: container)
        XCTAssertTrue(flags.hasCustomPrimary)
    }

    func testA5BothCustomizedWithSameClassificationMerges() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let keeper: Exercise = pressBanca(primary: [.chest], secondary: [.triceps])
        let duplicate: Exercise = benchPress(primary: [.chest], secondary: [.triceps])
        let keeperID: UUID = keeper.id
        let duplicateID: UUID = duplicate.id
        let bothCustom: MuscleClassificationProvenance = MuscleClassificationProvenance(
            hasCustomPrimary: true,
            hasCustomSecondary: true
        )
        try seed(
            [keeper, duplicate],
            provenance: [keeperID: bothCustom, duplicateID: bothCustom],
            in: container
        )

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )

        XCTAssertEqual(report.mergedGroups, 1)
        XCTAssertTrue(report.conflicts.isEmpty)
        XCTAssertNil(report.failure)
        XCTAssertFalse(try exists(duplicateID, in: container))

        let stored: Exercise = try XCTUnwrap(exercise(id: keeperID, in: container))
        XCTAssertEqual(stored.primaryMuscles, [.chest])
        XCTAssertEqual(stored.secondaryMuscles, [.triceps])
        let flags: MuscleClassificationProvenance = try storedFlags(for: keeperID, in: container)
        XCTAssertTrue(flags.hasCustomPrimary)
        XCTAssertTrue(flags.hasCustomSecondary)
    }

    func testA6DifferentCustomPrimaryIsAConflict() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let keeper: Exercise = pressBanca(primary: [.chest], secondary: [.triceps])
        let duplicate: Exercise = benchPress(primary: [.upperBack], secondary: [.triceps])
        let keeperID: UUID = keeper.id
        let duplicateID: UUID = duplicate.id
        let customPrimary: MuscleClassificationProvenance = MuscleClassificationProvenance(hasCustomPrimary: true)
        try seed(
            [keeper, duplicate],
            provenance: [keeperID: customPrimary, duplicateID: customPrimary],
            in: container
        )

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory
        )

        XCTAssertEqual(report.mergedGroups, 0)
        XCTAssertNil(report.failure)
        XCTAssertEqual(report.conflicts.count, 1)
        XCTAssertFalse(report.isComplete)
        let conflict: ExerciseDuplicateService.DuplicateMergeConflict = try XCTUnwrap(report.conflicts.first)
        XCTAssertTrue(conflict.isPrimaryConflict)
        XCTAssertFalse(conflict.isSecondaryConflict)
        XCTAssertEqual(conflict.keeperID, keeperID)
        XCTAssertEqual(conflict.duplicateIDs, [duplicateID])

        // Los dos ejercicios siguen existiendo con su clasificación intacta.
        XCTAssertTrue(try exists(keeperID, in: container))
        XCTAssertTrue(try exists(duplicateID, in: container))
        let storedKeeper: Exercise = try XCTUnwrap(exercise(id: keeperID, in: container))
        let storedDuplicate: Exercise = try XCTUnwrap(exercise(id: duplicateID, in: container))
        XCTAssertEqual(storedKeeper.primaryMuscles, [.chest])
        XCTAssertEqual(storedDuplicate.primaryMuscles, [.upperBack])
    }

    func testA7DifferentCustomSecondaryIsAConflict() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let keeper: Exercise = pressBanca(primary: [.chest], secondary: [.shoulder, .triceps])
        let duplicate: Exercise = benchPress(primary: [.chest], secondary: [.triceps])
        let keeperID: UUID = keeper.id
        let duplicateID: UUID = duplicate.id
        let customSecondary: MuscleClassificationProvenance = MuscleClassificationProvenance(hasCustomSecondary: true)
        try seed(
            [keeper, duplicate],
            provenance: [keeperID: customSecondary, duplicateID: customSecondary],
            in: container
        )

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )

        XCTAssertEqual(report.mergedGroups, 0)
        let conflict: ExerciseDuplicateService.DuplicateMergeConflict = try XCTUnwrap(report.conflicts.first)
        XCTAssertTrue(conflict.isSecondaryConflict)
        XCTAssertFalse(conflict.isPrimaryConflict)

        let storedKeeper: Exercise = try XCTUnwrap(exercise(id: keeperID, in: container))
        let storedDuplicate: Exercise = try XCTUnwrap(exercise(id: duplicateID, in: container))
        XCTAssertEqual(storedKeeper.secondaryMuscles, [.shoulder, .triceps])
        XCTAssertEqual(storedDuplicate.secondaryMuscles, [.triceps])
    }

    func testA8PrimaryAndSecondaryResolveIndependently() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let keeper: Exercise = pressBanca(primary: [.chest, .triceps], secondary: [.shoulder])
        let duplicate: Exercise = benchPress(primary: [.chest], secondary: [])
        let keeperID: UUID = keeper.id
        let duplicateID: UUID = duplicate.id
        try seed(
            [keeper, duplicate],
            provenance: [
                keeperID: MuscleClassificationProvenance(hasCustomPrimary: true),
                duplicateID: MuscleClassificationProvenance(hasCustomSecondary: true)
            ],
            in: container
        )

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )

        XCTAssertEqual(report.mergedGroups, 1)
        XCTAssertTrue(report.conflicts.isEmpty)

        let stored: Exercise = try XCTUnwrap(exercise(id: keeperID, in: container))
        // La primaria personalizada del conservado y la secundaria
        // personalizada (vacía) del duplicado se conservan a la vez.
        XCTAssertEqual(stored.primaryMuscles, [.chest, .triceps])
        XCTAssertEqual(stored.secondaryMuscles, [])
        let flags: MuscleClassificationProvenance = try storedFlags(for: keeperID, in: container)
        XCTAssertTrue(flags.hasCustomPrimary)
        XCTAssertTrue(flags.hasCustomSecondary)
    }

    func testA9ConflictStopsTheMergeWithoutWritingAnything() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let keeper: Exercise = pressBanca(primary: [.chest], secondary: [.triceps])
        let duplicate: Exercise = benchPress(primary: [.upperBack], secondary: [.triceps])
        let keeperID: UUID = keeper.id
        let duplicateID: UUID = duplicate.id
        let customPrimary: MuscleClassificationProvenance = MuscleClassificationProvenance(hasCustomPrimary: true)
        try seed(
            [keeper, duplicate],
            provenance: [keeperID: customPrimary, duplicateID: customPrimary],
            in: container
        )

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory
        )

        XCTAssertEqual(report.mergedGroups, 0)
        XCTAssertEqual(report.conflicts.count, 1)
        // No se marca la bandera: la pasada se repite cuando el conflicto se
        // pueda resolver, sin haber perdido datos.
        XCTAssertNil(defaults.object(forKey: ExerciseDuplicateService.mergeFlagKey))
        // Y no se escribe ninguna copia de seguridad porque no se fusiona nada.
        let backups: [String] = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        XCTAssertTrue(backups.isEmpty)
    }

    func testA10FailedMergeDeletesNeitherExerciseNorHistory() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let keeper: Exercise = pressBanca(primary: [.chest], secondary: [.triceps])
        let duplicate: Exercise = benchPress(primary: [.upperBack], secondary: [.triceps])
        let keeperID: UUID = keeper.id
        let duplicateID: UUID = duplicate.id
        let customPrimary: MuscleClassificationProvenance = MuscleClassificationProvenance(hasCustomPrimary: true)
        try seed(
            [keeper, duplicate],
            provenance: [keeperID: customPrimary, duplicateID: customPrimary],
            in: container
        )

        let seedContext: ModelContext = makeContext(container)
        let session: WorkoutSession = WorkoutSession(startDate: Date(), endDate: Date(), routineName: "PECHO")
        seedContext.insert(session)
        let seeded: [Exercise] = try seedContext.fetch(FetchDescriptor<Exercise>())
        let refreshedDuplicate: Exercise = try XCTUnwrap(
            seeded.first { (candidate: Exercise) -> Bool in
                return candidate.id == duplicateID
            }
        )
        let log: WorkoutSetLog = WorkoutSetLog(
            weight: 60.0,
            reps: 8,
            isCompleted: true,
            setNumber: 1,
            exercise: refreshedDuplicate,
            session: session
        )
        seedContext.insert(log)
        session.setsCompleted = [log]
        try seedContext.save()

        _ = merge(container: container, defaults: makeDefaults(), directory: directory)

        XCTAssertTrue(try exists(keeperID, in: container))
        XCTAssertTrue(try exists(duplicateID, in: container))

        let verifyContext: ModelContext = makeContext(container)
        let stored: [Exercise] = try verifyContext.fetch(FetchDescriptor<Exercise>())
        let storedDuplicate: Exercise = try XCTUnwrap(
            stored.first { (candidate: Exercise) -> Bool in
                return candidate.id == duplicateID
            }
        )
        XCTAssertEqual(storedDuplicate.logs.count, 1)
    }

    func testA11SuccessfulMergeKeepsHistoricalRelations() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        // El que más historial tiene se conserva, así que el keeper lleva dos
        // series y el duplicado una.
        let keeper: Exercise = pressBanca(primary: [.chest], secondary: [.triceps])
        let duplicate: Exercise = benchPress(primary: [.chest], secondary: [.triceps])
        let keeperID: UUID = keeper.id
        let duplicateID: UUID = duplicate.id
        try seed([keeper, duplicate], in: container)

        let setupContext: ModelContext = makeContext(container)
        let storedExercises: [Exercise] = try setupContext.fetch(FetchDescriptor<Exercise>())
        let storedKeeper: Exercise = try XCTUnwrap(
            storedExercises.first { (candidate: Exercise) -> Bool in
                return candidate.id == keeperID
            }
        )
        let storedDuplicate: Exercise = try XCTUnwrap(
            storedExercises.first { (candidate: Exercise) -> Bool in
                return candidate.id == duplicateID
            }
        )

        let session: WorkoutSession = WorkoutSession(startDate: Date(), endDate: Date(), routineName: "PECHO")
        setupContext.insert(session)
        var logs: [WorkoutSetLog] = []
        for index in 0..<3 {
            let ownedByKeeper: Bool = index < 2
            let log: WorkoutSetLog = WorkoutSetLog(
                weight: 60.0,
                reps: 8,
                isCompleted: true,
                setNumber: index + 1,
                exercise: ownedByKeeper ? storedKeeper : storedDuplicate,
                session: session
            )
            setupContext.insert(log)
            logs.append(log)
        }
        session.setsCompleted = logs

        let routine: Routine = Routine(name: "PECHO", source: .manual)
        setupContext.insert(routine)
        let link: RoutineExercise = RoutineExercise(exercise: storedDuplicate, sortOrder: 0)
        setupContext.insert(link)
        routine.exercises = [link]
        try setupContext.save()

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )
        XCTAssertEqual(report.mergedGroups, 1)
        XCTAssertTrue(report.conflicts.isEmpty)

        let verifyContext: ModelContext = makeContext(container)
        let survivors: [Exercise] = try verifyContext.fetch(FetchDescriptor<Exercise>())
        XCTAssertEqual(survivors.count, 1)
        let survivor: Exercise = try XCTUnwrap(survivors.first)
        // El identificador del ejercicio conservado no cambia.
        XCTAssertEqual(survivor.id, keeperID)
        XCTAssertEqual(survivor.logs.count, 3)
        // El duplicado no sobrevive: sus series pertenecen ya al conservado.
        XCTAssertFalse(try exists(duplicateID, in: container))

        let routines: [Routine] = try verifyContext.fetch(FetchDescriptor<Routine>())
        let storedRoutine: Routine = try XCTUnwrap(routines.first)
        XCTAssertEqual(storedRoutine.exercises.count, 1)
        XCTAssertEqual(storedRoutine.exercises.first?.exercise?.id, keeperID)
    }

    // MARK: - B. Guardado de la ficha del ejercicio

    private func makeSettingsExercise(in container: ModelContainer) throws -> UUID {
        let exercise: Exercise = Exercise(
            name: "Press banca inclinado",
            muscleGroup: .chest,
            equipmentType: .olympicBar,
            primaryMuscles: [.chest],
            secondaryMuscles: [.shoulder, .triceps],
            catalogPrimaryMusclesText: "Pecho",
            catalogSecondaryMusclesText: "Hombro anterior / lateral, Tríceps"
        )
        let id: UUID = exercise.id
        try seed([exercise], in: container)
        return id
    }

    private func settingsSnapshot(
        finalPrimary: [MuscleGroup] = [.chest],
        finalSecondary: [MuscleGroup] = [.shoulder, .triceps],
        initialPrimary: [MuscleGroup] = [.chest],
        initialSecondary: [MuscleGroup] = [.shoulder, .triceps],
        notes: String = ""
    ) -> ExerciseSettingsSnapshot {
        return ExerciseSettingsSnapshot(
            name: "Press banca inclinado",
            equipmentTypeRaw: EquipmentType.olympicBar.rawValue,
            hasCustomEquipment: false,
            requiresStraps: false,
            hasCustomRequiresStraps: false,
            targetRepsMin: 6,
            targetRepsMax: 8,
            isCompound: true,
            primaryMuscles: finalPrimary,
            secondaryMuscles: finalSecondary,
            initialPrimaryMuscles: initialPrimary,
            initialSecondaryMuscles: initialSecondary,
            whyGoodExercise: "bueno",
            whyBadExercise: "malo",
            whenRecommended: "siempre",
            whenNotRecommended: "nunca",
            notes: notes
        )
    }

    func testB1SaveWritesClassificationAndProvenance() throws {
        let container: ModelContainer = try makeContainer()
        let id: UUID = try makeSettingsExercise(in: container)

        let result: ExerciseSettingsSaveResult = try ExerciseSettingsSaveService.save(
            settingsSnapshot(finalSecondary: []),
            for: id,
            container: container
        )

        XCTAssertEqual(result.secondaryMuscles, [])
        XCTAssertTrue(result.provenance.hasCustomSecondary)
        XCTAssertFalse(result.provenance.hasCustomPrimary)

        let stored: Exercise = try XCTUnwrap(exercise(id: id, in: container))
        XCTAssertEqual(stored.primaryMuscles, [.chest])
        XCTAssertEqual(stored.secondaryMuscles, [])
        XCTAssertEqual(try storedFlags(for: id, in: container), result.provenance)
    }

    func testB2ReadFailureAbortsWithoutWriting() throws {
        let container: ModelContainer = try makeContainer()
        let id: UUID = try makeSettingsExercise(in: container)

        XCTAssertThrowsError(
            try ExerciseSettingsSaveService.save(
                settingsSnapshot(finalSecondary: [], notes: "borrador"),
                for: id,
                container: container,
                readProvenance: { (_: ModelContext, _: UUID) throws -> MuscleClassificationProvenance in
                    throw SimulatedReadError()
                }
            )
        ) { (error: Error) in
            guard let saveError: ExerciseSettingsSaveError = error as? ExerciseSettingsSaveError else {
                return XCTFail("Se esperaba ExerciseSettingsSaveError, llegó \(error)")
            }
            if case .provenanceUnavailable = saveError { return }
            XCTFail("Se esperaba provenanceUnavailable, llegó \(saveError)")
        }

        let stored: Exercise = try XCTUnwrap(exercise(id: id, in: container))
        XCTAssertEqual(stored.secondaryMuscles, [.shoulder, .triceps])
        XCTAssertEqual(stored.notes, "")
        XCTAssertEqual(try storedFlags(for: id, in: container), .none)
    }

    func testB3WriteFailureAbortsWithoutPartialSave() throws {
        let container: ModelContainer = try makeContainer()
        let id: UUID = try makeSettingsExercise(in: container)

        XCTAssertThrowsError(
            try ExerciseSettingsSaveService.save(
                settingsSnapshot(finalSecondary: []),
                for: id,
                container: container,
                save: { (_: ModelContext) throws -> Void in throw SimulatedSaveError() }
            )
        ) { (error: Error) in
            guard let saveError: ExerciseSettingsSaveError = error as? ExerciseSettingsSaveError else {
                return XCTFail("Se esperaba ExerciseSettingsSaveError, llegó \(error)")
            }
            if case .persistenceFailed = saveError { return }
            XCTFail("Se esperaba persistenceFailed, llegó \(saveError)")
        }

        // Ni la clasificación ni su procedencia se han persistido: no hay
        // guardado parcial.
        let stored: Exercise = try XCTUnwrap(exercise(id: id, in: container))
        XCTAssertEqual(stored.secondaryMuscles, [.shoulder, .triceps])
        XCTAssertEqual(try storedFlags(for: id, in: container), .none)
    }

    func testB4FailedSaveKeepsTheDraftAndThePersistedData() throws {
        let container: ModelContainer = try makeContainer()
        let id: UUID = try makeSettingsExercise(in: container)
        let draft: ExerciseSettingsSnapshot = settingsSnapshot(finalSecondary: [], notes: "borrador local")

        _ = try? ExerciseSettingsSaveService.save(
            draft,
            for: id,
            container: container,
            save: { (_: ModelContext) throws -> Void in throw SimulatedSaveError() }
        )

        // El borrador sigue disponible para reintentar y lo persistido no ha
        // cambiado: la pantalla puede quedarse abierta con los valores editados.
        XCTAssertEqual(draft.secondaryMuscles, [])
        XCTAssertEqual(draft.notes, "borrador local")
        let stored: Exercise = try XCTUnwrap(exercise(id: id, in: container))
        XCTAssertEqual(stored.secondaryMuscles, [.shoulder, .triceps])
        XCTAssertEqual(stored.notes, "")
    }

    func testB5FailedSaveDoesNotDiscardForeignPendingChanges() throws {
        let container: ModelContainer = try makeContainer()
        let id: UUID = try makeSettingsExercise(in: container)

        // Cambio pendiente de otro objeto del contexto principal.
        let mainContext: ModelContext = ModelContext(container)
        let other: Exercise = Exercise(name: "Remo con barra", muscleGroup: .upperBack, primaryMuscles: [.upperBack])
        mainContext.insert(other)
        try mainContext.save()
        other.notes = "borrador pendiente de otra pantalla"
        XCTAssertTrue(mainContext.hasChanges)

        _ = try? ExerciseSettingsSaveService.save(
            settingsSnapshot(finalSecondary: []),
            for: id,
            container: container,
            save: { (_: ModelContext) throws -> Void in throw SimulatedSaveError() }
        )

        // Sin rollback global: el cambio ajeno sigue pendiente e intacto.
        XCTAssertTrue(mainContext.hasChanges)
        XCTAssertEqual(other.notes, "borrador pendiente de otra pantalla")
    }

    func testB6RetryAfterFailureSucceeds() throws {
        let container: ModelContainer = try makeContainer()
        let id: UUID = try makeSettingsExercise(in: container)
        let draft: ExerciseSettingsSnapshot = settingsSnapshot(finalSecondary: [])

        XCTAssertThrowsError(
            try ExerciseSettingsSaveService.save(
                draft,
                for: id,
                container: container,
                save: { (_: ModelContext) throws -> Void in throw SimulatedSaveError() }
            )
        )

        let result: ExerciseSettingsSaveResult = try ExerciseSettingsSaveService.save(
            draft,
            for: id,
            container: container
        )
        XCTAssertEqual(result.secondaryMuscles, [])
        let stored: Exercise = try XCTUnwrap(exercise(id: id, in: container))
        XCTAssertEqual(stored.secondaryMuscles, [])
    }

    func testB7ProvenanceFollowsTheClassificationActuallySaved() throws {
        let container: ModelContainer = try makeContainer()
        let id: UUID = try makeSettingsExercise(in: container)

        // 1. Personalización: la lista vacía se guarda con su marca.
        _ = try ExerciseSettingsSaveService.save(
            settingsSnapshot(finalSecondary: []),
            for: id,
            container: container
        )
        var flags: MuscleClassificationProvenance = try storedFlags(for: id, in: container)
        XCTAssertTrue(flags.hasCustomSecondary)

        // 2. Vuelta a la clasificación del catálogo: la lista y la marca se
        //    guardan juntas, así que la fila de procedencia desaparece.
        _ = try ExerciseSettingsSaveService.save(
            settingsSnapshot(finalPrimary: [.chest], finalSecondary: [.shoulder, .triceps], initialSecondary: []),
            for: id,
            container: container
        )
        flags = try storedFlags(for: id, in: container)
        XCTAssertEqual(flags, .none)
        let stored: Exercise = try XCTUnwrap(exercise(id: id, in: container))
        XCTAssertEqual(stored.secondaryMuscles, [.shoulder, .triceps])
    }

    // MARK: - C. Volumen semanal con procedencia explícita

    /// Crea una sesión con series completadas. Devuelve también el contexto
    /// para que los objetos sigan vivos mientras se calcula el volumen.
    private func volumeFixture(
        exercise: Exercise,
        completedSets: Int,
        in container: ModelContainer
    ) throws -> (context: ModelContext, session: WorkoutSession) {
        let context: ModelContext = makeContext(container)
        context.insert(exercise)
        let session: WorkoutSession = WorkoutSession(startDate: Date(), endDate: Date(), routineName: "PECHO")
        context.insert(session)
        var logs: [WorkoutSetLog] = []
        for index in 0..<completedSets {
            let log: WorkoutSetLog = WorkoutSetLog(
                weight: 60.0,
                reps: 8,
                isCompleted: true,
                setNumber: index + 1,
                exercise: exercise,
                session: session
            )
            context.insert(log)
            logs.append(log)
        }
        session.setsCompleted = logs
        try context.save()
        return (context, session)
    }

    func testC1ExplicitEmptyProvenanceKeepsInferenceForFixtures() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = Exercise(
            name: "Press banca inclinado",
            muscleGroup: .chest,
            primaryMuscles: [.chest],
            secondaryMuscles: [.shoulder, .triceps],
            catalogPrimaryMusclesText: "Pecho",
            catalogSecondaryMusclesText: "Hombro anterior / lateral, Tríceps"
        )
        let fixture = try volumeFixture(exercise: exercise, completedSets: 3, in: container)

        // Fixture sin marcas guardadas: la procedencia vacía se pasa de forma
        // explícita y la clasificación del catálogo se aplica.
        let summary: WeeklyMuscleVolumeSummary = WeeklyMuscleVolumeService.summary(
            sessions: [fixture.session],
            provenance: [:],
            referenceDate: Date()
        )

        XCTAssertEqual(summary.volume(for: .chest).primarySets, 3)
        XCTAssertGreaterThan(summary.volume(for: .triceps).secondarySets, 0)
    }

    func testC2CustomEmptySecondaryAddsNoVolume() throws {
        let container: ModelContainer = try makeContainer()
        // La lista secundaria guardada está vacía a propósito y el catálogo
        // sigue diciendo «Hombro anterior / lateral, Tríceps»: la marca de
        // personalización es lo que impide que la inferencia la rellene.
        let exercise: Exercise = Exercise(
            name: "Press banca inclinado",
            muscleGroup: .chest,
            primaryMuscles: [.chest],
            secondaryMuscles: [],
            catalogPrimaryMusclesText: "Pecho",
            catalogSecondaryMusclesText: "Hombro anterior / lateral, Tríceps"
        )
        let id: UUID = exercise.id
        let fixture = try volumeFixture(exercise: exercise, completedSets: 3, in: container)

        let flags: MuscleClassificationProvenance = MuscleClassificationProvenance(hasCustomSecondary: true)
        let summary: WeeklyMuscleVolumeSummary = WeeklyMuscleVolumeService.summary(
            sessions: [fixture.session],
            provenance: [id: flags],
            referenceDate: Date()
        )

        // La lista secundaria personalizada está vacía: no vuelve a sumar.
        XCTAssertEqual(summary.volume(for: .chest).primarySets, 3)
        XCTAssertEqual(summary.volume(for: .triceps).secondarySets, 0)
        XCTAssertEqual(summary.volume(for: .shoulder).secondarySets, 0)
    }

    func testC3CustomPrimaryClassificationIsRespected() throws {
        let container: ModelContainer = try makeContainer()
        // El catálogo dice «Pecho», pero el usuario lo clasificó como espalda
        // alta: manda la personalización.
        let exercise: Exercise = Exercise(
            name: "Press banca inclinado",
            muscleGroup: .upperBack,
            primaryMuscles: [.upperBack],
            secondaryMuscles: [.triceps],
            catalogPrimaryMusclesText: "Pecho",
            catalogSecondaryMusclesText: "Tríceps"
        )
        let id: UUID = exercise.id
        let fixture = try volumeFixture(exercise: exercise, completedSets: 2, in: container)

        let flags: MuscleClassificationProvenance = MuscleClassificationProvenance(hasCustomPrimary: true)
        let summary: WeeklyMuscleVolumeSummary = WeeklyMuscleVolumeService.summary(
            sessions: [fixture.session],
            provenance: [id: flags],
            referenceDate: Date()
        )

        XCTAssertEqual(summary.volume(for: .upperBack).primarySets, 2)
        XCTAssertEqual(summary.volume(for: .chest).primarySets, 0)
    }

    // MARK: - D. Lecturas de procedencia

    func testD1EmptyReadIsNotAnError() throws {
        let container: ModelContainer = try makeContainer()
        let id: UUID = try makeSettingsExercise(in: container)

        let snapshot: MuscleProvenanceSnapshot = MuscleProvenanceStore.snapshot(in: makeContext(container))

        XCTAssertFalse(snapshot.isUnavailable)
        XCTAssertEqual(snapshot.map?.isEmpty, true)
        // Consulta correcta sin fila: `.none`, no «no se sabe».
        let flags: MuscleClassificationProvenance? = snapshot.flags(for: id)
        XCTAssertNotNil(flags)
        XCTAssertEqual(flags?.hasCustomPrimary, false)
        XCTAssertEqual(flags?.hasCustomSecondary, false)
    }

    func testD2FailedReadIsNotMistakenForNoRecords() {
        // Contrato del estado: un fallo no se puede leer como «sin
        // personalización».
        let snapshot: MuscleProvenanceSnapshot = .failed("simulado")
        XCTAssertTrue(snapshot.isUnavailable)
        XCTAssertNil(snapshot.map)
        XCTAssertNil(snapshot.flags(for: UUID()))
        XCTAssertNil(MuscleProvenanceSnapshot.loading.flags(for: UUID()))
    }

    func testD3SnapshotLoadsEveryFlagInOneRead() throws {
        let container: ModelContainer = try makeContainer()
        let first: Exercise = pressBanca(primary: [.chest], secondary: [.triceps])
        let second: Exercise = benchPress(primary: [.chest], secondary: [])
        let third: Exercise = Exercise(name: "Remo con barra", muscleGroup: .upperBack, primaryMuscles: [.upperBack])
        try seed(
            [first, second, third],
            provenance: [
                first.id: MuscleClassificationProvenance(hasCustomSecondary: true),
                second.id: MuscleClassificationProvenance(hasCustomPrimary: true)
            ],
            in: container
        )

        let snapshot: MuscleProvenanceSnapshot = MuscleProvenanceStore.snapshot(in: makeContext(container))

        XCTAssertFalse(snapshot.isUnavailable)
        XCTAssertEqual(snapshot.flags(for: first.id)?.hasCustomSecondary, true)
        XCTAssertEqual(snapshot.flags(for: second.id)?.hasCustomPrimary, true)
        // El tercero no tiene fila: una consulta correcta lo lee como `.none`.
        let thirdFlags: MuscleClassificationProvenance? = snapshot.flags(for: third.id)
        XCTAssertNotNil(thirdFlags)
        XCTAssertEqual(thirdFlags?.hasCustomPrimary, false)
        XCTAssertEqual(thirdFlags?.hasCustomSecondary, false)
    }

    func testD4BatchReadReturnsOnlyRequestedExercises() throws {
        let container: ModelContainer = try makeContainer()
        let first: Exercise = pressBanca(primary: [.chest], secondary: [.triceps])
        let second: Exercise = benchPress(primary: [.chest], secondary: [])
        let third: Exercise = Exercise(name: "Remo con barra", muscleGroup: .upperBack, primaryMuscles: [.upperBack])
        try seed(
            [first, second, third],
            provenance: [
                first.id: MuscleClassificationProvenance(hasCustomSecondary: true),
                third.id: MuscleClassificationProvenance(hasCustomPrimary: true)
            ],
            in: container
        )

        let context: ModelContext = makeContext(container)
        let flags: [UUID: MuscleClassificationProvenance] = try MuscleProvenanceStore.flags(
            for: [first.id, second.id],
            in: context
        )

        // Una sola lectura en lote, sin una consulta por ejercicio.
        XCTAssertEqual(flags[first.id]?.hasCustomSecondary, true)
        XCTAssertNil(flags[second.id])
        XCTAssertNil(flags[third.id])
    }
}
