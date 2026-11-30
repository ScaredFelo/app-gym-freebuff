import XCTest
import Foundation
import SwiftData

@testable import AppGym

/// GHOST: historial de referencia compartido por el modo normal y Big Picture.
///
/// Cubre las reglas de la Fase GHOST 01:
/// - identidad por `Exercise.id` (PUSH y UPPER comparten historial),
/// - selección de la última sesión anterior finalizada,
/// - emparejamiento exclusivo por `setNumber`,
/// - compatibilidad no destructiva con registros antiguos,
/// - paridad entre `buildSetStates` (modo normal) y `bigPictureSetRows`.
@MainActor
final class GhostHistoryTests: XCTestCase {

    private var container: ModelContainer!
    private var context: ModelContext!
    private var previousHeartRateSetting: Any?
    /// ViewModels vivos del test. Se detienen en `tearDown` para no dejar
    /// cuentas atrás ni avisos apuntando a sesiones de prueba.
    private var viewModels: [ActiveWorkoutViewModel] = []

    /// Instante base de las sesiones de referencia.
    private let baseStart = Date(timeIntervalSince1970: 1_757_000_000)
    private let hour: TimeInterval = 3_600
    private let day: TimeInterval = 86_400

    override func setUpWithError() throws {
        try super.setUpWithError()

        // El ViewModel pide HealthKit al arrancar si la medición está activa.
        previousHeartRateSetting = UserDefaults.standard.object(
            forKey: UserSettingsManager.isHeartRateTrackingEnabledKey
        )
        UserDefaults.standard.set(false, forKey: UserSettingsManager.isHeartRateTrackingEnabledKey)
        ActiveWorkoutStateStore.clear()

        let schema: Schema = Schema(versionedSchema: AppSchemaV6.self)
        container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        context = ModelContext(container)
    }

    override func tearDownWithError() throws {
        for viewModel in viewModels where viewModel.isResting && !viewModel.isRestPaused {
            viewModel.pauseRest()
        }
        viewModels.removeAll()
        ActiveWorkoutStateStore.clear()

        if let previousHeartRateSetting {
            UserDefaults.standard.set(
                previousHeartRateSetting,
                forKey: UserSettingsManager.isHeartRateTrackingEnabledKey
            )
        } else {
            UserDefaults.standard.removeObject(forKey: UserSettingsManager.isHeartRateTrackingEnabledKey)
        }

        context = nil
        container = nil
        try super.tearDownWithError()
    }

    // MARK: - Utilidades

    private func makeExercise(
        name: String = "Press banca",
        mode: ExerciseTrackingMode = .reps
    ) -> Exercise {
        let exercise: Exercise = Exercise(name: name, muscleGroup: .chest, trackingMode: mode)
        context.insert(exercise)
        return exercise
    }

    private func makeLink(
        exercise: Exercise,
        sets: Int,
        order: Int = 0
    ) -> RoutineExercise {
        let link: RoutineExercise = RoutineExercise(
            exercise: exercise,
            defaultSets: sets,
            targetRepsMin: 6,
            targetRepsMax: 8,
            sortOrder: order,
            defaultWeight: 0.0
        )
        context.insert(link)
        return link
    }

    private func makeRoutine(name: String, links: [RoutineExercise]) -> Routine {
        let routine: Routine = Routine(name: name, exercises: links)
        context.insert(routine)
        return routine
    }

    private func makeSession(name: String, start: Date, end: Date?) -> WorkoutSession {
        let session: WorkoutSession = WorkoutSession(
            startDate: start,
            endDate: end,
            routineName: name
        )
        context.insert(session)
        return session
    }

