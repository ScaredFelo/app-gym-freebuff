import XCTest
import Foundation
import SwiftData

@testable import AppGym

/// Regresiones de SHOULDER 01.4.3, 01.4.4 y 01.4.5: integridad de
/// `RoutineExercise`, backup completo de la unificación de duplicados y
/// unicidad global de `WorkoutSetLog`.
///
/// Cubre:
/// - la reasignación de `WorkoutSetLog.routineExerciseID` antes de eliminar
///   una aparición duplicada (casos A, B y C de la especificación);
/// - la conservación de la identidad de la aparición única;
/// - la detención segura cuando el destino no es inequívoco;
/// - el contenido completo del JSON (identidades, `routineExerciseID`,
///   procedencia por lista y series históricas) y su ciclo de codificación;
/// - la compatibilidad con copias anteriores sin los campos nuevos;
/// - los fallos de lectura, reasignación, backup y guardado.
///
/// Validación estática: este archivo se ha revisado, pero en el entorno de
/// trabajo (Windows sin Xcode) no se ha compilado ni ejecutado.
@MainActor
final class RoutineExerciseReferenceMergeTests: XCTestCase {

    private struct SimulatedFailure: Error {}

    private struct LogValues {
        let weight: Double
        let reps: Int
        let setNumber: Int?
        let date: Date
    }

    private struct Fixture {
        let keeperID: UUID
        let duplicateID: UUID
        let routineID: UUID
        let sessionID: UUID
        let keeperLinkIDs: [UUID]
        let duplicateLinkIDs: [UUID]
        let keeperFreeLogIDs: [UUID]
        let keeperLinkLogIDs: [UUID]
        let duplicateLogIDs: [[UUID]]
        let recordID: UUID
        let recordSetIDs: [UUID]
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
        let suiteName: String = "RoutineExerciseReferenceMergeTests.\(UUID().uuidString)"
        let defaults: UserDefaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url: URL = FileManager.default.temporaryDirectory
            .appendingPathComponent("RoutineExerciseReferenceMerge-\(UUID().uuidString)", isDirectory: true)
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

    private func backupFiles(in directory: URL) throws -> [URL] {
        return try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles
        )
    }

    private func readBackup(in directory: URL) throws -> ExerciseDuplicateService.Backup {
        let jsonFile: URL = try XCTUnwrap(
            try backupFiles(in: directory).first { (url: URL) -> Bool in
                return url.pathExtension == "json"
            }
        )
        let data: Data = try Data(contentsOf: jsonFile)
        return try ExerciseDuplicateService.decode(data)
    }

    /// Escenario completo y controlable.
    ///
    /// El ejercicio conservado necesita más historial que el duplicado para que
    /// `bestCandidate` lo elija: los registros libres (`routineExerciseID`
    /// nulo) permiten darle historial cuando la rutina no contiene su
    /// aparición. Así los casos B y C se prueban con la identidad correcta.
    private func makeFixture(
        in container: ModelContainer,
        keeperAppearances: Int = 1,
        duplicateAppearances: Int = 1,
        duplicateSortOrders: [Int]? = nil,
        keeperLogsPerAppearance: Int = 3,
        keeperFreeLogs: Int = 0,
        duplicateLogsPerAppearance: [Int] = [2],
        keeperProvenance: MuscleClassificationProvenance = .none,
        duplicateProvenance: MuscleClassificationProvenance = .none,
        keeperPrimary: [MuscleGroup] = [.chest],
        keeperSecondary: [MuscleGroup] = [.triceps],
        duplicatePrimary: [MuscleGroup] = [.chest],
        duplicateSecondary: [MuscleGroup] = [.triceps],
        sessionSetCount: Int = 1,
        routineSortOrder: Int = 0,
        duplicateDefaultSets: Int = 4,
        duplicateTargetRepsMin: Int = 5,
        duplicateTargetRepsMax: Int = 7,
        duplicateDefaultWeight: Double = 62.5,
        duplicateRestSeconds: Int = 150,
        duplicateNotes: String = "nota conservada",
        duplicateHasCustomRest: Bool = true,
        duplicateDefaultSetsPerAppearance: [Int]? = nil
    ) throws -> Fixture {
        let context: ModelContext = makeContext(container)

        let keeper: Exercise = Exercise(
            name: "Press banca",
            muscleGroup: keeperPrimary.first ?? .chest,
            targetRepsMin: 6,
            targetRepsMax: 8,
            primaryMuscles: keeperPrimary,
            secondaryMuscles: keeperSecondary,
            catalogPrimaryMusclesText: "Pecho",
            catalogSecondaryMusclesText: "Tríceps"
        )
        let duplicate: Exercise = Exercise(
            name: "Bench press",
            muscleGroup: duplicatePrimary.first ?? .chest,
            targetRepsMin: 6,
            targetRepsMax: 8,
            primaryMuscles: duplicatePrimary,
            secondaryMuscles: duplicateSecondary,
            catalogPrimaryMusclesText: "Pecho",
            catalogSecondaryMusclesText: "Tríceps"
        )
        keeper.whyGoodExercise = "Guía del conservado"
        keeper.whyBadExercise = "Aviso del conservado"
        keeper.whenRecommended = "Recomendado para fuerza"
        keeper.whenNotRecommended = "Evitar con molestias"
        duplicate.whyGoodExercise = "Guía del duplicado"
        duplicate.whyBadExercise = "Aviso del duplicado"
        duplicate.whenRecommended = "Recomendado para hipertrofia"
        duplicate.whenNotRecommended = "Evitar con fatiga"

        context.insert(keeper)
        context.insert(duplicate)

        let session: WorkoutSession = WorkoutSession(
            startDate: Date(timeIntervalSince1970: 1_700_000_000),
            endDate: Date(timeIntervalSince1970: 1_700_003_600),
            totalVolumeKg: 1_234.5,
            routineName: "PECHO"
        )
        context.insert(session)

        let routine: Routine = Routine(name: "PECHO", sortOrder: routineSortOrder, source: .manual)
        context.insert(routine)

        var keeperLinks: [RoutineExercise] = []
        var keeperLinkIDs: [UUID] = []
        for index in 0..<keeperAppearances {
            let link: RoutineExercise = RoutineExercise(
                exercise: keeper,
                defaultSets: 4,
                targetRepsMin: 5,
                targetRepsMax: 7,
                sortOrder: index,
                defaultWeight: 62.5,
                restSeconds: 150,
                notes: "nota conservada",
                hasCustomRest: true
            )
            context.insert(link)
            keeperLinks.append(link)
            keeperLinkIDs.append(link.id)
        }

        let orders: [Int] = duplicateSortOrders ?? (0..<duplicateAppearances).map { (index: Int) -> Int in
            return 10 + index
        }
        var duplicateLinks: [RoutineExercise] = []
        var duplicateLinkIDs: [UUID] = []
        for index in 0..<duplicateAppearances {
            let sortOrder: Int = orders.indices.contains(index) ? orders[index] : 10 + index
            let perAppearanceSets: Int? = duplicateDefaultSetsPerAppearance.flatMap { (values: [Int]) -> Int? in
                return values.indices.contains(index) ? values[index] : nil
            }
            let link: RoutineExercise = RoutineExercise(
                exercise: duplicate,
                defaultSets: perAppearanceSets ?? duplicateDefaultSets,
                targetRepsMin: duplicateTargetRepsMin,
                targetRepsMax: duplicateTargetRepsMax,
                sortOrder: sortOrder,
                defaultWeight: duplicateDefaultWeight,
                restSeconds: duplicateRestSeconds,
                notes: duplicateNotes,
                hasCustomRest: duplicateHasCustomRest
            )
            context.insert(link)
            duplicateLinks.append(link)
            duplicateLinkIDs.append(link.id)
        }
        routine.exercises = keeperLinks + duplicateLinks
        try context.save()

        var allLogs: [WorkoutSetLog] = []
        var keeperFreeLogIDs: [UUID] = []
        var keeperLinkLogIDs: [UUID] = []
        var duplicateLogIDs: [[UUID]] = []

        for index in 0..<keeperFreeLogs {
            let log: WorkoutSetLog = WorkoutSetLog(
                date: session.startDate.addingTimeInterval(Double(index) * 300.0),
                workoutStartDate: session.startDate,
                weight: 55.0,
                reps: 10,
                targetRepsMin: 6,
                targetRepsMax: 8,
                isCompleted: true,
                setNumber: index + 1,
                exercise: keeper,
                session: session
            )
            context.insert(log)
            allLogs.append(log)
            keeperFreeLogIDs.append(log.id)
        }

        for link in keeperLinks {
            for index in 0..<keeperLogsPerAppearance {
                let log: WorkoutSetLog = WorkoutSetLog(
                    date: session.startDate.addingTimeInterval(Double(index) * 600.0),
                    workoutStartDate: session.startDate,
                    weight: 60.0,
                    reps: 8,
                    targetRepsMin: 6,
                    targetRepsMax: 8,
                    isCompleted: true,
                    routineExerciseID: link.id,
                    setNumber: index + 1,
                    exercise: keeper,
                    session: session
                )
                context.insert(log)
                allLogs.append(log)
                keeperLinkLogIDs.append(log.id)
            }
        }

        for (index, link) in duplicateLinks.enumerated() {
            let count: Int = duplicateLogsPerAppearance.indices.contains(index)
                ? duplicateLogsPerAppearance[index]
                : 0
            var ids: [UUID] = []
            for setIndex in 0..<count {
                let log: WorkoutSetLog = WorkoutSetLog(
                    date: session.startDate.addingTimeInterval(Double(setIndex) * 420.0),
                    workoutStartDate: session.startDate,
                    weight: 80.0 + Double(setIndex) * 2.5,
                    reps: 5,
                    targetRepsMin: 6,
                    targetRepsMax: 8,
                    isCompleted: true,
                    routineExerciseID: link.id,
                    setNumber: setIndex + 1,
                    exercise: duplicate,
                    session: session
                )
                context.insert(log)
                allLogs.append(log)
                ids.append(log.id)
            }
            duplicateLogIDs.append(ids)
        }
        session.setsCompleted = allLogs

        let recordID: UUID = UUID()
        let sets: [WorkoutSetRecord] = (0..<sessionSetCount).map { (index: Int) -> WorkoutSetRecord in
            return WorkoutSetRecord(
                setNumber: index + 1,
                weight: 80.0 + Double(index) * 2.5,
                reps: 5 + index,
                setCompletedTime: session.startDate.addingTimeInterval(Double(index + 1) * 300.0),
                restDuration: index == sessionSetCount - 1 ? 0 : 120.0
            )
        }
        session.exerciseRecords = [
            WorkoutExerciseRecord(
                id: recordID,
                exerciseID: duplicate.id,
                exerciseName: "Bench press",
                exerciseStartTime: session.startDate,
                exerciseEndTime: session.startDate.addingTimeInterval(900.0),
                sets: sets
            )
        ]

        try MuscleProvenanceStore.setFlags(keeperProvenance, for: keeper.id, in: context)
        try MuscleProvenanceStore.setFlags(duplicateProvenance, for: duplicate.id, in: context)
        try context.save()

        return Fixture(
            keeperID: keeper.id,
            duplicateID: duplicate.id,
            routineID: routine.id,
            sessionID: session.id,
            keeperLinkIDs: keeperLinkIDs,
            duplicateLinkIDs: duplicateLinkIDs,
            keeperFreeLogIDs: keeperFreeLogIDs,
            keeperLinkLogIDs: keeperLinkLogIDs,
            duplicateLogIDs: duplicateLogIDs,
            recordID: recordID,
            recordSetIDs: sets.map { (set: WorkoutSetRecord) -> UUID in return set.id }
        )
    }

    /// Estado intacto tras una fusión abortada: dos ejercicios, las mismas
    /// apariciones, los mismos registros y la bandera sin marcar.
    private func assertIntact(
        _ fixture: Fixture,
        expectedLinkCount: Int,
        expectedLogCount: Int,
        defaults: UserDefaults,
        in container: ModelContainer,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let context: ModelContext = makeContext(container)

        let exercises: [Exercise] = try context.fetch(FetchDescriptor<Exercise>())
        XCTAssertEqual(exercises.count, 2, file: file, line: line)
        XCTAssertTrue(
            exercises.contains { (item: Exercise) -> Bool in return item.id == fixture.keeperID },
            "El ejercicio conservado ha desaparecido",
            file: file,
            line: line
        )
        XCTAssertTrue(
            exercises.contains { (item: Exercise) -> Bool in return item.id == fixture.duplicateID },
            "El duplicado se ha eliminado",
            file: file,
            line: line
        )

        let routines: [Routine] = try context.fetch(FetchDescriptor<Routine>())
        let routine: Routine = try XCTUnwrap(routines.first, file: file, line: line)
        XCTAssertEqual(routine.exercises.count, expectedLinkCount, file: file, line: line)

        let links: [RoutineExercise] = try context.fetch(FetchDescriptor<RoutineExercise>())
        XCTAssertEqual(links.count, expectedLinkCount, file: file, line: line)

        let logs: [WorkoutSetLog] = try context.fetch(FetchDescriptor<WorkoutSetLog>())
        XCTAssertEqual(logs.count, expectedLogCount, file: file, line: line)

        for (index, linkID) in fixture.duplicateLinkIDs.enumerated() {
            let expected: Int = fixture.duplicateLogIDs.indices.contains(index)
                ? fixture.duplicateLogIDs[index].count
                : 0
            let actual: Int = logs.filter { (log: WorkoutSetLog) -> Bool in
                return log.routineExerciseID == linkID
            }.count
            XCTAssertEqual(actual, expected, file: file, line: line)
        }

        XCTAssertFalse(
            defaults.bool(forKey: ExerciseDuplicateService.mergeFlagKey),
            "La bandera de unificación no puede marcarse sin completar la fusión",
            file: file,
            line: line
        )
    }

    // MARK: - A. Referencias de RoutineExercise

    func testA1BothAppearancesReassignEveryLogBeforeDeleting() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(
            in: container,
            keeperAppearances: 1,
            duplicateAppearances: 1,
            keeperLogsPerAppearance: 3,
            duplicateLogsPerAppearance: [2]
        )

