import XCTest
import Foundation
import SwiftData

@testable import AppGym

// MARK: - ROUTINE PREVIEW 01.2

/// Limpieza segura de las relaciones sesión ↔ rutina.
///
/// Cubre el contrato de `WorkoutSessionRoutineLinkStore.deleteLinks` y
/// `deleteAllLinks` (propagar el error de lectura, no guardar y no tratar un
/// fallo como «tabla vacía») y las tres rutas que las consumen: el descarte de
/// un entrenamiento, la eliminación desde Progreso, la limpieza de sesiones
/// abandonadas al arrancar y la restauración de una copia de seguridad.
///
/// Validación estática: este archivo se ha revisado, pero en el entorno de
/// trabajo (Windows sin Xcode) no se ha compilado ni ejecutado.
final class RoutineLinkCleanupTests: XCTestCase {

    private struct SimulatedReadError: Error {}

    private let baseDate: Date = Date(timeIntervalSince1970: 1_700_000_000)

    // MARK: - Andamiaje

    private func makeContainer() throws -> ModelContainer {
        let schema: Schema = Schema(versionedSchema: AppSchemaV8.self)
        let configuration: ModelConfiguration = ModelConfiguration(isStoredInMemoryOnly: true)
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    private func makeContext(_ container: ModelContainer) -> ModelContext {
        let context: ModelContext = ModelContext(container)
        context.autosaveEnabled = false
        return context
    }

    private func makeRoutine(_ name: String = "PUSH") -> Routine {
        return Routine(name: name, isTemplate: true, exercises: [])
    }

    private func makeSession(
        _ name: String = "PUSH",
        endDate: Date? = nil,
        startDate: Date? = nil
    ) -> WorkoutSession {
        return WorkoutSession(
            startDate: startDate ?? baseDate,
            endDate: endDate,
            routineName: name
        )
    }

    @discardableResult
    private func addLog(
        to session: WorkoutSession,
        context: ModelContext,
        weight: Double = 80.0,
        reps: Int = 8
    ) -> WorkoutSetLog {
        let exercise: Exercise = Exercise(name: "Press banca", muscleGroup: .chest)
        context.insert(exercise)
        let log: WorkoutSetLog = WorkoutSetLog(
            date: session.startDate.addingTimeInterval(60),
            workoutStartDate: session.startDate,
            weight: weight,
            reps: reps,
            isCompleted: true,
            routineExerciseID: UUID(),
            setNumber: 1,
            exercise: exercise,
            session: session
        )
        context.insert(log)
        session.setsCompleted.append(log)
        return log
    }

    private func sessionCount(in container: ModelContainer) throws -> Int {
        return try makeContext(container).fetchCount(FetchDescriptor<WorkoutSession>())
    }

    private func logCount(in container: ModelContainer) throws -> Int {
        return try makeContext(container).fetchCount(FetchDescriptor<WorkoutSetLog>())
    }

    private func linkCount(in container: ModelContainer) throws -> Int {
        return try WorkoutSessionRoutineLinkStore.links(in: makeContext(container)).count
    }

    private func linkCount(for sessionID: UUID, in container: ModelContainer) throws -> Int {
        return try WorkoutSessionRoutineLinkStore.links(
            forSessionID: sessionID,
            in: makeContext(container)
        ).count
    }

    // MARK: - A. Eliminación de relaciones

    func testA1DeletingTheRelationsOfASessionRemovesOnlyItsOwnLinks() throws {
        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let routine: Routine = makeRoutine()
        context.insert(routine)
        let first: WorkoutSession = makeSession("PUSH")
        let second: WorkoutSession = makeSession("PULL")
        context.insert(first)
        context.insert(second)
        try WorkoutSessionRoutineLinkStore.record(sessionID: first.id, routineID: routine.id, in: context)
        try WorkoutSessionRoutineLinkStore.record(sessionID: second.id, routineID: routine.id, in: context)
        try context.save()

        try WorkoutSessionRoutineLinkStore.deleteLinks(forSessionID: first.id, in: context)
        // La operación no guarda por su cuenta: eso lo decide el consumidor.
        XCTAssertTrue(context.hasChanges)
        try context.save()

        XCTAssertEqual(try linkCount(for: first.id, in: container), 0)
        XCTAssertEqual(try linkCount(for: second.id, in: container), 1)
        XCTAssertEqual(try linkCount(in: container), 1)
    }

    func testA2DeletingTheRelationsOfASessionWithoutLinksCompletesWithoutError() throws {
        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let session: WorkoutSession = makeSession()
        context.insert(session)
        try context.save()

        XCTAssertNoThrow(try WorkoutSessionRoutineLinkStore.deleteLinks(forSessionID: session.id, in: context))
        // Una sesión sin relaciones no genera un error artificial ni cambios.
        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(try linkCount(in: container), 0)
    }

    func testA3DeletingAllRelationsRemovesEveryLink() throws {
        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let routine: Routine = makeRoutine()
        context.insert(routine)
        let first: WorkoutSession = makeSession("PUSH")
        let second: WorkoutSession = makeSession("LEGS")
        context.insert(first)
        context.insert(second)
        try WorkoutSessionRoutineLinkStore.record(sessionID: first.id, routineID: routine.id, in: context)
        try WorkoutSessionRoutineLinkStore.record(sessionID: second.id, routineID: routine.id, in: context)
        try context.save()
        XCTAssertEqual(try linkCount(in: container), 2)

        try WorkoutSessionRoutineLinkStore.deleteAllLinks(in: context)
        XCTAssertTrue(context.hasChanges)
        try context.save()

        XCTAssertEqual(try linkCount(in: container), 0)
        // Las sesiones siguen ahí: esta limpieza no borra historial.
        XCTAssertEqual(try sessionCount(in: container), 2)
    }

    func testA4AReadFailureIsNeverTreatedAsAnEmptyList() throws {
        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let routine: Routine = makeRoutine()
        context.insert(routine)
        let first: WorkoutSession = makeSession("PUSH")
        let second: WorkoutSession = makeSession("PULL")
        context.insert(first)
        context.insert(second)
        try WorkoutSessionRoutineLinkStore.record(sessionID: first.id, routineID: routine.id, in: context)
        try WorkoutSessionRoutineLinkStore.record(sessionID: second.id, routineID: routine.id, in: context)
        try context.save()

        let failingSessionRead: WorkoutSessionRoutineLinkStore.SessionLinkReader = { (_: ModelContext, _: UUID) throws -> [WorkoutSessionRoutineLink] in
            throw SimulatedReadError()
        }
        XCTAssertThrowsError(
            try WorkoutSessionRoutineLinkStore.deleteLinks(
                forSessionID: first.id,
                in: context,
                read: failingSessionRead
            )
        )
        let failingRead: WorkoutSessionRoutineLinkStore.LinkReader = { (_: ModelContext) throws -> [WorkoutSessionRoutineLink] in
            throw SimulatedReadError()
        }
        XCTAssertThrowsError(
            try WorkoutSessionRoutineLinkStore.deleteAllLinks(in: context, read: failingRead)
        )

        // Ninguna de las dos operaciones ha podido modificar nada: el estado
        // persistido conserva las dos relaciones.
        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(try linkCount(in: container), 2)
    }

    func testA5RepeatingASuccessfulCleanupDoesNotProduceErrors() throws {
        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let routine: Routine = makeRoutine()
        context.insert(routine)
        let session: WorkoutSession = makeSession()
        context.insert(session)
        try WorkoutSessionRoutineLinkStore.record(sessionID: session.id, routineID: routine.id, in: context)
        try context.save()

        XCTAssertNoThrow(try WorkoutSessionRoutineLinkStore.deleteAllLinks(in: context))
        XCTAssertNoThrow(try WorkoutSessionRoutineLinkStore.deleteAllLinks(in: context))
        try context.save()

        XCTAssertEqual(try linkCount(in: container), 0)
        // Repetir la limpieza de una sesión concreta tampoco falla.
        XCTAssertNoThrow(try WorkoutSessionRoutineLinkStore.deleteLinks(forSessionID: session.id, in: context))
    }

    // MARK: - B. Descarte de un entrenamiento y borrado desde Progreso

    func testB1DeletingASessionKeepsItWhenTheRelationCleanupFails() throws {
        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let routine: Routine = makeRoutine()
        context.insert(routine)
        let session: WorkoutSession = makeSession()
        context.insert(session)
        try WorkoutSessionRoutineLinkStore.record(sessionID: session.id, routineID: routine.id, in: context)
        try context.save()

        let outcome: WorkoutSessionDeletionService.Outcome = WorkoutSessionDeletionService.delete(
            session: session,
            context: context,
            deleteLinks: { (_: UUID, _: ModelContext) throws -> Void in throw SimulatedReadError() }
        )

        XCTAssertEqual(outcome, .linksUnavailable)
        XCTAssertNotNil(outcome.message)
        // Estado persistido, no solo el mensaje: la sesión y su relación siguen.
        XCTAssertEqual(try sessionCount(in: container), 1)
        XCTAssertEqual(try linkCount(for: session.id, in: container), 1)
        XCTAssertNil(try makeContext(container).fetch(FetchDescriptor<WorkoutSession>()).first?.endDate)
    }

    func testB2DeletingASessionWithLogsFromProgressKeepsEverythingWhenCleanupFails() throws {
        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let routine: Routine = makeRoutine()
        context.insert(routine)
        let session: WorkoutSession = makeSession("LEGS", endDate: baseDate.addingTimeInterval(3_600))
        context.insert(session)
        addLog(to: session, context: context, weight: 100.0, reps: 5)
        try WorkoutSessionRoutineLinkStore.record(sessionID: session.id, routineID: routine.id, in: context)
        try context.save()

        let outcome: WorkoutSessionDeletionService.Outcome = WorkoutSessionDeletionService.delete(
            session: session,
            context: context,
            operation: "eliminar la sesión",
            deleteLinks: { (_: UUID, _: ModelContext) throws -> Void in throw SimulatedReadError() }
        )

        XCTAssertEqual(outcome, .linksUnavailable)
        XCTAssertNotNil(outcome.message)
        XCTAssertEqual(try sessionCount(in: container), 1)
        XCTAssertEqual(try logCount(in: container), 1)
        XCTAssertEqual(try linkCount(for: session.id, in: container), 1)
    }

    func testB3ASuccessfulDeletionRemovesTheSessionItsLogsAndItsRelationWithoutOrphans() throws {
        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let routine: Routine = makeRoutine()
        context.insert(routine)
        let deleted: WorkoutSession = makeSession("PUSH", endDate: baseDate.addingTimeInterval(3_600))
        let kept: WorkoutSession = makeSession("PULL", endDate: baseDate.addingTimeInterval(7_200))
        context.insert(deleted)
        context.insert(kept)
        addLog(to: deleted, context: context)
        try WorkoutSessionRoutineLinkStore.record(sessionID: deleted.id, routineID: routine.id, in: context)
        try WorkoutSessionRoutineLinkStore.record(sessionID: kept.id, routineID: routine.id, in: context)
        try context.save()

        let outcome: WorkoutSessionDeletionService.Outcome = WorkoutSessionDeletionService.delete(
            session: deleted,
            context: context
        )

        XCTAssertEqual(outcome, .deleted)
        XCTAssertNil(outcome.message)
        let remaining: [WorkoutSession] = try makeContext(container).fetch(FetchDescriptor<WorkoutSession>())
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining.first?.id, kept.id)
        XCTAssertEqual(try linkCount(for: deleted.id, in: container), 0)
        XCTAssertEqual(try linkCount(for: kept.id, in: container), 1)
        // No queda ninguna relación apuntando a la sesión borrada.
        let links: [WorkoutSessionRoutineLink] = try WorkoutSessionRoutineLinkStore.links(in: makeContext(container))
        XCTAssertFalse(links.contains { (link: WorkoutSessionRoutineLink) -> Bool in
            return link.sessionID == deleted.id
        })
    }