    @discardableResult
    private func addLog(
        to session: WorkoutSession,
        exercise: Exercise,
        routineExerciseID: UUID?,
        setNumber: Int?,
        weight: Double,
        reps: Int,
        date: Date,
        isCompleted: Bool = true
    ) -> WorkoutSetLog {
        let log: WorkoutSetLog = WorkoutSetLog(
            date: date,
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
        session.setsCompleted.append(log)
        return log
    }

    private func makeViewModel(
        session: WorkoutSession,
        routine: Routine
    ) throws -> ActiveWorkoutViewModel {
        try context.save()
        let viewModel: ActiveWorkoutViewModel = ActiveWorkoutViewModel(
            session: session,
            routine: routine,
            modelContext: context
        )
        viewModels.append(viewModel)
        return viewModel
    }

    private func setState(
        _ sets: [ActiveWorkoutViewModel.SetInputState],
        number: Int
    ) throws -> ActiveWorkoutViewModel.SetInputState {
        return try XCTUnwrap(sets.first(where: { (set: ActiveWorkoutViewModel.SetInputState) -> Bool in
            return set.setNumber == number
        }), "No existe la serie \(number)")
    }

    private func assertGhost(
        _ sets: [ActiveWorkoutViewModel.SetInputState],
        number: Int,
        weight: Double?,
        reps: Int?,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let set: ActiveWorkoutViewModel.SetInputState = try setState(sets, number: number)
        XCTAssertEqual(set.ghostWeight, weight, "Peso GHOST de la serie \(number)", file: file, line: line)
        XCTAssertEqual(set.ghostReps, reps, "Reps GHOST de la serie \(number)", file: file, line: line)
    }

    // MARK: - A. Identidad compartida entre rutinas

    func testGhostUsesTheSameCatalogExerciseFromAnotherRoutine() throws {
        let bench: Exercise = makeExercise()

        let pushLink: RoutineExercise = makeLink(exercise: bench, sets: 2, order: 0)
        let pushSession: WorkoutSession = makeSession(
            name: "PUSH",
            start: baseStart,
            end: baseStart + hour
        )
        addLog(to: pushSession, exercise: bench, routineExerciseID: pushLink.id, setNumber: 1, weight: 80.0, reps: 8, date: baseStart + 60)
        addLog(to: pushSession, exercise: bench, routineExerciseID: pushLink.id, setNumber: 2, weight: 80.0, reps: 7, date: baseStart + 600)

        let upperLink: RoutineExercise = makeLink(exercise: bench, sets: 3, order: 0)
        let upper: Routine = makeRoutine(name: "UPPER", links: [upperLink])
        let upperSession: WorkoutSession = makeSession(
            name: "UPPER",
            start: baseStart + 3 * day,
            end: nil
        )

        // La misma aparición del catálogo en otra rutina tiene otro UUID.
        XCTAssertNotEqual(pushLink.id, upperLink.id)

        let viewModel: ActiveWorkoutViewModel = try makeViewModel(session: upperSession, routine: upper)
        let sets: [ActiveWorkoutViewModel.SetInputState] = try XCTUnwrap(viewModel.activeSets[upperLink.id])

        XCTAssertEqual(sets.count, 3)
        try assertGhost(sets, number: 1, weight: 80.0, reps: 8)
        try assertGhost(sets, number: 2, weight: 80.0, reps: 7)
        try assertGhost(sets, number: 3, weight: nil, reps: nil)
    }

    func testGhostIsSharedInTheOppositeDirection() throws {
        let bench: Exercise = makeExercise()

        let upperLink: RoutineExercise = makeLink(exercise: bench, sets: 2, order: 0)
        let upperSession: WorkoutSession = makeSession(
            name: "UPPER",
            start: baseStart,
            end: baseStart + hour
        )
        addLog(to: upperSession, exercise: bench, routineExerciseID: upperLink.id, setNumber: 1, weight: 72.5, reps: 10, date: baseStart + 120)
        addLog(to: upperSession, exercise: bench, routineExerciseID: upperLink.id, setNumber: 2, weight: 72.5, reps: 9, date: baseStart + 700)

        let pushLink: RoutineExercise = makeLink(exercise: bench, sets: 3, order: 0)
        let push: Routine = makeRoutine(name: "PUSH", links: [pushLink])
        let pushSession: WorkoutSession = makeSession(
            name: "PUSH",
            start: baseStart + 4 * day,
            end: nil
        )

        let viewModel: ActiveWorkoutViewModel = try makeViewModel(session: pushSession, routine: push)
        let sets: [ActiveWorkoutViewModel.SetInputState] = try XCTUnwrap(viewModel.activeSets[pushLink.id])

        try assertGhost(sets, number: 1, weight: 72.5, reps: 10)
        try assertGhost(sets, number: 2, weight: 72.5, reps: 9)
        try assertGhost(sets, number: 3, weight: nil, reps: nil)
    }

    // MARK: - B. Cantidad de series

    func testThirdSetHasNoGhostWhenPreviousSessionHadTwo() throws {
        let bench: Exercise = makeExercise()
        let link: RoutineExercise = makeLink(exercise: bench, sets: 2, order: 0)
        let routine: Routine = makeRoutine(name: "PUSH", links: [link])
        let previous: WorkoutSession = makeSession(name: "PUSH", start: baseStart, end: baseStart + hour)
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: 1, weight: 80.0, reps: 8, date: baseStart + 60)
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: 2, weight: 80.0, reps: 7, date: baseStart + 600)

        // La rutina pasa a tres series sin que exista historial de la tercera.
        link.defaultSets = 3
        let current: WorkoutSession = makeSession(name: "PUSH", start: baseStart + 2 * day, end: nil)
        let viewModel: ActiveWorkoutViewModel = try makeViewModel(session: current, routine: routine)
        let sets: [ActiveWorkoutViewModel.SetInputState] = try XCTUnwrap(viewModel.activeSets[link.id])

