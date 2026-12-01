import XCTest
import Foundation
import SwiftData

@testable import AppGym

// MARK: - Integridad de identidades del historial

/// Verifica que la reconstrucción del historial no añade dos veces la misma
/// serie serializada, no elige una versión arbitraria cuando dos registros
/// comparten UUID con contenidos distintos y no descarta series legítimas por
/// una coincidencia temporal ambigua o por compartir valores.
final class ProgressIdentityIntegrityTests: XCTestCase {

    private var container: ModelContainer!
    private var context: ModelContext!

    private let sessionStart: Date = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUpWithError() throws {
        try super.setUpWithError()
        let schema: Schema = Schema(versionedSchema: AppSchemaV7.self)
        let configuration: ModelConfiguration = ModelConfiguration(isStoredInMemoryOnly: true)
        container = try ModelContainer(for: schema, configurations: [configuration])
        context = ModelContext(container)
    }

    override func tearDownWithError() throws {
        context = nil
        container = nil
        try super.tearDownWithError()
    }

    // MARK: Utilidades

    private func makeExercise(
        _ name: String,
        primary: [MuscleGroup] = [.chest]
    ) -> Exercise {
        let created: Exercise = Exercise(name: name, muscleGroup: primary.first ?? .chest)
        created.primaryMuscles = primary
        context.insert(created)
        return created
    }

    private func makeSession() -> WorkoutSession {
        let created: WorkoutSession = WorkoutSession(
            startDate: sessionStart,
            endDate: sessionStart.addingTimeInterval(5400.0),
            routineName: "PECHO"
        )
        context.insert(created)
        return created
    }

    @discardableResult
    private func makeLog(
        session: WorkoutSession,
        exercise: Exercise?,
        offset: TimeInterval,
        setNumber: Int?,
        weight: Double = 60.0,
        reps: Int = 8,
        isCompleted: Bool = true,
        routineExerciseID: UUID? = nil
    ) -> WorkoutSetLog {
        let log: WorkoutSetLog = WorkoutSetLog(
            date: session.startDate.addingTimeInterval(offset),
            workoutStartDate: session.startDate,
            weight: weight,
            reps: reps,
            isCompleted: isCompleted,
            routineExerciseID: routineExerciseID,
            setNumber: setNumber,
            exercise: exercise,
            session: session
        )
        context.insert(log)
        return log
    }

    private func setRecord(
        id: UUID = UUID(),
        number: Int,
        offset: TimeInterval,
        weight: Double = 60.0,
        reps: Int = 8,
        session: WorkoutSession
    ) -> WorkoutSetRecord {
        return WorkoutSetRecord(
            id: id,
            setNumber: number,
            weight: weight,
            reps: reps,
            setCompletedTime: session.startDate.addingTimeInterval(offset),
            restDuration: 60.0
        )
    }

    private func makeRecord(
        id: UUID = UUID(),
        exerciseID: UUID?,
        name: String,
        start: TimeInterval,
        end: TimeInterval,
        sets: [WorkoutSetRecord],
        session: WorkoutSession
    ) -> WorkoutExerciseRecord {
        return WorkoutExerciseRecord(
            id: id,
            exerciseID: exerciseID,
            exerciseName: name,
            exerciseStartTime: session.startDate.addingTimeInterval(start),
            exerciseEndTime: session.startDate.addingTimeInterval(end),
            sets: sets
        )
    }

    private func detail(_ session: WorkoutSession) -> WorkoutHistorySessionDetail {
        return WorkoutHistoryDetailBuilder.detail(for: session)
    }

    // MARK: E.1 — UUID serializado repetido con contenido idéntico

    func testSharedSerializedUUIDWithSameContentAppearsOnce() {
        let session: WorkoutSession = makeSession()
        let bench: Exercise = makeExercise("Press banca")
        let log: WorkoutSetLog = makeLog(session: session, exercise: bench, offset: 0.0, setNumber: 1)
        session.setsCompleted = [log]

        let sharedSetID: UUID = UUID()
        let first: WorkoutExerciseRecord = makeRecord(
            exerciseID: bench.id,
            name: "Press banca",
            start: 0.0,
            end: 600.0,
            sets: [setRecord(id: sharedSetID, number: 2, offset: 600.0, session: session)],
            session: session
        )
        let second: WorkoutExerciseRecord = makeRecord(
            exerciseID: bench.id,
            name: "Press banca",
            start: 0.0,
            end: 600.0,
            sets: [setRecord(id: sharedSetID, number: 2, offset: 600.0, session: session)],
            session: session
        )
        session.exerciseRecords = [first, second]

        let result: WorkoutHistorySessionDetail = detail(session)

        XCTAssertEqual(result.exerciseCount, 1)
        XCTAssertEqual(result.setCount, 2)
        XCTAssertEqual(result.exercises[0].sets.filter { (set: WorkoutHistorySetDetail) -> Bool in
            return set.id == sharedSetID
        }.count, 1)
        XCTAssertNil(result.exercises[0].sets.first(where: { (set: WorkoutHistorySetDetail) -> Bool in
            return set.id == sharedSetID
        })?.conflict)
        XCTAssertEqual(result.conflictingSetCount, 0)
    }