    func testB4AFailedSaveAfterRelationCleanupRestoresTheSession() throws {
        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let routine: Routine = makeRoutine()
        context.insert(routine)
        let session: WorkoutSession = makeSession()
        context.insert(session)
        try WorkoutSessionRoutineLinkStore.record(sessionID: session.id, routineID: routine.id, in: context)
        try context.save()

        let outcome: WorkoutSessionDeletionService.Outcome = WorkoutSessionDeletionService.delete(
            session: session,
            context: context,
            save: { (context: ModelContext, _: String) -> Bool in
                // Mismo efecto que `PersistenceService.saveOrRollback` cuando el
                // guardado falla.
                context.rollback()
                return false
            }
        )

        XCTAssertEqual(outcome, .saveFailed)
        XCTAssertNotNil(outcome.message)
        XCTAssertEqual(try sessionCount(in: container), 1)
        XCTAssertEqual(try linkCount(for: session.id, in: container), 1)
    }

    func testB5CancellingAWorkoutKeepsTheSessionWhenRelationCleanupFails() throws {
        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let exercise: Exercise = Exercise(name: "Press banca", muscleGroup: .chest)
        context.insert(exercise)
        let appearance: RoutineExercise = RoutineExercise(exercise: exercise, sortOrder: 0)
        context.insert(appearance)
        let routine: Routine = Routine(name: "PUSH", isTemplate: true, exercises: [appearance])
        context.insert(routine)
        let session: WorkoutSession = makeSession("PUSH")
        context.insert(session)
        try WorkoutSessionRoutineLinkStore.record(sessionID: session.id, routineID: routine.id, in: context)
        try context.save()

        let viewModel: ActiveWorkoutViewModel = ActiveWorkoutViewModel(
            session: session,
            routine: routine,
            modelContext: context
        )

        let cancelled: Bool = viewModel.cancelWorkout(
            modelContext: context,
            deleteLinks: { (_: UUID, _: ModelContext) throws -> Void in throw SimulatedReadError() }
        )

        XCTAssertFalse(cancelled)
        XCTAssertNotNil(viewModel.saveErrorMessage)
        // La cancelación no se presenta como completada y nada se ha borrado.
        XCTAssertEqual(try sessionCount(in: container), 1)
        XCTAssertEqual(try linkCount(for: session.id, in: container), 1)
        XCTAssertNil(try makeContext(container).fetch(FetchDescriptor<WorkoutSession>()).first?.endDate)
    }

