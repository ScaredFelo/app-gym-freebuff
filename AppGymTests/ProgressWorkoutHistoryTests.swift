import XCTest
import Foundation
import SwiftData

@testable import AppGym

// MARK: - Historial detallado de entrenamientos pasados

/// Verifica que una sesión pasada se puede reconstruir entera y de solo
/// lectura: todos sus ejercicios, todas sus series, con los valores y el nombre
/// que quedaron registrados, sin duplicar registros ni tocar SwiftData.
final class ProgressWorkoutHistoryTests: XCTestCase {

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

    private func makeSession(
        routineName: String = "PECHO",
        startDate: Date? = nil,
        endDate: Date? = nil
    ) -> WorkoutSession {
        let start: Date = startDate ?? sessionStart
        let created: WorkoutSession = WorkoutSession(
            startDate: start,
            endDate: endDate ?? start.addingTimeInterval(3600.0),
            routineName: routineName
        )
        context.insert(created)
        return created
    }

    @discardableResult
    private func makeLog(
        session: WorkoutSession,
        exercise: Exercise?,
        weight: Double = 60.0,
        reps: Int = 8,
        offset: TimeInterval,
        setNumber: Int,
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

    // MARK: Contenido del historial

    func testPastSessionShowsEveryExercise() {
        let session: WorkoutSession = makeSession()
        let bench: Exercise = makeExercise("Press banca", primary: [.chest], secondary: [.triceps])
        let military: Exercise = makeExercise("Press militar", primary: [.deltoidAnterior], secondary: [.triceps])

        let first: WorkoutSetLog = makeLog(session: session, exercise: bench, offset: 0.0, setNumber: 1)
        let second: WorkoutSetLog = makeLog(session: session, exercise: military, offset: 900.0, setNumber: 1)
        session.setsCompleted = [first, second]

        let detail: WorkoutHistorySessionDetail = WorkoutHistoryDetailBuilder.detail(for: session)

        XCTAssertEqual(detail.exerciseCount, 2)
        XCTAssertEqual(detail.exercises.map { (exercise: WorkoutHistoryExerciseDetail) -> String in exercise.name },
                       ["Press banca", "Press militar"])
        XCTAssertFalse(detail.isEmpty)
    }

    func testEachExerciseShowsItsIndividualSets() {
        let session: WorkoutSession = makeSession()
        let bench: Exercise = makeExercise("Press banca", primary: [.chest])

        let logs: [WorkoutSetLog] = [
            makeLog(session: session, exercise: bench, weight: 60.0, reps: 10, offset: 0.0, setNumber: 1),
            makeLog(session: session, exercise: bench, weight: 65.0, reps: 8, offset: 300.0, setNumber: 2),
            makeLog(session: session, exercise: bench, weight: 65.0, reps: 8, offset: 600.0, setNumber: 3)
        ]
        session.setsCompleted = logs

        let detail: WorkoutHistorySessionDetail = WorkoutHistoryDetailBuilder.detail(for: session)

        XCTAssertEqual(detail.exercises.count, 1)
        XCTAssertEqual(detail.exercises[0].sets.count, 3)
        XCTAssertEqual(detail.exercises[0].sets.map { (set: WorkoutHistorySetDetail) -> Int in set.setNumber }, [1, 2, 3])
    }

    func testWeightsAndRepsMatchStoredLogs() throws {
        let session: WorkoutSession = makeSession()
        let bench: Exercise = makeExercise("Press banca", primary: [.chest])

        let logs: [WorkoutSetLog] = [
            makeLog(session: session, exercise: bench, weight: 60.0, reps: 10, offset: 0.0, setNumber: 1),
            makeLog(session: session, exercise: bench, weight: 62.5, reps: 8, offset: 300.0, setNumber: 2)
        ]
        session.setsCompleted = logs
        try context.save()

        let detail: WorkoutHistorySessionDetail = WorkoutHistoryDetailBuilder.detail(for: session)
        let sets: [WorkoutHistorySetDetail] = detail.exercises[0].sets

        XCTAssertEqual(sets.map { (set: WorkoutHistorySetDetail) -> Double in set.weight }, [60.0, 62.5])
        XCTAssertEqual(sets.map { (set: WorkoutHistorySetDetail) -> Int in set.reps }, [10, 8])

        // La prueba comprueba el registro real, no el detalle reconstruido.
        let stored: [WorkoutSetLog] = try context.fetch(FetchDescriptor<WorkoutSetLog>())
        let storedWeights: [Double] = stored.sorted { (lhs: WorkoutSetLog, rhs: WorkoutSetLog) -> Bool in
            return lhs.date < rhs.date
        }.map { (log: WorkoutSetLog) -> Double in return log.weight }
        XCTAssertEqual(sets.map { $0.weight }, storedWeights)
    }

    func testExerciseOrderFollowsCompletionOrder() {
        let session: WorkoutSession = makeSession()
        let bench: Exercise = makeExercise("Press banca", primary: [.chest])
        let row: Exercise = makeExercise("Remo con barra", primary: [.lats])

        // El remo se completó primero aunque el pectoral sea el primer
        // ejercicio del catálogo: el historial respeta el orden real.
        let firstRow: WorkoutSetLog = makeLog(session: session, exercise: row, offset: 0.0, setNumber: 1)
        let firstBench: WorkoutSetLog = makeLog(session: session, exercise: bench, offset: 900.0, setNumber: 1)
        session.setsCompleted = [firstRow, firstBench]

        let detail: WorkoutHistorySessionDetail = WorkoutHistoryDetailBuilder.detail(for: session)

        XCTAssertEqual(detail.exercises.map { (exercise: WorkoutHistoryExerciseDetail) -> String in exercise.name.uppercased() },
                       ["REMO CON BARRA", "PRESS BANCA"])
    }

    func testTwoSessionsOfSameDayAreListedSeparately() {
        let morning: WorkoutSession = makeSession(
            routineName: "PECHO",
            startDate: sessionStart,
            endDate: sessionStart.addingTimeInterval(1800.0)
        )
        let bench: Exercise = makeExercise("Press banca", primary: [.chest])
        let morningLog: WorkoutSetLog = makeLog(session: morning, exercise: bench, offset: 0.0, setNumber: 1)
        morning.setsCompleted = [morningLog]

        let evening: WorkoutSession = makeSession(
            routineName: "ESPALDA",
            startDate: sessionStart.addingTimeInterval(3600.0),
            endDate: sessionStart.addingTimeInterval(5400.0)
        )
        let row: Exercise = makeExercise("Remo", primary: [.lats])
        let eveningFirst: WorkoutSetLog = makeLog(session: evening, exercise: row, offset: 0.0, setNumber: 1)
        let eveningSecond: WorkoutSetLog = makeLog(session: evening, exercise: row, offset: 300.0, setNumber: 2)
        evening.setsCompleted = [eveningFirst, eveningSecond]

        let sameDay: [WorkoutSession] = WorkoutDayCatalog.finishedSessions(on: sessionStart, from: [evening, morning])

        XCTAssertEqual(sameDay.count, 2)
        XCTAssertEqual(sameDay[0].id, morning.id)
        XCTAssertEqual(sameDay[1].id, evening.id)

        let morningDetail: WorkoutHistorySessionDetail = WorkoutHistoryDetailBuilder.detail(for: sameDay[0])
        let eveningDetail: WorkoutHistorySessionDetail = WorkoutHistoryDetailBuilder.detail(for: sameDay[1])

        XCTAssertEqual(morningDetail.displayRoutineName, "PECHO")
        XCTAssertEqual(morningDetail.setCount, 1)
        XCTAssertEqual(eveningDetail.displayRoutineName, "ESPALDA")
        XCTAssertEqual(eveningDetail.setCount, 2)
        XCTAssertEqual(eveningDetail.exercises.first?.name, "Remo")
    }

    func testEmptySessionInventsNoExercises() {
        let session: WorkoutSession = makeSession()
        session.setsCompleted = []

        let detail: WorkoutHistorySessionDetail = WorkoutHistoryDetailBuilder.detail(for: session)

        XCTAssertTrue(detail.isEmpty)
        XCTAssertEqual(detail.exerciseCount, 0)
        XCTAssertEqual(detail.setCount, 0)
        XCTAssertEqual(detail.completedSetCount, 0)
        XCTAssertEqual(detail.exercises, [])
    }

    func testRenamedExerciseKeepsHistoricalName() throws {
        let session: WorkoutSession = makeSession()
        let bench: Exercise = makeExercise("Press banca", primary: [.chest])
        let log: WorkoutSetLog = makeLog(session: session, exercise: bench, weight: 70.0, reps: 6, offset: 0.0, setNumber: 1)
        session.setsCompleted = [log]

        // La sesión guarda el nombre que tenía el ejercicio al terminar.
        session.exerciseRecords = WorkoutMetricsCalculator.buildExerciseRecords(for: session)
        XCTAssertEqual(session.exerciseRecords.first?.exerciseName, "Press banca")

        // Después el catálogo cambia de nombre, pero el historial no.
        bench.name = "Press banca con barra"
        try context.save()

        let detail: WorkoutHistorySessionDetail = WorkoutHistoryDetailBuilder.detail(for: session)

        XCTAssertEqual(detail.exercises.first?.name, "Press banca")
        XCTAssertNotEqual(detail.exercises.first?.name, bench.name)
        XCTAssertEqual(detail.exercises.first?.sets.first?.weight, 70.0)
    }

    func testReadingHistoryDoesNotModifySwiftData() throws {
        let session: WorkoutSession = makeSession()
        let bench: Exercise = makeExercise("Press banca", primary: [.chest])
        let logs: [WorkoutSetLog] = [
            makeLog(session: session, exercise: bench, weight: 60.0, reps: 10, offset: 0.0, setNumber: 1),
            makeLog(session: session, exercise: bench, weight: 62.5, reps: 8, offset: 300.0, setNumber: 2),
            makeLog(session: session, exercise: bench, weight: 62.5, reps: 7, offset: 600.0, setNumber: 3, isCompleted: false)
        ]
        session.setsCompleted = logs
        try context.save()

        let logCountBefore: Int = try context.fetch(FetchDescriptor<WorkoutSetLog>()).count
        let sessionCountBefore: Int = try context.fetch(FetchDescriptor<WorkoutSession>()).count

        _ = WorkoutHistoryDetailBuilder.detail(for: session)
        _ = WorkoutHistoryDetailBuilder.detail(for: session)

        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(try context.fetch(FetchDescriptor<WorkoutSetLog>()).count, logCountBefore)
        XCTAssertEqual(try context.fetch(FetchDescriptor<WorkoutSession>()).count, sessionCountBefore)
        XCTAssertEqual(session.startDate, sessionStart)
        XCTAssertEqual(session.endDate, sessionStart.addingTimeInterval(3600.0))
    }

    func testTimeBasedExerciseKeepsItsTrackingPresentation() {
        let session: WorkoutSession = makeSession()
        let plank: Exercise = makeExercise("Plancha", primary: [.abs], trackingMode: .seconds)
        let bike: Exercise = makeExercise("Bici estática", primary: [.cardio], trackingMode: .minutes)
        let bench: Exercise = makeExercise("Press banca", primary: [.chest])

        let plankLog: WorkoutSetLog = makeLog(session: session, exercise: plank, weight: 0.0, reps: 45, offset: 0.0, setNumber: 1)
        let bikeLog: WorkoutSetLog = makeLog(session: session, exercise: bike, weight: 0.0, reps: 20, offset: 300.0, setNumber: 1)
        let benchLog: WorkoutSetLog = makeLog(session: session, exercise: bench, weight: 62.5, reps: 8, offset: 600.0, setNumber: 1)
        session.setsCompleted = [plankLog, bikeLog, benchLog]

        let detail: WorkoutHistorySessionDetail = WorkoutHistoryDetailBuilder.detail(for: session)

        XCTAssertEqual(detail.exercises[0].trackingMode, .seconds)
        XCTAssertEqual(detail.exercises[1].trackingMode, .minutes)
        XCTAssertEqual(detail.exercises[2].trackingMode, .reps)

        // Segundos: el cronómetro no se presenta como repeticiones ni inventa
        // un peso que la serie no registró.
        XCTAssertEqual(WorkoutHistoryValueFormat.valueText(reps: 45, trackingMode: .seconds), "00:45")
        XCTAssertEqual(WorkoutHistoryValueFormat.weightText(weight: 0.0, trackingMode: .seconds), "—")
        XCTAssertEqual(WorkoutHistoryValueFormat.unitLabel(trackingMode: .seconds), "SEG")

        // Minutos: la duración mantiene su unidad.
        XCTAssertEqual(WorkoutHistoryValueFormat.valueText(reps: 20, trackingMode: .minutes), "20 min")
        XCTAssertEqual(WorkoutHistoryValueFormat.weightText(weight: 0.0, trackingMode: .minutes), "—")
        XCTAssertEqual(WorkoutHistoryValueFormat.unitLabel(trackingMode: .minutes), "MIN")

        // Peso y repeticiones se presentan con su unidad real.
        XCTAssertEqual(WorkoutHistoryValueFormat.valueText(reps: 8, trackingMode: .reps), "8")
        XCTAssertEqual(WorkoutHistoryValueFormat.weightText(weight: 62.5, trackingMode: .reps), "62.5 kg")
        XCTAssertEqual(WorkoutHistoryValueFormat.unitLabel(trackingMode: .reps), "REPS")

        // Un ejercicio desconocido no inventa unidad ni peso.
        XCTAssertEqual(WorkoutHistoryValueFormat.unitLabel(trackingMode: nil), "VALOR")
        XCTAssertEqual(WorkoutHistoryValueFormat.weightText(weight: 0.0, trackingMode: nil), "—")
    }

    func testSetsAreNotDuplicatedAcrossRelationships() throws {
        let session: WorkoutSession = makeSession()
        let bench: Exercise = makeExercise("Press banca", primary: [.chest])
        let logs: [WorkoutSetLog] = [
            makeLog(session: session, exercise: bench, offset: 0.0, setNumber: 1),
            makeLog(session: session, exercise: bench, offset: 300.0, setNumber: 2),
            makeLog(session: session, exercise: bench, offset: 600.0, setNumber: 3)
        ]
        session.setsCompleted = logs
        session.exerciseRecords = WorkoutMetricsCalculator.buildExerciseRecords(for: session)
        try context.save()

        // El mismo registro es alcanzable por la sesión y por `Exercise.logs`.
        XCTAssertEqual(bench.logs.count, 3)

        let detail: WorkoutHistorySessionDetail = WorkoutHistoryDetailBuilder.detail(for: session)

        XCTAssertEqual(detail.setCount, 3)
        XCTAssertEqual(detail.exercises.count, 1)
        XCTAssertEqual(detail.exercises[0].sets.count, 3)
        XCTAssertEqual(Set(detail.exercises[0].sets.map { (set: WorkoutHistorySetDetail) -> UUID in set.id }).count, 3)
    }

    func testHeaderTotalsCountExercisesAndCompletedSets() {
        let session: WorkoutSession = makeSession(routineName: "  PECHO  ")
        let bench: Exercise = makeExercise("Press banca", primary: [.chest])
        let row: Exercise = makeExercise("Remo", primary: [.lats])

        let logs: [WorkoutSetLog] = [
            makeLog(session: session, exercise: bench, offset: 0.0, setNumber: 1, isCompleted: true),
            makeLog(session: session, exercise: bench, offset: 300.0, setNumber: 2, isCompleted: true),
            makeLog(session: session, exercise: row, offset: 600.0, setNumber: 1, isCompleted: false)
        ]
        session.setsCompleted = logs

        let detail: WorkoutHistorySessionDetail = WorkoutHistoryDetailBuilder.detail(for: session)

        XCTAssertEqual(detail.exerciseCount, 2)
        XCTAssertEqual(detail.setCount, 3)
        XCTAssertEqual(detail.completedSetCount, 2)
        XCTAssertEqual(detail.displayRoutineName, "PECHO")
        XCTAssertEqual(detail.startDate, sessionStart)
        XCTAssertEqual(detail.endDate, sessionStart.addingTimeInterval(3600.0))
    }

    func testDurationIsOnlyReportedForClosedSessions() {
        let closed: WorkoutSession = makeSession(
            startDate: sessionStart,
            endDate: sessionStart.addingTimeInterval(5400.0)
        )
        let bench: Exercise = makeExercise("Press banca", primary: [.chest])
        let log: WorkoutSetLog = makeLog(session: closed, exercise: bench, offset: 0.0, setNumber: 1)
        closed.setsCompleted = [log]

        XCTAssertEqual(WorkoutHistoryDetailBuilder.detail(for: closed).duration, 5400.0)

        let open: WorkoutSession = makeSession(startDate: sessionStart)
        let openLog: WorkoutSetLog = makeLog(session: open, exercise: bench, offset: 0.0, setNumber: 1)
        open.setsCompleted = [openLog]
        open.endDate = nil

        let openDetail: WorkoutHistorySessionDetail = WorkoutHistoryDetailBuilder.detail(for: open)
        XCTAssertNil(openDetail.duration)
        XCTAssertNil(openDetail.endDate)
        XCTAssertEqual(openDetail.exercises.first?.sets.count, 1)
    }

    func testHistoricalOrderFollowsExecutionAcrossBothSources() {
        let session: WorkoutSession = makeSession()
        let bench: Exercise = makeExercise("Press banca", primary: [.chest])
        let row: Exercise = makeExercise("Remo", primary: [.lats])

        let benchLog: WorkoutSetLog = makeLog(session: session, exercise: bench, offset: 0.0, setNumber: 1)
        session.setsCompleted = [benchLog]

        // El remo solo existe en el respaldo serializado y se ejecutó después.
        session.exerciseRecords = [
            WorkoutExerciseRecord(
                id: row.id,
                exerciseID: row.id,
                exerciseName: "Remo",
                exerciseStartTime: sessionStart.addingTimeInterval(600.0),
                exerciseEndTime: sessionStart.addingTimeInterval(1200.0),
                sets: [
                    WorkoutSetRecord(
                        setNumber: 1,
                        weight: 40.0,
                        reps: 10,
                        setCompletedTime: sessionStart.addingTimeInterval(600.0),
                        restDuration: 60.0
                    )
                ]
            )
        ]

        let detail: WorkoutHistorySessionDetail = WorkoutHistoryDetailBuilder.detail(for: session)

        XCTAssertEqual(detail.exercises.map { (exercise: WorkoutHistoryExerciseDetail) -> String in exercise.name },
                       ["Press banca", "Remo"])
        XCTAssertEqual(detail.setCount, 2)
    }

    func testBuildingHistoryKeepsStoredRecordsUnchanged() throws {
        let session: WorkoutSession = makeSession()
        let bench: Exercise = makeExercise("Press banca", primary: [.chest])
        let logs: [WorkoutSetLog] = [
            makeLog(session: session, exercise: bench, weight: 60.0, reps: 10, offset: 0.0, setNumber: 1),
            makeLog(session: session, exercise: bench, weight: 62.5, reps: 8, offset: 300.0, setNumber: 2)
        ]
        session.setsCompleted = logs
        session.exerciseRecords = WorkoutMetricsCalculator.buildExerciseRecords(for: session)
        try context.save()

        let recordsBefore: [WorkoutExerciseRecord] = session.exerciseRecords
        XCTAssertFalse(recordsBefore.isEmpty)

        _ = WorkoutHistoryDetailBuilder.detail(for: session)
        _ = WorkoutHistoryDetailBuilder.detail(for: session)

        // El constructor solo lee: no reasigna identificadores, nombres ni
        // valores, y no deja cambios pendientes en el contexto.
        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(session.exerciseRecords, recordsBefore)
        XCTAssertEqual(session.exerciseRecords.first?.sets.map { (set: WorkoutSetRecord) -> UUID in set.id },
                       recordsBefore.first?.sets.map { (set: WorkoutSetRecord) -> UUID in set.id })
        XCTAssertEqual(session.exerciseRecords.first?.sets.map { (set: WorkoutSetRecord) -> Double in set.weight },
                       recordsBefore.first?.sets.map { (set: WorkoutSetRecord) -> Double in set.weight })
        XCTAssertEqual(try context.fetch(FetchDescriptor<WorkoutSetLog>()).count, logs.count)
    }
}
