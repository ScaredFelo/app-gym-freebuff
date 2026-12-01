import XCTest
import Foundation
import SwiftData

@testable import AppGym

/// Regresiones de SHOULDER 01.4.2: seguridad de la unificación de duplicados.
///
/// Cubre tres garantías:
/// - un fallo de lectura o de escritura aborta la fusión sin eliminar ningún
///   ejercicio ni perder historial, rutinas o referencias de sesión;
/// - una fusión correcta traslada todas las relaciones y se guarda una sola
///   vez en un contexto aislado;
/// - los conflictos de clasificación muscular quedan en el informe con nombres
///   de usuario y llegan a un aviso que no afirma haber fusionado.
///
/// Validación estática: este archivo se ha revisado, pero en el entorno de
/// trabajo (Windows sin Xcode) no se ha compilado ni ejecutado.
@MainActor
final class ExerciseDuplicateMergeSafetyTests: XCTestCase {

    private struct SimulatedFailure: Error {}

    /// Identificadores de un escenario con un duplicado real.
    private struct Scenario {
        let keeperID: UUID
        let duplicateID: UUID
        let routineID: UUID
        let sessionID: UUID
        let recordID: UUID
    }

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
        let suiteName: String = "ExerciseDuplicateMergeSafetyTests.\(UUID().uuidString)"
        let defaults: UserDefaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url: URL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExerciseMergeSafety-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func merge(
        container: ModelContainer,
        defaults: UserDefaults,
        directory: URL,
        source: ExerciseDuplicateService.MergeDataSource = .live
    ) -> ExerciseDuplicateService.DuplicateMergeReport {
        return ExerciseDuplicateService.mergeIfNeeded(
            container: container,
            defaults: defaults,
            backupDirectory: directory,
            dataSource: source
        )
    }

    private func pressBanca(primary: [MuscleGroup], secondary: [MuscleGroup]) -> Exercise {
        return Exercise(
            name: "Press banca",
            muscleGroup: primary.first ?? .chest,
            targetRepsMin: 6,
            targetRepsMax: 8,
            primaryMuscles: primary,
            secondaryMuscles: secondary,
            catalogPrimaryMusclesText: "Pecho",
            catalogSecondaryMusclesText: "Tríceps"
        )
    }

    private func benchPress(primary: [MuscleGroup], secondary: [MuscleGroup]) -> Exercise {
        return Exercise(
            name: "Bench press",
            muscleGroup: primary.first ?? .chest,
            targetRepsMin: 6,
            targetRepsMax: 8,
            primaryMuscles: primary,
            secondaryMuscles: secondary,
            catalogPrimaryMusclesText: "Pecho",
            catalogSecondaryMusclesText: "Tríceps"
        )
    }