    // MARK: - C. Limpieza de sesiones abandonadas al arrancar

    func testC1AStaleSessionWithoutSetsIsRemovedWithItsRelation() throws {
        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let routine: Routine = makeRoutine()
        context.insert(routine)
        let stale: WorkoutSession = makeSession("PUSH")
        context.insert(stale)
        try WorkoutSessionRoutineLinkStore.record(sessionID: stale.id, routineID: routine.id, in: context)
        try context.save()

        let outcome: WorkoutSessionCleanup.Outcome = WorkoutSessionCleanup.closeStaleSessions(
            context: context,
            keeping: nil
        )

        XCTAssertEqual(outcome.removedSessionIDs, [stale.id])
        XCTAssertTrue(outcome.preservedSessionIDs.isEmpty)
        XCTAssertFalse(outcome.readFailed)
        XCTAssertTrue(outcome.didSave)
        XCTAssertFalse(outcome.hasIssues)
        XCTAssertEqual(try sessionCount(in: container), 0)
        XCTAssertEqual(try linkCount(in: container), 0)
    }

    func testC2AStaleSessionIsPreservedWhenItsRelationCleanupFails() throws {
        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let routine: Routine = makeRoutine()
        context.insert(routine)
        let stale: WorkoutSession = makeSession("PUSH")
        context.insert(stale)
        try WorkoutSessionRoutineLinkStore.record(sessionID: stale.id, routineID: routine.id, in: context)
        try context.save()

        let outcome: WorkoutSessionCleanup.Outcome = WorkoutSessionCleanup.closeStaleSessions(
            context: context,
            keeping: nil,
            deleteLinks: { (_: UUID, _: ModelContext) throws -> Void in throw SimulatedReadError() }
        )

        XCTAssertEqual(outcome.preservedSessionIDs, [stale.id])
        XCTAssertTrue(outcome.removedSessionIDs.isEmpty)
        XCTAssertTrue(outcome.hasIssues)
        // Estado persistido: la sesión sigue abierta y su relación intacta.
        XCTAssertEqual(try sessionCount(in: container), 1)
        XCTAssertEqual(try linkCount(for: stale.id, in: container), 1)
        XCTAssertNil(try makeContext(container).fetch(FetchDescriptor<WorkoutSession>()).first?.endDate)
    }

