import XCTest
import Foundation
import SwiftData

@testable import AppGym

// MARK: - PROMPT 02.4.2 · COORDINACIÓN GLOBAL

/// Pruebas deterministas de la exclusión mutua entre operaciones fotográficas,
/// copias automáticas, exportaciones y restauración.
///
/// Validación estática: este archivo se revisó en Windows sin Xcode. No se ha
/// compilado ni ejecutado con XCTest.

private actor PhysicalProgressTestGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var isOpen: Bool = false

    func wait() async {
        if isOpen {
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            self.continuation = continuation
        }
    }

    func open() {
        isOpen = true
        continuation?.resume()
        continuation = nil
    }
}

private actor PhysicalProgressTestCounter {
    private var value: Int = 0

    func increment() {
        value += 1
    }

    func current() -> Int {
        return value
    }
}

/// Convierte las señales internas de encolado en expectativas ordenadas. Solo
/// vive en las pruebas y nunca participa en el comportamiento de producción.
private final class PhysicalProgressEnqueuedSignal: @unchecked Sendable {
    private let lock: NSLock = NSLock()
    private var count: Int = 0
    private let expectations: [XCTestExpectation]

    init(expectations: [XCTestExpectation]) {
        self.expectations = expectations
    }

    func signal() {
        lock.lock()
        let index: Int = count
        count += 1
        lock.unlock()

        if index < expectations.count {
            expectations[index].fulfill()
        }
    }

    var signaledCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

private actor PhysicalProgressTestRecorder {
    private var values: [String] = []

    func append(_ value: String) {
        values.append(value)
    }

    func snapshot() -> [String] {
        return values
    }
}

@MainActor
final class PhysicalProgressOperationCoordinatorTests: XCTestCase {

    private enum TestFailure: Error {
        case forced
    }

    private static let validPNGBase64: String = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGO4o6HxHwAFPAIsDsQvxQAAAABJRU5ErkJggg=="

    // MARK: - Andamiaje

