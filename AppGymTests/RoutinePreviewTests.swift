import XCTest
import Foundation
import SwiftData

@testable import AppGym

// MARK: - ROUTINE PREVIEW 01

/// Previsualización de rutina y estimación de duración.
///
/// Cubre el cálculo de la media con entrenamientos reales de la misma rutina,
/// la lectura del contenido de la hoja de ruta, la ausencia de escrituras al
/// abrir la previsualización y el inicio del entrenamiento desde el popup
/// (una sola sesión, con la identidad de la rutina y sin doble inicio).
final class RoutinePreviewTests: XCTestCase {

    private var container: ModelContainer!
    private var context: ModelContext!

    private let baseDate: Date = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUpWithError() throws {
        try super.setUpWithError()
        // V8: es la versión que incluye la entidad de relación sesión ↔ rutina.
        let schema: Schema = Schema(versionedSchema: AppSchemaV8.self)
        let configuration: ModelConfiguration = ModelConfiguration(isStoredInMemoryOnly: true)
        container = try ModelContainer(for: schema, configurations: [configuration])
        context = ModelContext(container)
    }

    override func tearDownWithError() throws {
        context = nil
        container = nil
        try super.tearDownWithError()
    }

    // MARK: - Utilidades

    private func makeExercise(
        _ name: String,
        trackingMode: ExerciseTrackingMode = .reps
    ) -> Exercise {
        let exercise: Exercise = Exercise(
            name: name,
            muscleGroup: .chest,
            trackingMode: trackingMode
        )
        context.insert(exercise)
        return exercise
    }

    @discardableResult
    private func makeAppearance(
        exercise: Exercise?,
        sets: Int = 3,
        repsMin: Int = 6,
        repsMax: Int = 8,
        order: Int = 0,
        weight: Double = 0.0,
        rest: Int = 120,
        notes: String = ""
    ) -> RoutineExercise {
        let appearance: RoutineExercise = RoutineExercise(
            exercise: exercise,
            defaultSets: sets,
            targetRepsMin: repsMin,
            targetRepsMax: repsMax,
            sortOrder: order,
            defaultWeight: weight,
            restSeconds: rest,
            notes: notes
        )
        context.insert(appearance)
        return appearance
    }

    @discardableResult
    private func makeRoutine(_ name: String, appearances: [RoutineExercise]) -> Routine {
        let routine: Routine = Routine(
            name: name,
            isTemplate: true,
            exercises: appearances
        )
        context.insert(routine)
        return routine
    }

    /// Sesión finalizada de la rutina indicada, con la duración real pedida.
    ///
    /// La identidad de la rutina se guarda en `WorkoutSessionRoutineLink`, igual
    /// que hace `RoutineWorkoutStarter`: `WorkoutSession` ya no tiene ninguna
    /// propiedad de rutina.
    @discardableResult
    private func makeSession(
        routine: Routine?,
        duration: TimeInterval,
        startOffset: TimeInterval = 0,
        recordsRoutineIdentity: Bool = true
    ) -> WorkoutSession {
        let start: Date = baseDate.addingTimeInterval(startOffset)
        let session: WorkoutSession = WorkoutSession(
            startDate: start,
            endDate: start.addingTimeInterval(duration),
            routineName: routine?.name ?? ""
        )
        context.insert(session)

        if recordsRoutineIdentity, let routine {
            try? WorkoutSessionRoutineLinkStore.record(
                sessionID: session.id,
                routineID: routine.id,
                in: context
            )
        }
        return session
    }

    private func makeSession(
        routineName: String,
        linkedRoutineID: UUID?,
        start: Date,
        end: Date?
    ) -> WorkoutSession {
        let session: WorkoutSession = WorkoutSession(
            startDate: start,
            endDate: end,
            routineName: routineName
        )
        context.insert(session)

        if let linkedRoutineID {
            try? WorkoutSessionRoutineLinkStore.record(
                sessionID: session.id,
                routineID: linkedRoutineID,
                in: context
            )
        }
        return session
    }

    /// Resolver con las relaciones explícitas realmente guardadas en el
    /// contexto, más el índice estructural de las rutinas indicadas.
    private func resolver(_ routines: [Routine]) -> RoutineHistoryResolver {
        let links: [WorkoutSessionRoutineLink] = (try? WorkoutSessionRoutineLinkStore.links(in: context)) ?? []
        return RoutineHistoryResolver(routines: routines, links: links)
    }