    func testC3AReadFailureDuringCleanupDeletesNothing() throws {
        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let routine: Routine = makeRoutine()
        context.insert(routine)
        let stale: WorkoutSession = makeSession("PUSH")
        let closed: WorkoutSession = makeSession("PULL", endDate: baseDate.addingTimeInterval(600))
        context.insert(stale)
        context.insert(closed)
        try WorkoutSessionRoutineLinkStore.record(sessionID: stale.id, routineID: routine.id, in: context)
        try context.save()

        let outcome: WorkoutSessionCleanup.Outcome = WorkoutSessionCleanup.closeStaleSessions(
            context: context,
            keeping: nil,
            readUnfinishedSessions: { (_: ModelContext) throws -> [WorkoutSession] in throw SimulatedReadError() }
        )

        XCTAssertTrue(outcome.readFailed)
        XCTAssertTrue(outcome.removedSessionIDs.isEmpty)
        XCTAssertTrue(outcome.closedSessionIDs.isEmpty)
        XCTAssertFalse(outcome.didSave)
        XCTAssertEqual(try sessionCount(in: container), 2)
        XCTAssertEqual(try linkCount(in: container), 1)
        XCTAssertFalse(context.hasChanges)
    }

    func testC4AStaleSessionWithSetsIsClosedAndKeepsItsRelation() throws {
        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let routine: Routine = makeRoutine()
        context.insert(routine)
        let stale: WorkoutSession = makeSession("PUSH")
        context.insert(stale)
        addLog(to: stale, context: context)
        try WorkoutSessionRoutineLinkStore.record(sessionID: stale.id, routineID: routine.id, in: context)
        try context.save()

        let outcome: WorkoutSessionCleanup.Outcome = WorkoutSessionCleanup.closeStaleSessions(
            context: context,
            keeping: nil
        )

        XCTAssertEqual(outcome.closedSessionIDs, [stale.id])
        XCTAssertTrue(outcome.removedSessionIDs.isEmpty)
        let stored: [WorkoutSession] = try makeContext(container).fetch(FetchDescriptor<WorkoutSession>())
        XCTAssertEqual(stored.count, 1)
        XCTAssertNotNil(stored.first?.endDate)
        XCTAssertEqual(try linkCount(for: stale.id, in: container), 1)
    }