    private func makeContainer() throws -> ModelContainer {
        let schema: Schema = Schema(versionedSchema: AppSchemaV9.self)
        let configuration: ModelConfiguration = ModelConfiguration(isStoredInMemoryOnly: true)
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    private func makeContext(_ container: ModelContainer) -> ModelContext {
        let context: ModelContext = ModelContext(container)
        context.autosaveEnabled = false
        return context
    }

    private func makeDirectory(_ name: String = "PhysicalProgressCoordinatorTests") throws -> URL {
        let directory: URL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func makeStorage(in directory: URL, name: String = "photos") throws -> PhysicalProgressPhotoStorageService {
        let root: URL = directory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return PhysicalProgressPhotoStorageService(rootDirectory: root)
    }

    private func makePhotoData() throws -> Data {
        return try XCTUnwrap(Data(base64Encoded: Self.validPNGBase64))
    }

    private func makeDay(day: Int = 15) throws -> PhysicalProgressDay {
        return try XCTUnwrap(PhysicalProgressDay(year: 2026, month: 3, day: day))
    }

    private func makeEntry(
        day: PhysicalProgressDay,
        in context: ModelContext
    ) throws -> PhysicalProgressEntry {
        return try PhysicalProgressService.createEntry(
            for: day,
            notes: "Registro de coordinación",
            now: Date(timeIntervalSince1970: 1_780_000_000),
            in: context
        )
    }

    private func addPhoto(
        data: Data,
        category: PhysicalProgressPhotoCategory = .frontal,
        to entry: PhysicalProgressEntry,
        storage: PhysicalProgressPhotoStorageService
    ) throws -> PhysicalProgressPhoto {
        guard let context: ModelContext = entry.modelContext else {
            throw TestFailure.forced
        }
        return try PhysicalProgressService.addPhoto(
            data: data,
            fileExtension: "png",
            category: category,
            to: entry,
            storage: storage,
            addedAt: Date(timeIntervalSince1970: 1_780_000_010),
            in: context
        )
    }

    private func writeBackup(_ data: Data, in directory: URL) throws -> URL {
        let url: URL = directory.appendingPathComponent("backup-\(UUID().uuidString).json")
        try data.write(to: url, options: .atomic)
        return url
    }

    private func assertOperationInProgress<T>(
        _ expression: @autoclosure () throws -> T,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try expression(), file: file, line: line) { (error: Error) in
            XCTAssertEqual(
                error as? PhysicalProgressOperationError,
                PhysicalProgressOperationError.operationInProgress,
                file: file,
                line: line
            )
        }
    }

    // MARK: - Coordinador

    func testGlobalCoordinatorAllowsOnlyOneOwnerAndRecoversAfterRelease() throws {
        let coordinator: PhysicalProgressOperationCoordinator = .shared
        let first: PhysicalProgressOperationCoordinator.Lease = try XCTUnwrap(coordinator.tryAcquire())
        XCTAssertNil(coordinator.tryAcquire())
        coordinator.release(first)

        let second: PhysicalProgressOperationCoordinator.Lease = try XCTUnwrap(coordinator.tryAcquire())
        coordinator.release(second)
    }

    func testAsyncAccessWaitsWithoutOverlappingAndReleasesWhenTheFirstOperationEnds() async throws {
        let coordinator: PhysicalProgressOperationCoordinator = .shared
        let gate: PhysicalProgressTestGate = PhysicalProgressTestGate()
        let counter: PhysicalProgressTestCounter = PhysicalProgressTestCounter()
        let firstEnqueued: XCTestExpectation = expectation(description: "primera solicitud encolada")
        let secondEnqueued: XCTestExpectation = expectation(description: "segunda solicitud encolada")
        let firstEntered: XCTestExpectation = expectation(description: "primera operación dentro")
        let signal: PhysicalProgressEnqueuedSignal = PhysicalProgressEnqueuedSignal(
            expectations: [firstEnqueued, secondEnqueued]
        )
        coordinator.testingWaiterEnqueuedObserver = { signal.signal() }
        defer {
            coordinator.testingWaiterEnqueuedObserver = nil
            coordinator.testingWaiterGrantedObserver = nil
        }

        let owner: PhysicalProgressOperationCoordinator.Lease = try XCTUnwrap(
            coordinator.tryAcquire()
        )

        let first: Task<Void, Error> = Task { @MainActor in
            try await coordinator.withExclusiveAccess {
                firstEntered.fulfill()
                await gate.wait()
            }
        }
        await fulfillment(of: [firstEnqueued], timeout: 5)

        let second: Task<Void, Error> = Task { @MainActor in
            try await coordinator.withExclusiveAccess {
                await counter.increment()
            }
        }
        await fulfillment(of: [secondEnqueued], timeout: 5)

        // Ambas tareas han confirmado que están realmente esperando. La
        // primera todavía no tiene el lease porque lo conserva la prueba.
        XCTAssertEqual(coordinator.testingPendingWaiterCount, 2)
        let before: Int = await counter.current()
        XCTAssertEqual(before, 0)

        coordinator.release(owner)
        await fulfillment(of: [firstEntered], timeout: 5)

        // La primera ya está dentro y bloqueada; la segunda sigue esperando.
        XCTAssertEqual(coordinator.testingPendingWaiterCount, 1)
        let whileFirstHolds: Int = await counter.current()
        XCTAssertEqual(whileFirstHolds, 0)

        await gate.open()
        try await first.value
        try await second.value

        let after: Int = await counter.current()
        XCTAssertEqual(after, 1)
        XCTAssertEqual(coordinator.testingPendingWaiterCount, 0)
    }

    func testCancellationDoesNotLeaveTheCoordinatorBlocked() async throws {
        let coordinator: PhysicalProgressOperationCoordinator = .shared
        let enqueued: XCTestExpectation = expectation(description: "solicitud encolada")
        let signal: PhysicalProgressEnqueuedSignal = PhysicalProgressEnqueuedSignal(expectations: [enqueued])
        coordinator.testingWaiterEnqueuedObserver = { signal.signal() }
        defer { coordinator.testingWaiterEnqueuedObserver = nil }

        let lease: PhysicalProgressOperationCoordinator.Lease = try XCTUnwrap(coordinator.tryAcquire())

        let waiting: Task<PhysicalProgressOperationCoordinator.Lease, Error> = Task {
            return try await coordinator.acquire()
        }
        await fulfillment(of: [enqueued], timeout: 5)
        XCTAssertEqual(coordinator.testingPendingWaiterCount, 1)

        waiting.cancel()

        do {
            _ = try await waiting.value
            XCTFail("La espera cancelada no debe adquirir el coordinador.")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }

        XCTAssertEqual(coordinator.testingPendingWaiterCount, 0)
        coordinator.release(lease)
        let next: PhysicalProgressOperationCoordinator.Lease = try XCTUnwrap(coordinator.tryAcquire())
        coordinator.release(next)
    }

    func testFIFOOrderAndSingleLeaseForMultipleWaiters() async throws {
        let coordinator: PhysicalProgressOperationCoordinator = .shared
        let firstEnqueued: XCTestExpectation = expectation(description: "primera encolada")
        let secondEnqueued: XCTestExpectation = expectation(description: "segunda encolada")
        let thirdEnqueued: XCTestExpectation = expectation(description: "tercera encolada")
        let signal: PhysicalProgressEnqueuedSignal = PhysicalProgressEnqueuedSignal(
            expectations: [firstEnqueued, secondEnqueued, thirdEnqueued]
        )
        coordinator.testingWaiterEnqueuedObserver = { signal.signal() }
        defer { coordinator.testingWaiterEnqueuedObserver = nil }

        let owner: PhysicalProgressOperationCoordinator.Lease = try XCTUnwrap(
            coordinator.tryAcquire()
        )
        let recorder: PhysicalProgressTestRecorder = PhysicalProgressTestRecorder()

        let first: Task<Void, Error> = Task {
            let lease: PhysicalProgressOperationCoordinator.Lease = try await coordinator.acquire()
            await recorder.append("primera")
            coordinator.release(lease)
        }
        await fulfillment(of: [firstEnqueued], timeout: 5)
        let second: Task<Void, Error> = Task {
            let lease: PhysicalProgressOperationCoordinator.Lease = try await coordinator.acquire()
            await recorder.append("segunda")
            coordinator.release(lease)
        }
        await fulfillment(of: [secondEnqueued], timeout: 5)
        let third: Task<Void, Error> = Task {
            let lease: PhysicalProgressOperationCoordinator.Lease = try await coordinator.acquire()
            await recorder.append("tercera")
            coordinator.release(lease)
        }
        await fulfillment(of: [thirdEnqueued], timeout: 5)

        XCTAssertEqual(coordinator.testingPendingWaiterCount, 3)
        coordinator.release(owner)
        try await first.value
        try await second.value
        try await third.value

        let order: [String] = await recorder.snapshot()
        XCTAssertEqual(order, ["primera", "segunda", "tercera"])
        XCTAssertEqual(coordinator.testingPendingWaiterCount, 0)
    }

    func testCancellingFirstPendingAllowsSecondToReceiveLease() async throws {
        let coordinator: PhysicalProgressOperationCoordinator = .shared
        let firstEnqueued: XCTestExpectation = expectation(description: "primera encolada")
        let secondEnqueued: XCTestExpectation = expectation(description: "segunda encolada")
        let signal: PhysicalProgressEnqueuedSignal = PhysicalProgressEnqueuedSignal(
            expectations: [firstEnqueued, secondEnqueued]
        )
        coordinator.testingWaiterEnqueuedObserver = { signal.signal() }
        defer { coordinator.testingWaiterEnqueuedObserver = nil }

        let owner: PhysicalProgressOperationCoordinator.Lease = try XCTUnwrap(
            coordinator.tryAcquire()
        )
        let first: Task<PhysicalProgressOperationCoordinator.Lease, Error> = Task {
            return try await coordinator.acquire()
        }
        await fulfillment(of: [firstEnqueued], timeout: 5)
        let second: Task<PhysicalProgressOperationCoordinator.Lease, Error> = Task {
            return try await coordinator.acquire()
        }
        await fulfillment(of: [secondEnqueued], timeout: 5)

        first.cancel()
        do {
            _ = try await first.value
            XCTFail("La primera solicitud cancelada no debe recibir el lease.")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(coordinator.testingPendingWaiterCount, 1)

        coordinator.release(owner)
        let secondLease: PhysicalProgressOperationCoordinator.Lease = try await second.value
        coordinator.release(secondLease)
        XCTAssertEqual(coordinator.testingPendingWaiterCount, 0)
    }

    func testCancellationDuringLeaseHandoffDoesNotLoseOrDuplicateAccess() async throws {
        let coordinator: PhysicalProgressOperationCoordinator = .shared
        let enqueued: XCTestExpectation = expectation(description: "solicitud encolada")
        let signal: PhysicalProgressEnqueuedSignal = PhysicalProgressEnqueuedSignal(expectations: [enqueued])
        coordinator.testingWaiterEnqueuedObserver = { signal.signal() }
        defer {
            coordinator.testingWaiterEnqueuedObserver = nil
            coordinator.testingWaiterGrantedObserver = nil
        }

        let owner: PhysicalProgressOperationCoordinator.Lease = try XCTUnwrap(
            coordinator.tryAcquire()
        )
        let waiting: Task<PhysicalProgressOperationCoordinator.Lease, Error> = Task {
            return try await coordinator.acquire()
        }
        await fulfillment(of: [enqueued], timeout: 5)

        // El observador se ejecuta después de que la concesión esté decidida y
        // antes de reanudar la continuación: la cancelación llega justo en la
        // carrera de entrega.
        coordinator.testingWaiterGrantedObserver = {
            waiting.cancel()
        }
        coordinator.release(owner)

        do {
            _ = try await waiting.value
            XCTFail("La tarea cancelada durante la entrega no debe conservar el lease.")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }

        XCTAssertEqual(coordinator.testingPendingWaiterCount, 0)
        let next: PhysicalProgressOperationCoordinator.Lease = try XCTUnwrap(coordinator.tryAcquire())
        coordinator.release(next)
    }

    func testCancellationAfterLeaseAcquisitionReleasesItWhenProtectedOperationEnds() async throws {
        let coordinator: PhysicalProgressOperationCoordinator = .shared
        let gate: PhysicalProgressTestGate = PhysicalProgressTestGate()
        let entered: XCTestExpectation = expectation(description: "operación dentro")
        let task: Task<Void, Error> = Task { @MainActor in
            try await coordinator.withExclusiveAccess {
                entered.fulfill()
                await gate.wait()
            }
        }
        await fulfillment(of: [entered], timeout: 5)

        task.cancel()
        await gate.open()
        try await task.value

        let next: PhysicalProgressOperationCoordinator.Lease = try XCTUnwrap(coordinator.tryAcquire())
        coordinator.release(next)
    }

    func testDuplicateAndForeignReleaseDoNotReleaseAnotherOwner() throws {
        let coordinator: PhysicalProgressOperationCoordinator = .shared
        let first: PhysicalProgressOperationCoordinator.Lease = try XCTUnwrap(coordinator.tryAcquire())
        coordinator.release(first)
        coordinator.release(first)

        let second: PhysicalProgressOperationCoordinator.Lease = try XCTUnwrap(coordinator.tryAcquire())
        coordinator.release(first)
        XCTAssertNil(coordinator.tryAcquire())
        coordinator.release(second)
    }

    func testSynchronousAcquireFailsImmediatelyWhileWaiterIsQueued() async throws {
        let coordinator: PhysicalProgressOperationCoordinator = .shared
        let enqueued: XCTestExpectation = expectation(description: "solicitud encolada")
        let signal: PhysicalProgressEnqueuedSignal = PhysicalProgressEnqueuedSignal(expectations: [enqueued])
        coordinator.testingWaiterEnqueuedObserver = { signal.signal() }
        defer { coordinator.testingWaiterEnqueuedObserver = nil }

        let owner: PhysicalProgressOperationCoordinator.Lease = try XCTUnwrap(
            coordinator.tryAcquire()
        )
        let waiting: Task<PhysicalProgressOperationCoordinator.Lease, Error> = Task {
            return try await coordinator.acquire()
        }
        await fulfillment(of: [enqueued], timeout: 5)

        XCTAssertNil(coordinator.tryAcquire())
        waiting.cancel()
        do {
            _ = try await waiting.value
            XCTFail("La espera cancelada no debe recibir el lease.")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        coordinator.release(owner)
    }

    // MARK: - Operaciones fotográficas bloqueadas

    func testAddPhotoCannotStartWhileExclusiveAccessIsHeld() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let storage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory)
        let entry: PhysicalProgressEntry = try makeEntry(day: try makeDay(), in: context)
        let lease: PhysicalProgressOperationCoordinator.Lease = try XCTUnwrap(
            PhysicalProgressOperationCoordinator.shared.tryAcquire()
        )

        assertOperationInProgress(
            try addPhoto(data: try makePhotoData(), to: entry, storage: storage)
        )
        XCTAssertTrue(try context.fetch(FetchDescriptor<PhysicalProgressPhoto>()).isEmpty)
        XCTAssertTrue(try storage.storedFileNames().isEmpty)

        PhysicalProgressOperationCoordinator.shared.release(lease)
        let photo: PhysicalProgressPhoto = try addPhoto(
            data: try makePhotoData(),
            to: entry,
            storage: storage
        )
        XCTAssertEqual(entry.photos.count, 1)
        XCTAssertTrue(storage.fileExists(fileName: photo.fileName))
    }

    func testReplacePhotoCannotStartWhileExclusiveAccessIsHeld() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let storage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory)
        let entry: PhysicalProgressEntry = try makeEntry(day: try makeDay(), in: context)
        let photo: PhysicalProgressPhoto = try addPhoto(
            data: try makePhotoData(),
            to: entry,
            storage: storage
        )
        let oldName: String = photo.fileName
        let oldData: Data = try storage.loadData(fileName: oldName)
        let lease: PhysicalProgressOperationCoordinator.Lease = try XCTUnwrap(
            PhysicalProgressOperationCoordinator.shared.tryAcquire()
        )