    private func estimate(
        _ routine: Routine,
        sessions: [WorkoutSession],
        allRoutines: [Routine]? = nil
    ) -> RoutineDurationEstimate {
        let routines: [Routine] = allRoutines ?? [routine]
        return RoutineDurationEstimateService.estimate(
            for: routine,
            sessions: sessions,
            resolver: resolver(routines)
        )
    }

    private func preview(
        _ routine: Routine,
        sessions: [WorkoutSession] = []
    ) -> RoutinePreviewContent {
        return RoutinePreviewBuilder.content(
            for: routine,
            sessions: sessions,
            resolver: resolver([routine])
        )
    }

    // MARK: - G.1 Estimación de duración

    func testAverageOfThreeSessionsUsesTheirRealDurations() {
        let exercise: Exercise = makeExercise("Press banca")
        let routine: Routine = makeRoutine("PUSH", appearances: [makeAppearance(exercise: exercise)])
        let sessions: [WorkoutSession] = [
            makeSession(routine: routine, duration: 3600.0),
            makeSession(routine: routine, duration: 4200.0),
            makeSession(routine: routine, duration: 4800.0)
        ]

        let result: RoutineDurationEstimate = estimate(routine, sessions: sessions)

        XCTAssertEqual(result.status, .average)
        XCTAssertEqual(result.sampleCount, 3)
        XCTAssertEqual(result.averageSeconds ?? 0.0, 4200.0, accuracy: 0.0001)
        XCTAssertEqual(result.durationText, "1 h 10 min")
        XCTAssertEqual(result.sampleText, "Basada en 3 entrenamientos anteriores")
        XCTAssertTrue(result.hasHistoricalData)
    }

    func testRoutineWithoutHistoryDoesNotInventAverage() {
        let routine: Routine = makeRoutine(
            "PUSH",
            appearances: [makeAppearance(exercise: makeExercise("Press banca"))]
        )

        let result: RoutineDurationEstimate = estimate(routine, sessions: [])

        XCTAssertEqual(result.status, .noHistory)
        XCTAssertNil(result.averageSeconds)
        XCTAssertNil(result.durationText)
        XCTAssertNil(result.sampleText)
        XCTAssertFalse(result.hasHistoricalData)
        XCTAssertEqual(result.sampleCount, 0)
    }

    func testSingleSessionIsPresentedAsOneSessionReference() {
        let routine: Routine = makeRoutine(
            "PUSH",
            appearances: [makeAppearance(exercise: makeExercise("Press banca"))]
        )
        let sessions: [WorkoutSession] = [makeSession(routine: routine, duration: 2700.0)]

        let result: RoutineDurationEstimate = estimate(routine, sessions: sessions)

        XCTAssertEqual(result.status, .singleSession)
        XCTAssertEqual(result.sampleCount, 1)
        XCTAssertEqual(result.durationText, "45 min")
        XCTAssertEqual(result.sampleText, "Basada en 1 entrenamiento anterior")
    }

    func testUnfinishedSessionIsExcluded() {
        let routine: Routine = makeRoutine(
            "PUSH",
            appearances: [makeAppearance(exercise: makeExercise("Press banca"))]
        )
        let finished: WorkoutSession = makeSession(routine: routine, duration: 3600.0)
        let unfinished: WorkoutSession = makeSession(
            routineName: "PUSH",
            linkedRoutineID: routine.id,
            start: baseDate.addingTimeInterval(7200.0),
            end: nil
        )

        let result: RoutineDurationEstimate = estimate(routine, sessions: [finished, unfinished])

        XCTAssertEqual(result.status, .singleSession)
        XCTAssertEqual(result.sampleCount, 1)
        XCTAssertEqual(result.averageSeconds ?? 0.0, 3600.0, accuracy: 0.0001)
    }

    func testSessionEndingBeforeStartIsExcluded() {
        let routine: Routine = makeRoutine(
            "PUSH",
            appearances: [makeAppearance(exercise: makeExercise("Press banca"))]
        )
        let valid: WorkoutSession = makeSession(routine: routine, duration: 3600.0)
        let invalid: WorkoutSession = makeSession(
            routineName: "PUSH",
            linkedRoutineID: routine.id,
            start: baseDate.addingTimeInterval(9000.0),
            end: baseDate.addingTimeInterval(8400.0)
        )

        let result: RoutineDurationEstimate = estimate(routine, sessions: [valid, invalid])

        XCTAssertEqual(result.sampleCount, 1)
        XCTAssertEqual(result.averageSeconds ?? 0.0, 3600.0, accuracy: 0.0001)
    }