        let beforeContext: ModelContext = makeContext(container)
        let beforeLogs: [WorkoutSetLog] = try beforeContext.fetch(FetchDescriptor<WorkoutSetLog>())
        let beforeByID: [UUID: LogValues] = Dictionary(uniqueKeysWithValues: beforeLogs.map { (log: WorkoutSetLog) -> (UUID, LogValues) in
            return (log.id, LogValues(weight: log.weight, reps: log.reps, setNumber: log.setNumber, date: log.date))
        })

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )

        XCTAssertEqual(report.mergedGroups, 1)
        XCTAssertNil(report.failure)
        XCTAssertTrue(report.conflicts.isEmpty)

        let context: ModelContext = makeContext(container)
        let routines: [Routine] = try context.fetch(FetchDescriptor<Routine>())
        let routine: Routine = try XCTUnwrap(routines.first)
        XCTAssertEqual(routine.exercises.count, 1)
        let link: RoutineExercise = try XCTUnwrap(routine.exercises.first)
        XCTAssertEqual(link.id, fixture.keeperLinkIDs[0])
        XCTAssertEqual(link.exercise?.id, fixture.keeperID)
        XCTAssertEqual(link.defaultSets, 4)
        XCTAssertEqual(link.notes, "nota conservada")

        let logs: [WorkoutSetLog] = try context.fetch(FetchDescriptor<WorkoutSetLog>())
        XCTAssertEqual(logs.count, 5)
        for log in logs {
            XCTAssertEqual(log.routineExerciseID, fixture.keeperLinkIDs[0])
            let previous = try XCTUnwrap(beforeByID[log.id])
            XCTAssertEqual(log.weight, previous.weight)
            XCTAssertEqual(log.reps, previous.reps)
            XCTAssertEqual(log.setNumber, previous.setNumber)
            XCTAssertEqual(log.date, previous.date)
        }
        XCTAssertEqual(
            Set(logs.map { (log: WorkoutSetLog) -> UUID in return log.id }),
            Set(fixture.keeperFreeLogIDs + fixture.keeperLinkLogIDs + fixture.duplicateLogIDs.flatMap { $0 })
        )
    }

    func testA2SingleDuplicateAppearanceKeepsItsIdentityAndLogs() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(
            in: container,
            keeperAppearances: 0,
            keeperLogsPerAppearance: 0,
            keeperFreeLogs: 3,
            duplicateAppearances: 1,
            duplicateLogsPerAppearance: [2]
        )

        let beforeContext: ModelContext = makeContext(container)
        let beforeLink: RoutineExercise = try XCTUnwrap(
            try beforeContext.fetch(FetchDescriptor<RoutineExercise>()).first
        )
        let configuration = (
            beforeLink.defaultSets,
            beforeLink.targetRepsMin,
            beforeLink.targetRepsMax,
            beforeLink.sortOrder,
            beforeLink.defaultWeight,
            beforeLink.restSeconds,
            beforeLink.notes,
            beforeLink.hasCustomRest
        )

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )
        XCTAssertEqual(report.mergedGroups, 1)
        XCTAssertNil(report.failure)

        let context: ModelContext = makeContext(container)
        let links: [RoutineExercise] = try context.fetch(FetchDescriptor<RoutineExercise>())
        XCTAssertEqual(links.count, 1)
        let link: RoutineExercise = try XCTUnwrap(links.first)
        XCTAssertEqual(link.id, fixture.duplicateLinkIDs[0])
        XCTAssertEqual(link.exercise?.id, fixture.keeperID)
        XCTAssertEqual(link.defaultSets, configuration.0)
        XCTAssertEqual(link.targetRepsMin, configuration.1)
        XCTAssertEqual(link.targetRepsMax, configuration.2)
        XCTAssertEqual(link.sortOrder, configuration.3)
        XCTAssertEqual(link.defaultWeight, configuration.4)
        XCTAssertEqual(link.restSeconds, configuration.5)
        XCTAssertEqual(link.notes, configuration.6)
        XCTAssertEqual(link.hasCustomRest, configuration.7)

        let logs: [WorkoutSetLog] = try context.fetch(FetchDescriptor<WorkoutSetLog>())
        XCTAssertEqual(logs.count, 5)
        let linked: [WorkoutSetLog] = logs.filter { (log: WorkoutSetLog) -> Bool in
            return log.routineExerciseID != nil
        }
        XCTAssertEqual(linked.count, 2)
        for log in linked {
            XCTAssertEqual(log.routineExerciseID, fixture.duplicateLinkIDs[0])
        }
        XCTAssertEqual(Set(linked.map { (log: WorkoutSetLog) -> UUID in return log.id }), Set(fixture.duplicateLogIDs[0]))
    }

    func testA3MultipleDuplicateAppearancesCollapseIntoOne() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(
            in: container,
            keeperAppearances: 0,
            keeperLogsPerAppearance: 0,
            keeperFreeLogs: 4,
            duplicateAppearances: 2,
            duplicateSortOrders: [0, 1],
            duplicateLogsPerAppearance: [2, 1]
        )

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )
        XCTAssertEqual(report.mergedGroups, 1)
        XCTAssertNil(report.failure)

        let context: ModelContext = makeContext(container)
        let routines: [Routine] = try context.fetch(FetchDescriptor<Routine>())
        let routine: Routine = try XCTUnwrap(routines.first)
        XCTAssertEqual(routine.exercises.count, 1)
        let link: RoutineExercise = try XCTUnwrap(routine.exercises.first)
        XCTAssertEqual(link.id, fixture.duplicateLinkIDs[0])
        XCTAssertEqual(link.exercise?.id, fixture.keeperID)

        let links: [RoutineExercise] = try context.fetch(FetchDescriptor<RoutineExercise>())
        XCTAssertEqual(links.count, 1)
        XCTAssertFalse(links.contains { (item: RoutineExercise) -> Bool in
            return item.id == fixture.duplicateLinkIDs[1]
        })

        let logs: [WorkoutSetLog] = try context.fetch(FetchDescriptor<WorkoutSetLog>())
        let linked: [WorkoutSetLog] = logs.filter { (log: WorkoutSetLog) -> Bool in
            return log.routineExerciseID != nil
        }
        XCTAssertEqual(linked.count, 3)
        for log in linked {
            XCTAssertEqual(log.routineExerciseID, fixture.duplicateLinkIDs[0])
        }
        XCTAssertEqual(
            Set(linked.map { (log: WorkoutSetLog) -> UUID in return log.id }),
            Set(fixture.duplicateLogIDs.flatMap { $0 })
        )
    }

    func testA4DuplicateWithoutLogsIsRemovedAfterTheCheck() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(
            in: container,
            keeperAppearances: 1,
            duplicateAppearances: 1,
            keeperLogsPerAppearance: 3,
            duplicateLogsPerAppearance: [0]
        )
        let defaults: UserDefaults = makeDefaults()

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory
        )
        XCTAssertEqual(report.mergedGroups, 1)
        XCTAssertNil(report.failure)

        let context: ModelContext = makeContext(container)
        let links: [RoutineExercise] = try context.fetch(FetchDescriptor<RoutineExercise>())
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(links.first?.id, fixture.keeperLinkIDs[0])
        XCTAssertFalse(links.contains { (item: RoutineExercise) -> Bool in
            return item.id == fixture.duplicateLinkIDs[0]
        })

        let logs: [WorkoutSetLog] = try context.fetch(FetchDescriptor<WorkoutSetLog>())
        XCTAssertEqual(logs.count, 3)
        XCTAssertTrue(logs.allSatisfy { (log: WorkoutSetLog) -> Bool in
            return log.routineExerciseID == fixture.keeperLinkIDs[0]
        })
        XCTAssertTrue(defaults.bool(forKey: ExerciseDuplicateService.mergeFlagKey))
    }

    func testA5AmbiguousKeeperAbortsWithoutDeletingAnything() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(
            in: container,
            keeperAppearances: 2,
            duplicateAppearances: 1,
            keeperLogsPerAppearance: 3,
            duplicateLogsPerAppearance: [2]
        )
        let defaults: UserDefaults = makeDefaults()

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory
        )

        XCTAssertNotNil(report.failure)
        XCTAssertEqual(report.mergedGroups, 0)
        try assertIntact(
            fixture,
            expectedLinkCount: 3,
            expectedLogCount: 8,
            defaults: defaults,
            in: container
        )
    }

    func testA6AmbiguousDuplicateSurvivorAbortsWithoutDeletingAnything() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(
            in: container,
            keeperAppearances: 0,
            keeperLogsPerAppearance: 0,
            keeperFreeLogs: 3,
            duplicateAppearances: 2,
            duplicateSortOrders: [0, 0],
            duplicateLogsPerAppearance: [1, 1]
        )
        let defaults: UserDefaults = makeDefaults()

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory
        )

        XCTAssertNotNil(report.failure)
        XCTAssertEqual(report.mergedGroups, 0)
        try assertIntact(
            fixture,
            expectedLinkCount: 2,
            expectedLogCount: 5,
            defaults: defaults,
            in: container
        )
    }

    func testA7TwoDifferentDuplicatesInOneRoutineKeepASingleAppearance() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let context: ModelContext = makeContext(container)

        let keeper: Exercise = Exercise(
            name: "Press banca",
            muscleGroup: .chest,
            targetRepsMin: 6,
            targetRepsMax: 8,
            primaryMuscles: [.chest],
            secondaryMuscles: [.triceps],
            catalogPrimaryMusclesText: "Pecho",
            catalogSecondaryMusclesText: "Tríceps"
        )
        let firstDuplicate: Exercise = Exercise(
            name: "Bench press",
            muscleGroup: .chest,
            targetRepsMin: 6,
            targetRepsMax: 8,
            primaryMuscles: [.chest],
            secondaryMuscles: [.triceps],
            catalogPrimaryMusclesText: "Pecho",
            catalogSecondaryMusclesText: "Tríceps"
        )
        let secondDuplicate: Exercise = Exercise(
            name: "Press de banca",
            muscleGroup: .chest,
            targetRepsMin: 6,
            targetRepsMax: 8,
            primaryMuscles: [.chest],
            secondaryMuscles: [.triceps],
            catalogPrimaryMusclesText: "Pecho",
            catalogSecondaryMusclesText: "Tríceps"
        )
        context.insert(keeper)
        context.insert(firstDuplicate)
        context.insert(secondDuplicate)

        let session: WorkoutSession = WorkoutSession(routineName: "PECHO")
        context.insert(session)
        try context.save()

        let routine: Routine = Routine(name: "PECHO", source: .manual)
        context.insert(routine)
        let firstLink: RoutineExercise = RoutineExercise(exercise: firstDuplicate, sortOrder: 0)
        let secondLink: RoutineExercise = RoutineExercise(exercise: secondDuplicate, sortOrder: 1)
        context.insert(firstLink)
        context.insert(secondLink)
        routine.exercises = [firstLink, secondLink]
        try context.save()

        let keeperID: UUID = keeper.id
        let firstDuplicateID: UUID = firstDuplicate.id
        let secondDuplicateID: UUID = secondDuplicate.id
        let firstLinkID: UUID = firstLink.id
        let secondLinkID: UUID = secondLink.id

        var allLogs: [WorkoutSetLog] = []
        for index in 0..<4 {
            let log: WorkoutSetLog = WorkoutSetLog(
                weight: 50.0,
                reps: 10,
                isCompleted: true,
                setNumber: index + 1,
                exercise: keeper,
                session: session
            )
            context.insert(log)
            allLogs.append(log)
        }
        for (link, count) in [(firstLink, 2), (secondLink, 1)] {
            for index in 0..<count {
                let log: WorkoutSetLog = WorkoutSetLog(
                    weight: 80.0,
                    reps: 5,
                    isCompleted: true,
                    routineExerciseID: link.id,
                    setNumber: index + 1,
                    exercise: link.exercise,
                    session: session
                )
                context.insert(log)
                allLogs.append(log)
            }
        }
        session.setsCompleted = allLogs
        try context.save()

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )
        XCTAssertEqual(report.mergedGroups, 1)
        XCTAssertNil(report.failure)

        let verifyContext: ModelContext = makeContext(container)
        let exercises: [Exercise] = try verifyContext.fetch(FetchDescriptor<Exercise>())
        XCTAssertEqual(exercises.count, 1)
        XCTAssertEqual(exercises.first?.id, keeperID)
        XCTAssertFalse(exercises.contains { (item: Exercise) -> Bool in
            return item.id == firstDuplicateID || item.id == secondDuplicateID
        })

        let links: [RoutineExercise] = try verifyContext.fetch(FetchDescriptor<RoutineExercise>())
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(links.first?.id, firstLinkID)
        XCTAssertEqual(links.first?.exercise?.id, keeperID)
        XCTAssertFalse(links.contains { (item: RoutineExercise) -> Bool in
            return item.id == secondLinkID
        })

        let logs: [WorkoutSetLog] = try verifyContext.fetch(FetchDescriptor<WorkoutSetLog>())
        let linked: [WorkoutSetLog] = logs.filter { (log: WorkoutSetLog) -> Bool in
            return log.routineExerciseID != nil
        }
        XCTAssertEqual(linked.count, 3)
        XCTAssertTrue(linked.allSatisfy { (log: WorkoutSetLog) -> Bool in
            return log.routineExerciseID == firstLinkID
        })
    }

    // MARK: - B. Integridad del backup

    func testB1BackupKeepsRoutineExerciseIdentitiesAndLogReferences() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)

        _ = merge(container: container, defaults: makeDefaults(), directory: directory)

        let backup: ExerciseDuplicateService.Backup = try readBackup(in: directory)
        XCTAssertEqual(backup.version, 5)
        XCTAssertNil(backup.sharedLogs)
        let group: ExerciseDuplicateService.BackupGroup = try XCTUnwrap(backup.groups.first)
        XCTAssertEqual(group.kept.id, fixture.keeperID)
        let removed: ExerciseDuplicateService.BackupExercise = try XCTUnwrap(group.removed.first)
        XCTAssertEqual(removed.id, fixture.duplicateID)

        XCTAssertEqual(
            Set(group.kept.routines.compactMap { (entry: ExerciseDuplicateService.BackupRoutineEntry) -> UUID? in
                return entry.routineExerciseID
            }),
            Set([fixture.keeperLinkIDs[0]])
        )
        XCTAssertEqual(
            Set(removed.routines.compactMap { (entry: ExerciseDuplicateService.BackupRoutineEntry) -> UUID? in
                return entry.routineExerciseID
            }),
            Set([fixture.duplicateLinkIDs[0]])
        )

        XCTAssertEqual(group.kept.logs.count, 3)
        XCTAssertTrue(group.kept.logs.allSatisfy { (log: ExerciseDuplicateService.BackupLog) -> Bool in
            return log.routineExerciseID == fixture.keeperLinkIDs[0]
        })
        XCTAssertEqual(removed.logs.count, 2)
        XCTAssertTrue(removed.logs.allSatisfy { (log: ExerciseDuplicateService.BackupLog) -> Bool in
            return log.routineExerciseID == fixture.duplicateLinkIDs[0]
        })
        XCTAssertEqual(
            Set(removed.logs.map { (log: ExerciseDuplicateService.BackupLog) -> UUID in return log.id }),
            Set(fixture.duplicateLogIDs[0])
        )
    }

    func testB2BackupKeepsFullSessionRecords() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container, sessionSetCount: 2)

        _ = merge(container: container, defaults: makeDefaults(), directory: directory)

        let backup: ExerciseDuplicateService.Backup = try readBackup(in: directory)
        let group: ExerciseDuplicateService.BackupGroup = try XCTUnwrap(backup.groups.first)
        let removed: ExerciseDuplicateService.BackupExercise = try XCTUnwrap(group.removed.first)
        let record: ExerciseDuplicateService.BackupSessionRecord = try XCTUnwrap(removed.sessionRecords.first)

        XCTAssertEqual(record.recordID, fixture.recordID)
        XCTAssertEqual(record.exerciseID, fixture.duplicateID)
        XCTAssertEqual(record.exerciseName, "Bench press")
        XCTAssertEqual(record.sessionID, fixture.sessionID)
        XCTAssertEqual(record.startDate, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(record.endDate, Date(timeIntervalSince1970: 1_700_003_600))
        XCTAssertEqual(record.routineName, "PECHO")
        XCTAssertEqual(record.totalVolumeKg, 1_234.5)
        XCTAssertEqual(record.exerciseStartTime, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(record.exerciseEndTime, Date(timeIntervalSince1970: 1_700_000_900))
        XCTAssertEqual(record.sets, 2)

        let setRecords: [ExerciseDuplicateService.BackupSetRecord] = try XCTUnwrap(record.setRecords)
        XCTAssertEqual(setRecords.map { (set: ExerciseDuplicateService.BackupSetRecord) -> UUID in return set.id }, fixture.recordSetIDs)
        XCTAssertEqual(setRecords[0].setNumber, 1)
        XCTAssertEqual(setRecords[0].weight, 80.0)
        XCTAssertEqual(setRecords[0].reps, 5)
        XCTAssertEqual(setRecords[0].restDuration, 120.0)
        XCTAssertEqual(setRecords[1].setNumber, 2)
        XCTAssertEqual(setRecords[1].weight, 82.5)
        XCTAssertEqual(setRecords[1].reps, 6)
        XCTAssertEqual(setRecords[1].restDuration, 0.0)
    }

    func testB3BackupKeepsIndependentProvenanceAndEmptyCustomLists() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(
            in: container,
            keeperProvenance: MuscleClassificationProvenance(hasCustomPrimary: true),
            duplicateProvenance: MuscleClassificationProvenance(hasCustomSecondary: true),
            keeperPrimary: [],
            duplicateSecondary: []
        )

        _ = merge(container: container, defaults: makeDefaults(), directory: directory)

        let backup: ExerciseDuplicateService.Backup = try readBackup(in: directory)
        let group: ExerciseDuplicateService.BackupGroup = try XCTUnwrap(backup.groups.first)
        XCTAssertEqual(group.kept.id, fixture.keeperID)
        XCTAssertEqual(group.kept.whyGoodExercise, "Guía del conservado")
        XCTAssertEqual(group.kept.whenNotRecommended, "Evitar con molestias")

        XCTAssertEqual(group.kept.hasCustomPrimaryMuscles, true)
        XCTAssertEqual(group.kept.hasCustomSecondaryMuscles, false)
        XCTAssertTrue(group.kept.primaryMuscles.isEmpty)

        let removed: ExerciseDuplicateService.BackupExercise = try XCTUnwrap(group.removed.first)
        XCTAssertEqual(removed.whyBadExercise, "Aviso del duplicado")
        XCTAssertEqual(removed.whenRecommended, "Recomendado para hipertrofia")
        XCTAssertEqual(removed.hasCustomPrimaryMuscles, false)
        XCTAssertEqual(removed.hasCustomSecondaryMuscles, true)
        XCTAssertTrue(removed.secondaryMuscles.isEmpty)
    }

    func testB4BackupKeepsTheWholeRoutineWithItsOrder() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container, routineSortOrder: 7)

        _ = merge(container: container, defaults: makeDefaults(), directory: directory)

        let backup: ExerciseDuplicateService.Backup = try readBackup(in: directory)
        let routine: ExerciseDuplicateService.BackupRoutine = try XCTUnwrap(backup.routines?.first)
        XCTAssertEqual(routine.id, fixture.routineID)
        XCTAssertEqual(routine.name, "PECHO")
        XCTAssertEqual(routine.sortOrder, 7)
        XCTAssertTrue(routine.isTemplate)
        XCTAssertFalse(routine.isArchived)
        XCTAssertEqual(routine.source, RoutineSource.manual.rawValue)
        XCTAssertEqual(routine.entries.count, 2)

        let first: ExerciseDuplicateService.BackupRoutineEntry = routine.entries[0]
        XCTAssertEqual(first.routineExerciseID, fixture.keeperLinkIDs[0])
        XCTAssertEqual(first.exerciseID, fixture.keeperID)
        XCTAssertEqual(first.routineID, fixture.routineID)
        XCTAssertEqual(first.routineName, "PECHO")
        XCTAssertEqual(first.defaultSets, 4)
        XCTAssertEqual(first.targetRepsMin, 5)
        XCTAssertEqual(first.targetRepsMax, 7)
        XCTAssertEqual(first.sortOrder, 0)
        XCTAssertEqual(first.defaultWeight, 62.5)
        XCTAssertEqual(first.restSeconds, 150)
        XCTAssertEqual(first.notes, "nota conservada")
        XCTAssertEqual(first.hasCustomRest, true)
        XCTAssertEqual(routine.entries[1].routineExerciseID, fixture.duplicateLinkIDs[0])
    }

    func testB5BackupRoundTripMatchesThePreviousState() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)
        _ = fixture

        let beforeContext: ModelContext = makeContext(container)
        let beforeLogs: [WorkoutSetLog] = try beforeContext.fetch(FetchDescriptor<WorkoutSetLog>())
        let beforeLinks: [RoutineExercise] = try beforeContext.fetch(FetchDescriptor<RoutineExercise>())

        _ = merge(container: container, defaults: makeDefaults(), directory: directory)

        let backup: ExerciseDuplicateService.Backup = try readBackup(in: directory)
        let encoded: Data = try ExerciseDuplicateService.encode(backup)
        let decoded: ExerciseDuplicateService.Backup = try ExerciseDuplicateService.decode(encoded)

        XCTAssertEqual(decoded.groups.count, backup.groups.count)
        XCTAssertEqual(decoded.routines?.count, backup.routines?.count)

        let allBackupLogs: [ExerciseDuplicateService.BackupLog] = decoded.groups.flatMap { (group: ExerciseDuplicateService.BackupGroup) -> [ExerciseDuplicateService.BackupLog] in
            var result: [ExerciseDuplicateService.BackupLog] = group.kept.logs
            for item in group.removed {
                result.append(contentsOf: item.logs)
            }
            return result
        }
        XCTAssertEqual(allBackupLogs.count, beforeLogs.count)

        for log in allBackupLogs {
            let original: WorkoutSetLog = try XCTUnwrap(beforeLogs.first { (candidate: WorkoutSetLog) -> Bool in
                return candidate.id == log.id
            })
            XCTAssertEqual(log.exerciseID, original.exercise?.id)
            XCTAssertEqual(log.routineExerciseID, original.routineExerciseID)
            XCTAssertEqual(log.weight, original.weight)
            XCTAssertEqual(log.reps, original.reps)
            XCTAssertEqual(log.setNumber, original.setNumber)
            XCTAssertEqual(log.date, original.date)
            XCTAssertEqual(log.workoutStartDate, original.workoutStartDate)
            XCTAssertEqual(log.targetRepsMin, original.targetRepsMin)
            XCTAssertEqual(log.targetRepsMax, original.targetRepsMax)
            XCTAssertEqual(log.isCompleted, original.isCompleted)
            XCTAssertEqual(log.sessionID, original.session?.id)
        }

        let entries: [ExerciseDuplicateService.BackupRoutineEntry] = (decoded.routines ?? []).flatMap { (routine: ExerciseDuplicateService.BackupRoutine) -> [ExerciseDuplicateService.BackupRoutineEntry] in
            return routine.entries
        }
        XCTAssertEqual(
            Set(entries.compactMap { (entry: ExerciseDuplicateService.BackupRoutineEntry) -> UUID? in
                return entry.routineExerciseID
            }),
            Set(beforeLinks.map { (link: RoutineExercise) -> UUID in return link.id })
        )
    }

    // MARK: - C. Compatibilidad con copias antiguas

    func testC1OldBackupWithoutNewFieldsStillDecodes() throws {
        let keptID: UUID = UUID()
        let logID: UUID = UUID()
        let sessionID: UUID = UUID()
        let routineID: UUID = UUID()
        let recordID: UUID = UUID()

        let json: String = """
        {
          "generatedAt": "2026-01-02T03:04:05Z",
          "reason": "copia anterior",
          "totalGroups": 1,
          "totalRemoved": 0,
          "totalLogsMoved": 1,
          "summary": ["«Press banca»"],
          "groups": [
            {
              "canonicalName": "press banca plano",
              "keptName": "Press banca",
              "finalName": "Press banca plano",
              "kept": {
                "id": "\(keptID.uuidString)",
                "name": "Press banca",
                "muscleGroup": "chest",
                "equipment": "olympicBar",
                "requiresStraps": false,
                "hasCustomRequiresStraps": false,
                "isCompound": true,
                "targetReps": "6-8",
                "primaryMuscles": ["chest"],
                "secondaryMuscles": ["triceps"],
                "notes": "",
                "logs": [
                  {
                    "id": "\(logID.uuidString)",
                    "date": "2026-01-02T03:04:05Z",
                    "weight": 80.0,
                    "reps": 5,
                    "setNumber": 1,
                    "isCompleted": true,
                    "sessionID": "\(sessionID.uuidString)"
                  }
                ],
                "routines": [
                  {
                    "routineID": "\(routineID.uuidString)",
                    "routineName": "PECHO",
                    "defaultSets": 3,
                    "targetRepsMin": 8,
                    "targetRepsMax": 12,
                    "sortOrder": 0,
                    "defaultWeight": 0.0
                  }
                ],
                "sessionRecords": [
                  {
                    "sessionID": "\(sessionID.uuidString)",
                    "startDate": "2026-01-02T03:04:05Z",
                    "recordID": "\(recordID.uuidString)",
                    "exerciseName": "Press banca",
                    "sets": 2
                  }
                ]
              },
              "removed": []
            }
          ]
        }
        """

        let data: Data = try XCTUnwrap(json.data(using: .utf8))
        let backup: ExerciseDuplicateService.Backup = try ExerciseDuplicateService.decode(data)

        XCTAssertNil(backup.version)
        XCTAssertNil(backup.routines)
        let group: ExerciseDuplicateService.BackupGroup = try XCTUnwrap(backup.groups.first)
        XCTAssertEqual(group.kept.id, keptID)
        XCTAssertEqual(group.kept.logs.count, 1)
        XCTAssertEqual(group.kept.logs.first?.weight, 80.0)
        XCTAssertNil(group.kept.logs.first?.routineExerciseID)
        XCTAssertNil(group.kept.logs.first?.exerciseID)
        XCTAssertNil(group.kept.routines.first?.routineExerciseID)
        XCTAssertNil(group.kept.sessionRecords.first?.setRecords)
        XCTAssertNil(group.kept.sessionRecords.first?.exerciseID)
        XCTAssertNil(group.kept.hasCustomPrimaryMuscles)
        XCTAssertEqual(group.kept.sessionRecords.first?.sets, 2)
    }

    func testC2CurrentBackupRoundTripsWithTheNewFields() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try makeFixture(in: container, sessionSetCount: 2)

        _ = merge(container: container, defaults: makeDefaults(), directory: directory)

        let backup: ExerciseDuplicateService.Backup = try readBackup(in: directory)
        XCTAssertEqual(backup.version, 5)
        XCTAssertEqual(backup.routines?.count, 1)
        XCTAssertNil(backup.sharedLogs)

        let data: Data = try ExerciseDuplicateService.encode(backup)
        let decoded: ExerciseDuplicateService.Backup = try ExerciseDuplicateService.decode(data)
        XCTAssertEqual(decoded.version, 5)
        XCTAssertEqual(decoded.groups.count, backup.groups.count)
        XCTAssertEqual(decoded.routines?.first?.entries.count, backup.routines?.first?.entries.count)

        let originalLog: ExerciseDuplicateService.BackupLog? = backup.groups.first?.kept.logs.first
        let decodedLog: ExerciseDuplicateService.BackupLog? = decoded.groups.first?.kept.logs.first
        XCTAssertEqual(decodedLog?.id, originalLog?.id)
        XCTAssertEqual(decodedLog?.routineExerciseID, originalLog?.routineExerciseID)

        let originalRecord: ExerciseDuplicateService.BackupSessionRecord? = backup.groups.first?.removed.first?.sessionRecords.first
        let decodedRecord: ExerciseDuplicateService.BackupSessionRecord? = decoded.groups.first?.removed.first?.sessionRecords.first
        XCTAssertEqual(decodedRecord?.setRecords?.count, originalRecord?.setRecords?.count)
        XCTAssertEqual(decodedRecord?.exerciseID, originalRecord?.exerciseID)
    }

    // MARK: - D. Fallos de fusión

    func testD1LogReadFailureAbortsWithoutMerging() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)
        let defaults: UserDefaults = makeDefaults()

        var source: ExerciseDuplicateService.MergeDataSource = ExerciseDuplicateService.MergeDataSource.live
        source.fetchLogs = { (_: ModelContext) throws -> [WorkoutSetLog] in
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
        XCTAssertTrue(try backupFiles(in: directory).isEmpty)
        try assertIntact(fixture, expectedLinkCount: 2, expectedLogCount: 5, defaults: defaults, in: container)
    }

    func testD2ReassignmentFailureLeavesEveryReferenceIntact() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)
        let defaults: UserDefaults = makeDefaults()

        var source: ExerciseDuplicateService.MergeDataSource = ExerciseDuplicateService.MergeDataSource.live
        source.reassignRoutineExercise = { (_: WorkoutSetLog, _: UUID) throws -> Void in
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
        XCTAssertEqual(
            try backupFiles(in: directory).filter { (url: URL) -> Bool in
                return url.pathExtension == "json"
            }.count,
            1
        )
        try assertIntact(fixture, expectedLinkCount: 2, expectedLogCount: 5, defaults: defaults, in: container)
    }

    func testD3SaveFailureRollsBackReassignmentsAndDeletions() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)
        let defaults: UserDefaults = makeDefaults()

        var source: ExerciseDuplicateService.MergeDataSource = ExerciseDuplicateService.MergeDataSource.live
        source.save = { (_: ModelContext) throws -> Void in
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
        try assertIntact(fixture, expectedLinkCount: 2, expectedLogCount: 5, defaults: defaults, in: container)
    }

    func testD4BackupIsWrittenBeforeTheFirstChange() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)
        let defaults: UserDefaults = makeDefaults()

        var observed: Bool = false
        var observedExercises: Int = 0
        var observedLinks: Int = 0
        var observedDuplicateLogs: Int = 0

        var source: ExerciseDuplicateService.MergeDataSource = ExerciseDuplicateService.MergeDataSource.live
        source.writeBackupFile = { (data: Data, url: URL) throws -> Void in
            try data.write(to: url, options: .atomic)

            let check: ModelContext = ModelContext(container)
            check.autosaveEnabled = false
            let exercises: [Exercise] = try check.fetch(FetchDescriptor<Exercise>())
            let routines: [Routine] = try check.fetch(FetchDescriptor<Routine>())
            let logs: [WorkoutSetLog] = try check.fetch(FetchDescriptor<WorkoutSetLog>())

            observed = true
            observedExercises = exercises.count
            observedLinks = routines.first?.exercises.count ?? 0
            observedDuplicateLogs = logs.filter { (log: WorkoutSetLog) -> Bool in
                return log.routineExerciseID == fixture.duplicateLinkIDs[0]
            }.count
        }

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory,
            source: source
        )

        XCTAssertEqual(report.mergedGroups, 1)
        XCTAssertNil(report.failure)
        XCTAssertTrue(observed, "El backup no llegó a escribirse")
        XCTAssertEqual(observedExercises, 2)
        XCTAssertEqual(observedLinks, 2)
        XCTAssertEqual(observedDuplicateLogs, 2)
    }

    func testD5NoLogReferencesADeletedRoutineExercise() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )
        XCTAssertEqual(report.mergedGroups, 1)

        let context: ModelContext = makeContext(container)
        let routines: [Routine] = try context.fetch(FetchDescriptor<Routine>())
        let validIDs: Set<UUID> = Set(routines.flatMap { (routine: Routine) -> [UUID] in
            return routine.exercises.map { (item: RoutineExercise) -> UUID in return item.id }
        })
        XCTAssertFalse(validIDs.contains(fixture.duplicateLinkIDs[0]))

        let logs: [WorkoutSetLog] = try context.fetch(FetchDescriptor<WorkoutSetLog>())
        for log in logs {
            guard let reference: UUID = log.routineExerciseID else { continue }
            XCTAssertTrue(
                validIDs.contains(reference),
                "El registro \(log.id.uuidString) apunta a la aparición inexistente \(reference.uuidString)"
            )
        }
    }

    func testD6ProvenanceWriteFailureRollsBackTheWholeMerge() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)
        let defaults: UserDefaults = makeDefaults()

        // La escritura de procedencia ocurre después de reasignar las
        // referencias y de borrar la aparición y el ejercicio duplicados: si el
        // contexto aislado no fuera propio, esos cambios persistirían.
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
        try assertIntact(fixture, expectedLinkCount: 2, expectedLogCount: 5, defaults: defaults, in: container)

        let context: ModelContext = makeContext(container)
        let links: [RoutineExercise] = try context.fetch(FetchDescriptor<RoutineExercise>())
        XCTAssertTrue(links.contains { (item: RoutineExercise) -> Bool in
            return item.id == fixture.duplicateLinkIDs[0]
        })
    }

    // MARK: - E. Unicidad y atribución del backup de sesiones

    private func readSessionRecords(
        sessionID: UUID,
        in container: ModelContainer
    ) throws -> [WorkoutExerciseRecord] {
        let context: ModelContext = makeContext(container)
        let sessions: [WorkoutSession] = try context.fetch(FetchDescriptor<WorkoutSession>())
        let session: WorkoutSession = try XCTUnwrap(sessions.first { (item: WorkoutSession) -> Bool in
            return item.id == sessionID
        })
        return session.exerciseRecords
    }

    private func updateSessionRecords(
        _ records: [WorkoutExerciseRecord],
        sessionID: UUID,
        in container: ModelContainer
    ) throws {
        let context: ModelContext = makeContext(container)
        let sessions: [WorkoutSession] = try context.fetch(FetchDescriptor<WorkoutSession>())
        let session: WorkoutSession = try XCTUnwrap(sessions.first { (item: WorkoutSession) -> Bool in
            return item.id == sessionID
        })
        session.exerciseRecords = records
        try context.save()
    }

    private func makeSessionRecord(
        exerciseID: UUID?,
        exerciseName: String,
        recordID: UUID = UUID(),
        sets: [WorkoutSetRecord] = [],
        startDate: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> WorkoutExerciseRecord {
        return WorkoutExerciseRecord(
            id: recordID,
            exerciseID: exerciseID,
            exerciseName: exerciseName,
            exerciseStartTime: startDate,
            exerciseEndTime: startDate.addingTimeInterval(600.0),
            sets: sets
        )
    }

    private func makeSetRecord(
        id: UUID = UUID(),
        setNumber: Int = 1,
        weight: Double = 60.0,
        reps: Int = 8
    ) -> WorkoutSetRecord {
        return WorkoutSetRecord(
            id: id,
            setNumber: setNumber,
            weight: weight,
            reps: reps,
            setCompletedTime: Date(timeIntervalSince1970: 1_700_000_100),
            restDuration: 90.0
        )
    }

    private func makeSingleExerciseScenario(
        in container: ModelContainer
    ) throws -> (exerciseID: UUID, sessionID: UUID, recordID: UUID) {
        let context: ModelContext = makeContext(container)
        let exercise: Exercise = Exercise(
            name: "Press banca",
            muscleGroup: .chest,
            targetRepsMin: 6,
            targetRepsMax: 8,
            primaryMuscles: [.chest],
            secondaryMuscles: [.triceps],
            catalogPrimaryMusclesText: "Pecho",
            catalogSecondaryMusclesText: "Tríceps"
        )
        context.insert(exercise)

        let session: WorkoutSession = WorkoutSession(
            startDate: Date(timeIntervalSince1970: 1_700_000_000),
            endDate: Date(timeIntervalSince1970: 1_700_003_600),
            routineName: "PECHO"
        )
        context.insert(session)
        let recordID: UUID = UUID()
        session.exerciseRecords = [
            makeSessionRecord(
                exerciseID: nil,
                exerciseName: "Press banca",
                recordID: recordID
            )
        ]
        try context.save()
        return (exercise.id, session.id, recordID)
    }

    private func assertConfigurationConflict(
        fixture: Fixture,
        container: ModelContainer,
        defaults: UserDefaults,
        directory: URL,
        expectedFields: Set<ExerciseDuplicateService.RoutineConfigurationField>
    ) throws -> ExerciseDuplicateService.DuplicateMergeReport {
        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory
        )

        XCTAssertEqual(report.mergedGroups, 0)
        XCTAssertNil(report.failure)
        XCTAssertEqual(report.configurationConflicts.count, 1)
        XCTAssertFalse(report.isComplete)
        XCTAssertFalse(defaults.bool(forKey: ExerciseDuplicateService.mergeFlagKey))

        let conflict: ExerciseDuplicateService.RoutineConfigurationConflict = try XCTUnwrap(report.configurationConflicts.first)
        XCTAssertEqual(conflict.routineName, "PECHO")
        XCTAssertEqual(conflict.keeperName, "Press banca")
        XCTAssertTrue(conflict.fields.isSuperset(of: expectedFields))

        try assertIntact(
            fixture,
            expectedLinkCount: 2,
            expectedLogCount: 5,
            defaults: defaults,
            in: container
        )

        let notice: ExerciseDuplicateService.DuplicateMergeNotice = try XCTUnwrap(report.notice)
        XCTAssertEqual(notice.title, "CONFIGURACIÓN DE RUTINA SIN RESOLVER")
        XCTAssertTrue(notice.hasConflicts)
        XCTAssertFalse(notice.isFailure)
        return report
    }

    func testE1SessionRecordWithKeeperIDBelongsToKeeperOnly() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)
        let keeperRecordID: UUID = UUID()
        try updateSessionRecords(
            [makeSessionRecord(
                exerciseID: fixture.keeperID,
                exerciseName: "Press banca",
                recordID: keeperRecordID
            )],
            sessionID: fixture.sessionID,
            in: container
        )

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )
        XCTAssertEqual(report.mergedGroups, 1)

        let backup: ExerciseDuplicateService.Backup = try readBackup(in: directory)
        let group: ExerciseDuplicateService.BackupGroup = try XCTUnwrap(backup.groups.first)
        XCTAssertEqual(group.kept.sessionRecords.map { (record: ExerciseDuplicateService.BackupSessionRecord) -> UUID in
            return record.recordID
        }, [keeperRecordID])
        XCTAssertTrue(group.removed.first?.sessionRecords.isEmpty ?? false)
        XCTAssertNil(group.sharedSessionRecords)
    }

    func testE2SessionRecordWithDuplicateIDBelongsToDuplicateOnly() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)

        _ = merge(container: container, defaults: makeDefaults(), directory: directory)

        let backup: ExerciseDuplicateService.Backup = try readBackup(in: directory)
        let group: ExerciseDuplicateService.BackupGroup = try XCTUnwrap(backup.groups.first)
        XCTAssertTrue(group.kept.sessionRecords.isEmpty)
        let removed: ExerciseDuplicateService.BackupExercise = try XCTUnwrap(group.removed.first)
        XCTAssertEqual(removed.sessionRecords.map { (record: ExerciseDuplicateService.BackupSessionRecord) -> UUID in
            return record.recordID
        }, [fixture.recordID])
        XCTAssertNil(group.sharedSessionRecords)
    }

    func testE3SameCanonicalKeyDoesNotDuplicateIdentifiedRecord() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)

        _ = merge(container: container, defaults: makeDefaults(), directory: directory)

        let backup: ExerciseDuplicateService.Backup = try readBackup(in: directory)
        let group: ExerciseDuplicateService.BackupGroup = try XCTUnwrap(backup.groups.first)
        let records: [ExerciseDuplicateService.BackupSessionRecord] = group.kept.sessionRecords
            + group.removed.flatMap { (item: ExerciseDuplicateService.BackupExercise) -> [ExerciseDuplicateService.BackupSessionRecord] in
                return item.sessionRecords
            }
            + (group.sharedSessionRecords ?? [])
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.recordID, fixture.recordID)
    }

    func testE4NilExerciseIDWithSingleCandidateIsAssignedOnce() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let scenario = try makeSingleExerciseScenario(in: container)

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )
        XCTAssertEqual(report.mergedGroups, 1)

        let backup: ExerciseDuplicateService.Backup = try readBackup(in: directory)
        let group: ExerciseDuplicateService.BackupGroup = try XCTUnwrap(backup.groups.first)
        XCTAssertEqual(group.kept.id, scenario.exerciseID)
        XCTAssertEqual(group.kept.sessionRecords.map { (record: ExerciseDuplicateService.BackupSessionRecord) -> UUID in
            return record.recordID
        }, [scenario.recordID])
        XCTAssertNil(group.sharedSessionRecords)
    }

    func testE5NilExerciseIDWithMultipleCandidatesGoesToSharedSection() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)
        let sharedRecordID: UUID = UUID()
        let existing: [WorkoutExerciseRecord] = try readSessionRecords(sessionID: fixture.sessionID, in: container)
        try updateSessionRecords(
            existing + [makeSessionRecord(
                exerciseID: nil,
                exerciseName: "Bench press",
                recordID: sharedRecordID
            )],
            sessionID: fixture.sessionID,
            in: container
        )

        _ = merge(container: container, defaults: makeDefaults(), directory: directory)

        let backup: ExerciseDuplicateService.Backup = try readBackup(in: directory)
        let group: ExerciseDuplicateService.BackupGroup = try XCTUnwrap(backup.groups.first)
        XCTAssertEqual(group.sharedSessionRecords?.map { (record: ExerciseDuplicateService.BackupSessionRecord) -> UUID in
            return record.recordID
        } ?? [], [sharedRecordID])
        XCTAssertTrue(group.kept.sessionRecords.isEmpty)
        XCTAssertEqual(group.removed.first?.sessionRecords.count, 1)
    }

    func testE6DuplicateSessionRecordIDAbortsBackup() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)
        let defaults: UserDefaults = makeDefaults()
        let layers: [WorkoutExerciseRecord] = [
            makeSessionRecord(
                exerciseID: fixture.duplicateID,
                exerciseName: "Bench press",
                recordID: fixture.recordID
            ),
            makeSessionRecord(
                exerciseID: fixture.keeperID,
                exerciseName: "Press banca",
                recordID: fixture.recordID
            )
        ]
        try updateSessionRecords(layers, sessionID: fixture.sessionID, in: container)

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory
        )

        XCTAssertNotNil(report.failure)
        XCTAssertEqual(report.mergedGroups, 0)
        XCTAssertTrue(try backupFiles(in: directory).isEmpty)
        try assertIntact(fixture, expectedLinkCount: 2, expectedLogCount: 5, defaults: defaults, in: container)
    }

    func testE7DuplicateSetRecordIDAbortsBackup() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)
        let defaults: UserDefaults = makeDefaults()
        let sharedSetID: UUID = UUID()
        let layers: [WorkoutExerciseRecord] = [
            makeSessionRecord(
                exerciseID: fixture.duplicateID,
                exerciseName: "Bench press",
                recordID: UUID(),
                sets: [makeSetRecord(id: sharedSetID)]
            ),
            makeSessionRecord(
                exerciseID: fixture.keeperID,
                exerciseName: "Press banca",
                recordID: UUID(),
                sets: [makeSetRecord(id: sharedSetID)]
            )
        ]
        try updateSessionRecords(layers, sessionID: fixture.sessionID, in: container)

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory
        )

        XCTAssertNotNil(report.failure)
        XCTAssertEqual(report.mergedGroups, 0)
        XCTAssertTrue(try backupFiles(in: directory).isEmpty)
        try assertIntact(fixture, expectedLinkCount: 2, expectedLogCount: 5, defaults: defaults, in: container)
    }

    func testE8EveryAffectedRecordAppearsExactlyOnce() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)
        let keeperRecordID: UUID = UUID()
        let duplicateRecordID: UUID = UUID()
        let sharedRecordID: UUID = UUID()
        let layers: [WorkoutExerciseRecord] = [
            makeSessionRecord(exerciseID: fixture.keeperID, exerciseName: "Press banca", recordID: keeperRecordID),
            makeSessionRecord(exerciseID: fixture.duplicateID, exerciseName: "Bench press", recordID: duplicateRecordID),
            makeSessionRecord(exerciseID: nil, exerciseName: "Press banca", recordID: sharedRecordID)
        ]
        try updateSessionRecords(layers, sessionID: fixture.sessionID, in: container)

        _ = merge(container: container, defaults: makeDefaults(), directory: directory)

        let backup: ExerciseDuplicateService.Backup = try readBackup(in: directory)
        let group: ExerciseDuplicateService.BackupGroup = try XCTUnwrap(backup.groups.first)
        let allRecords: [ExerciseDuplicateService.BackupSessionRecord] = group.kept.sessionRecords
            + group.removed.flatMap { (item: ExerciseDuplicateService.BackupExercise) -> [ExerciseDuplicateService.BackupSessionRecord] in
                return item.sessionRecords
            }
            + (group.sharedSessionRecords ?? [])
        XCTAssertEqual(allRecords.count, 3)
        XCTAssertEqual(
            Set(allRecords.map { (record: ExerciseDuplicateService.BackupSessionRecord) -> UUID in return record.recordID }),
            Set([keeperRecordID, duplicateRecordID, sharedRecordID])
        )
        XCTAssertTrue(allRecords.allSatisfy { (record: ExerciseDuplicateService.BackupSessionRecord) -> Bool in
            return record.sessionID == fixture.sessionID
        })
    }

    func testE9SessionRemapDoesNotTouchAnotherExerciseID() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)
        let keeperRecordID: UUID = UUID()
        try updateSessionRecords(
            [makeSessionRecord(
                exerciseID: fixture.keeperID,
                exerciseName: "Bench press",
                recordID: keeperRecordID
            )],
            sessionID: fixture.sessionID,
            in: container
        )

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )
        XCTAssertEqual(report.mergedGroups, 1)

        let records: [WorkoutExerciseRecord] = try readSessionRecords(sessionID: fixture.sessionID, in: container)
        let record: WorkoutExerciseRecord = try XCTUnwrap(records.first)
        XCTAssertEqual(record.id, keeperRecordID)
        XCTAssertEqual(record.exerciseID, fixture.keeperID)
        XCTAssertEqual(record.exerciseName, "Bench press")
    }

    // MARK: - F. Configuración de las apariciones de rutina

    func testF1IdenticalConfigurationsAllowMerge() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )

        XCTAssertEqual(report.mergedGroups, 1)
        XCTAssertTrue(report.configurationConflicts.isEmpty)
        XCTAssertNil(report.failure)
        let context: ModelContext = makeContext(container)
        let links: [RoutineExercise] = try context.fetch(FetchDescriptor<RoutineExercise>())
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(links.first?.id, fixture.keeperLinkIDs[0])
    }

    func testF2DifferentDefaultSetsConflict() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container, duplicateDefaultSets: 5)
        let defaults: UserDefaults = makeDefaults()

        let report: ExerciseDuplicateService.DuplicateMergeReport = try assertConfigurationConflict(
            fixture: fixture,
            container: container,
            defaults: defaults,
            directory: directory,
            expectedFields: Set([.defaultSets])
        )
        let conflict: ExerciseDuplicateService.RoutineConfigurationConflict = try XCTUnwrap(report.configurationConflicts.first)
        XCTAssertEqual(conflict.target.defaultSets, 4)
        XCTAssertEqual(conflict.removable.first?.defaultSets, 5)
    }

    func testF3DifferentTargetRepsConflict() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(
            in: container,
            duplicateTargetRepsMin: 6,
            duplicateTargetRepsMax: 8
        )

        let report: ExerciseDuplicateService.DuplicateMergeReport = try assertConfigurationConflict(
            fixture: fixture,
            container: container,
            defaults: makeDefaults(),
            directory: directory,
            expectedFields: Set([.targetReps])
        )
        let conflict: ExerciseDuplicateService.RoutineConfigurationConflict = try XCTUnwrap(report.configurationConflicts.first)
        XCTAssertEqual(conflict.target.targetRepsMin, 5)
        XCTAssertEqual(conflict.target.targetRepsMax, 7)
        XCTAssertEqual(conflict.removable.first?.targetRepsMin, 6)
        XCTAssertEqual(conflict.removable.first?.targetRepsMax, 8)
    }

    func testF4DifferentDefaultWeightConflict() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container, duplicateDefaultWeight: 70.0)

        let report: ExerciseDuplicateService.DuplicateMergeReport = try assertConfigurationConflict(
            fixture: fixture,
            container: container,
            defaults: makeDefaults(),
            directory: directory,
            expectedFields: Set([.defaultWeight])
        )
        let conflict: ExerciseDuplicateService.RoutineConfigurationConflict = try XCTUnwrap(report.configurationConflicts.first)
        XCTAssertEqual(conflict.target.defaultWeight, 62.5)
        XCTAssertEqual(conflict.removable.first?.defaultWeight, 70.0)
    }

    func testF5DifferentRestSecondsConflict() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container, duplicateRestSeconds: 120)

        let report: ExerciseDuplicateService.DuplicateMergeReport = try assertConfigurationConflict(
            fixture: fixture,
            container: container,
            defaults: makeDefaults(),
            directory: directory,
            expectedFields: Set([.restSeconds])
        )
        let conflict: ExerciseDuplicateService.RoutineConfigurationConflict = try XCTUnwrap(report.configurationConflicts.first)
        XCTAssertEqual(conflict.target.restSeconds, 150)
        XCTAssertEqual(conflict.removable.first?.restSeconds, 120)
    }

    func testF6DifferentNotesConflict() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container, duplicateNotes: "otra nota")

        let report: ExerciseDuplicateService.DuplicateMergeReport = try assertConfigurationConflict(
            fixture: fixture,
            container: container,
            defaults: makeDefaults(),
            directory: directory,
            expectedFields: Set([.notes])
        )
        let conflict: ExerciseDuplicateService.RoutineConfigurationConflict = try XCTUnwrap(report.configurationConflicts.first)
        XCTAssertEqual(conflict.target.notes, "nota conservada")
        XCTAssertEqual(conflict.removable.first?.notes, "otra nota")
    }

    func testF7DifferentHasCustomRestConflict() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container, duplicateHasCustomRest: false)

        let report: ExerciseDuplicateService.DuplicateMergeReport = try assertConfigurationConflict(
            fixture: fixture,
            container: container,
            defaults: makeDefaults(),
            directory: directory,
            expectedFields: Set([.hasCustomRest])
        )
        let conflict: ExerciseDuplicateService.RoutineConfigurationConflict = try XCTUnwrap(report.configurationConflicts.first)
        XCTAssertEqual(conflict.target.restSeconds, 150)
        XCTAssertEqual(conflict.removable.first?.restSeconds, 150)
        XCTAssertEqual(conflict.target.hasCustomRest, true)
        XCTAssertEqual(conflict.removable.first?.hasCustomRest, false)
    }

    func testF8OnlySortOrderDifferenceAllowsMerge() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container, duplicateSortOrders: [10])

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )

        XCTAssertEqual(report.mergedGroups, 1)
        XCTAssertTrue(report.configurationConflicts.isEmpty)
        let context: ModelContext = makeContext(container)
        let links: [RoutineExercise] = try context.fetch(FetchDescriptor<RoutineExercise>())
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(links.first?.id, fixture.keeperLinkIDs[0])
    }

    func testF9MultipleAppearancesWithMatchingConfigMerge() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(
            in: container,
            duplicateAppearances: 2,
            duplicateLogsPerAppearance: [2, 2]
        )

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )

        XCTAssertEqual(report.mergedGroups, 1)
        XCTAssertTrue(report.configurationConflicts.isEmpty)
        let context: ModelContext = makeContext(container)
        let links: [RoutineExercise] = try context.fetch(FetchDescriptor<RoutineExercise>())
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(links.first?.id, fixture.keeperLinkIDs[0])
        let logs: [WorkoutSetLog] = try context.fetch(FetchDescriptor<WorkoutSetLog>())
        XCTAssertEqual(logs.count, 7)
    }

    func testF10MultipleAppearancesWithIncompatibleConfigConflict() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(
            in: container,
            duplicateAppearances: 2,
            duplicateLogsPerAppearance: [2, 2],
            duplicateDefaultSetsPerAppearance: [4, 5]
        )
        let defaults: UserDefaults = makeDefaults()

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory
        )

        XCTAssertEqual(report.mergedGroups, 0)
        XCTAssertNil(report.failure)
        XCTAssertEqual(report.configurationConflicts.count, 1)
        let conflict: ExerciseDuplicateService.RoutineConfigurationConflict = try XCTUnwrap(report.configurationConflicts.first)
        XCTAssertEqual(conflict.removable.count, 1)
        XCTAssertTrue(conflict.fields.contains(.defaultSets))
        XCTAssertFalse(defaults.bool(forKey: ExerciseDuplicateService.mergeFlagKey))
        try assertIntact(fixture, expectedLinkCount: 3, expectedLogCount: 7, defaults: defaults, in: container)
    }

    func testF11ConflictPreservesAllAppearances() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container, duplicateDefaultSets: 5)
        let defaults: UserDefaults = makeDefaults()

        _ = try assertConfigurationConflict(
            fixture: fixture,
            container: container,
            defaults: defaults,
            directory: directory,
            expectedFields: Set([.defaultSets])
        )

        let context: ModelContext = makeContext(container)
        let links: [RoutineExercise] = try context.fetch(FetchDescriptor<RoutineExercise>())
        XCTAssertEqual(
            Set(links.map { (item: RoutineExercise) -> UUID in return item.id }),
            Set(fixture.keeperLinkIDs + fixture.duplicateLinkIDs)
        )
        let exercises: [Exercise] = try context.fetch(FetchDescriptor<Exercise>())
        XCTAssertEqual(exercises.count, 2)
    }

    func testF12ConflictNoticeReachesExistingUIChannel() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container, duplicateNotes: "otra nota")
        let defaults: UserDefaults = makeDefaults()

        let report: ExerciseDuplicateService.DuplicateMergeReport = try assertConfigurationConflict(
            fixture: fixture,
            container: container,
            defaults: defaults,
            directory: directory,
            expectedFields: Set([.notes])
        )
        let notice: ExerciseDuplicateService.DuplicateMergeNotice = try XCTUnwrap(report.notice)
        XCTAssertEqual(notice.title, "CONFIGURACIÓN DE RUTINA SIN RESOLVER")
        XCTAssertTrue(notice.message.contains("PECHO"))
        XCTAssertTrue(notice.message.contains("Press banca"))
        XCTAssertTrue(notice.message.contains("Bench press"))
        XCTAssertTrue(notice.message.contains("notas"))
        XCTAssertTrue(notice.hasConflicts)
        XCTAssertFalse(notice.isFailure)
    }

    // MARK: - G. Reintento, backup y compatibilidad

    func testG1RetryAfterManualConfigurationResolutionMerges() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container, duplicateDefaultSets: 5)
        let defaults: UserDefaults = makeDefaults()

        let first: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory
        )
        XCTAssertEqual(first.configurationConflicts.count, 1)
        XCTAssertFalse(defaults.bool(forKey: ExerciseDuplicateService.mergeFlagKey))

        let fixContext: ModelContext = makeContext(container)
        let links: [RoutineExercise] = try fixContext.fetch(FetchDescriptor<RoutineExercise>())
        let duplicateLink: RoutineExercise = try XCTUnwrap(links.first { (item: RoutineExercise) -> Bool in
            return item.id == fixture.duplicateLinkIDs[0]
        })
        duplicateLink.defaultSets = 4
        try fixContext.save()

        let second: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory
        )
        XCTAssertEqual(second.mergedGroups, 1)
        XCTAssertTrue(second.configurationConflicts.isEmpty)
        XCTAssertNil(second.failure)
        XCTAssertTrue(defaults.bool(forKey: ExerciseDuplicateService.mergeFlagKey))

        let verifyContext: ModelContext = makeContext(container)
        let after: [RoutineExercise] = try verifyContext.fetch(FetchDescriptor<RoutineExercise>())
        XCTAssertEqual(after.count, 1)
        XCTAssertEqual(after.first?.id, fixture.keeperLinkIDs[0])
    }

    func testG2ConfigurationConflictBackupKeepsFullAppearances() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container, duplicateDefaultSets: 5)

        _ = merge(container: container, defaults: makeDefaults(), directory: directory)

        let backup: ExerciseDuplicateService.Backup = try readBackup(in: directory)
        XCTAssertEqual(backup.version, 5)
        XCTAssertEqual(backup.totalRemoved, 0)
        XCTAssertEqual(backup.totalLogsMoved, 0)
        let group: ExerciseDuplicateService.BackupGroup = try XCTUnwrap(backup.groups.first)
        XCTAssertEqual(group.configurationConflict, true)
        XCTAssertEqual(group.kept.id, fixture.keeperID)
        XCTAssertEqual(group.removed.first?.id, fixture.duplicateID)
        XCTAssertEqual(group.kept.routines.count, 1)
        XCTAssertEqual(group.removed.first?.routines.count, 1)
        XCTAssertEqual(group.kept.routines.first?.defaultSets, 4)
        XCTAssertEqual(group.removed.first?.routines.first?.defaultSets, 5)
        XCTAssertEqual(backup.routines?.first?.entries.count, 2)
    }

    func testG3OldVersionThreeBackupWithoutSharedSectionStillDecodes() throws {
        let keptID: UUID = UUID()
        let json: String = """
        {
          "version": 3,
          "generatedAt": "2026-01-02T03:04:05Z",
          "reason": "copia v3",
          "totalGroups": 1,
          "totalRemoved": 0,
          "totalLogsMoved": 0,
          "summary": [],
          "groups": [
            {
              "canonicalName": "press banca plano",
              "keptName": "Press banca",
              "finalName": "Press banca plano",
              "kept": {
                "id": "\(keptID.uuidString)",
                "name": "Press banca",
                "muscleGroup": "chest",
                "equipment": "olympicBar",
                "requiresStraps": false,
                "hasCustomRequiresStraps": false,
                "isCompound": true,
                "targetReps": "6-8",
                "primaryMuscles": ["chest"],
                "secondaryMuscles": ["triceps"],
                "notes": "",
                "logs": [],
                "routines": [],
                "sessionRecords": []
              },
              "removed": []
            }
          ]
        }
        """

        let data: Data = try XCTUnwrap(json.data(using: .utf8))
        let backup: ExerciseDuplicateService.Backup = try ExerciseDuplicateService.decode(data)
        XCTAssertEqual(backup.version, 3)
        let group: ExerciseDuplicateService.BackupGroup = try XCTUnwrap(backup.groups.first)
        XCTAssertNil(group.sharedSessionRecords)
        XCTAssertNil(group.configurationConflict)
    }

    func testG4SharedRecordRoundTripsExactlyOnce() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)
        let sharedRecordID: UUID = UUID()
        let existing: [WorkoutExerciseRecord] = try readSessionRecords(sessionID: fixture.sessionID, in: container)
        try updateSessionRecords(
            existing + [makeSessionRecord(
                exerciseID: nil,
                exerciseName: "Bench press",
                recordID: sharedRecordID
            )],
            sessionID: fixture.sessionID,
            in: container
        )

        _ = merge(container: container, defaults: makeDefaults(), directory: directory)
        let backup: ExerciseDuplicateService.Backup = try readBackup(in: directory)
        let data: Data = try ExerciseDuplicateService.encode(backup)
        let decoded: ExerciseDuplicateService.Backup = try ExerciseDuplicateService.decode(data)

        let group: ExerciseDuplicateService.BackupGroup = try XCTUnwrap(decoded.groups.first)
        let allRecords: [ExerciseDuplicateService.BackupSessionRecord] = group.kept.sessionRecords
            + group.removed.flatMap { (item: ExerciseDuplicateService.BackupExercise) -> [ExerciseDuplicateService.BackupSessionRecord] in
                return item.sessionRecords
            }
            + (group.sharedSessionRecords ?? [])
        XCTAssertEqual(allRecords.count, 2)
        XCTAssertEqual(
            Set(allRecords.map { (record: ExerciseDuplicateService.BackupSessionRecord) -> UUID in return record.recordID }),
            Set([fixture.recordID, sharedRecordID])
        )
        XCTAssertEqual(group.sharedSessionRecords?.count, 1)
        XCTAssertEqual(group.sharedSessionRecords?.first?.recordID, sharedRecordID)
    }

    // MARK: - H. Integridad global de WorkoutSetLog (SHOULDER 01.4.5)

    /// Valores leídos de un registro histórico en un contexto nuevo. Se copian
    /// para no depender de la vida del `ModelContext` que los obtuvo.
    private struct StoredLog {
        let id: UUID
        let exerciseID: UUID?
        let routineExerciseID: UUID?
        let sessionID: UUID?
        let weight: Double
        let reps: Int
        let setNumber: Int?
        let date: Date
        let workoutStartDate: Date?
        let targetRepsMin: Int
        let targetRepsMax: Int
        let isCompleted: Bool
    }

    private struct TwoGroupFixture {
        let keeperOneID: UUID
        let duplicateOneID: UUID
        let duplicateOneLinkID: UUID
        let keeperTwoID: UUID
        let duplicateTwoID: UUID
        let duplicateTwoLinkID: UUID
        let crossLogID: UUID
        let sessionID: UUID
    }

    @discardableResult
    private func insertLog(
        in container: ModelContainer,
        exerciseID: UUID?,
        routineExerciseID: UUID?,
        sessionID: UUID,
        id: UUID = UUID(),
        weight: Double = 70.0,
        reps: Int = 7,
        setNumber: Int? = 1,
        date: Date = Date(timeIntervalSince1970: 1_700_000_500),
        workoutStartDate: Date? = Date(timeIntervalSince1970: 1_700_000_000),
        targetRepsMin: Int = 6,
        targetRepsMax: Int = 8,
        isCompleted: Bool = true
    ) throws -> UUID {
        let context: ModelContext = makeContext(container)
        let exercises: [Exercise] = try context.fetch(FetchDescriptor<Exercise>())
        let sessions: [WorkoutSession] = try context.fetch(FetchDescriptor<WorkoutSession>())

        let exercise: Exercise?
        if let exerciseID {
            exercise = try XCTUnwrap(exercises.first { (item: Exercise) -> Bool in
                return item.id == exerciseID
            })
        } else {
            exercise = nil
        }
        let session: WorkoutSession = try XCTUnwrap(sessions.first { (item: WorkoutSession) -> Bool in
            return item.id == sessionID
        })

        let log: WorkoutSetLog = WorkoutSetLog(
            id: id,
            date: date,
            workoutStartDate: workoutStartDate,
            weight: weight,
            reps: reps,
            targetRepsMin: targetRepsMin,
            targetRepsMax: targetRepsMax,
            isCompleted: isCompleted,
            routineExerciseID: routineExerciseID,
            setNumber: setNumber,
            exercise: exercise,
            session: session
        )
        context.insert(log)
        session.setsCompleted.append(log)
        try context.save()
        return log.id
    }

    private func storedLog(id: UUID, in container: ModelContainer) throws -> StoredLog {
        let context: ModelContext = makeContext(container)
        let logs: [WorkoutSetLog] = try context.fetch(FetchDescriptor<WorkoutSetLog>())
        let log: WorkoutSetLog = try XCTUnwrap(logs.first { (item: WorkoutSetLog) -> Bool in
            return item.id == id
        })
        return StoredLog(
            id: log.id,
            exerciseID: log.exercise?.id,
            routineExerciseID: log.routineExerciseID,
            sessionID: log.session?.id,
            weight: log.weight,
            reps: log.reps,
            setNumber: log.setNumber,
            date: log.date,
            workoutStartDate: log.workoutStartDate,
            targetRepsMin: log.targetRepsMin,
            targetRepsMax: log.targetRepsMax,
            isCompleted: log.isCompleted
        )
    }

    private func allBackupLogs(
        _ backup: ExerciseDuplicateService.Backup
    ) -> [ExerciseDuplicateService.BackupLog] {
        var result: [ExerciseDuplicateService.BackupLog] = backup.sharedLogs ?? []
        for group in backup.groups {
            result.append(contentsOf: group.kept.logs)
            for item in group.removed {
                result.append(contentsOf: item.logs)
            }
        }
        return result
    }

    private func appearanceExercises(in container: ModelContainer) throws -> [UUID: UUID] {
        let context: ModelContext = makeContext(container)
        let routines: [Routine] = try context.fetch(FetchDescriptor<Routine>())
        var result: [UUID: UUID] = [:]
        for routine in routines {
            for item in routine.exercises {
                if let exerciseID: UUID = item.exercise?.id {
                    result[item.id] = exerciseID
                }
            }
        }
        return result
    }

    private func makeBackupLog(
        id: UUID,
        exerciseID: UUID? = nil,
        routineExerciseID: UUID? = nil,
        weight: Double = 80.0
    ) -> ExerciseDuplicateService.BackupLog {
        return ExerciseDuplicateService.BackupLog(
            id: id,
            exerciseID: exerciseID,
            routineExerciseID: routineExerciseID,
            date: Date(timeIntervalSince1970: 1_700_000_000),
            workoutStartDate: Date(timeIntervalSince1970: 1_700_000_000),
            weight: weight,
            reps: 5,
            targetRepsMin: 6,
            targetRepsMax: 8,
            setNumber: 1,
            isCompleted: true,
            sessionID: UUID()
        )
    }

    private func assertBackupIntegrityError(
        _ operation: () throws -> Void,
        matches: (ExerciseDuplicateService.BackupIntegrityError) -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try operation(), file: file, line: line) { (error: Error) in
            guard let integrity: ExerciseDuplicateService.BackupIntegrityError = error as? ExerciseDuplicateService.BackupIntegrityError else {
                XCTFail("Error inesperado: \(error)", file: file, line: line)
                return
            }
            XCTAssertTrue(
                matches(integrity),
                "Error de integridad inesperado: \(integrity)",
                file: file,
                line: line
            )
        }
    }

    func testH1KeeperLogIsRepresentedOnce() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )
        XCTAssertEqual(report.mergedGroups, 1)
        XCTAssertNil(report.failure)

        let backup: ExerciseDuplicateService.Backup = try readBackup(in: directory)
        XCTAssertEqual(backup.version, 5)
        XCTAssertNil(backup.sharedLogs)
        let group: ExerciseDuplicateService.BackupGroup = try XCTUnwrap(backup.groups.first)
        XCTAssertEqual(
            Set(group.kept.logs.map { (log: ExerciseDuplicateService.BackupLog) -> UUID in return log.id }),
            Set(fixture.keeperLinkLogIDs)
        )
        XCTAssertEqual(group.kept.logs.count, fixture.keeperLinkLogIDs.count)
    }

    func testH2DuplicateLogIsRepresentedOnce() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)

        _ = merge(container: container, defaults: makeDefaults(), directory: directory)

        let backup: ExerciseDuplicateService.Backup = try readBackup(in: directory)
        let group: ExerciseDuplicateService.BackupGroup = try XCTUnwrap(backup.groups.first)
        let removed: ExerciseDuplicateService.BackupExercise = try XCTUnwrap(group.removed.first)
        let expectedIDs: Set<UUID> = Set(fixture.duplicateLogIDs[0])
        XCTAssertEqual(
            Set(removed.logs.map { (log: ExerciseDuplicateService.BackupLog) -> UUID in return log.id }),
            expectedIDs
        )
        XCTAssertEqual(removed.logs.count, expectedIDs.count)
        XCTAssertFalse(group.kept.logs.contains { (log: ExerciseDuplicateService.BackupLog) -> Bool in
            return expectedIDs.contains(log.id)
        })
    }

    func testH3KeeperExerciseWithDuplicateAppearanceGoesToSharedLogs() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)

        // Referencias cruzadas: el ejercicio es el conservado pero la aparición
        // de rutina pertenece al duplicado.
        let crossID: UUID = try insertLog(
            in: container,
            exerciseID: fixture.keeperID,
            routineExerciseID: fixture.duplicateLinkIDs[0],
            sessionID: fixture.sessionID,
            weight: 72.5
        )

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )
        XCTAssertEqual(report.mergedGroups, 1)
        XCTAssertNil(report.failure)

        let backup: ExerciseDuplicateService.Backup = try readBackup(in: directory)
        let group: ExerciseDuplicateService.BackupGroup = try XCTUnwrap(backup.groups.first)
        let shared: [ExerciseDuplicateService.BackupLog] = try XCTUnwrap(backup.sharedLogs)
        XCTAssertEqual(shared.map { (log: ExerciseDuplicateService.BackupLog) -> UUID in return log.id }, [crossID])
        XCTAssertEqual(shared.first?.exerciseID, fixture.keeperID)
        XCTAssertEqual(shared.first?.routineExerciseID, fixture.duplicateLinkIDs[0])
        XCTAssertFalse(group.kept.logs.contains { (log: ExerciseDuplicateService.BackupLog) -> Bool in
            return log.id == crossID
        })
        for item in group.removed {
            XCTAssertFalse(item.logs.contains { (log: ExerciseDuplicateService.BackupLog) -> Bool in
                return log.id == crossID
            })
        }

        let stored: StoredLog = try storedLog(id: crossID, in: container)
        XCTAssertEqual(stored.exerciseID, fixture.keeperID)
        XCTAssertEqual(stored.routineExerciseID, fixture.keeperLinkIDs[0])
    }

    func testH4DuplicateExerciseWithKeeperAppearanceGoesToSharedLogs() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container, keeperFreeLogs: 2)

        let crossID: UUID = try insertLog(
            in: container,
            exerciseID: fixture.duplicateID,
            routineExerciseID: fixture.keeperLinkIDs[0],
            sessionID: fixture.sessionID,
            weight: 74.0
        )

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )
        XCTAssertEqual(report.mergedGroups, 1)
        XCTAssertNil(report.failure)

        let backup: ExerciseDuplicateService.Backup = try readBackup(in: directory)
        let shared: [ExerciseDuplicateService.BackupLog] = try XCTUnwrap(backup.sharedLogs)
        XCTAssertEqual(shared.map { (log: ExerciseDuplicateService.BackupLog) -> UUID in return log.id }, [crossID])
        XCTAssertEqual(shared.first?.exerciseID, fixture.duplicateID)
        XCTAssertEqual(shared.first?.routineExerciseID, fixture.keeperLinkIDs[0])

        let stored: StoredLog = try storedLog(id: crossID, in: container)
        XCTAssertEqual(stored.exerciseID, fixture.keeperID)
        XCTAssertEqual(stored.routineExerciseID, fixture.keeperLinkIDs[0])
    }

    func testH5EveryAffectedLogAppearsExactlyOnce() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)

        _ = merge(container: container, defaults: makeDefaults(), directory: directory)

        let backup: ExerciseDuplicateService.Backup = try readBackup(in: directory)
        let logs: [ExerciseDuplicateService.BackupLog] = allBackupLogs(backup)
        let expectedIDs: Set<UUID> = Set(
            fixture.keeperLinkLogIDs
                + fixture.duplicateLogIDs.flatMap { (ids: [UUID]) -> [UUID] in return ids }
        )
        XCTAssertEqual(logs.count, expectedIDs.count)
        XCTAssertEqual(Set(logs.map { (log: ExerciseDuplicateService.BackupLog) -> UUID in return log.id }), expectedIDs)
        XCTAssertEqual(backup.totalLogsMoved, 2)
    }

    func testH6IncompatibleDuplicateLogIDAbortsBeforeWriting() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)
        let defaults: UserDefaults = makeDefaults()
        let sharedID: UUID = UUID()

        try insertLog(
            in: container,
            exerciseID: fixture.keeperID,
            routineExerciseID: nil,
            sessionID: fixture.sessionID,
            id: sharedID,
            weight: 70.0
        )
        try insertLog(
            in: container,
            exerciseID: fixture.duplicateID,
            routineExerciseID: nil,
            sessionID: fixture.sessionID,
            id: sharedID,
            weight: 95.0
        )

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory
        )

        XCTAssertNotNil(report.failure)
        XCTAssertTrue(report.failure?.contains(sharedID.uuidString) ?? false)
        XCTAssertEqual(report.mergedGroups, 0)
        XCTAssertTrue(try backupFiles(in: directory).isEmpty)
        try assertIntact(
            fixture,
            expectedLinkCount: 2,
            expectedLogCount: 7,
            defaults: defaults,
            in: container
        )
    }

    func testH7EqualRepresentationsOfTheSameLogIDAreCoalesced() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)
        let sharedID: UUID = UUID()

        // Dos objetos distintos con el mismo UUID y exactamente los mismos
        // valores: representan el mismo registro y el backup lo guarda una vez.
        try insertLog(
            in: container,
            exerciseID: fixture.keeperID,
            routineExerciseID: nil,
            sessionID: fixture.sessionID,
            id: sharedID,
            weight: 70.0
        )
        try insertLog(
            in: container,
            exerciseID: fixture.keeperID,
            routineExerciseID: nil,
            sessionID: fixture.sessionID,
            id: sharedID,
            weight: 70.0
        )

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )
        XCTAssertEqual(report.mergedGroups, 1)
        XCTAssertNil(report.failure)

        let backup: ExerciseDuplicateService.Backup = try readBackup(in: directory)
        let logs: [ExerciseDuplicateService.BackupLog] = allBackupLogs(backup)
        XCTAssertEqual(logs.filter { (log: ExerciseDuplicateService.BackupLog) -> Bool in
            return log.id == sharedID
        }.count, 1)
        XCTAssertEqual(Set(logs.map { (log: ExerciseDuplicateService.BackupLog) -> UUID in return log.id }).count, 6)
    }

    func testH8NoLogAppearsInMoreThanOneSection() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)

        let crossID: UUID = try insertLog(
            in: container,
            exerciseID: fixture.keeperID,
            routineExerciseID: fixture.duplicateLinkIDs[0],
            sessionID: fixture.sessionID,
            weight: 72.5
        )

        _ = merge(container: container, defaults: makeDefaults(), directory: directory)

        let backup: ExerciseDuplicateService.Backup = try readBackup(in: directory)
        var sections: [[ExerciseDuplicateService.BackupLog]] = [backup.sharedLogs ?? []]
        for group in backup.groups {
            sections.append(group.kept.logs)
            for item in group.removed {
                sections.append(item.logs)
            }
        }
        let all: [ExerciseDuplicateService.BackupLog] = sections.flatMap { (logs: [ExerciseDuplicateService.BackupLog]) -> [ExerciseDuplicateService.BackupLog] in
            return logs
        }
        XCTAssertEqual(all.count, 6)
        XCTAssertEqual(Set(all.map { (log: ExerciseDuplicateService.BackupLog) -> UUID in return log.id }).count, 6)
        XCTAssertEqual(all.filter { (log: ExerciseDuplicateService.BackupLog) -> Bool in
            return log.id == crossID
        }.count, 1)
    }

    func testH9LogWithoutExerciseIsPreservedOnceInSharedLogs() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)

        let orphanID: UUID = try insertLog(
            in: container,
            exerciseID: nil,
            routineExerciseID: fixture.duplicateLinkIDs[0],
            sessionID: fixture.sessionID,
            weight: 66.0
        )

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )
        XCTAssertEqual(report.mergedGroups, 1)
        XCTAssertNil(report.failure)

        let backup: ExerciseDuplicateService.Backup = try readBackup(in: directory)
        let shared: [ExerciseDuplicateService.BackupLog] = try XCTUnwrap(backup.sharedLogs)
        XCTAssertEqual(shared.map { (log: ExerciseDuplicateService.BackupLog) -> UUID in return log.id }, [orphanID])
        XCTAssertNil(shared.first?.exerciseID)
        XCTAssertEqual(shared.first?.routineExerciseID, fixture.duplicateLinkIDs[0])

        let logs: [ExerciseDuplicateService.BackupLog] = allBackupLogs(backup)
        XCTAssertEqual(logs.count, 6)
        XCTAssertEqual(Set(logs.map { (log: ExerciseDuplicateService.BackupLog) -> UUID in return log.id }).count, 6)

        let stored: StoredLog = try storedLog(id: orphanID, in: container)
        XCTAssertNil(stored.exerciseID)
        XCTAssertEqual(stored.routineExerciseID, fixture.keeperLinkIDs[0])
    }

    func testH10SharedLogKeepsEveryOriginalValue() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)
        let date: Date = Date(timeIntervalSince1970: 1_710_000_123)
        let start: Date = Date(timeIntervalSince1970: 1_710_000_000)

        let orphanID: UUID = try insertLog(
            in: container,
            exerciseID: nil,
            routineExerciseID: fixture.duplicateLinkIDs[0],
            sessionID: fixture.sessionID,
            weight: 91.5,
            reps: 6,
            setNumber: 4,
            date: date,
            workoutStartDate: start,
            targetRepsMin: 5,
            targetRepsMax: 7,
            isCompleted: false
        )

        _ = merge(container: container, defaults: makeDefaults(), directory: directory)

        let backup: ExerciseDuplicateService.Backup = try readBackup(in: directory)
        let shared: [ExerciseDuplicateService.BackupLog] = try XCTUnwrap(backup.sharedLogs)
        let entry: ExerciseDuplicateService.BackupLog = try XCTUnwrap(shared.first { (log: ExerciseDuplicateService.BackupLog) -> Bool in
            return log.id == orphanID
        })
        XCTAssertNil(entry.exerciseID)
        XCTAssertEqual(entry.routineExerciseID, fixture.duplicateLinkIDs[0])
        XCTAssertEqual(entry.weight, 91.5)
        XCTAssertEqual(entry.reps, 6)
        XCTAssertEqual(entry.setNumber, 4)
        XCTAssertEqual(entry.date, date)
        XCTAssertEqual(entry.workoutStartDate, start)
        XCTAssertEqual(entry.targetRepsMin, 5)
        XCTAssertEqual(entry.targetRepsMax, 7)
        XCTAssertFalse(entry.isCompleted)
        XCTAssertEqual(entry.sessionID, fixture.sessionID)
    }

    func testH11SharedLogIsNotDuplicatedBetweenMergeGroups() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: TwoGroupFixture = try makeTwoGroupScenario(in: container)

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )
        XCTAssertEqual(report.mergedGroups, 2)
        XCTAssertNil(report.failure)

        let backup: ExerciseDuplicateService.Backup = try readBackup(in: directory)
        let shared: [ExerciseDuplicateService.BackupLog] = try XCTUnwrap(backup.sharedLogs)
        XCTAssertEqual(shared.map { (log: ExerciseDuplicateService.BackupLog) -> UUID in return log.id }, [fixture.crossLogID])
        XCTAssertEqual(shared.first?.exerciseID, fixture.keeperOneID)
        XCTAssertEqual(shared.first?.routineExerciseID, fixture.duplicateTwoLinkID)

        for group in backup.groups {
            XCTAssertFalse(group.kept.logs.contains { (log: ExerciseDuplicateService.BackupLog) -> Bool in
                return log.id == fixture.crossLogID
            })
            for item in group.removed {
                XCTAssertFalse(item.logs.contains { (log: ExerciseDuplicateService.BackupLog) -> Bool in
                    return log.id == fixture.crossLogID
                })
            }
        }
        XCTAssertEqual(allBackupLogs(backup).filter { (log: ExerciseDuplicateService.BackupLog) -> Bool in
            return log.id == fixture.crossLogID
        }.count, 1)

        let stored: StoredLog = try storedLog(id: fixture.crossLogID, in: container)
        XCTAssertEqual(stored.exerciseID, fixture.keeperOneID)
        XCTAssertEqual(stored.routineExerciseID, fixture.duplicateTwoLinkID)
    }

    func testH12ValidatorRejectsALogInAnExerciseAndInShared() throws {
        let logID: UUID = UUID()
        let ownerID: UUID = UUID()
        let log: ExerciseDuplicateService.BackupLog = makeBackupLog(id: logID)

        assertBackupIntegrityError(
            {
                try ExerciseDuplicateService.validateBackupLogs(
                    owned: [ownerID: [log]],
                    shared: [log],
                    expected: [logID: log],
                    sharedIDs: [logID]
                )
            },
            matches: { (error: ExerciseDuplicateService.BackupIntegrityError) -> Bool in
                if case .duplicateLog(let duplicated) = error {
                    return duplicated == logID
                }
                return false
            }
        )
    }

    func testH13ValidatorRejectsWrongSectionAndChangedReferences() throws {
        let logID: UUID = UUID()
        let ownerID: UUID = UUID()
        let original: ExerciseDuplicateService.BackupLog = makeBackupLog(id: logID, exerciseID: ownerID)

        assertBackupIntegrityError(
            {
                try ExerciseDuplicateService.validateBackupLogs(
                    owned: [:],
                    shared: [original],
                    expected: [logID: original],
                    sharedIDs: []
                )
            },
            matches: { (error: ExerciseDuplicateService.BackupIntegrityError) -> Bool in
                if case .logInWrongSection(let misplaced) = error {
                    return misplaced == logID
                }
                return false
            }
        )

        let changed: ExerciseDuplicateService.BackupLog = makeBackupLog(id: logID, exerciseID: nil, weight: 10.0)
        assertBackupIntegrityError(
            {
                try ExerciseDuplicateService.validateBackupLogs(
                    owned: [ownerID: [changed]],
                    shared: [],
                    expected: [logID: original],
                    sharedIDs: []
                )
            },
            matches: { (error: ExerciseDuplicateService.BackupIntegrityError) -> Bool in
                if case .logRepresentationMismatch(let mismatched) = error {
                    return mismatched == logID
                }
                return false
            }
        )

        assertBackupIntegrityError(
            {
                try ExerciseDuplicateService.validateBackupLogs(
                    owned: [:],
                    shared: [],
                    expected: [logID: original],
                    sharedIDs: []
                )
            },
            matches: { (error: ExerciseDuplicateService.BackupIntegrityError) -> Bool in
                if case .missingLog(let missing) = error {
                    return missing == logID
                }
                return false
            }
        )
    }

    func testH14BothReferencesAreReassignedIndependently() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container, keeperFreeLogs: 2)

        let keeperExerciseCrossID: UUID = try insertLog(
            in: container,
            exerciseID: fixture.keeperID,
            routineExerciseID: fixture.duplicateLinkIDs[0],
            sessionID: fixture.sessionID,
            weight: 71.0
        )
        let duplicateExerciseCrossID: UUID = try insertLog(
            in: container,
            exerciseID: fixture.duplicateID,
            routineExerciseID: fixture.keeperLinkIDs[0],
            sessionID: fixture.sessionID,
            weight: 73.0
        )

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )
        XCTAssertEqual(report.mergedGroups, 1)
        XCTAssertNil(report.failure)

        let first: StoredLog = try storedLog(id: keeperExerciseCrossID, in: container)
        let second: StoredLog = try storedLog(id: duplicateExerciseCrossID, in: container)
        XCTAssertEqual(first.exerciseID, fixture.keeperID)
        XCTAssertEqual(first.routineExerciseID, fixture.keeperLinkIDs[0])
        XCTAssertEqual(second.exerciseID, fixture.keeperID)
        XCTAssertEqual(second.routineExerciseID, fixture.keeperLinkIDs[0])
    }

    func testH15MissingAppearanceReferenceBlocksTheMerge() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)
        let defaults: UserDefaults = makeDefaults()
        let missingID: UUID = UUID()

        let logID: UUID = try insertLog(
            in: container,
            exerciseID: fixture.duplicateID,
            routineExerciseID: missingID,
            sessionID: fixture.sessionID,
            weight: 77.0
        )

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory
        )

        XCTAssertNotNil(report.failure)
        XCTAssertTrue(report.failure?.contains(logID.uuidString) ?? false)
        XCTAssertEqual(report.mergedGroups, 0)
        XCTAssertTrue(try backupFiles(in: directory).isEmpty)
        try assertIntact(
            fixture,
            expectedLinkCount: 2,
            expectedLogCount: 6,
            defaults: defaults,
            in: container
        )
    }

    func testH16MissingExerciseRelationIsNeverInvented() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)

        let orphanID: UUID = try insertLog(
            in: container,
            exerciseID: nil,
            routineExerciseID: fixture.duplicateLinkIDs[0],
            sessionID: fixture.sessionID,
            weight: 68.0
        )

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )
        XCTAssertEqual(report.mergedGroups, 1)
        XCTAssertNil(report.failure)

        let stored: StoredLog = try storedLog(id: orphanID, in: container)
        XCTAssertNil(stored.exerciseID)
        XCTAssertEqual(stored.routineExerciseID, fixture.keeperLinkIDs[0])

        let backup: ExerciseDuplicateService.Backup = try readBackup(in: directory)
        let shared: [ExerciseDuplicateService.BackupLog] = try XCTUnwrap(backup.sharedLogs)
        XCTAssertNil(shared.first?.exerciseID)
        XCTAssertEqual(shared.first?.routineExerciseID, fixture.duplicateLinkIDs[0])
    }

    func testH17LogIdentityAndValuesSurviveTheMerge() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container, keeperFreeLogs: 2)
        let date: Date = Date(timeIntervalSince1970: 1_720_000_321)
        let start: Date = Date(timeIntervalSince1970: 1_720_000_000)

        let crossID: UUID = try insertLog(
            in: container,
            exerciseID: fixture.duplicateID,
            routineExerciseID: fixture.keeperLinkIDs[0],
            sessionID: fixture.sessionID,
            weight: 88.5,
            reps: 4,
            setNumber: 5,
            date: date,
            workoutStartDate: start,
            targetRepsMin: 4,
            targetRepsMax: 6,
            isCompleted: false
        )

        _ = merge(container: container, defaults: makeDefaults(), directory: directory)

        let stored: StoredLog = try storedLog(id: crossID, in: container)
        XCTAssertEqual(stored.id, crossID)
        XCTAssertEqual(stored.weight, 88.5)
        XCTAssertEqual(stored.reps, 4)
        XCTAssertEqual(stored.setNumber, 5)
        XCTAssertEqual(stored.date, date)
        XCTAssertEqual(stored.workoutStartDate, start)
        XCTAssertEqual(stored.targetRepsMin, 4)
        XCTAssertEqual(stored.targetRepsMax, 6)
        XCTAssertFalse(stored.isCompleted)
        XCTAssertEqual(stored.sessionID, fixture.sessionID)
        XCTAssertEqual(stored.exerciseID, fixture.keeperID)
        XCTAssertEqual(stored.routineExerciseID, fixture.keeperLinkIDs[0])

        let backup: ExerciseDuplicateService.Backup = try readBackup(in: directory)
        let shared: [ExerciseDuplicateService.BackupLog] = try XCTUnwrap(backup.sharedLogs)
        let entry: ExerciseDuplicateService.BackupLog = try XCTUnwrap(shared.first { (log: ExerciseDuplicateService.BackupLog) -> Bool in
            return log.id == crossID
        })
        XCTAssertEqual(entry.exerciseID, fixture.duplicateID)
        XCTAssertEqual(entry.routineExerciseID, fixture.keeperLinkIDs[0])
        XCTAssertEqual(entry.weight, 88.5)
    }

    func testH18NoLogReferencesADeletedAppearance() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container, keeperFreeLogs: 2)

        try insertLog(
            in: container,
            exerciseID: fixture.duplicateID,
            routineExerciseID: fixture.keeperLinkIDs[0],
            sessionID: fixture.sessionID,
            weight: 69.0
        )

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: makeDefaults(),
            directory: directory
        )
        XCTAssertEqual(report.mergedGroups, 1)

        let appearances: [UUID: UUID] = try appearanceExercises(in: container)
        let context: ModelContext = makeContext(container)
        let logs: [WorkoutSetLog] = try context.fetch(FetchDescriptor<WorkoutSetLog>())
        for log in logs {
            guard let reference: UUID = log.routineExerciseID else { continue }
            XCTAssertNotNil(appearances[reference], "Referencia huérfana en \(log.id.uuidString)")
            XCTAssertFalse(fixture.duplicateLinkIDs.contains(reference))
        }
    }

    func testH19LogReadFailureLeavesCrossReferencesIntact() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)
        let defaults: UserDefaults = makeDefaults()

        let crossID: UUID = try insertLog(
            in: container,
            exerciseID: fixture.keeperID,
            routineExerciseID: fixture.duplicateLinkIDs[0],
            sessionID: fixture.sessionID,
            weight: 72.5
        )

        var source: ExerciseDuplicateService.MergeDataSource = ExerciseDuplicateService.MergeDataSource.live
        source.fetchLogs = { (_: ModelContext) throws -> [WorkoutSetLog] in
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
        XCTAssertTrue(try backupFiles(in: directory).isEmpty)
        try assertIntact(
            fixture,
            expectedLinkCount: 2,
            expectedLogCount: 6,
            defaults: defaults,
            in: container
        )
        let stored: StoredLog = try storedLog(id: crossID, in: container)
        XCTAssertEqual(stored.exerciseID, fixture.keeperID)
        XCTAssertEqual(stored.routineExerciseID, fixture.duplicateLinkIDs[0])
    }

    func testH20BackupFailureWritesNoJSONAndKeepsReferences() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)
        let defaults: UserDefaults = makeDefaults()

        let crossID: UUID = try insertLog(
            in: container,
            exerciseID: fixture.keeperID,
            routineExerciseID: fixture.duplicateLinkIDs[0],
            sessionID: fixture.sessionID,
            weight: 72.5
        )

        var source: ExerciseDuplicateService.MergeDataSource = ExerciseDuplicateService.MergeDataSource.live
        source.encodeBackup = { (_: ExerciseDuplicateService.Backup) throws -> Data in
            throw SimulatedFailure()
        }

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory,
            source: source
        )

        XCTAssertNotNil(report.failure)
        XCTAssertTrue(try backupFiles(in: directory).isEmpty)
        try assertIntact(
            fixture,
            expectedLinkCount: 2,
            expectedLogCount: 6,
            defaults: defaults,
            in: container
        )
        let stored: StoredLog = try storedLog(id: crossID, in: container)
        XCTAssertEqual(stored.routineExerciseID, fixture.duplicateLinkIDs[0])
    }

    func testH21ReassignmentFailureRollsBackBothReferences() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container, keeperFreeLogs: 2)
        let defaults: UserDefaults = makeDefaults()

        let crossID: UUID = try insertLog(
            in: container,
            exerciseID: fixture.keeperID,
            routineExerciseID: fixture.duplicateLinkIDs[0],
            sessionID: fixture.sessionID,
            weight: 72.5
        )

        var source: ExerciseDuplicateService.MergeDataSource = ExerciseDuplicateService.MergeDataSource.live
        source.reassignRoutineExercise = { (_: WorkoutSetLog, _: UUID) throws -> Void in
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
        try assertIntact(
            fixture,
            expectedLinkCount: 2,
            expectedLogCount: 8,
            defaults: defaults,
            in: container
        )
        let stored: StoredLog = try storedLog(id: crossID, in: container)
        XCTAssertEqual(stored.exerciseID, fixture.keeperID)
        XCTAssertEqual(stored.routineExerciseID, fixture.duplicateLinkIDs[0])
    }

    func testH22SaveFailureRollsBackReferencesAndLeavesTheFlagUnset() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container, keeperFreeLogs: 2)
        let defaults: UserDefaults = makeDefaults()

        let crossID: UUID = try insertLog(
            in: container,
            exerciseID: fixture.keeperID,
            routineExerciseID: fixture.duplicateLinkIDs[0],
            sessionID: fixture.sessionID,
            weight: 72.5
        )

        var source: ExerciseDuplicateService.MergeDataSource = ExerciseDuplicateService.MergeDataSource.live
        source.save = { (_: ModelContext) throws -> Void in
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
        XCTAssertFalse(defaults.bool(forKey: ExerciseDuplicateService.mergeFlagKey))
        try assertIntact(
            fixture,
            expectedLinkCount: 2,
            expectedLogCount: 8,
            defaults: defaults,
            in: container
        )
        let stored: StoredLog = try storedLog(id: crossID, in: container)
        XCTAssertEqual(stored.exerciseID, fixture.keeperID)
        XCTAssertEqual(stored.routineExerciseID, fixture.duplicateLinkIDs[0])
    }

    func testH23PendingSharedContextChangesSurviveTheFailure() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture: Fixture = try makeFixture(in: container)
        let defaults: UserDefaults = makeDefaults()

        let sharedContext: ModelContext = makeContext(container)
        let exercises: [Exercise] = try sharedContext.fetch(FetchDescriptor<Exercise>())
        let keeper: Exercise = try XCTUnwrap(exercises.first { (item: Exercise) -> Bool in
            return item.id == fixture.keeperID
        })
        keeper.notes = "cambio pendiente"

        var source: ExerciseDuplicateService.MergeDataSource = ExerciseDuplicateService.MergeDataSource.live
        source.save = { (_: ModelContext) throws -> Void in
            throw SimulatedFailure()
        }

        let report: ExerciseDuplicateService.DuplicateMergeReport = merge(
            container: container,
            defaults: defaults,
            directory: directory,
            source: source
        )

        XCTAssertNotNil(report.failure)
        XCTAssertEqual(keeper.notes, "cambio pendiente")
        XCTAssertFalse(defaults.bool(forKey: ExerciseDuplicateService.mergeFlagKey))

        let freshContext: ModelContext = makeContext(container)
        let stored: [Exercise] = try freshContext.fetch(FetchDescriptor<Exercise>())
        XCTAssertEqual(stored.first { (item: Exercise) -> Bool in
            return item.id == fixture.keeperID
        }?.notes, "")
    }

    func testH24VersionFourBackupStillDecodesWithoutSharedLogs() throws {
        let keptID: UUID = UUID()
        let json: String = """
        {
          "version": 4,
          "generatedAt": "2026-01-02T03:04:05Z",
          "reason": "copia v4",
          "totalGroups": 1,
          "totalRemoved": 0,
          "totalLogsMoved": 0,
          "summary": [],
          "groups": [
            {
              "canonicalName": "press banca plano",
              "keptName": "Press banca",
              "finalName": "Press banca plano",
              "kept": {
                "id": "\(keptID.uuidString)",
                "name": "Press banca",
                "muscleGroup": "chest",
                "equipment": "olympicBar",
                "requiresStraps": false,
                "hasCustomRequiresStraps": false,
                "isCompound": true,
                "targetReps": "6-8",
                "primaryMuscles": ["chest"],
                "secondaryMuscles": ["triceps"],
                "notes": "",
                "logs": [],
                "routines": [],
                "sessionRecords": []
              },
              "removed": []
            }
          ]
        }
        """

        let data: Data = try XCTUnwrap(json.data(using: .utf8))
        let backup: ExerciseDuplicateService.Backup = try ExerciseDuplicateService.decode(data)
        XCTAssertEqual(backup.version, 4)
        XCTAssertNil(backup.sharedLogs)
        XCTAssertNil(backup.groups.first?.configurationConflict)
        XCTAssertNil(backup.groups.first?.sharedSessionRecords)
        XCTAssertEqual(backup.groups.first?.kept.id, keptID)
    }

    private func makeTwoGroupScenario(in container: ModelContainer) throws -> TwoGroupFixture {
        let context: ModelContext = makeContext(container)

        let keeperOne: Exercise = Exercise(
            name: "Press banca",
            muscleGroup: .chest,
            primaryMuscles: [.chest],
            secondaryMuscles: [.triceps]
        )
        let duplicateOne: Exercise = Exercise(
            name: "Bench press",
            muscleGroup: .chest,
            primaryMuscles: [.chest],
            secondaryMuscles: [.triceps]
        )
        let keeperTwo: Exercise = Exercise(
            name: "Sentadilla",
            muscleGroup: .quads,
            primaryMuscles: [.quads],
            secondaryMuscles: [.glutes]
        )
        let duplicateTwo: Exercise = Exercise(
            name: "Squat",
            muscleGroup: .quads,
            primaryMuscles: [.quads],
            secondaryMuscles: [.glutes]
        )
        context.insert(keeperOne)
        context.insert(duplicateOne)
        context.insert(keeperTwo)
        context.insert(duplicateTwo)

        let session: WorkoutSession = WorkoutSession(
            startDate: Date(timeIntervalSince1970: 1_700_000_000),
            endDate: Date(timeIntervalSince1970: 1_700_003_600),
            routineName: "MIXTO"
        )
        context.insert(session)

        let routineOne: Routine = Routine(name: "PECHO", sortOrder: 0, source: .manual)
        let routineTwo: Routine = Routine(name: "PIERNA", sortOrder: 1, source: .manual)
        context.insert(routineOne)
        context.insert(routineTwo)
        try context.save()

        let duplicateOneLink: RoutineExercise = RoutineExercise(exercise: duplicateOne, sortOrder: 0)
        let duplicateTwoLink: RoutineExercise = RoutineExercise(exercise: duplicateTwo, sortOrder: 0)
        context.insert(duplicateOneLink)
        context.insert(duplicateTwoLink)
        routineOne.exercises = [duplicateOneLink]
        routineTwo.exercises = [duplicateTwoLink]
        try context.save()

        var logs: [WorkoutSetLog] = []
        for exercise in [keeperOne, keeperTwo] {
            for index in 0..<3 {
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
        }
        for exercise in [duplicateOne, duplicateTwo] {
            let log: WorkoutSetLog = WorkoutSetLog(
                weight: 80.0,
                reps: 5,
                isCompleted: true,
                setNumber: 1,
                exercise: exercise,
                session: session
            )
            context.insert(log)
            logs.append(log)
        }
        session.setsCompleted = logs

        let crossLog: WorkoutSetLog = WorkoutSetLog(
            weight: 99.0,
            reps: 6,
            isCompleted: true,
            routineExerciseID: duplicateTwoLink.id,
            setNumber: 2,
            exercise: keeperOne,
            session: session
        )
        context.insert(crossLog)
        session.setsCompleted.append(crossLog)
        try context.save()

        return TwoGroupFixture(
            keeperOneID: keeperOne.id,
            duplicateOneID: duplicateOne.id,
            duplicateOneLinkID: duplicateOneLink.id,
            keeperTwoID: keeperTwo.id,
            duplicateTwoID: duplicateTwo.id,
            duplicateTwoLinkID: duplicateTwoLink.id,
            crossLogID: crossLog.id,
            sessionID: session.id
        )
    }
}