    /// Escenario fusionable completo: dos nombres del mismo movimiento, dos
    /// series en el conservado y una en el duplicado, una rutina que usa el
    /// duplicado y una sesión con un registro suyo.
    ///
    /// El conservado gana por historial (2 series frente a 1), así que su
    /// identidad es la que debe sobrevivir.
    private func makeScenario(
        keeperFlags: MuscleClassificationProvenance = .none,
        duplicateFlags: MuscleClassificationProvenance = .none,
        in container: ModelContainer
    ) throws -> Scenario {
        let keeper: Exercise = pressBanca(primary: [.chest], secondary: [.triceps])
        let duplicate: Exercise = benchPress(primary: [.chest], secondary: [.triceps])
        let keeperID: UUID = keeper.id
        let duplicateID: UUID = duplicate.id
        let recordID: UUID = UUID()

        let context: ModelContext = makeContext(container)
        context.insert(keeper)
        context.insert(duplicate)

        let session: WorkoutSession = WorkoutSession(
            startDate: Date(timeIntervalSince1970: 1_700_000_000),
            endDate: Date(timeIntervalSince1970: 1_700_003_600),
            routineName: "PECHO"
        )
        context.insert(session)
        let routine: Routine = Routine(name: "PECHO", source: .manual)
        context.insert(routine)
        try context.save()

        let stored: [Exercise] = try context.fetch(FetchDescriptor<Exercise>())
        let storedKeeper: Exercise = try XCTUnwrap(stored.first { (candidate: Exercise) -> Bool in
            return candidate.id == keeperID
        })
        let storedDuplicate: Exercise = try XCTUnwrap(stored.first { (candidate: Exercise) -> Bool in
            return candidate.id == duplicateID
        })

        var keeperLogs: [WorkoutSetLog] = []
        for index in 0..<2 {
            let log: WorkoutSetLog = WorkoutSetLog(
                weight: 60.0,
                reps: 8,
                isCompleted: true,
                setNumber: index + 1,
                exercise: storedKeeper,
                session: session
            )
            context.insert(log)
            keeperLogs.append(log)
        }
        let duplicateLog: WorkoutSetLog = WorkoutSetLog(
            weight: 80.0,
            reps: 5,
            isCompleted: true,
            setNumber: 3,
            exercise: storedDuplicate,
            session: session
        )
        context.insert(duplicateLog)
        session.setsCompleted = keeperLogs + [duplicateLog]

        let link: RoutineExercise = RoutineExercise(exercise: storedDuplicate, sortOrder: 0)
        context.insert(link)
        routine.exercises = [link]

        session.exerciseRecords = [
            WorkoutExerciseRecord(
                id: recordID,
                exerciseID: duplicateID,
                exerciseName: "Bench press",
                exerciseStartTime: session.startDate,
                exerciseEndTime: session.startDate.addingTimeInterval(600.0),
                sets: []
            )
        ]

        try MuscleProvenanceStore.setFlags(keeperFlags, for: keeperID, in: context)
        try MuscleProvenanceStore.setFlags(duplicateFlags, for: duplicateID, in: context)
        try context.save()

        return Scenario(
            keeperID: keeperID,
            duplicateID: duplicateID,
            routineID: routine.id,
            sessionID: session.id,
            recordID: recordID
        )
    }

    /// Comprueba que la fusión no ha tocado nada: los dos ejercicios siguen con
    /// sus series, la rutina sigue apuntando al duplicado, el registro de la
    /// sesión conserva su identificador y la bandera no se ha marcado.
    private func assertScenarioIntact(
        _ scenario: Scenario,
        in container: ModelContainer,
        defaults: UserDefaults,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let context: ModelContext = makeContext(container)
        let exercises: [Exercise] = try context.fetch(FetchDescriptor<Exercise>())
        XCTAssertEqual(exercises.count, 2, file: file, line: line)

        let keeper: Exercise? = exercises.first { (candidate: Exercise) -> Bool in
            return candidate.id == scenario.keeperID
        }
        let duplicate: Exercise? = exercises.first { (candidate: Exercise) -> Bool in
            return candidate.id == scenario.duplicateID
        }
        XCTAssertNotNil(keeper, "El ejercicio conservado ha desaparecido", file: file, line: line)
        XCTAssertNotNil(duplicate, "El duplicado se ha eliminado", file: file, line: line)
        XCTAssertEqual(keeper?.logs.count, 2, file: file, line: line)
        XCTAssertEqual(duplicate?.logs.count, 1, file: file, line: line)

        let routines: [Routine] = try context.fetch(FetchDescriptor<Routine>())
        XCTAssertEqual(routines.count, 1, file: file, line: line)
        XCTAssertEqual(routines.first?.exercises.count, 1, file: file, line: line)
        XCTAssertEqual(routines.first?.exercises.first?.exercise?.id, scenario.duplicateID, file: file, line: line)

        let sessions: [WorkoutSession] = try context.fetch(FetchDescriptor<WorkoutSession>())
        let records: [WorkoutExerciseRecord] = sessions.first?.exerciseRecords ?? []
        XCTAssertEqual(records.count, 1, file: file, line: line)
        XCTAssertEqual(records.first?.exerciseID, scenario.duplicateID, file: file, line: line)
        XCTAssertEqual(records.first?.exerciseName, "Bench press", file: file, line: line)

        XCTAssertFalse(
            defaults.bool(forKey: ExerciseDuplicateService.mergeFlagKey),
            "La bandera de unificación no puede marcarse sin completar la fusión",
            file: file,
            line: line
        )
    }