    func testZeroLengthSessionIsExcluded() {
        let routine: Routine = makeRoutine(
            "PUSH",
            appearances: [makeAppearance(exercise: makeExercise("Press banca"))]
        )
        let start: Date = baseDate.addingTimeInterval(3600.0)
        let zero: WorkoutSession = makeSession(
            routineName: "PUSH",
            linkedRoutineID: routine.id,
            start: start,
            end: start
        )

        let result: RoutineDurationEstimate = estimate(routine, sessions: [zero])

        XCTAssertEqual(result.status, .noHistory)
        XCTAssertNil(result.averageSeconds)
        XCTAssertEqual(result.sampleCount, 0)
    }

    func testSessionFromAnotherRoutineIsExcluded() {
        let push: Routine = makeRoutine("PUSH", appearances: [makeAppearance(exercise: makeExercise("Press banca"))])
        let pull: Routine = makeRoutine("PULL", appearances: [makeAppearance(exercise: makeExercise("Remo con barra"))])
        let pushSession: WorkoutSession = makeSession(routine: push, duration: 3600.0)
        let pullSession: WorkoutSession = makeSession(routine: pull, duration: 7200.0)

        let result: RoutineDurationEstimate = estimate(
            push,
            sessions: [pushSession, pullSession],
            allRoutines: [push, pull]
        )

        XCTAssertEqual(result.sampleCount, 1)
        XCTAssertEqual(result.averageSeconds ?? 0.0, 3600.0, accuracy: 0.0001)
    }

    func testTwoRoutinesWithTheSameNameKeepSeparateEstimates() {
        let pushA: Routine = makeRoutine("PUSH", appearances: [makeAppearance(exercise: makeExercise("Press banca"))])
        let pushB: Routine = makeRoutine("PUSH", appearances: [makeAppearance(exercise: makeExercise("Press inclinado"))])

        let sessionsA: [WorkoutSession] = (0..<3).map { (index: Int) -> WorkoutSession in
            return makeSession(routine: pushA, duration: 3600.0, startOffset: TimeInterval(index) * 10_000.0)
        }
        let sessionsB: [WorkoutSession] = (0..<2).map { (index: Int) -> WorkoutSession in
            return makeSession(routine: pushB, duration: 7200.0, startOffset: 100_000.0 + TimeInterval(index) * 10_000.0)
        }
        let all: [WorkoutSession] = sessionsA + sessionsB

        let resultA: RoutineDurationEstimate = estimate(pushA, sessions: all, allRoutines: [pushA, pushB])
        let resultB: RoutineDurationEstimate = estimate(pushB, sessions: all, allRoutines: [pushA, pushB])

        XCTAssertEqual(resultA.sampleCount, 3)
        XCTAssertEqual(resultA.averageSeconds ?? 0.0, 3600.0, accuracy: 0.0001)
        XCTAssertEqual(resultB.sampleCount, 2)
        XCTAssertEqual(resultB.averageSeconds ?? 0.0, 7200.0, accuracy: 0.0001)
    }

    func testAverageKeepsSecondPrecisionWithoutAccumulatedRounding() {
        let routine: Routine = makeRoutine(
            "PUSH",
            appearances: [makeAppearance(exercise: makeExercise("Press banca"))]
        )
        let sessions: [WorkoutSession] = [
            makeSession(routine: routine, duration: 3600.0),
            makeSession(routine: routine, duration: 3601.0, startOffset: 10_000.0),
            makeSession(routine: routine, duration: 3602.0, startOffset: 20_000.0)
        ]

        let result: RoutineDurationEstimate = estimate(routine, sessions: sessions)

        XCTAssertEqual(result.averageSeconds ?? 0.0, 3601.0, accuracy: 0.0001)
        XCTAssertEqual(result.sampleCount, 3)
        XCTAssertEqual(result.durationText, "1 h")
    }