    // MARK: E.2 — UUID serializado repetido con contenido contradictorio

    func testSharedSerializedUUIDWithConflictingContentKeepsBothVariants() {
        let session: WorkoutSession = makeSession()
        let bench: Exercise = makeExercise("Press banca")
        let log: WorkoutSetLog = makeLog(session: session, exercise: bench, offset: 0.0, setNumber: 1)
        session.setsCompleted = [log]

        let sharedSetID: UUID = UUID()
        let first: WorkoutExerciseRecord = makeRecord(
            exerciseID: bench.id,
            name: "Press banca",
            start: 0.0,
            end: 600.0,
            sets: [setRecord(id: sharedSetID, number: 2, offset: 600.0, weight: 60.0, reps: 8, session: session)],
            session: session
        )
        let second: WorkoutExerciseRecord = makeRecord(
            exerciseID: bench.id,
            name: "Press banca",
            start: 0.0,
            end: 600.0,
            sets: [setRecord(id: sharedSetID, number: 2, offset: 600.0, weight: 70.0, reps: 6, session: session)],
            session: session
        )
        session.exerciseRecords = [first, second]

        let result: WorkoutHistorySessionDetail = detail(session)

        XCTAssertEqual(result.setCount, 2)
        XCTAssertEqual(result.conflictingSetCount, 1)

        guard let conflicting: WorkoutHistorySetDetail = result.exercises[0].sets.first(where: { (set: WorkoutHistorySetDetail) -> Bool in
            return set.id == sharedSetID
        }), let conflict: WorkoutHistorySetConflict = conflicting.conflict else {
            return XCTFail("La serie compartida debe conservar su conflicto explícito")
        }

        XCTAssertEqual(conflict.kind, .sharedIdentity)
        // Ninguna de las dos versiones se descarta.
        XCTAssertEqual(conflict.variants.count, 2)
        XCTAssertTrue(conflict.variants.contains { (variant: WorkoutHistorySetVariant) -> Bool in
            return variant.weight == 60.0 && variant.reps == 8
        })
        XCTAssertTrue(conflict.variants.contains { (variant: WorkoutHistorySetVariant) -> Bool in
            return variant.weight == 70.0 && variant.reps == 6
        })
        // El UUID persistido no se sustituye.
        XCTAssertEqual(conflicting.id, sharedSetID)
    }

    // MARK: E.3 — Correspondencia temporal única

    func testUniqueTemporalMatchIsRepresentedOnce() {
        let session: WorkoutSession = makeSession()
        let bench: Exercise = makeExercise("Press banca")
        let log: WorkoutSetLog = makeLog(session: session, exercise: bench, offset: 0.0, setNumber: 1, weight: 60.0, reps: 8)
        session.setsCompleted = [log]

        session.exerciseRecords = [
            makeRecord(
                exerciseID: bench.id,
                name: "Press banca",
                start: 0.0,
                end: 1.5,
                sets: [setRecord(number: 1, offset: 1.5, weight: 60.0, reps: 8, session: session)],
                session: session
            )
        ]

        let result: WorkoutHistorySessionDetail = detail(session)

        XCTAssertEqual(result.setCount, 1)
        XCTAssertEqual(result.exercises[0].sets.first?.source, .log)
        XCTAssertNil(result.exercises[0].sets.first?.conflict)
    }

    // MARK: E.4 — Correspondencia temporal ambigua

    func testAmbiguousTemporalMatchKeepsSerializedSet() {
        let session: WorkoutSession = makeSession()
        let bench: Exercise = makeExercise("Press banca")

        let first: WorkoutSetLog = makeLog(session: session, exercise: bench, offset: 0.0, setNumber: 1, weight: 60.0, reps: 8)
        let second: WorkoutSetLog = makeLog(session: session, exercise: bench, offset: 0.5, setNumber: 1, weight: 60.0, reps: 8)
        session.setsCompleted = [first, second]

        let serializedID: UUID = UUID()
        session.exerciseRecords = [
            makeRecord(
                exerciseID: bench.id,
                name: "Press banca",
                start: 0.0,
                end: 1.0,
                sets: [setRecord(id: serializedID, number: 1, offset: 1.0, weight: 60.0, reps: 8, session: session)],
                session: session
            )
        ]

        let result: WorkoutHistorySessionDetail = detail(session)

        // No se elige uno de los dos logs ni se descarta la serie serializada.
        XCTAssertEqual(result.setCount, 3)
        XCTAssertEqual(result.conflictingSetCount, 1)

        guard let ambiguous: WorkoutHistorySetDetail = result.exercises[0].sets.first(where: { (set: WorkoutHistorySetDetail) -> Bool in
            return set.id == serializedID
        }), let conflict: WorkoutHistorySetConflict = ambiguous.conflict else {
            return XCTFail("La serie ambigua debe conservarse con su diagnóstico")
        }

        XCTAssertEqual(conflict.kind, .ambiguousTemporalMatch(candidates: 2))
        XCTAssertEqual(conflict.variants.count, 2)
        XCTAssertEqual(ambiguous.source, .serializedRecord)
    }