    func testC5TheActiveWorkoutIsNeverTouchedByTheCleanup() throws {
        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let routine: Routine = makeRoutine()
        context.insert(routine)
        let active: WorkoutSession = makeSession("PUSH")
        context.insert(active)
        try WorkoutSessionRoutineLinkStore.record(sessionID: active.id, routineID: routine.id, in: context)
        try context.save()

        let outcome: WorkoutSessionCleanup.Outcome = WorkoutSessionCleanup.closeStaleSessions(
            context: context,
            keeping: active.id
        )

        XCTAssertTrue(outcome.removedSessionIDs.isEmpty)
        XCTAssertTrue(outcome.closedSessionIDs.isEmpty)
        XCTAssertFalse(outcome.hasIssues)
        XCTAssertEqual(try sessionCount(in: container), 1)
        XCTAssertEqual(try linkCount(for: active.id, in: container), 1)
    }

    // MARK: - D. Restauración de copias de seguridad

    func testD1AFailedRelationCleanupDuringRestoreRollsBackEverything() throws {
        let sourceContainer: ModelContainer = try makeContainer()
        let source: ModelContext = makeContext(sourceContainer)
        let sourceRoutine: Routine = makeRoutine("FULL BODY")
        source.insert(sourceRoutine)
        let sourceSession: WorkoutSession = makeSession("FULL BODY")
        source.insert(sourceSession)
        try WorkoutSessionRoutineLinkStore.record(
            sessionID: sourceSession.id,
            routineID: sourceRoutine.id,
            in: source
        )
        try source.save()

        let exported: BackupExportResult = try BackupManager.createBackup(context: source)
        let directory: URL = FileManager.default.temporaryDirectory
            .appendingPathComponent("RoutineLinkCleanup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url: URL = directory.appendingPathComponent("copia.json")
        try exported.document.data.write(to: url)

        let targetContainer: ModelContainer = try makeContainer()
        let target: ModelContext = makeContext(targetContainer)
        let previousRoutine: Routine = makeRoutine("ANTERIOR")
        target.insert(previousRoutine)
        let previousSession: WorkoutSession = makeSession("ANTERIOR", endDate: baseDate.addingTimeInterval(3_600))
        target.insert(previousSession)
        try WorkoutSessionRoutineLinkStore.record(
            sessionID: previousSession.id,
            routineID: previousRoutine.id,
            in: target
        )
        try target.save()

        let plan: BackupImportPlan = try BackupManager.prepareImport(from: url, context: target)
        XCTAssertTrue(plan.report.canImport)

        XCTAssertThrowsError(
            try BackupManager.restoreBackup(
                using: plan,
                context: target,
                safetyCopyDirectory: directory.appendingPathComponent("seguridad", isDirectory: true),
                deleteLinks: { (_: ModelContext) throws -> Void in throw SimulatedReadError() }
            )
        )

        // Estado anterior intacto: sesiones, relaciones y rutinas.
        XCTAssertEqual(try sessionCount(in: targetContainer), 1)
        XCTAssertEqual(try target.fetchCount(FetchDescriptor<Routine>()), 1)
        XCTAssertEqual(try linkCount(in: targetContainer), 1)
        XCTAssertEqual(try linkCount(for: previousSession.id, in: targetContainer), 1)
        let stored: [WorkoutSession] = try makeContext(targetContainer).fetch(FetchDescriptor<WorkoutSession>())
        XCTAssertEqual(stored.first?.routineName, "ANTERIOR")
    }

    func testD2ASuccessfulRestoreKeepsTheRelationOfEachRestoredSession() throws {
        let sourceContainer: ModelContainer = try makeContainer()
        let source: ModelContext = makeContext(sourceContainer)
        let routine: Routine = makeRoutine("PUSH")
        source.insert(routine)
        let session: WorkoutSession = makeSession("PUSH", endDate: baseDate.addingTimeInterval(3_600))
        source.insert(session)
        try WorkoutSessionRoutineLinkStore.record(sessionID: session.id, routineID: routine.id, in: source)
        try source.save()

        let exported: BackupExportResult = try BackupManager.createBackup(context: source)
        let directory: URL = FileManager.default.temporaryDirectory
            .appendingPathComponent("RoutineLinkCleanup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url: URL = directory.appendingPathComponent("copia.json")
        try exported.document.data.write(to: url)

        let targetContainer: ModelContainer = try makeContainer()
        let target: ModelContext = makeContext(targetContainer)

        _ = try BackupManager.restoreBackup(
            from: url,
            context: target,
            safetyCopyDirectory: directory.appendingPathComponent("seguridad", isDirectory: true)
        )

        XCTAssertEqual(try sessionCount(in: targetContainer), 1)
        XCTAssertEqual(try linkCount(in: targetContainer), 1)
        let restored: [WorkoutSession] = try makeContext(targetContainer).fetch(FetchDescriptor<WorkoutSession>())
        XCTAssertEqual(try linkCount(for: try XCTUnwrap(restored.first).id, in: targetContainer), 1)
    }

    // MARK: - E. Atomicidad del guardado de la limpieza (01.2.1)

    /// Fallo de guardado con el mismo contrato que
    /// `PersistenceService.saveOrRollback`: deshace lo pendiente y devuelve
    /// `false`. No es un modo de prueba de la app: la operación de guardado se
    /// inyecta, y el rollback lo repite `closeStaleSessions` por su cuenta.
    private func failingSave(_ context: ModelContext) -> Bool {
        context.rollback()
        return false
    }

    func testE1AFailedSaveKeepsAStaleSessionWithoutSetsAndItsRelation() throws {
        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let routine: Routine = makeRoutine()
        context.insert(routine)
        let stale: WorkoutSession = makeSession("PUSH")
        context.insert(stale)
        try WorkoutSessionRoutineLinkStore.record(sessionID: stale.id, routineID: routine.id, in: context)
        try context.save()

        let outcome: WorkoutSessionCleanup.Outcome = WorkoutSessionCleanup.closeStaleSessions(
            context: context,
            keeping: nil,
            saveCleanup: failingSave
        )

        // El resultado no anuncia nada como eliminado: informa del fallo y de
        // que lo preparado se ha deshecho.
        XCTAssertTrue(outcome.saveFailed)
        XCTAssertFalse(outcome.didSave)
        XCTAssertTrue(outcome.hasIssues)
        XCTAssertTrue(outcome.removedSessionIDs.isEmpty)
        XCTAssertEqual(outcome.revertedSessionIDs, [stale.id])

        // Estado persistido: la sesión, su relación y su sesión abierta siguen.
        XCTAssertEqual(try sessionCount(in: container), 1)
        XCTAssertEqual(try linkCount(for: stale.id, in: container), 1)
        let stored: [WorkoutSession] = try makeContext(container).fetch(FetchDescriptor<WorkoutSession>())
        XCTAssertNil(stored.first?.endDate)

        // Y el contexto no arrastra la eliminación que no se ha guardado.
        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<WorkoutSession>()), 1)
    }