    func testDurationFormattingUsesMinutesAndHours() {
        XCTAssertEqual(RoutineDurationEstimate.formattedDuration(2520.0), "42 min")
        XCTAssertEqual(RoutineDurationEstimate.formattedDuration(3599.0), "1 h")
        XCTAssertEqual(RoutineDurationEstimate.formattedDuration(3600.0), "1 h")
        XCTAssertEqual(RoutineDurationEstimate.formattedDuration(4320.0), "1 h 12 min")
        XCTAssertEqual(RoutineDurationEstimate.formattedDuration(8100.0), "2 h 15 min")
        XCTAssertEqual(RoutineDurationEstimate.formattedDuration(30.0), "menos de 1 min")
        XCTAssertEqual(RoutineDurationEstimate.spokenDuration(4320.0), "1 hora y 12 minutos")
        XCTAssertEqual(RoutineDurationEstimate.spokenDuration(2520.0), "42 minutos")
    }

    func testLegacySessionIsAttributedByRoutineAppearance() {
        let exercise: Exercise = makeExercise("Press banca")
        let appearance: RoutineExercise = makeAppearance(exercise: exercise)
        let routine: Routine = makeRoutine("PUSH", appearances: [appearance])

        // Sesión anterior al vínculo: solo conserva la aparición de rutina.
        let legacy: WorkoutSession = makeSession(
            routineName: "PUSH",
            linkedRoutineID: nil,
            start: baseDate,
            end: baseDate.addingTimeInterval(3600.0)
        )
        let log: WorkoutSetLog = WorkoutSetLog(
            routineExerciseID: appearance.id,
            exercise: exercise,
            session: legacy
        )
        legacy.setsCompleted = [log]
        context.insert(log)

        let result: RoutineDurationEstimate = estimate(routine, sessions: [legacy])

        XCTAssertNotNil(log.routineExerciseID)
        XCTAssertEqual(result.status, .singleSession)
        XCTAssertEqual(result.sampleCount, 1)
    }

    func testLegacySessionIsNotAttributedWhenAppearanceIsShared() {
        let exercise: Exercise = makeExercise("Press banca")
        let shared: RoutineExercise = makeAppearance(exercise: exercise)
        let routineA: Routine = makeRoutine("PUSH A", appearances: [shared])
        let routineB: Routine = makeRoutine("PUSH B", appearances: [shared])

        let legacy: WorkoutSession = makeSession(
            routineName: "PUSH",
            linkedRoutineID: nil,
            start: baseDate,
            end: baseDate.addingTimeInterval(3600.0)
        )
        let log: WorkoutSetLog = WorkoutSetLog(routineExerciseID: shared.id, session: legacy)
        legacy.setsCompleted = [log]
        context.insert(log)

        let resultA: RoutineDurationEstimate = estimate(routineA, sessions: [legacy], allRoutines: [routineA, routineB])
        let resultB: RoutineDurationEstimate = estimate(routineB, sessions: [legacy], allRoutines: [routineA, routineB])

        XCTAssertEqual(resultA.status, .noHistory)
        XCTAssertEqual(resultB.status, .noHistory)
    }

    func testSessionWithAppearancesFromTwoRoutinesIsNotAttributed() {
        let push: Routine = makeRoutine(
            "PUSH",
            appearances: [makeAppearance(exercise: makeExercise("Press banca"))]
        )
        let pull: Routine = makeRoutine(
            "PULL",
            appearances: [makeAppearance(exercise: makeExercise("Remo con barra"))]
        )
        let pushAppearance: RoutineExercise = push.exercises[0]
        let pullAppearance: RoutineExercise = pull.exercises[0]

        let legacy: WorkoutSession = makeSession(
            routineName: "PUSH",
            linkedRoutineID: nil,
            start: baseDate,
            end: baseDate.addingTimeInterval(3600.0)
        )
        let pushLog: WorkoutSetLog = WorkoutSetLog(routineExerciseID: pushAppearance.id, session: legacy)
        let pullLog: WorkoutSetLog = WorkoutSetLog(routineExerciseID: pullAppearance.id, session: legacy)
        legacy.setsCompleted = [pushLog, pullLog]
        context.insert(pushLog)
        context.insert(pullLog)

        let resultPush: RoutineDurationEstimate = estimate(push, sessions: [legacy], allRoutines: [push, pull])
        let resultPull: RoutineDurationEstimate = estimate(pull, sessions: [legacy], allRoutines: [push, pull])

        XCTAssertEqual(resultPush.status, .noHistory)
        XCTAssertEqual(resultPull.status, .noHistory)
    }

    // MARK: - G.2 Popup y navegación