    // MARK: E.5 — Series diferentes con valores idénticos

    func testDifferentSetsWithIdenticalValuesAreBothKept() {
        let session: WorkoutSession = makeSession()
        let bench: Exercise = makeExercise("Press banca")

        let first: WorkoutSetLog = makeLog(session: session, exercise: bench, offset: 0.0, setNumber: 1, weight: 60.0, reps: 8)
        let second: WorkoutSetLog = makeLog(session: session, exercise: bench, offset: 1.0, setNumber: 1, weight: 60.0, reps: 8)
        session.setsCompleted = [first, second]

        let result: WorkoutHistorySessionDetail = detail(session)

        XCTAssertEqual(result.setCount, 2)
        XCTAssertEqual(Set(result.exercises[0].sets.map { (set: WorkoutHistorySetDetail) -> UUID in set.id }).count, 2)
        XCTAssertEqual(result.exercises[0].sets.map { (set: WorkoutHistorySetDetail) -> Double in set.weight }, [60.0, 60.0])
        XCTAssertEqual(result.exercises[0].sets.map { (set: WorkoutHistorySetDetail) -> Int in set.reps }, [8, 8])
    }

    // MARK: E.6 — Dos apariciones del mismo ejercicio

    func testTwoAppearancesKeepTheirSetsSeparate() {
        let session: WorkoutSession = makeSession()
        let bench: Exercise = makeExercise("Press banca")
        let firstAppearance: UUID = UUID()
        let secondAppearance: UUID = UUID()

        let firstSets: [WorkoutSetLog] = [
            makeLog(session: session, exercise: bench, offset: 0.0, setNumber: 1, routineExerciseID: firstAppearance),
            makeLog(session: session, exercise: bench, offset: 300.0, setNumber: 2, routineExerciseID: firstAppearance)
        ]
        let secondSets: [WorkoutSetLog] = [
            makeLog(session: session, exercise: bench, offset: 1800.0, setNumber: 1, routineExerciseID: secondAppearance),
            makeLog(session: session, exercise: bench, offset: 2100.0, setNumber: 2, routineExerciseID: secondAppearance)
        ]
        session.setsCompleted = firstSets + secondSets

        session.exerciseRecords = [
            makeRecord(
                id: firstAppearance,
                exerciseID: bench.id,
                name: "Press banca",
                start: 0.0,
                end: 300.0,
                sets: firstSets.map { (log: WorkoutSetLog) -> WorkoutSetRecord in
                    return setRecord(id: log.id, number: log.setNumber ?? 1, offset: log.date.timeIntervalSince(session.startDate), session: session)
                },
                session: session
            ),
            makeRecord(
                id: secondAppearance,
                exerciseID: bench.id,
                name: "Press banca",
                start: 1800.0,
                end: 2100.0,
                sets: secondSets.map { (log: WorkoutSetLog) -> WorkoutSetRecord in
                    return setRecord(id: log.id, number: log.setNumber ?? 1, offset: log.date.timeIntervalSince(session.startDate), session: session)
                },
                session: session
            )
        ]

        let result: WorkoutHistorySessionDetail = detail(session)

        XCTAssertEqual(result.exerciseCount, 2)
        XCTAssertEqual(result.exercises.map { (exercise: WorkoutHistoryExerciseDetail) -> UUID in exercise.id },
                       [firstAppearance, secondAppearance])
        XCTAssertEqual(result.exercises.map { (exercise: WorkoutHistoryExerciseDetail) -> Int in exercise.sets.count }, [2, 2])
        XCTAssertEqual(result.setCount, 4)
    }

    // MARK: E.7 — Ejercicios con nombres iguales