        assertOperationInProgress(
            try PhysicalProgressService.replacePhoto(
                photo,
                data: try makePhotoData(),
                fileExtension: "png",
                storage: storage,
                in: context
            )
        )
        XCTAssertEqual(photo.fileName, oldName)
        XCTAssertEqual(try storage.loadData(fileName: oldName), oldData)

        PhysicalProgressOperationCoordinator.shared.release(lease)
        let replacement: PhysicalProgressPhotoReplacement = try PhysicalProgressService.replacePhoto(
            photo,
            data: try makePhotoData(),
            fileExtension: "png",
            storage: storage,
            in: context
        )
        XCTAssertEqual(replacement.photoID, photo.id)
        XCTAssertNotEqual(replacement.newFileName, oldName)
        XCTAssertTrue(storage.fileExists(fileName: replacement.newFileName))
    }

    func testRemovePhotoCannotStartWhileExclusiveAccessIsHeld() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let storage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory)
        let entry: PhysicalProgressEntry = try makeEntry(day: try makeDay(), in: context)
        let photo: PhysicalProgressPhoto = try addPhoto(
            data: try makePhotoData(),
            to: entry,
            storage: storage
        )
        let fileName: String = photo.fileName
        let lease: PhysicalProgressOperationCoordinator.Lease = try XCTUnwrap(
            PhysicalProgressOperationCoordinator.shared.tryAcquire()
        )

        assertOperationInProgress(
            try PhysicalProgressService.removePhoto(photo, in: context, storage: storage)
        )
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 1)
        XCTAssertTrue(storage.fileExists(fileName: fileName))

        PhysicalProgressOperationCoordinator.shared.release(lease)
        let removal: PhysicalProgressPhotoRemoval = try PhysicalProgressService.removePhoto(
            photo,
            in: context,
            storage: storage
        )
        XCTAssertTrue(removal.fileIsGone)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 0)
    }

    func testRemovingTheLastContentPhotoCannotStartWhileExclusiveAccessIsHeld() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let storage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory)
        // Registro sin nota ni medidas: eliminar su única fotografía elimina
        // también el registro vacío, así que toda la baja comparte un lease.
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: try makeDay(day: 16),
            now: Date(timeIntervalSince1970: 1_780_000_000),
            in: context
        )
        let photo: PhysicalProgressPhoto = try addPhoto(
            data: try makePhotoData(),
            to: entry,
            storage: storage
        )
        let fileName: String = photo.fileName
        let lease: PhysicalProgressOperationCoordinator.Lease = try XCTUnwrap(
            PhysicalProgressOperationCoordinator.shared.tryAcquire()
        )

        assertOperationInProgress(
            try PhysicalProgressService.removePhoto(photo, in: context, storage: storage)
        )
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 1)
        XCTAssertTrue(storage.fileExists(fileName: fileName))

        PhysicalProgressOperationCoordinator.shared.release(lease)
        let removal: PhysicalProgressPhotoRemoval = try PhysicalProgressService.removePhoto(
            photo,
            in: context,
            storage: storage
        )
        XCTAssertEqual(removal.deletedEntryID, entry.id)
        XCTAssertTrue(removal.fileIsGone)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 0)
        XCTAssertFalse(storage.fileExists(fileName: fileName))
    }

    func testDeleteEntryCannotStartWhileExclusiveAccessIsHeld() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let storage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory)
        let entry: PhysicalProgressEntry = try makeEntry(day: try makeDay(), in: context)
        let photo: PhysicalProgressPhoto = try addPhoto(
            data: try makePhotoData(),
            to: entry,
            storage: storage
        )
        let fileName: String = photo.fileName
        let lease: PhysicalProgressOperationCoordinator.Lease = try XCTUnwrap(
            PhysicalProgressOperationCoordinator.shared.tryAcquire()
        )

        assertOperationInProgress(
            try PhysicalProgressService.deleteEntry(entry, storage: storage, in: context)
        )
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 1)
        XCTAssertTrue(storage.fileExists(fileName: fileName))

        PhysicalProgressOperationCoordinator.shared.release(lease)
        let deletion: PhysicalProgressEntryDeletion = try PhysicalProgressService.deleteEntry(
            entry,
            storage: storage,
            in: context
        )
        XCTAssertEqual(deletion.photoIDs, [photo.id])
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 0)
        XCTAssertFalse(storage.fileExists(fileName: fileName))
    }

    // MARK: - Copia automática, exportación y restauración

    func testAutomaticCopyCannotStartWhileExclusiveAccessIsHeld() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let storage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory)
        let entry: PhysicalProgressEntry = try makeEntry(day: try makeDay(), in: context)
        _ = try addPhoto(data: try makePhotoData(), to: entry, storage: storage)
        let safety: URL = directory.appendingPathComponent("safety", isDirectory: true)
        let lease: PhysicalProgressOperationCoordinator.Lease = try XCTUnwrap(
            PhysicalProgressOperationCoordinator.shared.tryAcquire()
        )

        assertOperationInProgress(
            try BackupManager.saveSafetyCopy(
                context: context,
                directory: safety,
                photoStorage: storage
            )
        )
        if FileManager.default.fileExists(atPath: safety.path) {
            let contents: [URL] = try FileManager.default.contentsOfDirectory(
                at: safety,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )
            XCTAssertTrue(contents.isEmpty)
        }

        PhysicalProgressOperationCoordinator.shared.release(lease)
        try BackupManager.saveSafetyCopy(context: context, directory: safety, photoStorage: storage)
        let urls: [URL] = try FileManager.default.contentsOfDirectory(
            at: safety,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ).filter { (url: URL) -> Bool in
            url.lastPathComponent.hasPrefix("AppGym_PreImport_") && url.pathExtension == "json"
        }
        XCTAssertEqual(urls.count, 1)
        let plan: BackupImportPlan = try BackupManager.prepareImport(
            from: try XCTUnwrap(urls.first),
            context: context
        )
        let physical: PhysicalProgressBackupDTO = try XCTUnwrap(plan.backup.physicalProgress)
        XCTAssertTrue(physical.includesPhotos)
        XCTAssertEqual(physical.entries.flatMap(\.photos).count, 1)
    }

    func testExportCannotStartWhileExclusiveAccessIsHeld() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let storage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory)
        let entry: PhysicalProgressEntry = try makeEntry(day: try makeDay(), in: context)
        _ = try addPhoto(data: try makePhotoData(), to: entry, storage: storage)
        let lease: PhysicalProgressOperationCoordinator.Lease = try XCTUnwrap(
            PhysicalProgressOperationCoordinator.shared.tryAcquire()
        )

        assertOperationInProgress(
            try BackupManager.createBackupIncludingPhysicalProgress(
                context: context,
                includePhotos: true,
                storage: storage
            )
        )

        PhysicalProgressOperationCoordinator.shared.release(lease)
        let export: BackupExportResult = try BackupManager.createBackupIncludingPhysicalProgress(
            context: context,
            includePhotos: true,
            storage: storage
        )
        XCTAssertEqual(export.includedPhotoCount, 1)
    }

    func testRestoreCannotStartWhilePhotoOperationOwnsAccess() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let sourceContainer: ModelContainer = try makeContainer()
        let source: ModelContext = makeContext(sourceContainer)
        let sourceStorage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory, name: "source")
        let sourceEntry: PhysicalProgressEntry = try makeEntry(day: try makeDay(), in: source)
        _ = try addPhoto(data: try makePhotoData(), to: sourceEntry, storage: sourceStorage)

        let export: BackupExportResult = try BackupManager.createBackup(context: source)
        let backupURL: URL = try writeBackup(export.document.data, in: directory)

        let targetContainer: ModelContainer = try makeContainer()
        let target: ModelContext = makeContext(targetContainer)
        let targetStorage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory, name: "target")
        let targetEntry: PhysicalProgressEntry = try makeEntry(day: try makeDay(day: 16), in: target)
        let safety: URL = directory.appendingPathComponent("safety-restore", isDirectory: true)
        let lease: PhysicalProgressOperationCoordinator.Lease = try XCTUnwrap(
            PhysicalProgressOperationCoordinator.shared.tryAcquire()
        )

        assertOperationInProgress(
            try BackupManager.restoreBackup(
                from: backupURL,
                context: target,
                safetyCopyDirectory: safety,
                photoStorage: targetStorage
            )
        )
        XCTAssertEqual(try target.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 1)
        XCTAssertEqual(try target.fetch(FetchDescriptor<PhysicalProgressEntry>()).first?.id, targetEntry.id)

        PhysicalProgressOperationCoordinator.shared.release(lease)
        let restored: BackupImportResult = try BackupManager.restoreBackup(
            from: backupURL,
            context: target,
            safetyCopyDirectory: safety,
            photoStorage: targetStorage
        )
        XCTAssertEqual(restored.importedPhotoCount, 0)
        XCTAssertEqual(try target.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 1)
    }

    func testTwoRestoreAttemptsCannotRunAtTheSameTime() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let sourceContainer: ModelContainer = try makeContainer()
        let source: ModelContext = makeContext(sourceContainer)
        let export: BackupExportResult = try BackupManager.createBackup(context: source)
        let backupURL: URL = try writeBackup(export.document.data, in: directory)

        let targetContainer: ModelContainer = try makeContainer()
        let target: ModelContext = makeContext(targetContainer)
        let safety: URL = directory.appendingPathComponent("safety-two", isDirectory: true)
        let lease: PhysicalProgressOperationCoordinator.Lease = try XCTUnwrap(
            PhysicalProgressOperationCoordinator.shared.tryAcquire()
        )

        assertOperationInProgress(
            try BackupManager.restoreBackup(
                from: backupURL,
                context: target,
                safetyCopyDirectory: safety
            )
        )
        assertOperationInProgress(
            try BackupManager.restoreBackup(
                from: backupURL,
                context: target,
                safetyCopyDirectory: safety
            )
        )

        PhysicalProgressOperationCoordinator.shared.release(lease)
        _ = try BackupManager.restoreBackup(
            from: backupURL,
            context: target,
            safetyCopyDirectory: safety
        )
    }

    // MARK: - Errores y liberación

    func testFailedPhotoOperationReleasesTheCoordinator() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let storage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory)
        let entry: PhysicalProgressEntry = try makeEntry(day: try makeDay(), in: context)

        XCTAssertThrowsError(
            try PhysicalProgressService.addPhoto(
                data: try makePhotoData(),
                fileExtension: "png",
                category: .free,
                to: entry,
                storage: storage,
                in: context,
                save: { (_: ModelContext, _: String) -> Bool in false }
            )
        )

        let lease: PhysicalProgressOperationCoordinator.Lease = try XCTUnwrap(
            PhysicalProgressOperationCoordinator.shared.tryAcquire()
        )
        PhysicalProgressOperationCoordinator.shared.release(lease)

        let photo: PhysicalProgressPhoto = try addPhoto(
            data: try makePhotoData(),
            to: entry,
            storage: storage
        )
        XCTAssertTrue(storage.fileExists(fileName: photo.fileName))
    }

    func testFailedSafetyCopyReleasesTheCoordinator() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let storage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory)
        let entry: PhysicalProgressEntry = try makeEntry(day: try makeDay(), in: context)
        _ = try addPhoto(data: try makePhotoData(), to: entry, storage: storage)

        let notADirectory: URL = directory.appendingPathComponent("not-a-directory")
        try Data("bloqueo".utf8).write(to: notADirectory, options: .atomic)

        XCTAssertThrowsError(
            try BackupManager.saveSafetyCopy(
                context: context,
                directory: notADirectory,
                photoStorage: storage
            )
        )

        let lease: PhysicalProgressOperationCoordinator.Lease = try XCTUnwrap(
            PhysicalProgressOperationCoordinator.shared.tryAcquire()
        )
        PhysicalProgressOperationCoordinator.shared.release(lease)
    }

    func testFailedRestoreReleasesTheCoordinator() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let sourceContainer: ModelContainer = try makeContainer()
        let source: ModelContext = makeContext(sourceContainer)
        let export: BackupExportResult = try BackupManager.createBackup(context: source)
        let backupURL: URL = try writeBackup(export.document.data, in: directory)

        let targetContainer: ModelContainer = try makeContainer()
        let target: ModelContext = makeContext(targetContainer)
        let notADirectory: URL = directory.appendingPathComponent("not-a-safety-directory")
        try Data("bloqueo".utf8).write(to: notADirectory, options: .atomic)

        XCTAssertThrowsError(
            try BackupManager.restoreBackup(
                from: backupURL,
                context: target,
                safetyCopyDirectory: notADirectory
            )
        )

        let lease: PhysicalProgressOperationCoordinator.Lease = try XCTUnwrap(
            PhysicalProgressOperationCoordinator.shared.tryAcquire()
        )
        PhysicalProgressOperationCoordinator.shared.release(lease)
    }

    // MARK: - ViewModels y consistencia

    func testTwoEditorViewModelsShareTheSameCoordinator() async throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let storage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory)
        let entry: PhysicalProgressEntry = try makeEntry(day: try makeDay(), in: context)
        let first: PhysicalProgressEntryEditorViewModel = PhysicalProgressEntryEditorViewModel(mode: .edit(entry))
        let second: PhysicalProgressEntryEditorViewModel = PhysicalProgressEntryEditorViewModel(mode: .edit(entry))
        let firstEnqueued: XCTestExpectation = expectation(description: "primer ViewModel encolado")
        let secondEnqueued: XCTestExpectation = expectation(description: "segundo ViewModel encolado")
        let signal: PhysicalProgressEnqueuedSignal = PhysicalProgressEnqueuedSignal(
            expectations: [firstEnqueued, secondEnqueued]
        )
        PhysicalProgressOperationCoordinator.shared.testingWaiterEnqueuedObserver = { signal.signal() }
        defer { PhysicalProgressOperationCoordinator.shared.testingWaiterEnqueuedObserver = nil }

        let lease: PhysicalProgressOperationCoordinator.Lease = try XCTUnwrap(
            PhysicalProgressOperationCoordinator.shared.tryAcquire()
        )

        let firstTask: Task<PhysicalProgressPhoto, Error> = Task { @MainActor in
            return try await first.addPhoto(
                data: try makePhotoData(),
                fileExtension: "png",
                category: .frontal,
                storage: storage,
                context: context
            )
        }
        await fulfillment(of: [firstEnqueued], timeout: 5)
        let secondTask: Task<PhysicalProgressPhoto, Error> = Task { @MainActor in
            return try await second.addPhoto(
                data: try makePhotoData(),
                fileExtension: "png",
                category: .lateral,
                storage: storage,
                context: context
            )
        }
        await fulfillment(of: [secondEnqueued], timeout: 5)

        XCTAssertEqual(PhysicalProgressOperationCoordinator.shared.testingPendingWaiterCount, 2)
        XCTAssertEqual(entry.photos.count, 0)
        XCTAssertTrue(try storage.storedFileNames().isEmpty)

        PhysicalProgressOperationCoordinator.shared.release(lease)
        _ = try await firstTask.value
        _ = try await secondTask.value
        XCTAssertEqual(entry.photos.count, 2)
    }

    func testSafetyCopyWithPhotosRemainsCompleteAndRecoverableAfterWaiting() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let sourceContainer: ModelContainer = try makeContainer()
        let source: ModelContext = makeContext(sourceContainer)
        let sourceStorage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory, name: "source")
        let entry: PhysicalProgressEntry = try makeEntry(day: try makeDay(), in: source)
        let firstPhoto: PhysicalProgressPhoto = try addPhoto(
            data: try makePhotoData(),
            category: .frontal,
            to: entry,
            storage: sourceStorage
        )
        let secondPhoto: PhysicalProgressPhoto = try addPhoto(
            data: try makePhotoData(),
            category: .back,
            to: entry,
            storage: sourceStorage
        )
        let photoIDs: Set<UUID> = [firstPhoto.id, secondPhoto.id]
        let safety: URL = directory.appendingPathComponent("safety-complete", isDirectory: true)
        let lease: PhysicalProgressOperationCoordinator.Lease = try XCTUnwrap(
            PhysicalProgressOperationCoordinator.shared.tryAcquire()
        )

        assertOperationInProgress(
            try BackupManager.saveSafetyCopy(
                context: source,
                directory: safety,
                photoStorage: sourceStorage
            )
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: safety.path))

        PhysicalProgressOperationCoordinator.shared.release(lease)
        try BackupManager.saveSafetyCopy(context: source, directory: safety, photoStorage: sourceStorage)

        let safetyURL: URL = try XCTUnwrap(
            try FileManager.default.contentsOfDirectory(
                at: safety,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ).first
        )
        let plan: BackupImportPlan = try BackupManager.prepareImport(from: safetyURL, context: source)
        let physical: PhysicalProgressBackupDTO = try XCTUnwrap(plan.backup.physicalProgress)
        XCTAssertTrue(physical.includesPhotos)
        XCTAssertEqual(Set(physical.entries.flatMap(\.photos).map(\.id)), photoIDs)
        for photo in physical.entries.flatMap(\.photos) {
            XCTAssertEqual(photo.data, try makePhotoData())
            XCTAssertEqual(photo.byteCount, photo.data.count)
            XCTAssertEqual(photo.sha256, BackupManager.sha256Hex(photo.data))
        }

        for fileName in try sourceStorage.storedFileNames() {
            try sourceStorage.remove(fileName: fileName)
        }

        let targetContainer: ModelContainer = try makeContainer()
        let target: ModelContext = makeContext(targetContainer)
        let targetStorage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory, name: "target")
        let restored: BackupImportResult = try BackupManager.restoreBackup(
            from: safetyURL,
            context: target,
            safetyCopyDirectory: directory.appendingPathComponent("safety-target", isDirectory: true),
            photoStorage: targetStorage
        )
        XCTAssertEqual(restored.importedPhotoCount, 2)
        XCTAssertTrue(restored.importedRoutineIDs.isEmpty)
        XCTAssertEqual(try target.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 1)
        for photo in try target.fetch(FetchDescriptor<PhysicalProgressPhoto>()) {
            XCTAssertTrue(photoIDs.contains(photo.id))
            XCTAssertEqual(try targetStorage.loadData(fileName: photo.fileName), try makePhotoData())
        }
    }
}