    func testE2AFailedSaveLeavesASessionWithSetsOpenAndUntouched() throws {
        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let routine: Routine = makeRoutine()
        context.insert(routine)
        let stale: WorkoutSession = makeSession("PUSH")
        context.insert(stale)
        let log: WorkoutSetLog = addLog(to: stale, context: context, weight: 90.0, reps: 6)
        try WorkoutSessionRoutineLinkStore.record(sessionID: stale.id, routineID: routine.id, in: context)
        try context.save()

        let outcome: WorkoutSessionCleanup.Outcome = WorkoutSessionCleanup.closeStaleSessions(
            context: context,
            keeping: nil,
            saveCleanup: failingSave
        )

        XCTAssertTrue(outcome.saveFailed)
        XCTAssertTrue(outcome.closedSessionIDs.isEmpty)
        XCTAssertEqual(outcome.revertedSessionIDs, [stale.id])
        XCTAssertFalse(outcome.didSave)

        // Sigue abierta, con sus series y su relación, y sin `endDate` inventado.
        let stored: [WorkoutSession] = try makeContext(container).fetch(FetchDescriptor<WorkoutSession>())
        XCTAssertEqual(stored.count, 1)
        XCTAssertNil(stored.first?.endDate)
        XCTAssertEqual(try logCount(in: container), 1)
        XCTAssertEqual(try linkCount(for: stale.id, in: container), 1)
        // Las series siguen intactas y no se ha recalculado ningún registro.
        XCTAssertEqual(log.weight, 90.0)
        XCTAssertEqual(log.reps, 6)
        XCTAssertNil(stored.first?.exerciseRecordsData)
        XCTAssertFalse(context.hasChanges)
    }