        XCTAssertEqual(sets.count, 3)
        try assertGhost(sets, number: 1, weight: 80.0, reps: 8)
        try assertGhost(sets, number: 2, weight: 80.0, reps: 7)
        try assertGhost(sets, number: 3, weight: nil, reps: nil)
    }

    func testTwoSetsShowFirstTwoReferencesWhenPreviousSessionHadThree() throws {
        let bench: Exercise = makeExercise()
        let link: RoutineExercise = makeLink(exercise: bench, sets: 2, order: 0)
        let routine: Routine = makeRoutine(name: "PUSH", links: [link])
        let previous: WorkoutSession = makeSession(name: "PUSH", start: baseStart, end: baseStart + hour)
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: 1, weight: 80.0, reps: 8, date: baseStart + 60)
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: 2, weight: 80.0, reps: 7, date: baseStart + 600)
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: 3, weight: 75.0, reps: 8, date: baseStart + 1_200)

        let current: WorkoutSession = makeSession(name: "PUSH", start: baseStart + 2 * day, end: nil)
        let viewModel: ActiveWorkoutViewModel = try makeViewModel(session: current, routine: routine)
        let sets: [ActiveWorkoutViewModel.SetInputState] = try XCTUnwrap(viewModel.activeSets[link.id])

        XCTAssertEqual(sets.count, 2)
        try assertGhost(sets, number: 1, weight: 80.0, reps: 8)
        try assertGhost(sets, number: 2, weight: 80.0, reps: 7)
    }

    func testMostRecentTwoSetSessionWinsOverOlderThreeSetSession() throws {
        let bench: Exercise = makeExercise()
        let link: RoutineExercise = makeLink(exercise: bench, sets: 3, order: 0)
        let routine: Routine = makeRoutine(name: "PUSH", links: [link])

        let oldest: WorkoutSession = makeSession(name: "PUSH", start: baseStart, end: baseStart + hour)
        addLog(to: oldest, exercise: bench, routineExerciseID: link.id, setNumber: 1, weight: 60.0, reps: 10, date: baseStart + 60)
        addLog(to: oldest, exercise: bench, routineExerciseID: link.id, setNumber: 2, weight: 60.0, reps: 10, date: baseStart + 600)
        addLog(to: oldest, exercise: bench, routineExerciseID: link.id, setNumber: 3, weight: 60.0, reps: 9, date: baseStart + 1_200)

        let recentStart: Date = baseStart + day
        let recent: WorkoutSession = makeSession(name: "PUSH", start: recentStart, end: recentStart + hour)
        addLog(to: recent, exercise: bench, routineExerciseID: link.id, setNumber: 1, weight: 80.0, reps: 8, date: recentStart + 60)
        addLog(to: recent, exercise: bench, routineExerciseID: link.id, setNumber: 2, weight: 80.0, reps: 7, date: recentStart + 600)

        let current: WorkoutSession = makeSession(name: "PUSH", start: baseStart + 2 * day, end: nil)
        let viewModel: ActiveWorkoutViewModel = try makeViewModel(session: current, routine: routine)
        let sets: [ActiveWorkoutViewModel.SetInputState] = try XCTUnwrap(viewModel.activeSets[link.id])

        try assertGhost(sets, number: 1, weight: 80.0, reps: 8)
        try assertGhost(sets, number: 2, weight: 80.0, reps: 7)
        // La tercera serie de la sesión antigua no rellena el hueco.
        try assertGhost(sets, number: 3, weight: nil, reps: nil)
    }

    func testAddingSetDoesNotInheritGhostFromPreviousSet() throws {
        let bench: Exercise = makeExercise()
        let link: RoutineExercise = makeLink(exercise: bench, sets: 2, order: 0)
        let routine: Routine = makeRoutine(name: "PUSH", links: [link])
        let previous: WorkoutSession = makeSession(name: "PUSH", start: baseStart, end: baseStart + hour)
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: 1, weight: 80.0, reps: 8, date: baseStart + 60)
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: 2, weight: 80.0, reps: 7, date: baseStart + 600)

        let current: WorkoutSession = makeSession(name: "PUSH", start: baseStart + 2 * day, end: nil)
        let viewModel: ActiveWorkoutViewModel = try makeViewModel(session: current, routine: routine)

        XCTAssertTrue(viewModel.addSet(for: link.id, modelContext: context))
        let sets: [ActiveWorkoutViewModel.SetInputState] = try XCTUnwrap(viewModel.activeSets[link.id])

        XCTAssertEqual(sets.count, 3)
        let added: ActiveWorkoutViewModel.SetInputState = try setState(sets, number: 3)
        // Peso/reps editables precargados de la serie anterior...
        XCTAssertEqual(added.weight, 80.0)
        XCTAssertEqual(added.reps, link.targetRepsMax)
        // ...pero sin referencia histórica: la serie 3 no existió.
        XCTAssertNil(added.ghostWeight)
        XCTAssertNil(added.ghostReps)
    }

    func testAddedSetUsesItsOwnHistoricalReference() throws {
        let bench: Exercise = makeExercise()
        let link: RoutineExercise = makeLink(exercise: bench, sets: 2, order: 0)
        let routine: Routine = makeRoutine(name: "PUSH", links: [link])
        let previous: WorkoutSession = makeSession(name: "PUSH", start: baseStart, end: baseStart + hour)
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: 1, weight: 80.0, reps: 8, date: baseStart + 60)
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: 2, weight: 80.0, reps: 7, date: baseStart + 600)
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: 3, weight: 70.0, reps: 6, date: baseStart + 1_200)

        let current: WorkoutSession = makeSession(name: "PUSH", start: baseStart + 2 * day, end: nil)
        let viewModel: ActiveWorkoutViewModel = try makeViewModel(session: current, routine: routine)

        XCTAssertTrue(viewModel.addSet(for: link.id, modelContext: context))
        let sets: [ActiveWorkoutViewModel.SetInputState] = try XCTUnwrap(viewModel.activeSets[link.id])

        try assertGhost(sets, number: 3, weight: 70.0, reps: 6)
    }

    // MARK: - C. Huecos y números de serie

    func testGapInPreviousSessionLeavesMiddleSetWithoutGhost() throws {
        let bench: Exercise = makeExercise()
        let link: RoutineExercise = makeLink(exercise: bench, sets: 3, order: 0)
        let routine: Routine = makeRoutine(name: "PUSH", links: [link])
        let previous: WorkoutSession = makeSession(name: "PUSH", start: baseStart, end: baseStart + hour)
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: 1, weight: 80.0, reps: 8, date: baseStart + 60)
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: 3, weight: 85.0, reps: 6, date: baseStart + 900)

        let current: WorkoutSession = makeSession(name: "PUSH", start: baseStart + 2 * day, end: nil)
        let viewModel: ActiveWorkoutViewModel = try makeViewModel(session: current, routine: routine)
        let sets: [ActiveWorkoutViewModel.SetInputState] = try XCTUnwrap(viewModel.activeSets[link.id])

        try assertGhost(sets, number: 1, weight: 80.0, reps: 8)
        try assertGhost(sets, number: 2, weight: nil, reps: nil)
        try assertGhost(sets, number: 3, weight: 85.0, reps: 6)
    }

    func testLegacyLogWithoutSetNumberNeverMatchesASeries() throws {
        let bench: Exercise = makeExercise()
        let link: RoutineExercise = makeLink(exercise: bench, sets: 2, order: 0)
        let routine: Routine = makeRoutine(name: "PUSH", links: [link])
        let previous: WorkoutSession = makeSession(name: "PUSH", start: baseStart, end: baseStart + hour)
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: nil, weight: 80.0, reps: 8, date: baseStart + 60)

        let current: WorkoutSession = makeSession(name: "PUSH", start: baseStart + 2 * day, end: nil)
        let viewModel: ActiveWorkoutViewModel = try makeViewModel(session: current, routine: routine)
        let sets: [ActiveWorkoutViewModel.SetInputState] = try XCTUnwrap(viewModel.activeSets[link.id])

        try assertGhost(sets, number: 1, weight: nil, reps: nil)
        try assertGhost(sets, number: 2, weight: nil, reps: nil)

        // El registro histórico sigue intacto: se descarta solo como referencia.
        let logs: [WorkoutSetLog] = try context.fetch(FetchDescriptor<WorkoutSetLog>())
        XCTAssertEqual(logs.count, 1)
        XCTAssertNil(logs.first?.setNumber)
        XCTAssertEqual(logs.first?.weight, 80.0)
    }

    func testReferencesAreOrderedBySetNumberEvenWhenLoggedOutOfOrder() throws {
        let bench: Exercise = makeExercise()
        let link: RoutineExercise = makeLink(exercise: bench, sets: 2, order: 0)
        let routine: Routine = makeRoutine(name: "PUSH", links: [link])
        let previous: WorkoutSession = makeSession(name: "PUSH", start: baseStart, end: baseStart + hour)
        // La serie 2 se registró antes que la 1 (series desordenadas por fecha).
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: 2, weight: 80.0, reps: 7, date: baseStart + 60)
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: 1, weight: 82.5, reps: 8, date: baseStart + 900)

        let current: WorkoutSession = makeSession(name: "PUSH", start: baseStart + 2 * day, end: nil)
        let viewModel: ActiveWorkoutViewModel = try makeViewModel(session: current, routine: routine)
        let sets: [ActiveWorkoutViewModel.SetInputState] = try XCTUnwrap(viewModel.activeSets[link.id])

        try assertGhost(sets, number: 1, weight: 82.5, reps: 8)
        try assertGhost(sets, number: 2, weight: 80.0, reps: 7)
    }

    // MARK: - D. Selección de sesión

    func testIntermediateSessionsWithoutTheExerciseAreIgnored() throws {
        let bench: Exercise = makeExercise()
        let squat: Exercise = makeExercise(name: "Sentadilla")

        let link: RoutineExercise = makeLink(exercise: bench, sets: 2, order: 0)
        let routine: Routine = makeRoutine(name: "PUSH", links: [link])

        let monday: WorkoutSession = makeSession(name: "PUSH", start: baseStart, end: baseStart + hour)
        addLog(to: monday, exercise: bench, routineExerciseID: link.id, setNumber: 1, weight: 70.0, reps: 10, date: baseStart + 60)

        let wednesdayStart: Date = baseStart + 2 * day
        let wednesday: WorkoutSession = makeSession(name: "PULL", start: wednesdayStart, end: wednesdayStart + hour)
        addLog(to: wednesday, exercise: squat, routineExerciseID: nil, setNumber: 1, weight: 100.0, reps: 5, date: wednesdayStart + 60)

        let fridayStart: Date = baseStart + 4 * day
        let friday: WorkoutSession = makeSession(name: "UPPER", start: fridayStart, end: fridayStart + hour)
        addLog(to: friday, exercise: bench, routineExerciseID: link.id, setNumber: 1, weight: 80.0, reps: 8, date: fridayStart + 60)
        addLog(to: friday, exercise: bench, routineExerciseID: link.id, setNumber: 2, weight: 80.0, reps: 7, date: fridayStart + 600)

        let current: WorkoutSession = makeSession(name: "PUSH", start: baseStart + 7 * day, end: nil)
        let viewModel: ActiveWorkoutViewModel = try makeViewModel(session: current, routine: routine)
        let sets: [ActiveWorkoutViewModel.SetInputState] = try XCTUnwrap(viewModel.activeSets[link.id])

        try assertGhost(sets, number: 1, weight: 80.0, reps: 8)
        try assertGhost(sets, number: 2, weight: 80.0, reps: 7)
    }

    func testCurrentSessionIsNeverItsOwnReference() throws {
        let bench: Exercise = makeExercise()
        let link: RoutineExercise = makeLink(exercise: bench, sets: 2, order: 0)
        let routine: Routine = makeRoutine(name: "PUSH", links: [link])

        let previous: WorkoutSession = makeSession(name: "PUSH", start: baseStart, end: baseStart + hour)
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: 1, weight: 80.0, reps: 8, date: baseStart + 60)

        // La sesión en curso ya tiene marcas (estado restaurado).
        let currentStart: Date = baseStart + 2 * day
        let current: WorkoutSession = makeSession(name: "PUSH", start: currentStart, end: nil)
        addLog(to: current, exercise: bench, routineExerciseID: link.id, setNumber: 1, weight: 100.0, reps: 5, date: currentStart + 120)

        let viewModel: ActiveWorkoutViewModel = try makeViewModel(session: current, routine: routine)
        let sets: [ActiveWorkoutViewModel.SetInputState] = try XCTUnwrap(viewModel.activeSets[link.id])

        try assertGhost(sets, number: 1, weight: 80.0, reps: 8)
        // La marca de la sesión actual se conserva como dato del entrenamiento,
        // no como referencia histórica.
        let current1: ActiveWorkoutViewModel.SetInputState = try setState(sets, number: 1)
        XCTAssertEqual(current1.weight, 100.0)
        XCTAssertTrue(current1.isCompleted)
        XCTAssertNotNil(current1.existingLog)
    }

    func testUnfinishedPreviousSessionIsIgnored() throws {
        let bench: Exercise = makeExercise()
        let link: RoutineExercise = makeLink(exercise: bench, sets: 1, order: 0)
        let routine: Routine = makeRoutine(name: "PUSH", links: [link])

        let finished: WorkoutSession = makeSession(name: "PUSH", start: baseStart, end: baseStart + hour)
        addLog(to: finished, exercise: bench, routineExerciseID: link.id, setNumber: 1, weight: 80.0, reps: 8, date: baseStart + 60)

        // Sesión posterior que quedó abierta (sin `endDate`).
        let openStart: Date = baseStart + day
        let openSession: WorkoutSession = makeSession(name: "PUSH", start: openStart, end: nil)
        addLog(to: openSession, exercise: bench, routineExerciseID: link.id, setNumber: 1, weight: 100.0, reps: 5, date: openStart + 60)

        let current: WorkoutSession = makeSession(name: "PUSH", start: baseStart + 3 * day, end: nil)
        let viewModel: ActiveWorkoutViewModel = try makeViewModel(session: current, routine: routine)
        let sets: [ActiveWorkoutViewModel.SetInputState] = try XCTUnwrap(viewModel.activeSets[link.id])

        try assertGhost(sets, number: 1, weight: 80.0, reps: 8)
    }

    func testIncompleteSetLogsAreNotReferences() throws {
        let bench: Exercise = makeExercise()
        let link: RoutineExercise = makeLink(exercise: bench, sets: 2, order: 0)
        let routine: Routine = makeRoutine(name: "PUSH", links: [link])
        let previous: WorkoutSession = makeSession(name: "PUSH", start: baseStart, end: baseStart + hour)
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: 1, weight: 80.0, reps: 8, date: baseStart + 60, isCompleted: true)
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: 2, weight: 100.0, reps: 5, date: baseStart + 600, isCompleted: false)

        let current: WorkoutSession = makeSession(name: "PUSH", start: baseStart + 2 * day, end: nil)
        let viewModel: ActiveWorkoutViewModel = try makeViewModel(session: current, routine: routine)
        let sets: [ActiveWorkoutViewModel.SetInputState] = try XCTUnwrap(viewModel.activeSets[link.id])

        try assertGhost(sets, number: 1, weight: 80.0, reps: 8)
        try assertGhost(sets, number: 2, weight: nil, reps: nil)
    }

    func testSessionEndingAfterCurrentStartIsIgnored() throws {
        let bench: Exercise = makeExercise()
        let link: RoutineExercise = makeLink(exercise: bench, sets: 1, order: 0)
        let routine: Routine = makeRoutine(name: "PUSH", links: [link])

        let older: WorkoutSession = makeSession(name: "PUSH", start: baseStart, end: baseStart + hour)
        addLog(to: older, exercise: bench, routineExerciseID: link.id, setNumber: 1, weight: 80.0, reps: 8, date: baseStart + 60)

        let currentStart: Date = baseStart + 2 * day
        // Sesión que termina después de empezar el entrenamiento actual.
        let overlapping: WorkoutSession = makeSession(name: "PUSH", start: baseStart + day, end: currentStart + hour)
        addLog(to: overlapping, exercise: bench, routineExerciseID: link.id, setNumber: 1, weight: 100.0, reps: 5, date: baseStart + day + 60)

        let current: WorkoutSession = makeSession(name: "PUSH", start: currentStart, end: nil)
        let viewModel: ActiveWorkoutViewModel = try makeViewModel(session: current, routine: routine)
        let sets: [ActiveWorkoutViewModel.SetInputState] = try XCTUnwrap(viewModel.activeSets[link.id])

        try assertGhost(sets, number: 1, weight: 80.0, reps: 8)
    }

    func testLogRegisteredAfterCurrentStartIsIgnored() throws {
        let bench: Exercise = makeExercise()
        let link: RoutineExercise = makeLink(exercise: bench, sets: 2, order: 0)
        let routine: Routine = makeRoutine(name: "PUSH", links: [link])

        let currentStart: Date = baseStart + 2 * day
        let previous: WorkoutSession = makeSession(
            name: "PUSH",
            start: currentStart - day,
            end: currentStart - hour
        )
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: 1, weight: 80.0, reps: 8, date: currentStart - 2 * hour)
        // Marca con fecha posterior al inicio del entrenamiento actual.
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: 2, weight: 100.0, reps: 5, date: currentStart + 60)

        let current: WorkoutSession = makeSession(name: "PUSH", start: currentStart, end: nil)
        let viewModel: ActiveWorkoutViewModel = try makeViewModel(session: current, routine: routine)
        let sets: [ActiveWorkoutViewModel.SetInputState] = try XCTUnwrap(viewModel.activeSets[link.id])

        try assertGhost(sets, number: 1, weight: 80.0, reps: 8)
        try assertGhost(sets, number: 2, weight: nil, reps: nil)
    }

    // MARK: - E. Compatibilidad histórica

    func testLegacyLogWithoutRoutineExerciseIDIsAValidReference() throws {
        let bench: Exercise = makeExercise()
        let link: RoutineExercise = makeLink(exercise: bench, sets: 1, order: 0)
        let routine: Routine = makeRoutine(name: "UPPER", links: [link])
        let previous: WorkoutSession = makeSession(name: "PUSH", start: baseStart, end: baseStart + hour)
        addLog(to: previous, exercise: bench, routineExerciseID: nil, setNumber: 1, weight: 80.0, reps: 8, date: baseStart + 60)

        let current: WorkoutSession = makeSession(name: "UPPER", start: baseStart + 2 * day, end: nil)
        let viewModel: ActiveWorkoutViewModel = try makeViewModel(session: current, routine: routine)
        let sets: [ActiveWorkoutViewModel.SetInputState] = try XCTUnwrap(viewModel.activeSets[link.id])

        try assertGhost(sets, number: 1, weight: 80.0, reps: 8)
    }

    func testLogWithoutSessionIsIgnored() throws {
        let bench: Exercise = makeExercise()
        let link: RoutineExercise = makeLink(exercise: bench, sets: 1, order: 0)
        let routine: Routine = makeRoutine(name: "PUSH", links: [link])

        let previous: WorkoutSession = makeSession(name: "PUSH", start: baseStart, end: baseStart + hour)
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: 1, weight: 80.0, reps: 8, date: baseStart + 60)

        // Registro huérfano (sin sesión) y más reciente: no puede ser referencia.
        let orphan: WorkoutSetLog = WorkoutSetLog(
            date: baseStart + day,
            weight: 100.0,
            reps: 5,
            isCompleted: true,
            setNumber: 1,
            exercise: bench,
            session: nil
        )
        context.insert(orphan)

        let current: WorkoutSession = makeSession(name: "PUSH", start: baseStart + 2 * day, end: nil)
        let viewModel: ActiveWorkoutViewModel = try makeViewModel(session: current, routine: routine)
        let sets: [ActiveWorkoutViewModel.SetInputState] = try XCTUnwrap(viewModel.activeSets[link.id])

        try assertGhost(sets, number: 1, weight: 80.0, reps: 8)
    }

    func testDiscardedLegacyLogsRemainInTheStore() throws {
        let bench: Exercise = makeExercise()
        let link: RoutineExercise = makeLink(exercise: bench, sets: 1, order: 0)
        let routine: Routine = makeRoutine(name: "PUSH", links: [link])
        let previous: WorkoutSession = makeSession(name: "PUSH", start: baseStart, end: baseStart + hour)
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: nil, weight: 80.0, reps: 8, date: baseStart + 60)
        addLog(to: previous, exercise: bench, routineExerciseID: nil, setNumber: 1, weight: 82.5, reps: 6, date: baseStart + 600, isCompleted: false)

        let orphan: WorkoutSetLog = WorkoutSetLog(
            date: baseStart + day,
            weight: 90.0,
            reps: 4,
            isCompleted: true,
            setNumber: 2,
            exercise: bench,
            session: nil
        )
        context.insert(orphan)

        let current: WorkoutSession = makeSession(name: "PUSH", start: baseStart + 2 * day, end: nil)
        _ = try makeViewModel(session: current, routine: routine)

        let logs: [WorkoutSetLog] = try context.fetch(FetchDescriptor<WorkoutSetLog>())
        XCTAssertEqual(logs.count, 3)
        XCTAssertTrue(logs.contains { (log: WorkoutSetLog) -> Bool in
            return log.setNumber == nil && log.weight == 80.0
        })
        XCTAssertTrue(logs.contains { (log: WorkoutSetLog) -> Bool in
            return log.session == nil && log.weight == 90.0
        })
        XCTAssertTrue(logs.contains { (log: WorkoutSetLog) -> Bool in
            return !log.isCompleted && log.weight == 82.5
        })
    }

    // MARK: - F. Paridad de interfaces

    func testNormalAndBigPictureShowTheSameGhostForRepsExercise() throws {
        let bench: Exercise = makeExercise()
        let link: RoutineExercise = makeLink(exercise: bench, sets: 3, order: 0)
        let routine: Routine = makeRoutine(name: "PUSH", links: [link])
        let previous: WorkoutSession = makeSession(name: "PUSH", start: baseStart, end: baseStart + hour)
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: 1, weight: 80.0, reps: 8, date: baseStart + 60)
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: 2, weight: 80.0, reps: 7, date: baseStart + 600)

        let current: WorkoutSession = makeSession(name: "PUSH", start: baseStart + 2 * day, end: nil)
        let viewModel: ActiveWorkoutViewModel = try makeViewModel(session: current, routine: routine)
        let sets: [ActiveWorkoutViewModel.SetInputState] = try XCTUnwrap(viewModel.activeSets[link.id])

        let rows: [ActiveWorkoutViewModel.BigPictureSetRow] = viewModel.bigPictureSetRows()
        XCTAssertEqual(rows.count, sets.count)

        for set in sets {
            let row: ActiveWorkoutViewModel.BigPictureSetRow = try XCTUnwrap(
                rows.first(where: { (candidate: ActiveWorkoutViewModel.BigPictureSetRow) -> Bool in
                    return candidate.setNumber == set.setNumber
                })
            )
            if let ghostWeight = set.ghostWeight, let ghostReps = set.ghostReps {
                XCTAssertEqual(
                    row.previousText,
                    GhostMark.text(weight: ghostWeight, reps: ghostReps, mode: .reps)
                )
            } else {
                XCTAssertNil(row.previousText)
            }
        }

        XCTAssertEqual(rows.first(where: { $0.setNumber == 1 })?.previousText, "80 kg × 8")
        XCTAssertEqual(rows.first(where: { $0.setNumber == 2 })?.previousText, "80 kg × 7")
        XCTAssertNil(rows.first(where: { $0.setNumber == 3 })?.previousText)

        // Recalcular la parrilla no altera el estado compartido: cambiar de modo
        // no puede modificar el ghost.
        let ghostBefore: [Double?] = sets.map { $0.ghostWeight }
        let secondRows: [ActiveWorkoutViewModel.BigPictureSetRow] = viewModel.bigPictureSetRows()
        XCTAssertEqual(secondRows.map { $0.previousText }, rows.map { $0.previousText })
        XCTAssertEqual(try XCTUnwrap(viewModel.activeSets[link.id]).map { $0.ghostWeight }, ghostBefore)
    }

    func testTimeBasedExerciseShowsTheSameReferenceInBothModes() throws {
        let plank: Exercise = makeExercise(name: "Plancha", mode: .seconds)
        let bike: Exercise = makeExercise(name: "Bici", mode: .minutes)

        let plankLink: RoutineExercise = makeLink(exercise: plank, sets: 1, order: 0)
        let bikeLink: RoutineExercise = makeLink(exercise: bike, sets: 1, order: 1)
        let routine: Routine = makeRoutine(name: "LOWER", links: [plankLink, bikeLink])

        let previous: WorkoutSession = makeSession(name: "LOWER", start: baseStart, end: baseStart + hour)
        addLog(to: previous, exercise: plank, routineExerciseID: plankLink.id, setNumber: 1, weight: 0.0, reps: 45, date: baseStart + 60)
        addLog(to: previous, exercise: bike, routineExerciseID: bikeLink.id, setNumber: 1, weight: 0.0, reps: 25, date: baseStart + 600)

        let current: WorkoutSession = makeSession(name: "LOWER", start: baseStart + 2 * day, end: nil)
        let viewModel: ActiveWorkoutViewModel = try makeViewModel(session: current, routine: routine)

        // 1) Big Picture con el isométrico como ejercicio actual.
        let plankRows: [ActiveWorkoutViewModel.BigPictureSetRow] = viewModel.bigPictureSetRows()
        XCTAssertEqual(plankRows.first?.previousText, "45 s")

        let plankSets: [ActiveWorkoutViewModel.SetInputState] = try XCTUnwrap(viewModel.activeSets[plankLink.id])
        try assertGhost(plankSets, number: 1, weight: 0.0, reps: 45)

        // 2) Al completar el isométrico, Big Picture pasa al cardio.
        viewModel.toggleSetCompletion(for: plankLink.id, setIndex: 0, modelContext: context)
        let bikeRows: [ActiveWorkoutViewModel.BigPictureSetRow] = viewModel.bigPictureSetRows()
        XCTAssertEqual(bikeRows.first?.previousText, "25 min")

        let bikeSets: [ActiveWorkoutViewModel.SetInputState] = try XCTUnwrap(viewModel.activeSets[bikeLink.id])
        try assertGhost(bikeSets, number: 1, weight: 0.0, reps: 25)
    }

    func testHistoricalReferencesAreNotReportedAsCurrentSessionMarks() throws {
        let bench: Exercise = makeExercise()
        let link: RoutineExercise = makeLink(exercise: bench, sets: 2, order: 0)
        let routine: Routine = makeRoutine(name: "PUSH", links: [link])
        let previous: WorkoutSession = makeSession(name: "PUSH", start: baseStart, end: baseStart + hour)
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: 1, weight: 80.0, reps: 7, date: baseStart + 60)

        let current: WorkoutSession = makeSession(name: "PUSH", start: baseStart + 2 * day, end: nil)
        let viewModel: ActiveWorkoutViewModel = try makeViewModel(session: current, routine: routine)
        let sets: [ActiveWorkoutViewModel.SetInputState] = try XCTUnwrap(viewModel.activeSets[link.id])

        let first: ActiveWorkoutViewModel.SetInputState = try setState(sets, number: 1)
        XCTAssertEqual(first.ghostReps, 7)
        XCTAssertEqual(first.ghostWeight, 80.0)
        // El ghost no se registra como serie realizada.
        XCTAssertFalse(first.isCompleted)
        XCTAssertNil(first.existingLog)
        XCTAssertEqual(first.reps, link.targetRepsMax)
        XCTAssertTrue(viewModel.session.setsCompleted.isEmpty)
    }

    func testLegacySessionWithoutSetNumbersWinsOverOlderNumberedSession() throws {
        let bench: Exercise = makeExercise()
        let link: RoutineExercise = makeLink(exercise: bench, sets: 2, order: 0)
        let routine: Routine = makeRoutine(name: "PUSH", links: [link])

        // Sesión antigua con series numeradas.
        let oldest: WorkoutSession = makeSession(name: "PUSH", start: baseStart, end: baseStart + hour)
        addLog(to: oldest, exercise: bench, routineExerciseID: link.id, setNumber: 1, weight: 80.0, reps: 8, date: baseStart + 60)

        // Sesión posterior del mismo ejercicio con registros completados sin número de serie.
        let recentStart: Date = baseStart + day
        let recent: WorkoutSession = makeSession(name: "UPPER", start: recentStart, end: recentStart + hour)
        addLog(to: recent, exercise: bench, routineExerciseID: link.id, setNumber: nil, weight: 90.0, reps: 6, date: recentStart + 60)

        let current: WorkoutSession = makeSession(name: "PUSH", start: baseStart + 2 * day, end: nil)
        let viewModel: ActiveWorkoutViewModel = try makeViewModel(session: current, routine: routine)
        let sets: [ActiveWorkoutViewModel.SetInputState] = try XCTUnwrap(viewModel.activeSets[link.id])

        // La sesión reciente prevalece: no se reutiliza el dato de la sesión antigua.
        try assertGhost(sets, number: 1, weight: nil, reps: nil)
        try assertGhost(sets, number: 2, weight: nil, reps: nil)
    }

    func testNumberedAndLegacyRecordsInTheSameSessionOnlyUseNumbered() throws {
        let bench: Exercise = makeExercise()
        let link: RoutineExercise = makeLink(exercise: bench, sets: 2, order: 0)
        let routine: Routine = makeRoutine(name: "PUSH", links: [link])
        let previous: WorkoutSession = makeSession(name: "PUSH", start: baseStart, end: baseStart + hour)
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: 1, weight: 80.0, reps: 8, date: baseStart + 60)
        // Registro legacy de la misma sesión: no puede ocupar la serie 2.
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: nil, weight: 95.0, reps: 4, date: baseStart + 600)

        let current: WorkoutSession = makeSession(name: "PUSH", start: baseStart + 2 * day, end: nil)
        let viewModel: ActiveWorkoutViewModel = try makeViewModel(session: current, routine: routine)
        let sets: [ActiveWorkoutViewModel.SetInputState] = try XCTUnwrap(viewModel.activeSets[link.id])

        try assertGhost(sets, number: 1, weight: 80.0, reps: 8)
        try assertGhost(sets, number: 2, weight: nil, reps: nil)
    }

    func testRetryingGhostReferencesKeepsTheSameReferences() throws {
        let bench: Exercise = makeExercise()
        let link: RoutineExercise = makeLink(exercise: bench, sets: 3, order: 0)
        let routine: Routine = makeRoutine(name: "PUSH", links: [link])
        let previous: WorkoutSession = makeSession(name: "PUSH", start: baseStart, end: baseStart + hour)
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: 1, weight: 80.0, reps: 8, date: baseStart + 60)
        addLog(to: previous, exercise: bench, routineExerciseID: link.id, setNumber: 2, weight: 80.0, reps: 7, date: baseStart + 600)

        let current: WorkoutSession = makeSession(name: "PUSH", start: baseStart + 2 * day, end: nil)
        let viewModel: ActiveWorkoutViewModel = try makeViewModel(session: current, routine: routine)

        XCTAssertNil(viewModel.ghostReferenceLoadFailure)
        let setsBefore: [ActiveWorkoutViewModel.SetInputState] = try XCTUnwrap(viewModel.activeSets[link.id])
        let ghostsBefore: [Double?] = setsBefore.map { $0.ghostWeight }

        viewModel.retryGhostReferences(modelContext: context)

        XCTAssertNil(viewModel.ghostReferenceLoadFailure)
        let setsAfter: [ActiveWorkoutViewModel.SetInputState] = try XCTUnwrap(viewModel.activeSets[link.id])
        XCTAssertEqual(setsAfter.map { $0.ghostWeight }, ghostsBefore)
        try assertGhost(setsAfter, number: 1, weight: 80.0, reps: 8)
        try assertGhost(setsAfter, number: 2, weight: 80.0, reps: 7)
        try assertGhost(setsAfter, number: 3, weight: nil, reps: nil)
    }

    func testAddingExerciseMidWorkoutUsesCachedHistoryReferences() throws {
        let bench: Exercise = makeExercise()
        let previous: WorkoutSession = makeSession(name: "PUSH", start: baseStart, end: baseStart + hour)
        addLog(to: previous, exercise: bench, routineExerciseID: nil, setNumber: 1, weight: 80.0, reps: 8, date: baseStart + 60)
        addLog(to: previous, exercise: bench, routineExerciseID: nil, setNumber: 2, weight: 80.0, reps: 7, date: baseStart + 600)

        let routine: Routine = makeRoutine(name: "PUSH", links: [])
        let current: WorkoutSession = makeSession(name: "PUSH", start: baseStart + 2 * day, end: nil)
        let viewModel: ActiveWorkoutViewModel = try makeViewModel(session: current, routine: routine)

        let added: RoutineExercise = viewModel.addExercise(bench, modelContext: context)
        let sets: [ActiveWorkoutViewModel.SetInputState] = try XCTUnwrap(viewModel.activeSets[added.id])

        XCTAssertEqual(sets.count, 3)
        try assertGhost(sets, number: 1, weight: 80.0, reps: 8)
        try assertGhost(sets, number: 2, weight: 80.0, reps: 7)
        try assertGhost(sets, number: 3, weight: nil, reps: nil)
    }
}