    func testExercisesWithEqualNamesAreNotMerged() {
        let session: WorkoutSession = makeSession()
        let first: Exercise = makeExercise("Press banca")
        let second: Exercise = makeExercise("Press banca")
        XCTAssertNotEqual(first.id, second.id)

        session.setsCompleted = [
            makeLog(session: session, exercise: first, offset: 0.0, setNumber: 1),
            makeLog(session: session, exercise: second, offset: 300.0, setNumber: 1)
        ]

        let result: WorkoutHistorySessionDetail = detail(session)

        XCTAssertEqual(result.exerciseCount, 2)
        XCTAssertEqual(result.exercises.map { (exercise: WorkoutHistoryExerciseDetail) -> UUID in exercise.id },
                       [first.id, second.id])
    }

    // MARK: E.8 — Integridad de las rutas de creación y serialización

    func testSerializedRecordIdentifiersAreUniquePerSession() {
        let session: WorkoutSession = makeSession()
        let bench: Exercise = makeExercise("Press banca")
        let row: Exercise = makeExercise("Remo", primary: [.lats])

        let logs: [WorkoutSetLog] = [
            makeLog(session: session, exercise: bench, offset: 0.0, setNumber: 1),
            makeLog(session: session, exercise: bench, offset: 300.0, setNumber: 2),
            makeLog(session: session, exercise: row, offset: 900.0, setNumber: 1),
            makeLog(session: session, exercise: row, offset: 1200.0, setNumber: 2),
            makeLog(session: session, exercise: row, offset: 1500.0, setNumber: 3)
        ]
        session.setsCompleted = logs

        let records: [WorkoutExerciseRecord] = WorkoutMetricsCalculator.buildExerciseRecords(for: session)

        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(Set(records.map { (record: WorkoutExerciseRecord) -> UUID in record.id }).count, 2)

        let setIDs: [UUID] = records.flatMap { (record: WorkoutExerciseRecord) -> [UUID] in
            return record.sets.map { (set: WorkoutSetRecord) -> UUID in set.id }
        }
        XCTAssertEqual(setIDs.count, 5)
        XCTAssertEqual(Set(setIDs).count, 5)
        // La identidad de cada serie serializada es la de su log real.
        XCTAssertEqual(Set(setIDs), Set(logs.map { (log: WorkoutSetLog) -> UUID in log.id }))
    }

    @MainActor
    func testCopyingRoutineAppearanceGetsFreshIdentity() {
        let exercise: Exercise = makeExercise("Press banca")
        let original: RoutineExercise = RoutineExercise(
            exercise: exercise,
            defaultSets: 4,
            targetRepsMin: 6,
            targetRepsMax: 8,
            sortOrder: 2,
            defaultWeight: 70.0,
            restSeconds: 120
        )

        let firstCopy: RoutineExercise = ActiveWorkoutViewModel.copyOfRoutineExercise(original)
        let secondCopy: RoutineExercise = ActiveWorkoutViewModel.copyOfRoutineExercise(original)

        // Copiar una rutina crea apariciones independientes: nunca reutiliza la
        // identidad de la aparición de origen.
        XCTAssertNotEqual(firstCopy.id, original.id)
        XCTAssertNotEqual(secondCopy.id, original.id)
        XCTAssertNotEqual(firstCopy.id, secondCopy.id)
        // El ejercicio del catálogo sí se comparte: su identidad no cambia.
        XCTAssertTrue(firstCopy.exercise === exercise)
        XCTAssertEqual(firstCopy.defaultSets, 4)
        XCTAssertEqual(firstCopy.restSeconds, 120)
    }

    // MARK: Diagnóstico de identidad frente al log

    func testStaleSerializedValuesDoNotDuplicateTheLog() {
        let session: WorkoutSession = makeSession()
        let bench: Exercise = makeExercise("Press banca")
        let log: WorkoutSetLog = makeLog(session: session, exercise: bench, offset: 0.0, setNumber: 1, weight: 60.0, reps: 8)
        session.setsCompleted = [log]

        // El respaldo conserva la identidad del log pero con otros valores.
        session.exerciseRecords = [
            makeRecord(
                exerciseID: bench.id,
                name: "Press banca",
                start: 0.0,
                end: 0.0,
                sets: [setRecord(id: log.id, number: 1, offset: 0.0, weight: 90.0, reps: 3, session: session)],
                session: session
            )
        ]

        let result: WorkoutHistorySessionDetail = detail(session)

        XCTAssertEqual(result.setCount, 1)
        XCTAssertEqual(result.exercises[0].sets.first?.weight, 60.0)
        XCTAssertEqual(result.conflictingSetCount, 1)

        guard let conflict: WorkoutHistorySetConflict = result.exercises[0].sets.first?.conflict else {
            return XCTFail("El desvío de valores debe quedar registrado")
        }
        XCTAssertEqual(conflict.kind, .divergentValues(candidates: 1))
        XCTAssertEqual(conflict.variants.count, 2)
    }
}