    func testE3AMixedCleanupLeavesNoPartialStateAfterAFailedSave() throws {
        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let routine: Routine = makeRoutine()
        context.insert(routine)

        let withoutSets: WorkoutSession = makeSession("PUSH")
        let withSets: WorkoutSession = makeSession("PULL")
        let unreadable: WorkoutSession = makeSession("LEGS")
        context.insert(withoutSets)
        context.insert(withSets)
        context.insert(unreadable)
        addLog(to: withSets, context: context)
        for session in [withoutSets, withSets, unreadable] {
            try WorkoutSessionRoutineLinkStore.record(sessionID: session.id, routineID: routine.id, in: context)
        }
        try context.save()

        let unreadableID: UUID = unreadable.id
        let outcome: WorkoutSessionCleanup.Outcome = WorkoutSessionCleanup.closeStaleSessions(
            context: context,
            keeping: nil,
            deleteLinks: { (sessionID: UUID, context: ModelContext) throws -> Void in
                guard sessionID == unreadableID else {
                    try WorkoutSessionRoutineLinkStore.deleteLinks(forSessionID: sessionID, in: context)
                    return
                }
                throw SimulatedReadError()
            },
            saveCleanup: failingSave
        )

        // Una preservada por error de limpieza + dos preparadas y deshechas.
        XCTAssertEqual(outcome.preservedSessionIDs, [unreadableID])
        XCTAssertEqual(Set(outcome.revertedSessionIDs), Set([withoutSets.id, withSets.id]))
        XCTAssertTrue(outcome.removedSessionIDs.isEmpty)
        XCTAssertTrue(outcome.closedSessionIDs.isEmpty)
        XCTAssertTrue(outcome.saveFailed)
        XCTAssertTrue(outcome.hasIssues)

        // Estado final idéntico al anterior: nadie borrado, nada cerrado, sin
        // series perdidas y sin relaciones huérfanas.
        XCTAssertEqual(try sessionCount(in: container), 3)
        XCTAssertEqual(try logCount(in: container), 1)
        XCTAssertEqual(try linkCount(in: container), 3)
        for session in [withoutSets, withSets, unreadable] {
            XCTAssertEqual(try linkCount(for: session.id, in: container), 1)
        }
        let stored: [WorkoutSession] = try makeContext(container).fetch(FetchDescriptor<WorkoutSession>())
        XCTAssertTrue(stored.allSatisfy { (session: WorkoutSession) -> Bool in
            return session.endDate == nil
        })
        XCTAssertFalse(context.hasChanges)
        let links: [WorkoutSessionRoutineLink] = try WorkoutSessionRoutineLinkStore.links(in: makeContext(container))
        let sessionIDs: Set<UUID> = Set(stored.map { (session: WorkoutSession) -> UUID in return session.id })
        XCTAssertTrue(links.allSatisfy { (link: WorkoutSessionRoutineLink) -> Bool in
            return sessionIDs.contains(link.sessionID)
        })
    }

    func testE4PendingLaunchChangesArePersistedBeforeTheCleanupAndSurviveItsFailure() throws {
        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let routine: Routine = makeRoutine()
        context.insert(routine)
        let stale: WorkoutSession = makeSession("PUSH")
        context.insert(stale)
        try WorkoutSessionRoutineLinkStore.record(sessionID: stale.id, routineID: routine.id, in: context)
        try context.save()

        // Cambio legítimo pendiente de otra tarea del arranque: se inserta en el
        // mismo contexto y no se guarda.
        context.insert(makeRoutine("PENDIENTE"))
        XCTAssertTrue(context.hasChanges)
        XCTAssertEqual(try makeContext(container).fetchCount(FetchDescriptor<Routine>()), 1)

        let outcome: WorkoutSessionCleanup.Outcome = WorkoutSessionCleanup.closeStaleSessions(
            context: context,
            keeping: nil,
            saveCleanup: failingSave
        )

        // El trabajo previo se ha persistido y no lo ha deshecho el rollback de
        // la limpieza; la limpieza sí se ha deshecho.
        XCTAssertTrue(outcome.saveFailed)
        XCTAssertFalse(outcome.pendingChangesUnpersisted)
        XCTAssertEqual(outcome.revertedSessionIDs, [stale.id])
        XCTAssertEqual(try makeContext(container).fetchCount(FetchDescriptor<Routine>()), 2)
        XCTAssertEqual(try sessionCount(in: container), 1)
        XCTAssertEqual(try linkCount(for: stale.id, in: container), 1)
        XCTAssertFalse(context.hasChanges)
    }

    func testE5TheCleanupDoesNotStartWhenPendingChangesCannotBePersisted() throws {
        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let routine: Routine = makeRoutine()
        context.insert(routine)
        let stale: WorkoutSession = makeSession("PUSH")
        context.insert(stale)
        try WorkoutSessionRoutineLinkStore.record(sessionID: stale.id, routineID: routine.id, in: context)
        try context.save()

        context.insert(makeRoutine("PENDIENTE"))
        XCTAssertTrue(context.hasChanges)

        var cleanupPersisted: Bool = false
        let outcome: WorkoutSessionCleanup.Outcome = WorkoutSessionCleanup.closeStaleSessions(
            context: context,
            keeping: nil,
            savePendingChanges: { (_: ModelContext) -> Bool in return false },
            saveCleanup: { (context: ModelContext) -> Bool in
                cleanupPersisted = true
                return failingSave(context)
            }
        )

        XCTAssertTrue(outcome.pendingChangesUnpersisted)
        XCTAssertFalse(outcome.saveFailed)
        XCTAssertFalse(outcome.didSave)
        XCTAssertTrue(outcome.hasIssues)
        // La limpieza ni siquiera se ha intentado.
        XCTAssertFalse(cleanupPersisted)
        XCTAssertTrue(outcome.removedSessionIDs.isEmpty)
        XCTAssertTrue(outcome.closedSessionIDs.isEmpty)
        XCTAssertTrue(outcome.revertedSessionIDs.isEmpty)
        // Y no se ha descartado el trabajo previo, que sigue pendiente.
        XCTAssertTrue(context.hasChanges)
        XCTAssertEqual(try makeContext(container).fetchCount(FetchDescriptor<Routine>()), 1)
        XCTAssertEqual(try sessionCount(in: container), 1)
        XCTAssertEqual(try linkCount(for: stale.id, in: container), 1)
    }