    func testPreviewListsExercisesInStoredOrder() {
        let bench: Exercise = makeExercise("Press banca")
        let row: Exercise = makeExercise("Remo con barra")
        let curl: Exercise = makeExercise("Curl con mancuernas")

        let third: RoutineExercise = makeAppearance(exercise: curl, order: 30)
        let first: RoutineExercise = makeAppearance(exercise: bench, order: 10)
        let second: RoutineExercise = makeAppearance(exercise: row, order: 20)
        let routine: Routine = makeRoutine("PUSH", appearances: [third, first, second])

        let content: RoutinePreviewContent = preview(routine)

        XCTAssertEqual(
            content.exercises.map { (item: RoutinePreviewExerciseRow) -> String in item.name },
            ["Press banca", "Remo con barra", "Curl con mancuernas"]
        )
        XCTAssertEqual(
            content.exercises.map { (item: RoutinePreviewExerciseRow) -> Int in item.position },
            [1, 2, 3]
        )
        XCTAssertEqual(
            content.exercises.map { (item: RoutinePreviewExerciseRow) -> UUID in item.id },
            [first.id, second.id, third.id]
        )
        XCTAssertEqual(content.routineID, routine.id)
        XCTAssertEqual(content.routineName, "PUSH")
    }

    func testPreviewShowsSetsRepsAndRestFromTheRoutine() {
        let bench: Exercise = makeExercise("Press banca")
        let appearance: RoutineExercise = makeAppearance(
            exercise: bench,
            sets: 3,
            repsMin: 6,
            repsMax: 8,
            rest: 120
        )
        let routine: Routine = makeRoutine("PUSH", appearances: [appearance])

        let content: RoutinePreviewContent = preview(routine)

        XCTAssertEqual(content.exercises.count, 1)
        XCTAssertEqual(content.exercises[0].sets, 3)
        XCTAssertEqual(content.exercises[0].repsText, "6–8 repeticiones")
        XCTAssertEqual(content.exercises[0].restText, "120 s de descanso")
        XCTAssertNil(content.exercises[0].loadText)
        XCTAssertNil(content.exercises[0].notes)
    }

    func testPreviewShowsLoadOnlyWhenTheRoutineFixesIt() {
        let bench: Exercise = makeExercise("Press banca")
        let withLoad: RoutineExercise = makeAppearance(exercise: bench, order: 0, weight: 60.0)
        let withoutLoad: RoutineExercise = makeAppearance(exercise: bench, order: 1, weight: 0.0)
        let routine: Routine = makeRoutine("PUSH", appearances: [withLoad, withoutLoad])

        let content: RoutinePreviewContent = preview(routine)

        XCTAssertEqual(content.exercises[0].loadText, "60 kg")
        XCTAssertNil(content.exercises[1].loadText)
    }

    func testPreviewShowsNotesOnlyWhenPresent() {
        let bench: Exercise = makeExercise("Press banca")
        let withNotes: RoutineExercise = makeAppearance(exercise: bench, order: 0, notes: "Codos a 45º")
        let blank: RoutineExercise = makeAppearance(exercise: bench, order: 1, notes: "   ")
        let routine: Routine = makeRoutine("PUSH", appearances: [withNotes, blank])

        let content: RoutinePreviewContent = preview(routine)

        XCTAssertEqual(content.exercises[0].notes, "Codos a 45º")
        XCTAssertNil(content.exercises[1].notes)
    }

    func testPreviewUsesTheEstimateOfTheSelectedRoutine() {
        let push: Routine = makeRoutine("PUSH", appearances: [makeAppearance(exercise: makeExercise("Press banca"))])
        let pull: Routine = makeRoutine("PULL", appearances: [makeAppearance(exercise: makeExercise("Remo con barra"))])
        let sessions: [WorkoutSession] = [
            makeSession(routine: push, duration: 3600.0),
            makeSession(routine: push, duration: 3600.0, startOffset: 10_000.0),
            makeSession(routine: pull, duration: 7200.0, startOffset: 20_000.0)
        ]

        let pushContent: RoutinePreviewContent = RoutinePreviewBuilder.content(
            for: push,
            sessions: sessions,
            resolver: resolver([push, pull])
        )
        let pullContent: RoutinePreviewContent = RoutinePreviewBuilder.content(
            for: pull,
            sessions: sessions,
            resolver: resolver([push, pull])
        )

        XCTAssertEqual(pushContent.estimate.sampleCount, 2)
        XCTAssertEqual(pushContent.estimate.durationText, "1 h")
        XCTAssertEqual(pullContent.estimate.sampleCount, 1)
        XCTAssertEqual(pullContent.estimate.durationText, "2 h")
    }

