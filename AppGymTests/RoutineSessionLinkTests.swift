import XCTest
import Foundation
import SwiftData

@testable import AppGym

// MARK: - ROUTINE PREVIEW 01.1

/// Identidad persistente rutina ↔ sesión y migración `AppSchemaV7 → V8`.
///
/// Cubre las cuatro garantías de la fase: que la relación se guarda en su propia
/// entidad con los UUID reales, que la sesión y la relación forman una única
/// operación lógica, que la estimación de duración usa primero la relación
/// explícita y que las copias de seguridad y la migración no pierden ni
/// inventan identidades.
final class RoutineSessionLinkTests: XCTestCase {

    private var container: ModelContainer!
    private var context: ModelContext!

    private let baseDate: Date = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUpWithError() throws {
        try super.setUpWithError()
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

    private func makeExercise(_ name: String) -> Exercise {
        let exercise: Exercise = Exercise(name: name, muscleGroup: .chest)
        context.insert(exercise)
        return exercise
    }

    @discardableResult
    private func makeAppearance(exercise: Exercise, order: Int = 0) -> RoutineExercise {
        let appearance: RoutineExercise = RoutineExercise(
            exercise: exercise,
            defaultSets: 3,
            targetRepsMin: 6,
            targetRepsMax: 8,
            sortOrder: order,
            restSeconds: 120
        )
        context.insert(appearance)
        return appearance
    }

    @discardableResult
    private func makeRoutine(
        _ name: String,
        appearances: [RoutineExercise]? = nil
    ) -> Routine {
        let routine: Routine = Routine(
            name: name,
            isTemplate: true,
            exercises: appearances ?? [makeAppearance(exercise: makeExercise("Press banca"))]
        )
        context.insert(routine)
        return routine
    }

    /// Sesión finalizada y guardada, con su relación explícita si se pide.
    @discardableResult
    private func makeFinishedSession(
        routine: Routine?,
        duration: TimeInterval,
        startOffset: TimeInterval = 0,
        linked: Bool = true
    ) -> WorkoutSession {
        let start: Date = baseDate.addingTimeInterval(startOffset)
        let session: WorkoutSession = WorkoutSession(
            startDate: start,
            endDate: start.addingTimeInterval(duration),
            routineName: routine?.name ?? ""
        )
        context.insert(session)

        if linked, let routine {
            try? WorkoutSessionRoutineLinkStore.record(
                sessionID: session.id,
                routineID: routine.id,
                in: context
            )
        }
        return session
    }

    private func makeLog(
        appearanceID: UUID?,
        session: WorkoutSession,
        exercise: Exercise? = nil
    ) -> WorkoutSetLog {
        let log: WorkoutSetLog = WorkoutSetLog(
            routineExerciseID: appearanceID,
            exercise: exercise,
            session: session
        )
        context.insert(log)
        return log
    }

    private func resolver(_ routines: [Routine]) -> RoutineHistoryResolver {
        let links: [WorkoutSessionRoutineLink] = (try? WorkoutSessionRoutineLinkStore.links(in: context)) ?? []
        return RoutineHistoryResolver(routines: routines, links: links)
    }

    private func links() throws -> [WorkoutSessionRoutineLink] {
        return try context.fetch(FetchDescriptor<WorkoutSessionRoutineLink>())
    }

    // MARK: - G.1 Persistencia de la relación

    func testStartingWorkoutCreatesExactlyOneLink() throws {
        let routine: Routine = makeRoutine("PUSH")
        try context.save()

        let outcome: RoutineWorkoutStarter.Outcome = RoutineWorkoutStarter.start(
            routine: routine,
            context: context,
            now: baseDate,
            isWorkoutActive: false
        )

        guard case .started(let session) = outcome else {
            return XCTFail("El inicio debería haber creado la sesión.")
        }

        let stored: [WorkoutSessionRoutineLink] = try links()
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored.first?.sessionID, session.id)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<WorkoutSession>()), 1)
    }

    func testLinkKeepsTheExactRoutineAndSessionUUIDs() throws {
        let routine: Routine = makeRoutine("PUSH")
        let routineID: UUID = routine.id
        try context.save()

        guard case .started(let session) = RoutineWorkoutStarter.start(
            routine: routine,
            context: context,
            now: baseDate,
            isWorkoutActive: false
        ) else {
            return XCTFail("El inicio debería haber creado la sesión.")
        }
        let sessionID: UUID = session.id
        try context.save()

        let stored: [WorkoutSessionRoutineLink] = try links()
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored.first?.routineID, routineID)
        XCTAssertEqual(stored.first?.sessionID, sessionID)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Routine>()), 1)
    }

    /// La sesión no guarda ninguna identidad propia: se resuelve por la relación,
    /// así que dos rutinas distintas con el mismo nombre no se confunden.
    func testIdentityIsResolvedThroughTheLinkAndNotByName() throws {
        let pushA: Routine = makeRoutine("PUSH")
        let pushB: Routine = makeRoutine("PUSH")
        let session: WorkoutSession = makeFinishedSession(routine: pushB, duration: 3600.0)

        let resultA: RoutineDurationEstimate = RoutineDurationEstimateService.estimate(
            for: pushA,
            sessions: [session],
            resolver: resolver([pushA, pushB])
        )
        let resultB: RoutineDurationEstimate = RoutineDurationEstimateService.estimate(
            for: pushB,
            sessions: [session],
            resolver: resolver([pushA, pushB])
        )

        XCTAssertEqual(
            RoutineDurationEstimateService.attribution(of: session, resolver: resolver([pushA, pushB])),
            .routine(pushB.id)
        )
        XCTAssertEqual(resultA.status, .noHistory)
        XCTAssertEqual(resultB.status, .singleSession)
        XCTAssertEqual(resultB.averageSeconds ?? 0.0, 3600.0, accuracy: 0.0001)
    }

    func testLinkSurvivesANewContext() throws {
        let routine: Routine = makeRoutine("PUSH")
        try context.save()

        guard case .started(let session) = RoutineWorkoutStarter.start(
            routine: routine,
            context: context,
            now: baseDate,
            isWorkoutActive: false
        ) else {
            return XCTFail("El inicio debería haber creado la sesión.")
        }
        try context.save()

        let sessionID: UUID = session.id
        let routineID: UUID = routine.id

        // Contexto nuevo sobre el mismo contenedor: es lo que ocurre al reabrir
        // la app y al leer el historial desde otra pantalla.
        let reopened: ModelContext = ModelContext(container)
        let stored: [WorkoutSessionRoutineLink] = try reopened.fetch(
            FetchDescriptor<WorkoutSessionRoutineLink>()
        )

        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored.first?.sessionID, sessionID)
        XCTAssertEqual(stored.first?.routineID, routineID)
    }

    func testSecondDifferentRoutineForTheSameSessionIsRejected() throws {
        let first: Routine = makeRoutine("PUSH")
        let second: Routine = makeRoutine("PULL")
        let session: WorkoutSession = makeFinishedSession(routine: first, duration: 3600.0)
        try context.save()

        XCTAssertThrowsError(
            try WorkoutSessionRoutineLinkStore.record(
                sessionID: session.id,
                routineID: second.id,
                in: context
            )
        ) { (error: Error) in
            guard case WorkoutSessionRoutineLinkError.conflictingLink(
                let sessionID,
                let existingRoutineID,
                let requestedRoutineID
            ) = error else {
                return XCTFail("Se esperaba un conflicto de relación, no \(error).")
            }
            XCTAssertEqual(sessionID, session.id)
            XCTAssertEqual(existingRoutineID, first.id)
            XCTAssertEqual(requestedRoutineID, second.id)
        }

        let stored: [WorkoutSessionRoutineLink] = try links()
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored.first?.routineID, first.id)
    }

    func testRecordingTheSameLinkTwiceDoesNotDuplicateIt() throws {
        let routine: Routine = makeRoutine("PUSH")
        let session: WorkoutSession = makeFinishedSession(routine: routine, duration: 3600.0)

        try WorkoutSessionRoutineLinkStore.record(
            sessionID: session.id,
            routineID: routine.id,
            in: context
        )

        XCTAssertEqual(try links().count, 1)
    }

    /// Dos filas contradictorias (posibles solo con datos manipulados) no se
    /// resuelven eligiendo la primera: la sesión queda sin atribución.
    func testContradictoryLinksAreNotResolvedArbitrarily() throws {
        let first: Routine = makeRoutine("PUSH")
        let second: Routine = makeRoutine("PULL")
        let session: WorkoutSession = makeFinishedSession(routine: first, duration: 3600.0)
        context.insert(WorkoutSessionRoutineLink(sessionID: session.id, routineID: second.id))
        try context.save()

        let stored: [WorkoutSessionRoutineLink] = try links()
        XCTAssertEqual(stored.count, 2)
        XCTAssertTrue(WorkoutSessionRoutineLinkStore.uniqueRoutineIDBySession(stored).isEmpty)
        XCTAssertTrue(WorkoutSessionRoutineLinkStore.ambiguousSessionIDs(stored).contains(session.id))
        XCTAssertEqual(
            RoutineDurationEstimateService.attribution(of: session, resolver: resolver([first, second])),
            .conflict
        )
    }

    // MARK: - G.2 Guardado atómico y protecciones

    /// Un guardado fallido no deja la sesión creada: la inserción y su relación
    /// se deshacen juntas.
    func testFailedSaveLeavesNoSession() throws {
        let routine: Routine = makeRoutine("PUSH")
        try context.save()

        let outcome: RoutineWorkoutStarter.Outcome = RoutineWorkoutStarter.start(
            routine: routine,
            context: context,
            now: baseDate,
            isWorkoutActive: false,
            persist: { (_: ModelContext) -> Bool in false }
        )

        guard case .saveFailed = outcome else {
            return XCTFail("El inicio debería haber fallado al guardar.")
        }
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<WorkoutSession>()), 0)
        XCTAssertFalse(context.hasChanges)
    }

    /// Y tampoco deja una relación sin sesión.
    func testFailedSaveLeavesNoLink() throws {
        let routine: Routine = makeRoutine("PUSH")
        try context.save()

        _ = RoutineWorkoutStarter.start(
            routine: routine,
            context: context,
            now: baseDate,
            isWorkoutActive: false,
            persist: { (_: ModelContext) -> Bool in false }
        )

        XCTAssertEqual(try links().count, 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<WorkoutSession>()), 0)
    }

    func testSecondStartRequestCreatesNoExtraSessionOrLink() throws {
        let routine: Routine = makeRoutine("PUSH")
        try context.save()

        guard case .started = RoutineWorkoutStarter.start(
            routine: routine,
            context: context,
            now: baseDate,
            isWorkoutActive: false
        ) else {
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
        XCTAssertEqual(try links().count, 1)
    }

    func testActiveWorkoutBlocksWithoutCreatingAnyEntity() throws {
        let routine: Routine = makeRoutine("PUSH")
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
        XCTAssertEqual(try links().count, 0)
    }

    func testStartedSessionKeepsItsDescriptiveFields() throws {
        let routine: Routine = makeRoutine("PUSH")
        try context.save()

        guard case .started(let session) = RoutineWorkoutStarter.start(
            routine: routine,
            context: context,
            now: baseDate,
            isWorkoutActive: false
        ) else {
            return XCTFail("El inicio debería haber creado la sesión.")
        }

        XCTAssertEqual(session.routineName, "PUSH")
        XCTAssertEqual(session.startDate, baseDate)
        XCTAssertNil(session.endDate)
        XCTAssertEqual(session.totalVolumeKg, 0.0)
        XCTAssertTrue(session.setsCompleted.isEmpty)
    }

    // MARK: - G.3 Estimación

    func testExplicitLinkAttributesTheSessionToItsRoutine() {
        let push: Routine = makeRoutine("PUSH")
        let pull: Routine = makeRoutine("PULL")
        let session: WorkoutSession = makeFinishedSession(routine: push, duration: 3600.0)

        let result: RoutineDurationEstimate = RoutineDurationEstimateService.estimate(
            for: push,
            sessions: [session],
            resolver: resolver([push, pull])
        )

        XCTAssertEqual(result.status, .singleSession)
        XCTAssertEqual(result.sampleCount, 1)
        XCTAssertEqual(
            RoutineDurationEstimateService.attribution(of: session, resolver: resolver([push, pull])),
            .routine(push.id)
        )
    }

    func testTwoRoutinesDoNotShareEstimates() {
        let push: Routine = makeRoutine("PUSH")
        let pull: Routine = makeRoutine("PULL")
        let sessions: [WorkoutSession] = [
            makeFinishedSession(routine: push, duration: 3600.0),
            makeFinishedSession(routine: push, duration: 3600.0, startOffset: 10_000.0),
            makeFinishedSession(routine: pull, duration: 7200.0, startOffset: 20_000.0)
        ]

        let pushResult: RoutineDurationEstimate = RoutineDurationEstimateService.estimate(
            for: push,
            sessions: sessions,
            resolver: resolver([push, pull])
        )
        let pullResult: RoutineDurationEstimate = RoutineDurationEstimateService.estimate(
            for: pull,
            sessions: sessions,
            resolver: resolver([push, pull])
        )

        XCTAssertEqual(pushResult.sampleCount, 2)
        XCTAssertEqual(pushResult.averageSeconds ?? 0.0, 3600.0, accuracy: 0.0001)
        XCTAssertEqual(pullResult.sampleCount, 1)
        XCTAssertEqual(pullResult.averageSeconds ?? 0.0, 7200.0, accuracy: 0.0001)
    }

    func testSameNameRoutinesKeepTheirOwnAverages() {
        let pushA: Routine = makeRoutine("PUSH")
        let pushB: Routine = makeRoutine("PUSH")
        let sessions: [WorkoutSession] = [
            makeFinishedSession(routine: pushA, duration: 1800.0),
            makeFinishedSession(routine: pushB, duration: 5400.0)
        ]

        let resultA: RoutineDurationEstimate = RoutineDurationEstimateService.estimate(
            for: pushA,
            sessions: sessions,
            resolver: resolver([pushA, pushB])
        )
        let resultB: RoutineDurationEstimate = RoutineDurationEstimateService.estimate(
            for: pushB,
            sessions: sessions,
            resolver: resolver([pushA, pushB])
        )

        XCTAssertEqual(resultA.averageSeconds ?? 0.0, 1800.0, accuracy: 0.0001)
        XCTAssertEqual(resultB.averageSeconds ?? 0.0, 5400.0, accuracy: 0.0001)
    }

    func testLegacySessionIsAttributedByItsRoutineAppearance() {
        let bench: Exercise = makeExercise("Press banca")
        let appearance: RoutineExercise = makeAppearance(exercise: bench)
        let routine: Routine = makeRoutine("PUSH", appearances: [appearance])

        let legacy: WorkoutSession = makeFinishedSession(routine: nil, duration: 3600.0, linked: false)
        legacy.routineName = "PUSH"
        legacy.setsCompleted = [makeLog(appearanceID: appearance.id, session: legacy, exercise: bench)]

        XCTAssertEqual(
            RoutineDurationEstimateService.attribution(of: legacy, resolver: resolver([routine])),
            .routine(routine.id)
        )
        XCTAssertEqual(
            RoutineDurationEstimateService.estimate(
                for: routine,
                sessions: [legacy],
                resolver: resolver([routine])
            ).sampleCount,
            1
        )
    }

    func testLegacySessionWithASharedAppearanceIsExcluded() {
        let shared: RoutineExercise = makeAppearance(exercise: makeExercise("Press banca"))
        let routineA: Routine = makeRoutine("PUSH A", appearances: [shared])
        let routineB: Routine = makeRoutine("PUSH B", appearances: [shared])

        let legacy: WorkoutSession = makeFinishedSession(routine: nil, duration: 3600.0, linked: false)
        legacy.setsCompleted = [makeLog(appearanceID: shared.id, session: legacy)]

        XCTAssertEqual(
            RoutineDurationEstimateService.attribution(of: legacy, resolver: resolver([routineA, routineB])),
            .unlinked
        )
    }

    /// La relación explícita no se ignora cuando las series apuntan a otra
    /// rutina: se trata como conflicto, no se elige ninguna de las dos.
    func testExplicitLinkContradictedByLogsIsAConflict() {
        let push: Routine = makeRoutine("PUSH")
        let pullExercise: Exercise = makeExercise("Remo con barra")
        let pullAppearance: RoutineExercise = makeAppearance(exercise: pullExercise)
        let pull: Routine = makeRoutine("PULL", appearances: [pullAppearance])

        let session: WorkoutSession = makeFinishedSession(routine: push, duration: 3600.0)
        session.setsCompleted = [makeLog(appearanceID: pullAppearance.id, session: session)]

        let sharedResolver: RoutineHistoryResolver = resolver([push, pull])
        XCTAssertEqual(
            RoutineDurationEstimateService.attribution(of: session, resolver: sharedResolver),
            .conflict
        )
        XCTAssertEqual(
            RoutineDurationEstimateService.estimate(for: push, sessions: [session], resolver: sharedResolver).status,
            .noHistory
        )
        XCTAssertEqual(
            RoutineDurationEstimateService.estimate(for: pull, sessions: [session], resolver: sharedResolver).status,
            .noHistory
        )
    }

    func testTwoLinksForTheSameSessionExcludeItFromBothEstimates() {
        let push: Routine = makeRoutine("PUSH")
        let pull: Routine = makeRoutine("PULL")
        let session: WorkoutSession = makeFinishedSession(routine: push, duration: 3600.0)
        context.insert(WorkoutSessionRoutineLink(sessionID: session.id, routineID: pull.id))

        let sharedResolver: RoutineHistoryResolver = resolver([push, pull])
        XCTAssertEqual(RoutineDurationEstimateService.attribution(of: session, resolver: sharedResolver), .conflict)
        XCTAssertEqual(
            RoutineDurationEstimateService.estimate(for: push, sessions: [session], resolver: sharedResolver).status,
            .noHistory
        )
        XCTAssertEqual(
            RoutineDurationEstimateService.estimate(for: pull, sessions: [session], resolver: sharedResolver).status,
            .noHistory
        )
    }

    /// Sin relación ni estructura utilizable no se atribuye por nombre.
    func testSessionWithoutReliableIdentityIsNotAttributedByName() {
        let routine: Routine = makeRoutine("PUSH")
        let session: WorkoutSession = makeFinishedSession(routine: nil, duration: 3600.0, linked: false)
        session.routineName = "PUSH"

        XCTAssertEqual(
            RoutineDurationEstimateService.attribution(of: session, resolver: resolver([routine])),
            .unlinked
        )
        XCTAssertEqual(
            RoutineDurationEstimateService.estimate(for: routine, sessions: [session], resolver: resolver([routine])).status,
            .noHistory
        )
    }

    /// Una relación con una rutina que ya no está en el catálogo conserva su
    /// identidad: no se reinterpreta con la estructura ni se atribuye a otra.
    func testLinkToAMissingRoutineKeepsItsOwnIdentity() {
        let current: Routine = makeRoutine("PUSH")
        let deletedRoutineID: UUID = UUID()
        let session: WorkoutSession = makeFinishedSession(routine: nil, duration: 3600.0, linked: false)
        try? WorkoutSessionRoutineLinkStore.record(
            sessionID: session.id,
            routineID: deletedRoutineID,
            in: context
        )

        XCTAssertEqual(
            RoutineDurationEstimateService.attribution(of: session, resolver: resolver([current])),
            .routine(deletedRoutineID)
        )
        XCTAssertEqual(
            RoutineDurationEstimateService.estimate(for: current, sessions: [session], resolver: resolver([current])).status,
            .noHistory
        )
    }

    /// Las reglas de la media no cambian: sesiones abiertas, fechas invertidas y
    /// duraciones nulas se siguen descartando.
    func testAverageStillIgnoresIncompleteAndInvalidDurations() {
        let routine: Routine = makeRoutine("PUSH")
        let valid: [WorkoutSession] = [
            makeFinishedSession(routine: routine, duration: 3600.0),
            makeFinishedSession(routine: routine, duration: 5400.0, startOffset: 10_000.0)
        ]

        let open: WorkoutSession = WorkoutSession(
            startDate: baseDate.addingTimeInterval(20_000.0),
            endDate: nil,
            routineName: "PUSH"
        )
        context.insert(open)
        try? WorkoutSessionRoutineLinkStore.record(sessionID: open.id, routineID: routine.id, in: context)

        let inverted: WorkoutSession = WorkoutSession(
            startDate: baseDate.addingTimeInterval(30_000.0),
            endDate: baseDate.addingTimeInterval(29_000.0),
            routineName: "PUSH"
        )
        context.insert(inverted)
        try? WorkoutSessionRoutineLinkStore.record(sessionID: inverted.id, routineID: routine.id, in: context)

        let zeroStart: Date = baseDate.addingTimeInterval(40_000.0)
        let zero: WorkoutSession = WorkoutSession(startDate: zeroStart, endDate: zeroStart, routineName: "PUSH")
        context.insert(zero)
        try? WorkoutSessionRoutineLinkStore.record(sessionID: zero.id, routineID: routine.id, in: context)

        let result: RoutineDurationEstimate = RoutineDurationEstimateService.estimate(
            for: routine,
            sessions: valid + [open, inverted, zero],
            resolver: resolver([routine])
        )

        XCTAssertEqual(result.status, .average)
        XCTAssertEqual(result.sampleCount, 2)
        XCTAssertEqual(result.averageSeconds ?? 0.0, 4500.0, accuracy: 0.0001)
        XCTAssertEqual(result.durationText, "1 h 15 min")
    }

    // MARK: - G.4 Copias de seguridad

    func testExportIncludesTheRoutineIdentity() throws {
        let routine: Routine = makeRoutine("PUSH")
        let session: WorkoutSession = makeFinishedSession(routine: routine, duration: 3600.0)
        let legacy: WorkoutSession = makeFinishedSession(
            routine: nil,
            duration: 1800.0,
            startOffset: 10_000.0,
            linked: false
        )
        try context.save()

        let exported: BackupExportResult = try BackupManager.createBackup(context: context)
        let decoded: AppBackupData = try decode(exported.document.data)

        let byID: [UUID: WorkoutSessionBackupDTO] = Dictionary(
            uniqueKeysWithValues: decoded.sessions.map { (dto: WorkoutSessionBackupDTO) -> (UUID, WorkoutSessionBackupDTO) in
                return (dto.id, dto)
            }
        )
        XCTAssertEqual(decoded.version, AppBackupData.currentVersion)
        XCTAssertEqual(byID[session.id]?.routineID, routine.id)
        XCTAssertNil(byID[legacy.id]?.routineID)
    }

    func testRestoreRecoversTheExactLink() throws {
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let routine: Routine = makeRoutine("PUSH")
        let session: WorkoutSession = makeFinishedSession(routine: routine, duration: 3600.0)
        try context.save()

        let url: URL = try writeBackup(of: context, in: directory, named: "con-relacion.json")

        let target: ModelContext = try makeContext()
        try BackupManager.restoreBackup(
            from: url,
            context: target,
            safetyCopyDirectory: try makeDirectory(at: directory.appendingPathComponent("copias", isDirectory: true))
        )

        let links: [WorkoutSessionRoutineLink] = try target.fetch(FetchDescriptor<WorkoutSessionRoutineLink>())
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(links.first?.sessionID, session.id)
        XCTAssertEqual(links.first?.routineID, routine.id)

        let sessions: [WorkoutSession] = try target.fetch(FetchDescriptor<WorkoutSession>())
        XCTAssertEqual(sessions.first?.id, session.id)
        XCTAssertEqual(sessions.first?.routineName, "PUSH")
    }

    /// Una copia del formato anterior (sin el campo, versión 1) se sigue
    /// importando y no exige la relación nueva.
    func testOldBackupWithoutRoutineIdentityStillImports() throws {
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let routineID: UUID = UUID()
        let sessionID: UUID = UUID()
        let backup: AppBackupData = AppBackupData(
            version: 1,
            exportDate: baseDate,
            routines: [
                RoutineBackupDTO(
                    id: routineID,
                    name: "Antigua",
                    isTemplate: true,
                    sortOrder: 0,
                    source: "manual",
                    exercises: []
                )
            ],
            sessions: [
                WorkoutSessionBackupDTO(
                    id: sessionID,
                    routineName: "Antigua",
                    startDate: baseDate,
                    endDate: baseDate.addingTimeInterval(3600.0),
                    totalVolumeKg: 0.0,
                    exercises: [],
                    bpmSamples: []
                )
            ],
            settings: makeBackupSettings()
        )

        // Reproduce un archivo realmente antiguo: el campo no existe en el JSON.
        let url: URL = directory.appendingPathComponent("antigua.json")
        try writeJSONWithoutRoutineID(backup, to: url)

        let target: ModelContext = try makeContext()
        let plan: BackupImportPlan = try BackupManager.prepareImport(from: url, context: target)
        XCTAssertTrue(plan.report.canImport)

        try BackupManager.restoreBackup(
            using: plan,
            context: target,
            safetyCopyDirectory: try makeDirectory(at: directory.appendingPathComponent("copias", isDirectory: true))
        )

        XCTAssertEqual(try target.fetchCount(FetchDescriptor<WorkoutSession>()), 1)
        XCTAssertEqual(try target.fetchCount(FetchDescriptor<WorkoutSessionRoutineLink>()), 0)
    }

    /// Una sesión restaurada de una copia antigua sigue usando su atribución
    /// estructural cuando la tiene.
    func testRestoredLegacySessionUsesStructuralAttribution() throws {
        let routine: Routine = makeRoutine("PUSH")
        let appearance: RoutineExercise = try XCTUnwrap(routine.exercises.first)
        let exercise: Exercise = try XCTUnwrap(appearance.exercise)
        let legacy: WorkoutSession = makeFinishedSession(routine: nil, duration: 3600.0, linked: false)
        legacy.setsCompleted = [makeLog(appearanceID: appearance.id, session: legacy, exercise: exercise)]
        try context.save()

        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url: URL = try writeBackup(of: context, in: directory, named: "legacy.json")

        let target: ModelContext = try makeContext()
        try BackupManager.restoreBackup(
            from: url,
            context: target,
            safetyCopyDirectory: try makeDirectory(at: directory.appendingPathComponent("copias", isDirectory: true))
        )

        let restoredSessions: [WorkoutSession] = try target.fetch(FetchDescriptor<WorkoutSession>())
        let restoredRoutines: [Routine] = try target.fetch(FetchDescriptor<Routine>())
        XCTAssertEqual(try target.fetchCount(FetchDescriptor<WorkoutSessionRoutineLink>()), 0)

        let restored: WorkoutSession = try XCTUnwrap(restoredSessions.first)
        let restoredRoutine: Routine = try XCTUnwrap(restoredRoutines.first)
        let restoredResolver: RoutineHistoryResolver = RoutineHistoryResolver(routines: [restoredRoutine])

        XCTAssertEqual(
            RoutineDurationEstimateService.attribution(of: restored, resolver: restoredResolver),
            .routine(restoredRoutine.id)
        )
        XCTAssertEqual(
            RoutineDurationEstimateService.estimate(
                for: restoredRoutine,
                sessions: restoredSessions,
                resolver: restoredResolver
            ).sampleCount,
            1
        )
        XCTAssertNotNil(restored.setsCompleted.first?.routineExerciseID)
    }

    /// Dos identidades de sesión iguales con rutinas distintas se rechazan antes
    /// de insertar ninguna relación.
    func testDuplicateSessionIdentityInBackupIsRejectedBeforeCreatingLinks() throws {
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let sessionID: UUID = UUID()
        let routineA: UUID = UUID()
        let routineB: UUID = UUID()
        let backup: AppBackupData = AppBackupData(
            version: AppBackupData.currentVersion,
            exportDate: baseDate,
            routines: [
                RoutineBackupDTO(id: routineA, name: "A", isTemplate: true, sortOrder: 0, source: "manual", exercises: []),
                RoutineBackupDTO(id: routineB, name: "B", isTemplate: true, sortOrder: 1, source: "manual", exercises: [])
            ],
            sessions: [
                sessionBackup(id: sessionID, routineID: routineA),
                sessionBackup(id: sessionID, routineID: routineB)
            ],
            settings: makeBackupSettings()
        )

        let url: URL = directory.appendingPathComponent("duplicada.json")
        try makeEncoder().encode(backup).write(to: url)

        let target: ModelContext = try makeContext()
        let plan: BackupImportPlan = try BackupManager.prepareImport(from: url, context: target)

        XCTAssertFalse(plan.report.canImport)
        XCTAssertTrue(plan.report.blockingIssues.contains { (issue: BackupIssue) -> Bool in
            return issue.code == .duplicateSessionID
        })
        XCTAssertThrowsError(
            try BackupManager.restoreBackup(
                using: plan,
                context: target,
                safetyCopyDirectory: try makeDirectory(at: directory.appendingPathComponent("copias", isDirectory: true))
            )
        )
        XCTAssertEqual(try target.fetchCount(FetchDescriptor<WorkoutSessionRoutineLink>()), 0)
        XCTAssertEqual(try target.fetchCount(FetchDescriptor<WorkoutSession>()), 0)
    }

    /// Una copia con una relación que contradice las series no rompe la
    /// importación: la identidad se conserva y la estimación detecta el
    /// conflicto sin atribuir la sesión.
    func testContradictoryLinkedBackupIsDetectedWhenEstimating() throws {
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let push: Routine = makeRoutine("PUSH")
        let pullExercise: Exercise = makeExercise("Remo con barra")
        let pullAppearance: RoutineExercise = makeAppearance(exercise: pullExercise)
        let pull: Routine = makeRoutine("PULL", appearances: [pullAppearance])
        let session: WorkoutSession = makeFinishedSession(routine: push, duration: 3600.0)
        session.setsCompleted = [makeLog(appearanceID: pullAppearance.id, session: session)]
        try context.save()

        let url: URL = try writeBackup(of: context, in: directory, named: "contradictoria.json")

        let target: ModelContext = try makeContext()
        try BackupManager.restoreBackup(
            from: url,
            context: target,
            safetyCopyDirectory: try makeDirectory(at: directory.appendingPathComponent("copias", isDirectory: true))
        )

        let sessions: [WorkoutSession] = try target.fetch(FetchDescriptor<WorkoutSession>())
        let routines: [Routine] = try target.fetch(FetchDescriptor<Routine>())
        let links: [WorkoutSessionRoutineLink] = try target.fetch(FetchDescriptor<WorkoutSessionRoutineLink>())
        let restored: WorkoutSession = try XCTUnwrap(sessions.first)

        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(links.first?.routineID, push.id)

        let restoredResolver: RoutineHistoryResolver = RoutineHistoryResolver(routines: routines, links: links)
        XCTAssertEqual(
            RoutineDurationEstimateService.attribution(of: restored, resolver: restoredResolver),
            .conflict
        )
        XCTAssertEqual(
            RoutineDurationEstimateService.estimate(
                for: try XCTUnwrap(routines.first(where: { (routine: Routine) -> Bool in routine.id == push.id })),
                sessions: sessions,
                resolver: restoredResolver
            ).status,
            .noHistory
        )
    }

    /// Una importación rechazada en la validación previa no toca ni las
    /// sesiones ni las relaciones existentes.
    func testRejectedImportLeavesExistingLinksUntouched() throws {
        let routine: Routine = makeRoutine("PUSH")
        let session: WorkoutSession = makeFinishedSession(routine: routine, duration: 3600.0)
        try context.save()

        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let brokenExerciseID: UUID = UUID()
        let backup: AppBackupData = AppBackupData(
            version: AppBackupData.currentVersion,
            exportDate: baseDate,
            routines: [
                RoutineBackupDTO(
                    id: UUID(),
                    name: "Rota",
                    isTemplate: true,
                    sortOrder: 0,
                    source: "manual",
                    exercises: [
                        RoutineExerciseBackupDTO(
                            id: UUID(),
                            sortOrder: 0,
                            targetSets: 3,
                            targetRepsMin: 6,
                            targetRepsMax: 8,
                            targetWeight: 0.0,
                            restSeconds: 90,
                            notes: "",
                            exercise: nil,
                            exerciseID: brokenExerciseID
                        )
                    ]
                )
            ],
            sessions: [],
            settings: makeBackupSettings()
        )

        let url: URL = directory.appendingPathComponent("rota.json")
        try makeEncoder().encode(backup).write(to: url)

        let plan: BackupImportPlan = try BackupManager.prepareImport(from: url, context: context)
        XCTAssertFalse(plan.report.canImport)
        XCTAssertThrowsError(
            try BackupManager.restoreBackup(
                using: plan,
                context: context,
                safetyCopyDirectory: try makeDirectory(at: directory.appendingPathComponent("copias", isDirectory: true))
            )
        )

        XCTAssertEqual(try context.fetchCount(FetchDescriptor<WorkoutSession>()), 1)
        let stored: [WorkoutSessionRoutineLink] = try links()
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored.first?.sessionID, session.id)
        XCTAssertEqual(stored.first?.routineID, routine.id)
    }

    /// Restaurar sustituye también las relaciones: no sobrevive ninguna fila
    /// apuntando a una sesión que ya no existe.
    func testRestoringReplacesPreviousLinks() throws {
        let oldRoutine: Routine = makeRoutine("VIEJA")
        _ = makeFinishedSession(routine: oldRoutine, duration: 3600.0)
        try context.save()

        let newRoutine: Routine = makeRoutine("NUEVA")
        let newSession: WorkoutSession = makeFinishedSession(
            routine: newRoutine,
            duration: 1800.0,
            startOffset: 100_000.0
        )
        try context.save()

        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url: URL = try writeBackup(of: context, in: directory, named: "nueva.json")

        let target: ModelContext = try makeContext()
        // El destino ya tiene una relación que debe desaparecer.
        let staleSession: WorkoutSession = WorkoutSession(startDate: baseDate, endDate: baseDate)
        target.insert(staleSession)
        try WorkoutSessionRoutineLinkStore.record(
            sessionID: staleSession.id,
            routineID: oldRoutine.id,
            in: target
        )
        try target.save()

        try BackupManager.restoreBackup(
            from: url,
            context: target,
            safetyCopyDirectory: try makeDirectory(at: directory.appendingPathComponent("copias", isDirectory: true))
        )

        let restoredLinks: [WorkoutSessionRoutineLink] = try target.fetch(FetchDescriptor<WorkoutSessionRoutineLink>())
        let restoredSessions: [WorkoutSession] = try target.fetch(FetchDescriptor<WorkoutSession>())

        XCTAssertEqual(restoredLinks.count, 2)
        XCTAssertTrue(restoredLinks.allSatisfy { (link: WorkoutSessionRoutineLink) -> Bool in
            return restoredSessions.contains { (session: WorkoutSession) -> Bool in session.id == link.sessionID }
        })
        XCTAssertTrue(restoredLinks.contains { (link: WorkoutSessionRoutineLink) -> Bool in
            return link.sessionID == newSession.id && link.routineID == newRoutine.id
        })
    }

    // MARK: - G.5 Migración V7 → V8

    func testSchemaV8AddsOnlyTheRoutineLinkEntity() {
        XCTAssertEqual(AppSchemaV7.models.count, 8)
        XCTAssertEqual(AppSchemaV8.models.count, 9)
        XCTAssertTrue(AppSchemaV8.models.contains { (model: any PersistentModel.Type) -> Bool in
            return String(describing: model) == String(describing: WorkoutSessionRoutineLink.self)
        })
        XCTAssertEqual(AppSchemaV8.versionIdentifier, Schema.Version(8, 0, 0))
        XCTAssertEqual(AppSchemaV7.versionIdentifier, Schema.Version(7, 0, 0))
        // El plan crece con cada versión que cambia la forma del esquema:
        // V1, V5, V6, V7, V8 y V9 (Evolución Física, que solo añade tablas).
        XCTAssertEqual(AppMigrationPlan.schemas.count, 6)
        XCTAssertEqual(AppMigrationPlan.stages.count, 5)
        // El plan termina en la versión vigente del contenedor (V9 desde
        // Evolución Física, que solo añade dos tablas).
        XCTAssertEqual(
            AppMigrationPlan.schemas.last.map { (schema: any VersionedSchema.Type) -> String in String(describing: schema) },
            Optional(String(describing: AppSchemaV9.self))
        )
    }

    /// Un store real creado con la definición histórica de V7 se abre con el
    /// contenedor de la app (V8 + plan de migración) sin perder nada.
    func testV7StoreMigratesToV8KeepingHistory() throws {
        let migrated: MigratedV7Store = try migrateV7StoreToV8()
        defer { try? FileManager.default.removeItem(at: migrated.directory) }

        let context: ModelContext = ModelContext(migrated.container)

        let routines: [Routine] = try context.fetch(FetchDescriptor<Routine>())
        let routine: Routine = try XCTUnwrap(routines.first)
        XCTAssertEqual(routines.count, 1)
        XCTAssertEqual(routine.id, migrated.routineID)
        XCTAssertEqual(routine.name, "Rutina anterior")
        XCTAssertEqual(routine.sortOrder, 2)
        XCTAssertEqual(routine.exercises.count, 1)

        let appearance: RoutineExercise = try XCTUnwrap(routine.exercises.first)
        XCTAssertEqual(appearance.id, migrated.appearanceID)
        XCTAssertEqual(appearance.defaultSets, 4)
        XCTAssertEqual(appearance.targetRepsMin, 5)
        XCTAssertEqual(appearance.targetRepsMax, 7)
        XCTAssertEqual(appearance.restSeconds, 150)

        let sessions: [WorkoutSession] = try context.fetch(FetchDescriptor<WorkoutSession>())
        let session: WorkoutSession = try XCTUnwrap(sessions.first)
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(session.id, migrated.sessionID)
        XCTAssertEqual(session.routineName, "Rutina anterior")
        XCTAssertEqual(session.totalVolumeKg, 1_600.0)
        XCTAssertEqual(session.startDate, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(session.endDate, Date(timeIntervalSince1970: 1_700_003_600))

        let logs: [WorkoutSetLog] = try context.fetch(FetchDescriptor<WorkoutSetLog>())
        let log: WorkoutSetLog = try XCTUnwrap(logs.first)
        XCTAssertEqual(logs.count, 1)
        XCTAssertEqual(log.id, migrated.logID)
        XCTAssertEqual(log.weight, 80.0)
        XCTAssertEqual(log.reps, 5)
        XCTAssertEqual(log.routineExerciseID, migrated.appearanceID)
        XCTAssertEqual(log.exercise?.id, migrated.exerciseID)

        // La migración no inventa relaciones para el historial anterior.
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<WorkoutSessionRoutineLink>()), 0)
    }

    func testLinkCanBeStoredAfterMigratingFromV7() throws {
        let migrated: MigratedV7Store = try migrateV7StoreToV8()
        defer { try? FileManager.default.removeItem(at: migrated.directory) }

        let context: ModelContext = ModelContext(migrated.container)
        try WorkoutSessionRoutineLinkStore.record(
            sessionID: migrated.sessionID,
            routineID: migrated.routineID,
            in: context
        )
        try context.save()

        let reopened: ModelContext = ModelContext(migrated.container)
        let links: [WorkoutSessionRoutineLink] = try reopened.fetch(FetchDescriptor<WorkoutSessionRoutineLink>())
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(links.first?.sessionID, migrated.sessionID)
        XCTAssertEqual(links.first?.routineID, migrated.routineID)
    }

    /// Tras migrar, una sesión antigua sin relación se sigue atribuyendo por la
    /// aparición de rutina de sus series.
    func testMigratedLegacySessionKeepsStructuralAttribution() throws {
        let migrated: MigratedV7Store = try migrateV7StoreToV8()
        defer { try? FileManager.default.removeItem(at: migrated.directory) }

        let context: ModelContext = ModelContext(migrated.container)
        let sessions: [WorkoutSession] = try context.fetch(FetchDescriptor<WorkoutSession>())
        let routines: [Routine] = try context.fetch(FetchDescriptor<Routine>())
        let links: [WorkoutSessionRoutineLink] = try context.fetch(FetchDescriptor<WorkoutSessionRoutineLink>())
        let session: WorkoutSession = try XCTUnwrap(sessions.first)

        let resolver: RoutineHistoryResolver = RoutineHistoryResolver(routines: routines, links: links)
        XCTAssertEqual(
            RoutineDurationEstimateService.attribution(of: session, resolver: resolver),
            .routine(migrated.routineID)
        )
        XCTAssertEqual(
            RoutineDurationEstimateService.estimate(for: try XCTUnwrap(routines.first), sessions: sessions, resolver: resolver).sampleCount,
            1
        )
    }

    // MARK: - Utilidades de migración

    private struct MigratedV7Store {
        let container: ModelContainer
        let directory: URL
        let routineID: UUID
        let appearanceID: UUID
        let sessionID: UUID
        let logID: UUID
        let exerciseID: UUID
    }

    /// Crea un store en disco con la definición **histórica** de V7, lo cierra y
    /// lo vuelve a abrir con el contenedor de la app (`AppSchemaV8` + plan de
    /// migración), que es exactamente el camino de una instalación existente.
    private func migrateV7StoreToV8() throws -> MigratedV7Store {
        let directory: URL = try makeTemporaryDirectory()
        let storeURL: URL = directory.appendingPathComponent("default.store")

        var routineID: UUID = UUID()
        var appearanceID: UUID = UUID()
        var sessionID: UUID = UUID()
        var logID: UUID = UUID()
        var exerciseID: UUID = UUID()

        do {
            let schema: Schema = Schema(versionedSchema: AppSchemaV7.self)
            let configuration: ModelConfiguration = ModelConfiguration(url: storeURL)
            let container: ModelContainer = try ModelContainer(
                for: schema,
                configurations: [configuration]
            )
            let context: ModelContext = ModelContext(container)

            let exercise: Exercise = Exercise(id: UUID(), name: "Press banca", muscleGroup: .chest)
            context.insert(exercise)

            let routine: Routine = Routine(
                name: "Rutina anterior",
                isTemplate: true,
                sortOrder: 2,
                exercises: [],
                source: .manual
            )
            context.insert(routine)

            let appearance: RoutineExercise = RoutineExercise(
                exercise: exercise,
                defaultSets: 4,
                targetRepsMin: 5,
                targetRepsMax: 7,
                sortOrder: 0,
                defaultWeight: 80.0,
                restSeconds: 150
            )
            context.insert(appearance)
            routine.exercises = [appearance]

            let session: WorkoutSession = WorkoutSession(
                startDate: Date(timeIntervalSince1970: 1_700_000_000),
                endDate: Date(timeIntervalSince1970: 1_700_003_600),
                totalVolumeKg: 1_600.0,
                routineName: routine.name
            )
            context.insert(session)

            let log: WorkoutSetLog = WorkoutSetLog(
                date: Date(timeIntervalSince1970: 1_700_000_120),
                workoutStartDate: session.startDate,
                weight: 80.0,
                reps: 5,
                isCompleted: true,
                routineExerciseID: appearance.id,
                setNumber: 1,
                exercise: exercise,
                session: session
            )
            context.insert(log)
            session.setsCompleted = [log]

            try context.save()

            routineID = routine.id
            appearanceID = appearance.id
            sessionID = session.id
            logID = log.id
            exerciseID = exercise.id
        }

        let outcome: StoreBootstrap.Outcome = StoreBootstrap.makeContainer(storeURL: storeURL)
        let container: ModelContainer = try XCTUnwrap(outcome.container)

        return MigratedV7Store(
            container: container,
            directory: directory,
            routineID: routineID,
            appearanceID: appearanceID,
            sessionID: sessionID,
            logID: logID,
            exerciseID: exerciseID
        )
    }

    // MARK: - Utilidades de copia de seguridad

    private func makeContext() throws -> ModelContext {
        let schema: Schema = Schema(versionedSchema: AppSchemaV8.self)
        let configuration: ModelConfiguration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container: ModelContainer = try ModelContainer(
            for: schema,
            configurations: [configuration]
        )
        return ModelContext(container)
    }

    private func writeBackup(
        of context: ModelContext,
        in directory: URL,
        named name: String
    ) throws -> URL {
        let exported: BackupExportResult = try BackupManager.createBackup(context: context)
        let url: URL = directory.appendingPathComponent(name)
        try exported.document.data.write(to: url)
        return url
    }

    /// Escribe el JSON quitando el campo de identidad, como un archivo del
    /// formato 1 real.
    private func writeJSONWithoutRoutineID(_ backup: AppBackupData, to url: URL) throws {
        let data: Data = try makeEncoder().encode(backup)
        var root: [String: Any] = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        var sessions: [[String: Any]] = try XCTUnwrap(root["sessions"] as? [[String: Any]])
        for index in sessions.indices {
            sessions[index].removeValue(forKey: "routineID")
        }
        root["sessions"] = sessions

        let stripped: Data = try JSONSerialization.data(withJSONObject: root)
        try stripped.write(to: url)
    }

    private func sessionBackup(id: UUID, routineID: UUID) -> WorkoutSessionBackupDTO {
        return WorkoutSessionBackupDTO(
            id: id,
            routineName: "Rutina",
            startDate: baseDate,
            routineID: routineID,
            endDate: baseDate.addingTimeInterval(3600.0),
            totalVolumeKg: 0.0,
            exercises: [],
            bpmSamples: []
        )
    }

    private func makeBackupSettings() -> SettingsBackupDTO {
        return SettingsBackupDTO(
            isBigPictureMode: false,
            multipowerBarWeight: 20.0,
            ezBarWeight: 10.0,
            standardBarWeight: 20.0,
            availablePlates: [1.25, 2.5, 5.0, 10.0, 20.0],
            hrMax: 190.0,
            hrRest: 60.0
        )
    }

    private func makeEncoder() -> JSONEncoder {
        let encoder: JSONEncoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private func decode(_ data: Data) throws -> AppBackupData {
        let decoder: JSONDecoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(AppBackupData.self, from: data)
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory: URL = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppGym-Link-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func makeDirectory(at url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