    func testE6TheWidgetNeverReadsACleanupThatWasNotPersisted() throws {
        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let routine: Routine = makeRoutine()
        context.insert(routine)
        let finished: WorkoutSession = makeSession("PULL", endDate: baseDate.addingTimeInterval(3_600))
        let stale: WorkoutSession = makeSession("PUSH")
        context.insert(finished)
        context.insert(stale)
        addLog(to: stale, context: context)
        try WorkoutSessionRoutineLinkStore.record(sessionID: stale.id, routineID: routine.id, in: context)
        try context.save()

        // `WidgetStreakStore.refresh(modelContext:)` calcula la racha con las
        // sesiones que devuelve este mismo contexto.
        let before: [WorkoutSession] = try context.fetch(FetchDescriptor<WorkoutSession>())
        let snapshotBefore: WorkoutStreakSnapshot = WidgetStreakStore.makeSnapshot(
            workoutDates: before.compactMap { (session: WorkoutSession) -> Date? in
                guard session.endDate != nil else { return nil }
                return session.startDate
            },
            weeklyGoal: 2
        )

        let outcome: WorkoutSessionCleanup.Outcome = WorkoutSessionCleanup.closeStaleSessions(
            context: context,
            keeping: nil,
            saveCleanup: failingSave
        )
        XCTAssertTrue(outcome.saveFailed)

        let after: [WorkoutSession] = try context.fetch(FetchDescriptor<WorkoutSession>())
        XCTAssertEqual(Set(after.map { (session: WorkoutSession) -> UUID in return session.id }), Set(before.map { (session: WorkoutSession) -> UUID in return session.id }))
        XCTAssertFalse(context.hasChanges)
        let snapshotAfter: WorkoutStreakSnapshot = WidgetStreakStore.makeSnapshot(
            workoutDates: after.compactMap { (session: WorkoutSession) -> Date? in
                guard session.endDate != nil else { return nil }
                return session.startDate
            },
            weeklyGoal: 2
        )
        // La racha que se publicaría es exactamente la anterior: ni una sesión
        // menos por una limpieza que solo existía en memoria.
        XCTAssertEqual(snapshotAfter, snapshotBefore)
        XCTAssertEqual(try sessionCount(in: container), 2)
    }

    func testE7AFailedCancelKeepsTheWorkoutRunning() throws {
        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let exercise: Exercise = Exercise(name: "Press banca", muscleGroup: .chest)
        context.insert(exercise)
        let appearance: RoutineExercise = RoutineExercise(exercise: exercise, sortOrder: 0)
        context.insert(appearance)
        let routine: Routine = Routine(name: "PUSH", isTemplate: true, exercises: [appearance])
        context.insert(routine)
        let session: WorkoutSession = makeSession("PUSH")
        context.insert(session)
        try WorkoutSessionRoutineLinkStore.record(sessionID: session.id, routineID: routine.id, in: context)
        try context.save()

        let viewModel: ActiveWorkoutViewModel = ActiveWorkoutViewModel(
            session: session,
            routine: routine,
            modelContext: context
        )
        // Entrenamiento en marcha con descanso activo: es el estado que la
        // pantalla está mostrando.
        viewModel.isResting = true
        viewModel.isRestTimerActive = true
        viewModel.isRestPaused = true

        let cancelled: Bool = viewModel.cancelWorkout(
            modelContext: context,
            persist: { (context: ModelContext, _: String) -> Bool in
                return failingSave(context)
            }
        )

        XCTAssertFalse(cancelled)
        XCTAssertNotNil(viewModel.saveErrorMessage)
        // Sigue activo y **con su estado de ejecución**: no se ha apagado el
        // descanso, el cronómetro ni el seguimiento de pulsaciones de un
        // entrenamiento que la pantalla sigue mostrando.
        XCTAssertTrue(viewModel.isResting)
        XCTAssertTrue(viewModel.isRestTimerActive)
        XCTAssertTrue(viewModel.isRestPaused)
        // Y persistido: la sesión sigue abierta y su relación intacta.
        XCTAssertEqual(try sessionCount(in: container), 1)
        XCTAssertEqual(try linkCount(for: session.id, in: container), 1)
        let stored: [WorkoutSession] = try makeContext(container).fetch(FetchDescriptor<WorkoutSession>())
        XCTAssertNil(stored.first?.endDate)
        XCTAssertFalse(context.hasChanges)
    }
}