    func testPreviewTotalsMatchItsRows() {
        let bench: Exercise = makeExercise("Press banca")
        let row: Exercise = makeExercise("Remo con barra")
        let routine: Routine = makeRoutine(
            "PUSH",
            appearances: [
                makeAppearance(exercise: bench, sets: 3, order: 0),
                makeAppearance(exercise: row, sets: 2, order: 1)
            ]
        )

        let content: RoutinePreviewContent = preview(routine)

        XCTAssertEqual(content.exerciseCount, 2)
        XCTAssertEqual(content.totalSets, 5)
    }

    func testPreviewMirrorsSingleSetRuleForCardioMinutes() {
        let bike: Exercise = makeExercise("Bici estática", trackingMode: .minutes)
        let appearance: RoutineExercise = makeAppearance(
            exercise: bike,
            sets: 3,
            repsMin: 5,
            repsMax: 10,
            rest: 0
        )
        let routine: Routine = makeRoutine("CARDIO", appearances: [appearance])

        let content: RoutinePreviewContent = preview(routine)

        XCTAssertEqual(content.exercises[0].sets, 1)
        XCTAssertEqual(content.exercises[0].repsText, "5–10 min")
        XCTAssertEqual(content.exercises[0].restText, "Sin descanso")
    }

    func testBuildingPreviewDoesNotCreateSessionsOrSaveChanges() throws {
        let routine: Routine = makeRoutine(
            "PUSH",
            appearances: [makeAppearance(exercise: makeExercise("Press banca"))]
        )
        try context.save()

        let sessionsBefore: Int = try context.fetchCount(FetchDescriptor<WorkoutSession>())
        XCTAssertEqual(sessionsBefore, 0)

        let content: RoutinePreviewContent = preview(routine)
        let viewModel = RoutinePreviewViewModel(routine: routine, context: context, routines: [routine])

        XCTAssertEqual(content.exerciseCount, 1)
        XCTAssertEqual(viewModel.content.estimate.status, .noHistory)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<WorkoutSession>()), 0)
        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Routine>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<RoutineExercise>()), 1)
    }

    func testBuildingPreviewDoesNotModifyTheRoutine() throws {
        let bench: Exercise = makeExercise("Press banca")
        let first: RoutineExercise = makeAppearance(
            exercise: bench,
            sets: 4,
            repsMin: 5,
            repsMax: 6,
            order: 7,
            weight: 80.0,
            rest: 150,
            notes: "Sin rebote"
        )
        let second: RoutineExercise = makeAppearance(exercise: bench, sets: 2, order: 9, weight: 40.0, rest: 60)
        let routine: Routine = makeRoutine("PUSH", appearances: [first, second])
        try context.save()

        let before: [String] = routine.exercises
            .sorted { (lhs: RoutineExercise, rhs: RoutineExercise) -> Bool in lhs.sortOrder < rhs.sortOrder }
            .map { (appearance: RoutineExercise) -> String in
                return "\(appearance.id.uuidString)|\(appearance.defaultSets)|\(appearance.targetRepsMin)|\(appearance.targetRepsMax)|\(appearance.restSeconds)|\(appearance.defaultWeight)|\(appearance.notes)|\(appearance.sortOrder)"
            }

        _ = preview(routine)
        _ = estimate(routine, sessions: [])
        _ = RoutinePreviewViewModel(routine: routine, context: context, routines: [routine])

        let after: [String] = routine.exercises
            .sorted { (lhs: RoutineExercise, rhs: RoutineExercise) -> Bool in lhs.sortOrder < rhs.sortOrder }
            .map { (appearance: RoutineExercise) -> String in
                return "\(appearance.id.uuidString)|\(appearance.defaultSets)|\(appearance.targetRepsMin)|\(appearance.targetRepsMax)|\(appearance.restSeconds)|\(appearance.defaultWeight)|\(appearance.notes)|\(appearance.sortOrder)"
            }

        XCTAssertEqual(before, after)
        XCTAssertEqual(routine.name, "PUSH")
        XCTAssertEqual(routine.exercises.count, 2)
        XCTAssertFalse(context.hasChanges)
    }

    // MARK: - Inicio desde la previsualización

    func testStartingWorkoutCreatesOneSessionWithRoutineIdentity() throws {
        let routine: Routine = makeRoutine(
            "PUSH",
            appearances: [
                makeAppearance(exercise: makeExercise("Press banca"), order: 0),
                makeAppearance(exercise: makeExercise("Remo con barra"), order: 1)
            ]
        )
        try context.save()

        let outcome: RoutineWorkoutStarter.Outcome = RoutineWorkoutStarter.start(
            routine: routine,
            context: context,
            now: baseDate,
            isWorkoutActive: false
        )

        guard case .started(let session) = outcome else {
            return XCTFail("El inicio debería haber creado una sesión.")
        }

        XCTAssertEqual(session.routineName, "PUSH")
        XCTAssertNil(session.endDate)
        XCTAssertEqual(session.startDate, baseDate)
        XCTAssertEqual(session.setsCompleted.count, 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<WorkoutSession>()), 1)

        // La identidad de la rutina vive en su propia entidad, con los UUID
        // reales de la sesión y de la rutina.
        let links: [WorkoutSessionRoutineLink] = try context.fetch(FetchDescriptor<WorkoutSessionRoutineLink>())
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(links.first?.sessionID, session.id)
        XCTAssertEqual(links.first?.routineID, routine.id)
    }

    func testSecondStartIsBlockedWithoutCreatingAnotherSession() throws {
        let routine: Routine = makeRoutine(
            "PUSH",
            appearances: [makeAppearance(exercise: makeExercise("Press banca"))]
        )
        try context.save()

        let first: RoutineWorkoutStarter.Outcome = RoutineWorkoutStarter.start(
            routine: routine,
            context: context,
            now: baseDate,
            isWorkoutActive: false
        )
        guard case .started = first else {
            return XCTFail("El primer inicio debería crear la sesión.")
        }

        let second: RoutineWorkoutStarter.Outcome = RoutineWorkoutStarter.start(
            routine: routine,
            context: context,
            now: baseDate.addingTimeInterval(1.0),
            isWorkoutActive: false
        )

        guard case .blockedByActiveWorkout = second else {
            return XCTFail("La segunda pulsación no debe crear otra sesión.")
        }
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<WorkoutSession>()), 1)
    }

    func testStartIsBlockedWhenAnotherWorkoutIsActive() throws {
        let routine: Routine = makeRoutine(
            "PUSH",
            appearances: [makeAppearance(exercise: makeExercise("Press banca"))]
        )
        try context.save()

        let outcome: RoutineWorkoutStarter.Outcome = RoutineWorkoutStarter.start(
            routine: routine,
            context: context,
            now: baseDate,
            isWorkoutActive: true
        )

        guard case .blockedByActiveWorkout = outcome else {
            return XCTFail("Con un entrenamiento activo no se debe iniciar otro.")
        }
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<WorkoutSession>()), 0)
    }

    func testStartingWorkoutKeepsRoutineAppearanceIdentities() throws {
        let bench: Exercise = makeExercise("Press banca")
        let first: RoutineExercise = makeAppearance(exercise: bench, sets: 4, order: 0)
        let second: RoutineExercise = makeAppearance(exercise: bench, sets: 2, order: 1)
        let routine: Routine = makeRoutine("PUSH", appearances: [first, second])
        try context.save()

        let appearanceIDsBefore: Set<UUID> = Set(routine.exercises.map { (appearance: RoutineExercise) -> UUID in appearance.id })
        let exerciseIDBefore: UUID = bench.id

        let outcome: RoutineWorkoutStarter.Outcome = RoutineWorkoutStarter.start(
            routine: routine,
            context: context,
            now: baseDate,
            isWorkoutActive: false
        )
        guard case .started = outcome else {
            return XCTFail("El inicio debería haber creado una sesión.")
        }

        XCTAssertEqual(Set(routine.exercises.map { (appearance: RoutineExercise) -> UUID in appearance.id }), appearanceIDsBefore)
        XCTAssertEqual(routine.exercises.count, 2)
        XCTAssertTrue(routine.exercises.allSatisfy { (appearance: RoutineExercise) -> Bool in
            return appearance.exercise?.id == exerciseIDBefore
        })
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<RoutineExercise>()), 2)
    }
}
