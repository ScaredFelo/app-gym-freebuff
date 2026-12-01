import XCTest
import Foundation
import SwiftData

@testable import AppGym

// MARK: - Robustez del historial y del respaldo serializado

/// Verifica las tres correcciones de PROGRESS 02.1: los ejercicios sin
/// identificador no se agrupan arbitrariamente, el respaldo serializado se
/// integra ejercicio a ejercicio (no solo cuando la sesión entera carece de
/// logs) y ninguna serie se duplica al combinar las dos fuentes.
final class ProgressHistoryFallbackTests: XCTestCase {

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
        primary: [MuscleGroup],
        secondary: [MuscleGroup] = [],
        trackingMode: ExerciseTrackingMode = .reps
    ) -> Exercise {
        let created: Exercise = Exercise(
            name: name,
            muscleGroup: primary.first ?? .chest,
            trackingMode: trackingMode
        )
        created.primaryMuscles = primary
        created.secondaryMuscles = secondary
        context.insert(created)
        return created
    }

    private func makeSession(routineName: String = "PECHO") -> WorkoutSession {
        let created: WorkoutSession = WorkoutSession(
            startDate: sessionStart,
            endDate: sessionStart.addingTimeInterval(5400.0),
            routineName: routineName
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
        number: Int,
        offset: TimeInterval,
        weight: Double = 60.0,
        reps: Int = 8,
        id: UUID = UUID(),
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

    // MARK: A. Agrupación histórica

    func testDifferentRoutineAppearancesAreNeverGrouped() {
        let session: WorkoutSession = makeSession()
        let bench: Exercise = makeExercise("Press banca", primary: [.chest])
        let first: UUID = UUID()
        let second: UUID = UUID()

        session.setsCompleted = [
            makeLog(session: session, exercise: bench, offset: 0.0, setNumber: 1, routineExerciseID: first),
            makeLog(session: session, exercise: bench, offset: 300.0, setNumber: 2, routineExerciseID: first),
            makeLog(session: session, exercise: bench, offset: 1800.0, setNumber: 1, routineExerciseID: second),
            makeLog(session: session, exercise: bench, offset: 2100.0, setNumber: 2, routineExerciseID: second)
        ]

        let result: WorkoutHistorySessionDetail = detail(session)

        // Dos bloques de la rutina, dos ejercicios: nunca uno solo.
        XCTAssertEqual(result.exerciseCount, 2)
        XCTAssertEqual(result.exercises.map { (exercise: WorkoutHistoryExerciseDetail) -> Int in exercise.sets.count }, [2, 2])
        XCTAssertEqual(Set(result.exercises.map { (exercise: WorkoutHistoryExerciseDetail) -> UUID in exercise.id }).count, 2)
    }

    func testDifferentCatalogExercisesAreNeverGrouped() {
        let session: WorkoutSession = makeSession()
        let bench: Exercise = makeExercise("Press banca", primary: [.chest])
        let row: Exercise = makeExercise("Remo", primary: [.lats])

        session.setsCompleted = [
            makeLog(session: session, exercise: bench, offset: 0.0, setNumber: 1),
            makeLog(session: session, exercise: row, offset: 300.0, setNumber: 1)
        ]

        let result: WorkoutHistorySessionDetail = detail(session)

        XCTAssertEqual(result.exerciseCount, 2)
        XCTAssertEqual(result.exercises.map { (exercise: WorkoutHistoryExerciseDetail) -> String in exercise.name }, ["Press banca", "Remo"])
    }

    func testLogsWithoutIdentityStaySeparate() {
        let session: WorkoutSession = makeSession()

        // Sin aparición, sin ejercicio y sin registros serializados: no hay
        // ninguna identidad común, así que no se agrupan.
        session.setsCompleted = [
            makeLog(session: session, exercise: nil, offset: 0.0, setNumber: 1),
            makeLog(session: session, exercise: nil, offset: 300.0, setNumber: 1)
        ]

        let result: WorkoutHistorySessionDetail = detail(session)

        XCTAssertEqual(result.exerciseCount, 2)
        XCTAssertEqual(result.exercises.map { (exercise: WorkoutHistoryExerciseDetail) -> Int in exercise.sets.count }, [1, 1])
        XCTAssertEqual(Set(result.exercises.map { (exercise: WorkoutHistoryExerciseDetail) -> UUID in exercise.id }).count, 2)
    }

    func testSerializedRecordRestoresIdentityOfUnidentifiedLogs() {
        let session: WorkoutSession = makeSession()
        let row: Exercise = makeExercise("Remo", primary: [.lats])

        let log: WorkoutSetLog = makeLog(session: session, exercise: nil, offset: 300.0, setNumber: 1)
        session.setsCompleted = [log]
        session.exerciseRecords = [
            makeRecord(
                exerciseID: row.id,
                name: "Remo",
                start: 0.0,
                end: 600.0,
                sets: [setRecord(number: 1, offset: 300.0, session: session)],
                session: session
            )
        ]

        let result: WorkoutHistorySessionDetail = detail(session)

        // La correspondencia inequívoca recupera la identidad del ejercicio y
        // la serie no se duplica.
        XCTAssertEqual(result.exerciseCount, 1)
        XCTAssertEqual(result.exercises.first?.name, "Remo")
        XCTAssertEqual(result.setCount, 1)
        XCTAssertEqual(result.exercises.first?.id, row.id)
    }

    func testSameNameDoesNotMergeUnidentifiedExercises() {
        let session: WorkoutSession = makeSession()

        let first: WorkoutSetLog = makeLog(session: session, exercise: nil, offset: 0.0, setNumber: 1)
        let second: WorkoutSetLog = makeLog(session: session, exercise: nil, offset: 1800.0, setNumber: 1)
        session.setsCompleted = [first, second]

        // Dos registros distintos con el mismo nombre: el nombre no es una
        // identidad suficiente.
        session.exerciseRecords = [
            makeRecord(exerciseID: nil, name: "Press banca", start: -60.0, end: 60.0,
                       sets: [setRecord(number: 1, offset: 0.0, session: session)], session: session),
            makeRecord(exerciseID: nil, name: "Press banca", start: 1740.0, end: 1860.0,
                       sets: [setRecord(number: 1, offset: 1800.0, session: session)], session: session)
        ]

        let result: WorkoutHistorySessionDetail = detail(session)

        XCTAssertEqual(result.exerciseCount, 2)
        XCTAssertEqual(result.exercises.map { (exercise: WorkoutHistoryExerciseDetail) -> UUID in exercise.id }.count, 2)
        XCTAssertEqual(result.setCount, 2)
    }

    func testAmbiguousRecordsDoNotMerge() {
        let session: WorkoutSession = makeSession()

        // La serie cae dentro de dos bloques serializados: no se puede saber a
        // cuál pertenece, así que no se asigna a ninguno.
        session.setsCompleted = [makeLog(session: session, exercise: nil, offset: 300.0, setNumber: 1)]
        session.exerciseRecords = [
            makeRecord(exerciseID: nil, name: "Press banca", start: 0.0, end: 600.0,
                       sets: [setRecord(number: 1, offset: 0.0, weight: 80.0, reps: 5, session: session)], session: session),
            makeRecord(exerciseID: nil, name: "Remo", start: 120.0, end: 900.0,
                       sets: [setRecord(number: 1, offset: 600.0, weight: 40.0, reps: 10, session: session)], session: session)
        ]

        let result: WorkoutHistorySessionDetail = detail(session)

        // El log queda como bloque propio y los dos registros conservan sus
        // series: no se inventa una asignación.
        XCTAssertEqual(result.exerciseCount, 3)
        XCTAssertEqual(result.setCount, 3)
        XCTAssertEqual(result.exercises.map { (exercise: WorkoutHistoryExerciseDetail) -> Int in exercise.sets.count }, [1, 1, 1])
    }

    // MARK: B. Respaldo parcial por ejercicio

    func testPartialFallbackKeepsEveryExercise() {
        let session: WorkoutSession = makeSession()
        let bench: Exercise = makeExercise("Press banca", primary: [.chest])
        let row: Exercise = makeExercise("Remo", primary: [.lats])
        let curl: Exercise = makeExercise("Curl bíceps", primary: [.biceps])

        let logs: [WorkoutSetLog] = [
            makeLog(session: session, exercise: bench, offset: 0.0, setNumber: 1),
            makeLog(session: session, exercise: bench, offset: 300.0, setNumber: 2),
            makeLog(session: session, exercise: bench, offset: 600.0, setNumber: 3)
        ]
        session.setsCompleted = logs

        // El respaldo repite Press banca (con los mismos identificadores de
        // serie) y añade Remo y Curl, que no tienen logs.
        let benchRecord: WorkoutExerciseRecord = makeRecord(
            exerciseID: bench.id,
            name: "Press banca",
            start: 0.0,
            end: 600.0,
            sets: [
                setRecord(number: 1, offset: 0.0, id: logs[0].id, session: session),
                setRecord(number: 2, offset: 300.0, id: logs[1].id, session: session),
                setRecord(number: 3, offset: 600.0, id: logs[2].id, session: session)
            ],
            session: session
        )
        let rowRecord: WorkoutExerciseRecord = makeRecord(
            exerciseID: row.id,
            name: "Remo",
            start: 1200.0,
            end: 2100.0,
            sets: (1...4).map { (number: Int) -> WorkoutSetRecord in
                setRecord(number: number, offset: 1200.0 + Double(number) * 300.0, weight: 40.0, reps: 10, session: session)
            },
            session: session
        )
        let curlRecord: WorkoutExerciseRecord = makeRecord(
            exerciseID: curl.id,
            name: "Curl bíceps",
            start: 2400.0,
            end: 2700.0,
            sets: (1...2).map { (number: Int) -> WorkoutSetRecord in
                setRecord(number: number, offset: 2400.0 + Double(number) * 300.0, weight: 12.0, reps: 12, session: session)
            },
            session: session
        )
        session.exerciseRecords = [benchRecord, rowRecord, curlRecord]

        let result: WorkoutHistorySessionDetail = detail(session)

        XCTAssertEqual(result.exerciseCount, 3)
        XCTAssertEqual(result.exercises.map { (exercise: WorkoutHistoryExerciseDetail) -> String in exercise.name },
                       ["Press banca", "Remo", "Curl bíceps"])
        XCTAssertEqual(result.exercises.map { (exercise: WorkoutHistoryExerciseDetail) -> Int in exercise.sets.count }, [3, 4, 2])
        XCTAssertEqual(result.setCount, 9)
        XCTAssertEqual(result.completedSetCount, 9)
    }

    func testIncompleteLogsKeepSerializedSets() {
        let session: WorkoutSession = makeSession()
        let bench: Exercise = makeExercise("Press banca", primary: [.chest])

        let completed: WorkoutSetLog = makeLog(session: session, exercise: bench, offset: 0.0, setNumber: 1)
        let incomplete: WorkoutSetLog = makeLog(session: session, exercise: bench, offset: 300.0, setNumber: 2, isCompleted: false)
        session.setsCompleted = [completed, incomplete]
        session.exerciseRecords = [
            makeRecord(
                exerciseID: bench.id,
                name: "Press banca",
                start: 0.0,
                end: 600.0,
                sets: [
                    setRecord(number: 1, offset: 0.0, id: completed.id, session: session),
                    setRecord(number: 2, offset: 300.0, id: incomplete.id, session: session),
                    setRecord(number: 3, offset: 600.0, session: session)
                ],
                session: session
            )
        ]

        let result: WorkoutHistorySessionDetail = detail(session)

        // Las series 1 y 2 son los logs reales (la 2 sigue pendiente) y la 3
        // solo existe en el respaldo: ninguna se duplica ni se inventa.
        XCTAssertEqual(result.exerciseCount, 1)
        XCTAssertEqual(result.setCount, 3)
        XCTAssertEqual(result.completedSetCount, 2)
        XCTAssertEqual(result.exercises.first?.sets.map { (set: WorkoutHistorySetDetail) -> Int in set.setNumber }, [1, 2, 3])
        XCTAssertEqual(result.exercises.first?.sets[1].isCompleted, false)
        XCTAssertEqual(result.exercises.first?.sets[2].source, .serializedRecord)
    }

    func testExerciseWithLogsAndExerciseWithRecordOnlyCoexist() {
        let session: WorkoutSession = makeSession()
        let bench: Exercise = makeExercise("Press banca", primary: [.chest])
        let row: Exercise = makeExercise("Remo", primary: [.lats])

        session.setsCompleted = [
            makeLog(session: session, exercise: bench, offset: 0.0, setNumber: 1),
            makeLog(session: session, exercise: bench, offset: 300.0, setNumber: 2)
        ]
        session.exerciseRecords = [
            makeRecord(exerciseID: row.id, name: "Remo", start: 600.0, end: 1200.0,
                       sets: [setRecord(number: 1, offset: 600.0, weight: 45.0, reps: 10, session: session)],
                       session: session)
        ]

        let result: WorkoutHistorySessionDetail = detail(session)

        XCTAssertEqual(result.exerciseCount, 2)
        XCTAssertEqual(result.exercises.map { (exercise: WorkoutHistoryExerciseDetail) -> Int in exercise.sets.count }, [2, 1])
        XCTAssertEqual(result.exercises.last?.name, "Remo")
        XCTAssertEqual(result.exercises.last?.sets.first?.source, .serializedRecord)
    }

    func testLegacySessionWithoutLogsIsFullyRebuilt() {
        let session: WorkoutSession = makeSession()
        session.setsCompleted = []
        session.exerciseRecords = [
            makeRecord(exerciseID: nil, name: "Sentadilla", start: 0.0, end: 900.0,
                       sets: (1...3).map { (number: Int) -> WorkoutSetRecord in
                           setRecord(number: number, offset: Double(number) * 300.0, weight: 100.0, reps: 5, session: session)
                       },
                       session: session),
            makeRecord(exerciseID: nil, name: "Peso muerto", start: 1200.0, end: 1800.0,
                       sets: [setRecord(number: 1, offset: 1200.0, weight: 120.0, reps: 3, session: session)],
                       session: session)
        ]

        let result: WorkoutHistorySessionDetail = detail(session)

        XCTAssertEqual(result.exerciseCount, 2)
        XCTAssertEqual(result.exercises.map { (exercise: WorkoutHistoryExerciseDetail) -> String in exercise.name },
                       ["Sentadilla", "Peso muerto"])
        XCTAssertEqual(result.setCount, 4)
        XCTAssertEqual(result.exercises.first?.sets.map { (set: WorkoutHistorySetDetail) -> Double in set.weight },
                       [100.0, 100.0, 100.0])
    }

    func testRecordWithoutSetsIsPreservedWithoutInventingSets() {
        let session: WorkoutSession = makeSession()
        session.setsCompleted = []
        session.exerciseRecords = [
            makeRecord(exerciseID: nil, name: "Press militar", start: 0.0, end: 120.0, sets: [], session: session),
            makeRecord(exerciseID: nil, name: "Remo", start: 300.0, end: 600.0,
                       sets: [setRecord(number: 1, offset: 300.0, session: session)], session: session)
        ]

        let result: WorkoutHistorySessionDetail = detail(session)

        XCTAssertEqual(result.exerciseCount, 2)
        XCTAssertEqual(result.exercises[0].name, "Press militar")
        XCTAssertEqual(result.exercises[0].sets.count, 0)
        XCTAssertEqual(result.exercises[1].sets.count, 1)
        XCTAssertEqual(result.setCount, 1)
    }

    func testSeveralSerializedRecordsKeepTheirOwnSets() {
        let session: WorkoutSession = makeSession()
        session.setsCompleted = []
        session.exerciseRecords = [
            makeRecord(exerciseID: nil, name: "Press banca", start: 0.0, end: 600.0,
                       sets: (1...3).map { (number: Int) -> WorkoutSetRecord in
                           setRecord(number: number, offset: Double(number) * 200.0, session: session)
                       },
                       session: session),
            makeRecord(exerciseID: nil, name: "Remo", start: 900.0, end: 1500.0,
                       sets: (1...2).map { (number: Int) -> WorkoutSetRecord in
                           setRecord(number: number, offset: 900.0 + Double(number) * 300.0, weight: 40.0, session: session)
                       },
                       session: session)
        ]

        let result: WorkoutHistorySessionDetail = detail(session)

        XCTAssertEqual(result.exerciseCount, 2)
        XCTAssertEqual(result.exercises.map { (exercise: WorkoutHistoryExerciseDetail) -> Int in exercise.sets.count }, [3, 2])
        XCTAssertEqual(result.setCount, 5)
    }

    func testAmbiguousCorrespondenceKeepsSourcesSeparate() {
        let session: WorkoutSession = makeSession()
        let bench: Exercise = makeExercise("Press banca", primary: [.chest])

        session.setsCompleted = [
            makeLog(session: session, exercise: bench, offset: 0.0, setNumber: 1),
            makeLog(session: session, exercise: bench, offset: 300.0, setNumber: 2)
        ]
        // Registro sin ejercicio y con el mismo nombre: no hay identidad
        // suficiente para asegurar que es el mismo bloque.
        session.exerciseRecords = [
            makeRecord(exerciseID: nil, name: "Press banca", start: 0.0, end: 300.0,
                       sets: [setRecord(number: 1, offset: 899.0, session: session)], session: session)
        ]

        let result: WorkoutHistorySessionDetail = detail(session)

        XCTAssertEqual(result.exerciseCount, 2)
        XCTAssertEqual(result.exercises.map { (exercise: WorkoutHistoryExerciseDetail) -> Int in exercise.sets.count }, [2, 1])
        XCTAssertEqual(result.setCount, 3)
    }

    func testEqualWeightAndRepsSetsAreNotCollapsed() {
        let session: WorkoutSession = makeSession()
        let bench: Exercise = makeExercise("Press banca", primary: [.chest])

        session.setsCompleted = [
            makeLog(session: session, exercise: bench, offset: 0.0, setNumber: 1, weight: 60.0, reps: 8),
            makeLog(session: session, exercise: bench, offset: 300.0, setNumber: 2, weight: 60.0, reps: 8),
            makeLog(session: session, exercise: bench, offset: 600.0, setNumber: 3, weight: 60.0, reps: 8)
        ]
        session.exerciseRecords = [
            makeRecord(exerciseID: bench.id, name: "Press banca", start: 0.0, end: 600.0,
                       sets: [setRecord(number: 4, offset: 900.0, weight: 60.0, reps: 8, session: session)],
                       session: session)
        ]

        let result: WorkoutHistorySessionDetail = detail(session)

        // Cuatro series distintas con el mismo peso y las mismas repeticiones.
        XCTAssertEqual(result.setCount, 4)
        XCTAssertEqual(result.exercises.first?.sets.map { (set: WorkoutHistorySetDetail) -> Int in set.setNumber }, [1, 2, 3, 4])
    }

    // MARK: D. Historial permanente frente a la ventana de siete días

    func testOldSessionsRemainInHistoryBeyondWindow() {
        let oldStart: Date = sessionStart.addingTimeInterval(-40.0 * 86400.0)
        let session: WorkoutSession = WorkoutSession(
            startDate: oldStart,
            endDate: oldStart.addingTimeInterval(3600.0),
            routineName: "ESPALDA"
        )
        context.insert(session)
        session.setsCompleted = []
        session.exerciseRecords = [
            WorkoutExerciseRecord(
                id: UUID(),
                exerciseID: nil,
                exerciseName: "Remo",
                exerciseStartTime: oldStart,
                exerciseEndTime: oldStart.addingTimeInterval(600.0),
                sets: (1...2).map { (number: Int) -> WorkoutSetRecord in
                    WorkoutSetRecord(
                        setNumber: number,
                        weight: 40.0,
                        reps: 10,
                        setCompletedTime: oldStart.addingTimeInterval(Double(number) * 300.0),
                        restDuration: 60.0
                    )
                }
            )
        ]

        let result: WorkoutHistorySessionDetail = detail(session)
        XCTAssertEqual(result.exerciseCount, 1)
        XCTAssertEqual(result.setCount, 2)

        // La caducidad afecta a las estadísticas, nunca al historial.
        let summary: WeeklyMuscleVolumeSummary = WeeklyMuscleVolumeService.summary(
            sessions: [session],
            provenance: [:],
            referenceDate: sessionStart
        )
        XCTAssertEqual(summary, WeeklyMuscleVolumeSummary())
    }
}