    private func backupFiles(in directory: URL) throws -> [URL] {
        return try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles
        )
    }

    // MARK: - B. Errores durante la fusión

    func testB1RoutineReadFailureAbortsWithoutMerging() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults: UserDefaults = makeDefaults()
        let scenario: Scenario = try makeScenario(in: container)

        var source: ExerciseDuplicateService.MergeDataSource = ExerciseDuplicateService.MergeDataSource.live
        source.fetchRoutines = { (_: ModelContext) throws -> [Routine] in throw SimulatedFailure() }

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory,
            source: source
        )

        XCTAssertNotNil(report.failure)
        XCTAssertEqual(report.mergedGroups, 0)
        XCTAssertTrue(try backupFiles(in: directory).isEmpty)
        try assertScenarioIntact(scenario, in: container, defaults: defaults)
    }

    func testB2SessionReadFailureAbortsWithoutMerging() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults: UserDefaults = makeDefaults()
        let scenario: Scenario = try makeScenario(in: container)

        var source: ExerciseDuplicateService.MergeDataSource = ExerciseDuplicateService.MergeDataSource.live
        source.fetchSessions = { (_: ModelContext) throws -> [WorkoutSession] in throw SimulatedFailure() }

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory,
            source: source
        )

        XCTAssertNotNil(report.failure)
        XCTAssertEqual(report.mergedGroups, 0)
        try assertScenarioIntact(scenario, in: container, defaults: defaults)
    }

    func testB3ProvenanceReadFailureAbortsWithoutMerging() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults: UserDefaults = makeDefaults()
        let scenario: Scenario = try makeScenario(in: container)

        var source: ExerciseDuplicateService.MergeDataSource = ExerciseDuplicateService.MergeDataSource.live
        source.fetchProvenance = { (_: ModelContext) throws -> [UUID: MuscleClassificationProvenance] in
            throw SimulatedFailure()
        }

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory,
            source: source
        )

        XCTAssertNotNil(report.failure)
        XCTAssertEqual(report.mergedGroups, 0)
        try assertScenarioIntact(scenario, in: container, defaults: defaults)
    }

    func testB4BackupBuildFailureAbortsWithoutMerging() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults: UserDefaults = makeDefaults()
        let scenario: Scenario = try makeScenario(in: container)

        var source: ExerciseDuplicateService.MergeDataSource = ExerciseDuplicateService.MergeDataSource.live
        source.encodeBackup = { (_: ExerciseDuplicateService.Backup) throws -> Data in throw SimulatedFailure() }

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory,
            source: source
        )

        XCTAssertNotNil(report.failure)
        XCTAssertEqual(report.mergedGroups, 0)
        XCTAssertTrue(try backupFiles(in: directory).isEmpty)
        try assertScenarioIntact(scenario, in: container, defaults: defaults)
    }

    func testB5BackupWriteFailureAbortsWithoutMerging() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults: UserDefaults = makeDefaults()
        let scenario: Scenario = try makeScenario(in: container)

        var source: ExerciseDuplicateService.MergeDataSource = ExerciseDuplicateService.MergeDataSource.live
        source.writeBackupFile = { (_: Data, _: URL) throws -> Void in throw SimulatedFailure() }

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory,
            source: source
        )

        XCTAssertNotNil(report.failure)
        XCTAssertEqual(report.mergedGroups, 0)
        XCTAssertTrue(try backupFiles(in: directory).isEmpty)
        try assertScenarioIntact(scenario, in: container, defaults: defaults)
    }

    func testB6ApplyFailureRollsBackTheIsolatedContext() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults: UserDefaults = makeDefaults()
        let scenario: Scenario = try makeScenario(in: container)

        // La escritura de procedencia ocurre al final de `apply`, después de
        // haber borrado el duplicado: si el contexto aislado no fuera propio, el
        // borrado podría persistir.
        var source: ExerciseDuplicateService.MergeDataSource = ExerciseDuplicateService.MergeDataSource.live
        source.writeProvenance = { (_: ModelContext, _: UUID, _: MuscleClassificationProvenance) throws -> Void in
            throw SimulatedFailure()
        }

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory,
            source: source
        )

        XCTAssertNotNil(report.failure)
        XCTAssertEqual(report.mergedGroups, 0)
        try assertScenarioIntact(scenario, in: container, defaults: defaults)
    }

    func testB7SaveFailureRollsBackTheWholeMerge() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults: UserDefaults = makeDefaults()
        let scenario: Scenario = try makeScenario(in: container)

        var source: ExerciseDuplicateService.MergeDataSource = ExerciseDuplicateService.MergeDataSource.live
        source.save = { (_: ModelContext) throws -> Void in throw SimulatedFailure() }

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory,
            source: source
        )

        XCTAssertNotNil(report.failure)
        XCTAssertEqual(report.mergedGroups, 0)
        try assertScenarioIntact(scenario, in: container, defaults: defaults)
    }

    // MARK: - C. Fusión correcta

    func testC1LogsMoveToTheKeeper() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let scenario: Scenario = try makeScenario(in: container)

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )

        XCTAssertEqual(report.mergedGroups, 1)
        XCTAssertNil(report.failure)
        XCTAssertTrue(report.conflicts.isEmpty)

        let context: ModelContext = makeContext(container)
        let exercises: [Exercise] = try context.fetch(FetchDescriptor<Exercise>())
        XCTAssertEqual(exercises.count, 1)
        let survivor: Exercise = try XCTUnwrap(exercises.first)
        XCTAssertEqual(survivor.id, scenario.keeperID)
        XCTAssertEqual(survivor.logs.count, 3)
    }

    func testC2RoutinesPointToTheKeeper() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let scenario: Scenario = try makeScenario(in: container)

        _ = merge(container: container, defaults: makeDefaults(), directory: directory)

        let context: ModelContext = makeContext(container)
        let routines: [Routine] = try context.fetch(FetchDescriptor<Routine>())
        let routine: Routine = try XCTUnwrap(routines.first)
        XCTAssertEqual(routine.exercises.count, 1)
        XCTAssertEqual(routine.exercises.first?.exercise?.id, scenario.keeperID)
    }

    func testC3SessionRecordsPointToTheKeeper() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let scenario: Scenario = try makeScenario(in: container)

        _ = merge(container: container, defaults: makeDefaults(), directory: directory)

        let context: ModelContext = makeContext(container)
        let sessions: [WorkoutSession] = try context.fetch(FetchDescriptor<WorkoutSession>())
        let session: WorkoutSession = try XCTUnwrap(sessions.first)
        let record: WorkoutExerciseRecord = try XCTUnwrap(session.exerciseRecords.first)
        XCTAssertEqual(record.id, scenario.recordID)
        XCTAssertEqual(record.exerciseID, scenario.keeperID)
        XCTAssertEqual(record.exerciseName, "Press banca plano")
    }

    func testC4RoutineNeverKeepsTheSameExerciseTwice() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let keeper: Exercise = pressBanca(primary: [.chest], secondary: [.triceps])
        let duplicate: Exercise = benchPress(primary: [.chest], secondary: [.triceps])
        let keeperID: UUID = keeper.id
        let duplicateID: UUID = duplicate.id

        let context: ModelContext = makeContext(container)
        context.insert(keeper)
        context.insert(duplicate)
        try context.save()

        let stored: [Exercise] = try context.fetch(FetchDescriptor<Exercise>())
        let storedKeeper: Exercise = try XCTUnwrap(stored.first { (candidate: Exercise) -> Bool in
            return candidate.id == keeperID
        })
        let storedDuplicate: Exercise = try XCTUnwrap(stored.first { (candidate: Exercise) -> Bool in
            return candidate.id == duplicateID
        })

        let routine: Routine = Routine(name: "PECHO", source: .manual)
        context.insert(routine)
        let keeperLink: RoutineExercise = RoutineExercise(exercise: storedKeeper, sortOrder: 0)
        let duplicateLink: RoutineExercise = RoutineExercise(exercise: storedDuplicate, sortOrder: 1)
        context.insert(keeperLink)
        context.insert(duplicateLink)
        routine.exercises = [keeperLink, duplicateLink]
        try context.save()

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )
        XCTAssertEqual(report.mergedGroups, 1)

        let verifyContext: ModelContext = makeContext(container)
        let routines: [Routine] = try verifyContext.fetch(FetchDescriptor<Routine>())
        let mergedRoutine: Routine = try XCTUnwrap(routines.first)
        XCTAssertEqual(mergedRoutine.exercises.count, 1)
        XCTAssertEqual(mergedRoutine.exercises.first?.exercise?.id, keeperID)
    }

    func testC5KeeperIdentityIsStable() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let scenario: Scenario = try makeScenario(in: container)

        _ = merge(container: container, defaults: makeDefaults(), directory: directory)

        let context: ModelContext = makeContext(container)
        let exercises: [Exercise] = try context.fetch(FetchDescriptor<Exercise>())
        XCTAssertEqual(exercises.count, 1)
        XCTAssertEqual(exercises.first?.id, scenario.keeperID)
        XCTAssertEqual(exercises.first?.name, "Press banca plano")
        let duplicateGone: Bool = !exercises.contains { (candidate: Exercise) -> Bool in
            return candidate.id == scenario.duplicateID
        }
        XCTAssertTrue(duplicateGone)
    }

    func testC6BackupContainsThePreviousState() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        _ = try makeScenario(in: container)
        _ = merge(container: container, defaults: makeDefaults(), directory: directory)

        let jsonFile: URL = try XCTUnwrap(
            try backupFiles(in: directory).first { (url: URL) -> Bool in
                return url.pathExtension == "json"
            }
        )
        let data: Data = try Data(contentsOf: jsonFile)
        let root: [String: Any] = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: data) as? [String: Any]
        )

        let groups: [[String: Any]] = try XCTUnwrap(root["groups"] as? [[String: Any]])
        XCTAssertEqual(groups.count, 1)
        let group: [String: Any] = try XCTUnwrap(groups.first)

        let kept: [String: Any] = try XCTUnwrap(group["kept"] as? [String: Any])
        XCTAssertEqual(kept["name"] as? String, "Press banca")
        XCTAssertEqual((kept["logs"] as? [[String: Any]])?.count, 2)

        let removed: [[String: Any]] = try XCTUnwrap(group["removed"] as? [[String: Any]])
        XCTAssertEqual(removed.count, 1)
        XCTAssertEqual(removed.first?["name"] as? String, "Bench press")
        XCTAssertEqual((removed.first?["logs"] as? [[String: Any]])?.count, 1)
        XCTAssertEqual((removed.first?["routines"] as? [[String: Any]])?.count, 1)
        XCTAssertEqual((removed.first?["sessionRecords"] as? [[String: Any]])?.count, 1)
    }

    func testC7SuccessfulMergeSavesExactlyOnce() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try makeScenario(in: container)

        var source: ExerciseDuplicateService.MergeDataSource = ExerciseDuplicateService.MergeDataSource.live
        let liveSave: (ModelContext) throws -> Void = source.save
        var saveCount: Int = 0
        source.save = { (context: ModelContext) throws -> Void in
            saveCount += 1
            try liveSave(context)
        }

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory,
            source: source
        )

        XCTAssertEqual(report.mergedGroups, 1)
        XCTAssertEqual(saveCount, 1)
    }

    func testC8FlagIsMarkedOnlyAfterACompleteMerge() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try makeScenario(in: container)
        let defaults: UserDefaults = makeDefaults()

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory
        )

        XCTAssertTrue(report.isComplete)
        XCTAssertTrue(defaults.bool(forKey: ExerciseDuplicateService.mergeFlagKey))
    }

    // MARK: - D. Conflictos comunicados

    func testD1PrimaryConflictAppearsInTheReport() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults: UserDefaults = makeDefaults()
        let customPrimary: MuscleClassificationProvenance = MuscleClassificationProvenance(hasCustomPrimary: true)
        let scenario: Scenario = try makeScenario(
            keeperFlags: customPrimary,
            duplicateFlags: customPrimary,
            in: container
        )

        // La lista se personaliza distinta en el duplicado tras el sembrado.
        let context: ModelContext = makeContext(container)
        let exercises: [Exercise] = try context.fetch(FetchDescriptor<Exercise>())
        let duplicate: Exercise = try XCTUnwrap(exercises.first { (candidate: Exercise) -> Bool in
            return candidate.id == scenario.duplicateID
        })
        duplicate.primaryMuscles = [.upperBack]
        try context.save()

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory
        )

        XCTAssertEqual(report.conflicts.count, 1)
        let conflict: ExerciseDuplicateService.DuplicateMergeConflict = try XCTUnwrap(report.conflicts.first)
        XCTAssertTrue(conflict.isPrimaryConflict)
        XCTAssertFalse(conflict.isSecondaryConflict)
        XCTAssertEqual(report.mergedGroups, 0)
        try assertScenarioIntact(scenario, in: container, defaults: defaults)
    }

    func testD2SecondaryConflictAppearsInTheReport() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults: UserDefaults = makeDefaults()
        let customSecondary: MuscleClassificationProvenance = MuscleClassificationProvenance(hasCustomSecondary: true)
        let scenario: Scenario = try makeScenario(
            keeperFlags: customSecondary,
            duplicateFlags: customSecondary,
            in: container
        )

        let context: ModelContext = makeContext(container)
        let exercises: [Exercise] = try context.fetch(FetchDescriptor<Exercise>())
        let duplicate: Exercise = try XCTUnwrap(exercises.first { (candidate: Exercise) -> Bool in
            return candidate.id == scenario.duplicateID
        })
        duplicate.secondaryMuscles = [.shoulder]
        try context.save()

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory
        )

        XCTAssertEqual(report.conflicts.count, 1)
        let conflict: ExerciseDuplicateService.DuplicateMergeConflict = try XCTUnwrap(report.conflicts.first)
        XCTAssertTrue(conflict.isSecondaryConflict)
        XCTAssertFalse(conflict.isPrimaryConflict)
        try assertScenarioIntact(scenario, in: container, defaults: defaults)
    }

    func testD3ConflictInBothListsIsReported() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults: UserDefaults = makeDefaults()
        let custom: MuscleClassificationProvenance = MuscleClassificationProvenance(
            hasCustomPrimary: true,
            hasCustomSecondary: true
        )
        let scenario: Scenario = try makeScenario(
            keeperFlags: custom,
            duplicateFlags: custom,
            in: container
        )

        let context: ModelContext = makeContext(container)
        let exercises: [Exercise] = try context.fetch(FetchDescriptor<Exercise>())
        let duplicate: Exercise = try XCTUnwrap(exercises.first { (candidate: Exercise) -> Bool in
            return candidate.id == scenario.duplicateID
        })
        duplicate.primaryMuscles = [.upperBack]
        duplicate.secondaryMuscles = [.shoulder]
        try context.save()

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory
        )

        let conflict: ExerciseDuplicateService.DuplicateMergeConflict = try XCTUnwrap(report.conflicts.first)
        XCTAssertTrue(conflict.isPrimaryConflict)
        XCTAssertTrue(conflict.isSecondaryConflict)
        XCTAssertEqual(conflict.lists, Set([.primary, .secondary]))
        try assertScenarioIntact(scenario, in: container, defaults: defaults)
    }

    func testD4NoticeShowsExerciseNames() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults: UserDefaults = makeDefaults()
        let customPrimary: MuscleClassificationProvenance = MuscleClassificationProvenance(hasCustomPrimary: true)
        _ = try makeScenario(keeperFlags: customPrimary, duplicateFlags: customPrimary, in: container)
        _ = try customizeDuplicatePrimary(in: container)

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory
        )

        let conflict: ExerciseDuplicateService.DuplicateMergeConflict = try XCTUnwrap(report.conflicts.first)
        XCTAssertEqual(conflict.keeperName, "Press banca")
        XCTAssertEqual(conflict.duplicateNames, ["Bench press"])

        let notice: ExerciseDuplicateService.DuplicateMergeNotice = try XCTUnwrap(report.notice)
        XCTAssertTrue(notice.message.contains("Press banca"))
        XCTAssertTrue(notice.message.contains("Bench press"))
    }

    func testD5NoticeDoesNotClaimTheMergeIsComplete() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let customPrimary: MuscleClassificationProvenance = MuscleClassificationProvenance(hasCustomPrimary: true)
        _ = try makeScenario(keeperFlags: customPrimary, duplicateFlags: customPrimary, in: container)
        _ = try customizeDuplicatePrimary(in: container)

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )

        XCTAssertFalse(report.isComplete)
        XCTAssertEqual(report.mergedGroups, 0)

        let notice: ExerciseDuplicateService.DuplicateMergeNotice = try XCTUnwrap(report.notice)
        XCTAssertFalse(notice.isFailure)
        XCTAssertTrue(notice.hasConflicts)
        XCTAssertEqual(notice.title, "DUPLICADOS SIN FUSIONAR")
        XCTAssertTrue(notice.message.contains("no se han fusionado"))
        XCTAssertTrue(notice.message.contains("No se ha eliminado ningún ejercicio"))
        XCTAssertFalse(notice.message.contains("unificación completada"))
    }

    func testD6ConflictingExercisesRemainIntact() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults: UserDefaults = makeDefaults()
        let customPrimary: MuscleClassificationProvenance = MuscleClassificationProvenance(hasCustomPrimary: true)
        let scenario: Scenario = try makeScenario(
            keeperFlags: customPrimary,
            duplicateFlags: customPrimary,
            in: container
        )
        _ = try customizeDuplicatePrimary(in: container)

        _ = merge(container: container, defaults: defaults, directory: directory)

        try assertScenarioIntact(scenario, in: container, defaults: defaults)
    }

    func testD7ManualCorrectionAllowsRetryingTheMerge() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults: UserDefaults = makeDefaults()
        let customPrimary: MuscleClassificationProvenance = MuscleClassificationProvenance(hasCustomPrimary: true)
        let scenario: Scenario = try makeScenario(
            keeperFlags: customPrimary,
            duplicateFlags: customPrimary,
            in: container
        )
        _ = try customizeDuplicatePrimary(in: container)

        let first: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory
        )
        XCTAssertFalse(first.conflicts.isEmpty)
        XCTAssertFalse(defaults.bool(forKey: ExerciseDuplicateService.mergeFlagKey))

        // Corrección manual: las dos personalizaciones pasan a coincidir.
        let fixContext: ModelContext = makeContext(container)
        let exercises: [Exercise] = try fixContext.fetch(FetchDescriptor<Exercise>())
        let keeper: Exercise = try XCTUnwrap(exercises.first { (candidate: Exercise) -> Bool in
            return candidate.id == scenario.keeperID
        })
        let duplicate: Exercise = try XCTUnwrap(exercises.first { (candidate: Exercise) -> Bool in
            return candidate.id == scenario.duplicateID
        })
        keeper.primaryMuscles = [.chest]
        duplicate.primaryMuscles = [.chest]
        try MuscleProvenanceStore.setFlags(customPrimary, for: keeper.id, in: fixContext)
        try MuscleProvenanceStore.setFlags(customPrimary, for: duplicate.id, in: fixContext)
        try fixContext.save()

        let second: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory
        )

        XCTAssertEqual(second.mergedGroups, 1)
        XCTAssertTrue(second.conflicts.isEmpty)
        XCTAssertNil(second.failure)
        XCTAssertTrue(defaults.bool(forKey: ExerciseDuplicateService.mergeFlagKey))

        let verifyContext: ModelContext = makeContext(container)
        let survivors: [Exercise] = try verifyContext.fetch(FetchDescriptor<Exercise>())
        XCTAssertEqual(survivors.count, 1)
        XCTAssertEqual(survivors.first?.id, scenario.keeperID)
    }

    // MARK: - Utilidades de los conflictos

    /// Personaliza la lista principal del duplicado con un contenido distinto
    /// al del ejercicio conservado.
    @discardableResult
    private func customizeDuplicatePrimary(in container: ModelContainer) throws -> UUID {
        let context: ModelContext = makeContext(container)
        let exercises: [Exercise] = try context.fetch(FetchDescriptor<Exercise>())
        let duplicate: Exercise = try XCTUnwrap(exercises.first { (candidate: Exercise) -> Bool in
            return candidate.name == "Bench press"
        })
        duplicate.primaryMuscles = [.upperBack]
        try context.save()
        return duplicate.id
    }
}
