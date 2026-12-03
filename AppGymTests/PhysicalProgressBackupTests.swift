import XCTest
import Foundation
import SwiftData

@testable import AppGym

// MARK: - PROMPT 02.4 · COPIA DE SEGURIDAD DE EVOLUCIÓN FÍSICA

/// Exportación, restauración, integridad, rollback y compatibilidad de las
/// fotografías de Evolución Física.
///
/// Validación estática: este archivo se ha revisado en un entorno Windows sin
/// Xcode. No se ha compilado ni ejecutado con XCTest.
@MainActor
final class PhysicalProgressBackupTests: XCTestCase {

    private enum TestFailure: Error {
        case forced
    }

    /// PNG 1×1 RGBA válido, generado con CRC e IDAT correctos. No se usa el
    /// payload sintético de otras pruebas porque ImageIO debe poder decodificarlo.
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

    private func makeDirectory(_ name: String = "PhysicalProgressBackupTests") throws -> URL {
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

    private func makeDay(
        year: Int = 2026,
        month: Int = 3,
        day: Int = 15
    ) throws -> PhysicalProgressDay {
        return try XCTUnwrap(PhysicalProgressDay(year: year, month: month, day: day))
    }

    private func makeEntry(
        day: PhysicalProgressDay,
        notes: String = "",
        measurements: PhysicalProgressMeasurements = .empty,
        in context: ModelContext
    ) throws -> PhysicalProgressEntry {
        return try PhysicalProgressService.createEntry(
            for: day,
            notes: notes,
            measurements: measurements,
            now: Date(timeIntervalSince1970: 1_780_000_000),
            in: context
        )
    }

    private func addPhoto(
        data: Data,
        category: PhysicalProgressPhotoCategory,
        to entry: PhysicalProgressEntry,
        storage: PhysicalProgressPhotoStorageService,
        addedAt: Date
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
            addedAt: addedAt,
            in: context
        )
    }

    private func decodeBackup(_ data: Data) throws -> AppBackupData {
        let decoder: JSONDecoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(AppBackupData.self, from: data)
    }

    private func writeBackup(_ data: Data, in directory: URL) throws -> URL {
        let url: URL = directory.appendingPathComponent("backup-\(UUID().uuidString).json")
        try data.write(to: url, options: .atomic)
        return url
    }

    private func makeSettings() -> SettingsBackupDTO {
        return SettingsBackupDTO(
            isBigPictureMode: false,
            multipowerBarWeight: 10.0,
            ezBarWeight: 7.5,
            standardBarWeight: 20.0,
            availablePlates: [1.25, 2.5, 5.0, 10.0, 20.0],
            hrMax: 190.0,
            hrRest: 55.0
        )
    }

    // MARK: - Exportación con fotografías

    func testExportWithPhotosIncludesMetadataBytesAndHash() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let storage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory)
        let photoData: Data = try makePhotoData()
        let entry: PhysicalProgressEntry = try makeEntry(
            day: try makeDay(),
            notes: "Primera revisión",
            measurements: PhysicalProgressMeasurements(weightKg: 82.5, chestCm: 101.0),
            in: context
        )
        let firstAddedAt: Date = Date(timeIntervalSince1970: 1_770_000_100)
        let secondAddedAt: Date = Date(timeIntervalSince1970: 1_770_000_200)
        let first: PhysicalProgressPhoto = try addPhoto(
            data: photoData,
            category: .frontal,
            to: entry,
            storage: storage,
            addedAt: firstAddedAt
        )
        let second: PhysicalProgressPhoto = try addPhoto(
            data: photoData,
            category: .back,
            to: entry,
            storage: storage,
            addedAt: secondAddedAt
        )
        let firstFileName: String = first.fileName
        let secondFileName: String = second.fileName

        let result: BackupExportResult = try BackupManager.createBackupIncludingPhysicalProgress(
            context: context,
            includePhotos: true,
            storage: storage
        )

        XCTAssertEqual(result.includedPhotoCount, 2)
        XCTAssertTrue(result.includesPhysicalProgressPhotos)
        XCTAssertEqual(result.includedPhysicalProgressEntryCount, 1)

        let backup: AppBackupData = try decodeBackup(result.document.data)
        XCTAssertEqual(backup.version, AppBackupData.currentVersion)
        let physical: PhysicalProgressBackupDTO = try XCTUnwrap(backup.physicalProgress)
        XCTAssertTrue(physical.includesPhotos)
        let entryDTO: PhysicalProgressEntryBackupDTO = try XCTUnwrap(physical.entries.first)
        XCTAssertEqual(entryDTO.id, entry.id)
        XCTAssertEqual(entryDTO.dayKey, 20260315)
        XCTAssertEqual(entryDTO.notes, "Primera revisión")
        XCTAssertEqual(entryDTO.measurements.weightKg, 82.5)
        XCTAssertEqual(entryDTO.measurements.chestCm, 101.0)
        XCTAssertEqual(entryDTO.photos.count, 2)

        let firstDTO: PhysicalProgressPhotoBackupDTO = try XCTUnwrap(
            entryDTO.photos.first { $0.id == first.id }
        )
        let secondDTO: PhysicalProgressPhotoBackupDTO = try XCTUnwrap(
            entryDTO.photos.first { $0.id == second.id }
        )
        XCTAssertEqual(firstDTO.categoryRaw, PhysicalProgressPhotoCategory.frontal.rawValue)
        XCTAssertEqual(secondDTO.categoryRaw, PhysicalProgressPhotoCategory.back.rawValue)
        XCTAssertEqual(firstDTO.addedAt, firstAddedAt)
        XCTAssertEqual(secondDTO.addedAt, secondAddedAt)
        XCTAssertEqual(firstDTO.fileName, firstFileName)
        XCTAssertEqual(secondDTO.fileName, secondFileName)
        XCTAssertEqual(firstDTO.data, photoData)
        XCTAssertEqual(secondDTO.data, photoData)
        XCTAssertEqual(firstDTO.byteCount, photoData.count)
        XCTAssertEqual(secondDTO.byteCount, photoData.count)
        XCTAssertEqual(firstDTO.sha256, BackupManager.sha256Hex(photoData))
        XCTAssertEqual(secondDTO.sha256, BackupManager.sha256Hex(photoData))

        // La exportación es de solo lectura: los archivos originales siguen ahí.
        XCTAssertTrue(storage.fileExists(fileName: firstFileName))
        XCTAssertTrue(storage.fileExists(fileName: secondFileName))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 2)
    }

    func testExportWithoutPhotosKeepsEntriesMeasurementsAndNotes() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let storage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory)
        let entry: PhysicalProgressEntry = try makeEntry(
            day: try makeDay(),
            notes: "Sin imágenes",
            measurements: PhysicalProgressMeasurements(waistCm: 79.0),
            in: context
        )
        let photo: PhysicalProgressPhoto = try addPhoto(
            data: try makePhotoData(),
            category: .lateral,
            to: entry,
            storage: storage,
            addedAt: Date(timeIntervalSince1970: 1_770_000_100)
        )
        let originalFileName: String = photo.fileName

        let result: BackupExportResult = try BackupManager.createBackupIncludingPhysicalProgress(
            context: context,
            includePhotos: false,
            storage: storage
        )

        XCTAssertEqual(result.includedPhotoCount, 0)
        XCTAssertFalse(result.includesPhysicalProgressPhotos)
        XCTAssertEqual(result.includedPhysicalProgressEntryCount, 1)
        XCTAssertTrue(result.report.warnings.contains { $0.code == .physicalProgressPhotosNotIncluded })

        let backup: AppBackupData = try decodeBackup(result.document.data)
        let physical: PhysicalProgressBackupDTO = try XCTUnwrap(backup.physicalProgress)
        XCTAssertFalse(physical.includesPhotos)
        let entryDTO: PhysicalProgressEntryBackupDTO = try XCTUnwrap(physical.entries.first)
        XCTAssertEqual(entryDTO.id, entry.id)
        XCTAssertEqual(entryDTO.notes, "Sin imágenes")
        XCTAssertEqual(entryDTO.measurements.waistCm, 79.0)
        XCTAssertTrue(entryDTO.photos.isEmpty)

        // No se elimina ni se modifica la fotografía del dispositivo de origen.
        XCTAssertTrue(storage.fileExists(fileName: originalFileName))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 1)
    }

    func testAsyncExportWithPhotosIncludesTheSameMetadata() async throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let storage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory)
        let entry: PhysicalProgressEntry = try makeEntry(
            day: try makeDay(),
            notes: "Asíncrona",
            in: context
        )
        let photo: PhysicalProgressPhoto = try addPhoto(
            data: try makePhotoData(),
            category: .lateral,
            to: entry,
            storage: storage,
            addedAt: Date(timeIntervalSince1970: 1_780_000_100)
        )
        let photoID: UUID = photo.id
        let originalFileName: String = photo.fileName

        let result: BackupExportResult = try await BackupManager.createBackupIncludingPhysicalProgressAsync(
            context: context,
            includePhotos: true,
            storage: storage
        )

        XCTAssertEqual(result.includedPhotoCount, 1)
        XCTAssertTrue(result.includesPhysicalProgressPhotos)
        let backup: AppBackupData = try decodeBackup(result.document.data)
        let physical: PhysicalProgressBackupDTO = try XCTUnwrap(backup.physicalProgress)
        XCTAssertTrue(physical.includesPhotos)
        let entryDTO: PhysicalProgressEntryBackupDTO = try XCTUnwrap(physical.entries.first)
        XCTAssertEqual(entryDTO.notes, "Asíncrona")
        let photoDTO: PhysicalProgressPhotoBackupDTO = try XCTUnwrap(
            entryDTO.photos.first { $0.id == photoID }
        )
        XCTAssertEqual(photoDTO.fileName, originalFileName)
        XCTAssertEqual(photoDTO.data, try makePhotoData())
        XCTAssertEqual(photoDTO.sha256, BackupManager.sha256Hex(try makePhotoData()))
        XCTAssertTrue(storage.fileExists(fileName: originalFileName))
    }

    func testSummaryCountsEntriesAndPhotosWithoutChangingData() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let storage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory)
        let first: PhysicalProgressEntry = try makeEntry(day: try makeDay(day: 15), in: context)
        let second: PhysicalProgressEntry = try makeEntry(day: try makeDay(day: 16), in: context)
        _ = try addPhoto(
            data: try makePhotoData(),
            category: .frontal,
            to: first,
            storage: storage,
            addedAt: Date()
        )
        _ = try addPhoto(
            data: try makePhotoData(),
            category: .free,
            to: second,
            storage: storage,
            addedAt: Date()
        )

        let summary: PhysicalProgressBackupSummary = try BackupManager.physicalProgressSummary(
            context: context
        )

        XCTAssertEqual(summary.entryCount, 2)
        XCTAssertEqual(summary.photoCount, 2)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 2)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 2)
    }

    // MARK: - Restauración con fotografías

    func testRestoreWithPhotosRecreatesFilesAndRelationships() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let sourceContainer: ModelContainer = try makeContainer()
        let source: ModelContext = makeContext(sourceContainer)
        let sourceStorage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory, name: "source")
        let entry: PhysicalProgressEntry = try makeEntry(
            day: try makeDay(),
            notes: "Restaurada",
            measurements: PhysicalProgressMeasurements(weightKg: 80.0, hipsCm: 96.0),
            in: source
        )
        let first: PhysicalProgressPhoto = try addPhoto(
            data: try makePhotoData(),
            category: .frontal,
            to: entry,
            storage: sourceStorage,
            addedAt: Date(timeIntervalSince1970: 1_770_000_100)
        )
        let second: PhysicalProgressPhoto = try addPhoto(
            data: try makePhotoData(),
            category: .back,
            to: entry,
            storage: sourceStorage,
            addedAt: Date(timeIntervalSince1970: 1_770_000_200)
        )
        let entryID: UUID = entry.id
        let firstID: UUID = first.id
        let secondID: UUID = second.id
        let oldFirstFileName: String = first.fileName

        let export: BackupExportResult = try BackupManager.createBackupIncludingPhysicalProgress(
            context: source,
            includePhotos: true,
            storage: sourceStorage
        )
        let url: URL = try writeBackup(export.document.data, in: directory)

        let targetContainer: ModelContainer = try makeContainer()
        let target: ModelContext = makeContext(targetContainer)
        let targetStorage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory, name: "target")
        let safety: URL = directory.appendingPathComponent("safety", isDirectory: true)

        let result: BackupImportResult = try BackupManager.restoreBackup(
            from: url,
            context: target,
            safetyCopyDirectory: safety,
            photoStorage: targetStorage
        )

        XCTAssertEqual(result.importedPhysicalProgressEntryCount, 1)
        XCTAssertEqual(result.importedPhotoCount, 2)
        XCTAssertTrue(result.orphanedPhotoFileNames.isEmpty)

        let entries: [PhysicalProgressEntry] = try target.fetch(FetchDescriptor<PhysicalProgressEntry>())
        XCTAssertEqual(entries.count, 1)
        let restored: PhysicalProgressEntry = try XCTUnwrap(entries.first)
        XCTAssertEqual(restored.id, entryID)
        XCTAssertEqual(restored.dayKey, 20260315)
        XCTAssertEqual(restored.notes, "Restaurada")
        XCTAssertEqual(restored.measurements.weightKg, 80.0)
        XCTAssertEqual(restored.measurements.hipsCm, 96.0)
        XCTAssertEqual(restored.photos.count, 2)

        let restoredFirst: PhysicalProgressPhoto = try XCTUnwrap(
            restored.photos.first { $0.id == firstID }
        )
        let restoredSecond: PhysicalProgressPhoto = try XCTUnwrap(
            restored.photos.first { $0.id == secondID }
        )
        XCTAssertEqual(restoredFirst.categoryRaw, PhysicalProgressPhotoCategory.frontal.rawValue)
        XCTAssertEqual(restoredSecond.categoryRaw, PhysicalProgressPhotoCategory.back.rawValue)
        XCTAssertNotEqual(restoredFirst.fileName, oldFirstFileName)
        XCTAssertNotEqual(restoredFirst.fileName, restoredSecond.fileName)
        XCTAssertTrue(targetStorage.fileExists(fileName: restoredFirst.fileName))
        XCTAssertTrue(targetStorage.fileExists(fileName: restoredSecond.fileName))
        XCTAssertEqual(
            try targetStorage.loadData(fileName: restoredFirst.fileName),
            try makePhotoData()
        )
        XCTAssertEqual(
            try targetStorage.loadData(fileName: restoredSecond.fileName),
            try makePhotoData()
        )
        XCTAssertEqual(try target.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 2)
    }

    func testRestoreWithoutPhotosRemovesOldPhotosAndKeepsMeasurementsAndNotes() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let sourceContainer: ModelContainer = try makeContainer()
        let source: ModelContext = makeContext(sourceContainer)
        let sourceStorage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory, name: "source")
        let sourceEntry: PhysicalProgressEntry = try makeEntry(
            day: try makeDay(day: 17),
            notes: "Copia ligera",
            measurements: PhysicalProgressMeasurements(weightKg: 78.0, waistCm: 77.0),
            in: source
        )
        _ = try addPhoto(
            data: try makePhotoData(),
            category: .free,
            to: sourceEntry,
            storage: sourceStorage,
            addedAt: Date()
        )
        let export: BackupExportResult = try BackupManager.createBackupIncludingPhysicalProgress(
            context: source,
            includePhotos: false,
            storage: sourceStorage
        )
        let url: URL = try writeBackup(export.document.data, in: directory)

        let targetContainer: ModelContainer = try makeContainer()
        let target: ModelContext = makeContext(targetContainer)
        let targetStorage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory, name: "target")
        let oldEntry: PhysicalProgressEntry = try makeEntry(day: try makeDay(day: 1), notes: "Antigua", in: target)
        let oldPhoto: PhysicalProgressPhoto = try addPhoto(
            data: try makePhotoData(),
            category: .frontal,
            to: oldEntry,
            storage: targetStorage,
            addedAt: Date()
        )
        let oldFileName: String = oldPhoto.fileName

        let result: BackupImportResult = try BackupManager.restoreBackup(
            from: url,
            context: target,
            safetyCopyDirectory: directory.appendingPathComponent("safety"),
            photoStorage: targetStorage
        )

        XCTAssertEqual(result.importedPhysicalProgressEntryCount, 1)
        XCTAssertEqual(result.importedPhotoCount, 0)
        let entries: [PhysicalProgressEntry] = try target.fetch(FetchDescriptor<PhysicalProgressEntry>())
        XCTAssertEqual(entries.count, 1)
        let restored: PhysicalProgressEntry = try XCTUnwrap(entries.first)
        XCTAssertEqual(restored.dayKey, 20260317)
        XCTAssertEqual(restored.notes, "Copia ligera")
        XCTAssertEqual(restored.measurements.weightKg, 78.0)
        XCTAssertEqual(restored.measurements.waistCm, 77.0)
        XCTAssertTrue(restored.photos.isEmpty)
        XCTAssertEqual(try target.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 0)
        XCTAssertFalse(targetStorage.fileExists(fileName: oldFileName))
        XCTAssertTrue(try targetStorage.storedFileNames().isEmpty)
    }

    // MARK: - Compatibilidad

    func testLegacyBackupWithoutPhysicalSectionPreservesCurrentPhotos() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let targetContainer: ModelContainer = try makeContainer()
        let target: ModelContext = makeContext(targetContainer)
        let targetStorage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory)
        let existing: PhysicalProgressEntry = try makeEntry(
            day: try makeDay(),
            notes: "Se conserva",
            measurements: PhysicalProgressMeasurements(weightKg: 81.0),
            in: target
        )
        let existingPhoto: PhysicalProgressPhoto = try addPhoto(
            data: try makePhotoData(),
            category: .lateral,
            to: existing,
            storage: targetStorage,
            addedAt: Date()
        )
        let existingID: UUID = existing.id
        let existingFileName: String = existingPhoto.fileName

        let legacy: AppBackupData = AppBackupData(
            version: 2,
            exportDate: Date(timeIntervalSince1970: 1_700_000_000),
            routines: [],
            sessions: [],
            settings: makeSettings(),
            assistedWeeks: nil,
            folders: nil,
            physicalProgress: nil
        )
        let encoder: JSONEncoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let url: URL = try writeBackup(try encoder.encode(legacy), in: directory)

        let result: BackupImportResult = try BackupManager.restoreBackup(
            from: url,
            context: target,
            safetyCopyDirectory: directory.appendingPathComponent("safety"),
            photoStorage: targetStorage
        )

        XCTAssertEqual(result.importedPhysicalProgressEntryCount, 0)
        XCTAssertEqual(result.importedPhotoCount, 0)
        let entries: [PhysicalProgressEntry] = try target.fetch(FetchDescriptor<PhysicalProgressEntry>())
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.id, existingID)
        XCTAssertEqual(entries.first?.notes, "Se conserva")
        XCTAssertEqual(entries.first?.photos.count, 1)
        XCTAssertTrue(targetStorage.fileExists(fileName: existingFileName))
        XCTAssertEqual(
            try targetStorage.loadData(fileName: existingFileName),
            try makePhotoData()
        )
    }

    // MARK: - Integridad y errores

    func testCorruptHashBlocksImportWithoutTouchingData() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let sourceContainer: ModelContainer = try makeContainer()
        let source: ModelContext = makeContext(sourceContainer)
        let sourceStorage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory, name: "source")
        let entry: PhysicalProgressEntry = try makeEntry(day: try makeDay(), in: source)
        _ = try addPhoto(
            data: try makePhotoData(),
            category: .frontal,
            to: entry,
            storage: sourceStorage,
            addedAt: Date()
        )
        let export: BackupExportResult = try BackupManager.createBackupIncludingPhysicalProgress(
            context: source,
            includePhotos: true,
            storage: sourceStorage
        )
        var backup: AppBackupData = try decodeBackup(export.document.data)
        var physical: PhysicalProgressBackupDTO = try XCTUnwrap(backup.physicalProgress)
        var photo: PhysicalProgressPhotoBackupDTO = try XCTUnwrap(physical.entries.first?.photos.first)
        photo.sha256 = String(repeating: "0", count: 64)
        physical.entries[0].photos[0] = photo
        backup.physicalProgress = physical
        let encoder: JSONEncoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let url: URL = try writeBackup(try encoder.encode(backup), in: directory)

        let targetContainer: ModelContainer = try makeContainer()
        let target: ModelContext = makeContext(targetContainer)
        let targetStorage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory, name: "target")
        let sentinel: PhysicalProgressEntry = try makeEntry(day: try makeDay(day: 2), notes: "No tocar", in: target)

        let plan: BackupImportPlan = try BackupManager.prepareImport(from: url, context: target)
        XCTAssertFalse(plan.report.canImport)
        XCTAssertTrue(plan.report.blockingIssues.contains { $0.code == .physicalProgressPhotoHashMismatch })
        XCTAssertThrowsError(
            try BackupManager.restoreBackup(
                using: plan,
                context: target,
                safetyCopyDirectory: directory.appendingPathComponent("safety"),
                photoStorage: targetStorage
            )
        )
        XCTAssertEqual(try target.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 1)
        XCTAssertEqual(try target.fetch(FetchDescriptor<PhysicalProgressEntry>()).first?.id, sentinel.id)
        XCTAssertTrue(try targetStorage.storedFileNames().isEmpty)
    }

    func testDangerousPhotoFileNameBlocksImport() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let sourceContainer: ModelContainer = try makeContainer()
        let source: ModelContext = makeContext(sourceContainer)
        let sourceStorage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory, name: "source")
        let entry: PhysicalProgressEntry = try makeEntry(day: try makeDay(), in: source)
        _ = try addPhoto(
            data: try makePhotoData(),
            category: .frontal,
            to: entry,
            storage: sourceStorage,
            addedAt: Date()
        )
        let export: BackupExportResult = try BackupManager.createBackupIncludingPhysicalProgress(
            context: source,
            includePhotos: true,
            storage: sourceStorage
        )
        var backup: AppBackupData = try decodeBackup(export.document.data)
        var physical: PhysicalProgressBackupDTO = try XCTUnwrap(backup.physicalProgress)
        var photo: PhysicalProgressPhotoBackupDTO = try XCTUnwrap(physical.entries.first?.photos.first)
        photo.fileName = "../evil.png"
        physical.entries[0].photos[0] = photo
        backup.physicalProgress = physical
        let encoder: JSONEncoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let url: URL = try writeBackup(try encoder.encode(backup), in: directory)

        let targetContainer: ModelContainer = try makeContainer()
        let target: ModelContext = makeContext(targetContainer)
        let plan: BackupImportPlan = try BackupManager.prepareImport(from: url, context: target)

        XCTAssertFalse(plan.report.canImport)
        XCTAssertTrue(plan.report.blockingIssues.contains { $0.code == .invalidPhysicalProgressPhoto })
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: directory.appendingPathComponent("evil.png").path
            )
        )
        XCTAssertTrue(try target.fetch(FetchDescriptor<PhysicalProgressEntry>()).isEmpty)
    }

    func testMissingSourceFileFailsExportWithoutPartialBackup() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let storage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory)
        let entry: PhysicalProgressEntry = try makeEntry(day: try makeDay(), in: context)
        let photo: PhysicalProgressPhoto = try addPhoto(
            data: try makePhotoData(),
            category: .frontal,
            to: entry,
            storage: storage,
            addedAt: Date()
        )
        let fileName: String = photo.fileName
        try FileManager.default.removeItem(at: try storage.fileURL(for: fileName))

        XCTAssertThrowsError(
            try BackupManager.createBackupIncludingPhysicalProgress(
                context: context,
                includePhotos: true,
                storage: storage
            )
        ) { (error: Error) in
            XCTAssertTrue(error is BackupError)
        }

        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 1)
        XCTAssertTrue(try storage.storedFileNames().isEmpty)
    }

    func testThrowingLinkCleanupRollsBackPreparedPhotoFiles() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let sourceContainer: ModelContainer = try makeContainer()
        let source: ModelContext = makeContext(sourceContainer)
        let sourceStorage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory, name: "source")
        let sourceEntry: PhysicalProgressEntry = try makeEntry(day: try makeDay(), in: source)
        _ = try addPhoto(
            data: try makePhotoData(),
            category: .frontal,
            to: sourceEntry,
            storage: sourceStorage,
            addedAt: Date()
        )
        let export: BackupExportResult = try BackupManager.createBackupIncludingPhysicalProgress(
            context: source,
            includePhotos: true,
            storage: sourceStorage
        )
        let url: URL = try writeBackup(export.document.data, in: directory)

        let targetContainer: ModelContainer = try makeContainer()
        let target: ModelContext = makeContext(targetContainer)
        let targetStorage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory, name: "target")
        let oldEntry: PhysicalProgressEntry = try makeEntry(
            day: try makeDay(day: 3),
            notes: "Datos previos",
            in: target
        )
        let oldPhoto: PhysicalProgressPhoto = try addPhoto(
            data: try makePhotoData(),
            category: .lateral,
            to: oldEntry,
            storage: targetStorage,
            addedAt: Date()
        )
        let oldFileName: String = oldPhoto.fileName
        let plan: BackupImportPlan = try BackupManager.prepareImport(from: url, context: target)

        XCTAssertThrowsError(
            try BackupManager.restoreBackup(
                using: plan,
                context: target,
                safetyCopyDirectory: directory.appendingPathComponent("safety"),
                photoStorage: targetStorage,
                deleteLinks: { (_: ModelContext) throws -> Void in
                    throw TestFailure.forced
                }
            )
        )

        let entries: [PhysicalProgressEntry] = try target.fetch(FetchDescriptor<PhysicalProgressEntry>())
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.id, oldEntry.id)
        XCTAssertEqual(entries.first?.notes, "Datos previos")
        XCTAssertEqual(entries.first?.photos.count, 1)
        XCTAssertTrue(targetStorage.fileExists(fileName: oldFileName))
        XCTAssertEqual(try targetStorage.storedFileNames(), [oldFileName])
    }

    func testDamagedPhotoBytesBlockImportWithoutTouchingData() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let sourceContainer: ModelContainer = try makeContainer()
        let source: ModelContext = makeContext(sourceContainer)
        let sourceStorage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory, name: "source")
        let entry: PhysicalProgressEntry = try makeEntry(day: try makeDay(), in: source)
        _ = try addPhoto(
            data: try makePhotoData(),
            category: .frontal,
            to: entry,
            storage: sourceStorage,
            addedAt: Date()
        )
        let export: BackupExportResult = try BackupManager.createBackupIncludingPhysicalProgress(
            context: source,
            includePhotos: true,
            storage: sourceStorage
        )
        var backup: AppBackupData = try decodeBackup(export.document.data)
        var physical: PhysicalProgressBackupDTO = try XCTUnwrap(backup.physicalProgress)
        var photo: PhysicalProgressPhotoBackupDTO = try XCTUnwrap(physical.entries.first?.photos.first)
        let damaged: Data = Data([0x00, 0x01, 0x02, 0x03, 0x04])
        photo.data = damaged
        photo.byteCount = damaged.count
        photo.sha256 = BackupManager.sha256Hex(damaged)
        physical.entries[0].photos[0] = photo
        backup.physicalProgress = physical
        let encoder: JSONEncoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let url: URL = try writeBackup(try encoder.encode(backup), in: directory)

        let targetContainer: ModelContainer = try makeContainer()
        let target: ModelContext = makeContext(targetContainer)
        let targetStorage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory, name: "target")
        let plan: BackupImportPlan = try BackupManager.prepareImport(from: url, context: target)

        XCTAssertFalse(plan.report.canImport)
        XCTAssertTrue(plan.report.blockingIssues.contains { $0.code == .invalidPhysicalProgressPhoto })
        XCTAssertTrue(try target.fetch(FetchDescriptor<PhysicalProgressEntry>()).isEmpty)
        XCTAssertTrue(try targetStorage.storedFileNames().isEmpty)
    }

    func testRestoreWriteFailureLeavesPreviousDataAndFiles() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let sourceContainer: ModelContainer = try makeContainer()
        let source: ModelContext = makeContext(sourceContainer)
        let sourceStorage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory, name: "source")
        let sourceEntry: PhysicalProgressEntry = try makeEntry(day: try makeDay(), in: source)
        _ = try addPhoto(
            data: try makePhotoData(),
            category: .back,
            to: sourceEntry,
            storage: sourceStorage,
            addedAt: Date()
        )
        let export: BackupExportResult = try BackupManager.createBackupIncludingPhysicalProgress(
            context: source,
            includePhotos: true,
            storage: sourceStorage
        )
        let url: URL = try writeBackup(export.document.data, in: directory)

        let targetContainer: ModelContainer = try makeContainer()
        let target: ModelContext = makeContext(targetContainer)
        let targetStorage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory, name: "target")
        let oldEntry: PhysicalProgressEntry = try makeEntry(
            day: try makeDay(day: 4),
            notes: "Datos previos a un fallo de escritura",
            in: target
        )
        let oldPhoto: PhysicalProgressPhoto = try addPhoto(
            data: try makePhotoData(),
            category: .frontal,
            to: oldEntry,
            storage: targetStorage,
            addedAt: Date()
        )
        let oldFileName: String = oldPhoto.fileName

        let blockedRoot: URL = directory.appendingPathComponent("blocked-storage", isDirectory: false)
        try Data([0x00]).write(to: blockedRoot)
        let blockedStorage: PhysicalProgressPhotoStorageService = PhysicalProgressPhotoStorageService(
            rootDirectory: blockedRoot
        )

        XCTAssertThrowsError(
            try BackupManager.restoreBackup(
                from: url,
                context: target,
                safetyCopyDirectory: directory.appendingPathComponent("safety"),
                photoStorage: blockedStorage
            )
        )

        let entries: [PhysicalProgressEntry] = try target.fetch(FetchDescriptor<PhysicalProgressEntry>())
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.id, oldEntry.id)
        XCTAssertEqual(entries.first?.notes, "Datos previos a un fallo de escritura")
        XCTAssertEqual(entries.first?.photos.count, 1)
        XCTAssertTrue(targetStorage.fileExists(fileName: oldFileName))
        XCTAssertEqual(try targetStorage.storedFileNames(), [oldFileName])
    }

    // MARK: - Copia automática completa

    func testSafetyCopyContainsAllPhysicalProgressAndSurvivesRestore() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let sourceContainer: ModelContainer = try makeContainer()
        let source: ModelContext = makeContext(sourceContainer)
        let sourceStorage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory, name: "source")
        let firstEntry: PhysicalProgressEntry = try makeEntry(
            day: try makeDay(day: 20),
            notes: "Copia automática completa",
            measurements: PhysicalProgressMeasurements(weightKg: 79.5, waistCm: 76.0),
            in: source
        )
        let firstPhoto: PhysicalProgressPhoto = try addPhoto(
            data: try makePhotoData(),
            category: .frontal,
            to: firstEntry,
            storage: sourceStorage,
            addedAt: Date(timeIntervalSince1970: 1_780_000_010)
        )
        let secondPhoto: PhysicalProgressPhoto = try addPhoto(
            data: try makePhotoData(),
            category: .frontal,
            to: firstEntry,
            storage: sourceStorage,
            addedAt: Date(timeIntervalSince1970: 1_780_000_020)
        )
        let secondEntry: PhysicalProgressEntry = try makeEntry(
            day: try makeDay(day: 21),
            notes: "Medidas parciales",
            measurements: PhysicalProgressMeasurements(hipsCm: 95.0),
            in: source
        )
        let thirdPhoto: PhysicalProgressPhoto = try addPhoto(
            data: try makePhotoData(),
            category: .lateral,
            to: secondEntry,
            storage: sourceStorage,
            addedAt: Date(timeIntervalSince1970: 1_780_000_030)
        )
        try source.save()

        let firstEntryID: UUID = firstEntry.id
        let secondEntryID: UUID = secondEntry.id
        let photoIDs: Set<UUID> = [firstPhoto.id, secondPhoto.id, thirdPhoto.id]
        let safetyDirectory: URL = directory.appendingPathComponent("safety-source", isDirectory: true)

        try BackupManager.saveSafetyCopy(
            context: source,
            directory: safetyDirectory,
            photoStorage: sourceStorage
        )

        let safetyURLs: [URL] = try FileManager.default.contentsOfDirectory(
            at: safetyDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ).filter { (url: URL) -> Bool in
            return url.lastPathComponent.hasPrefix("AppGym_PreImport_")
                && url.pathExtension.lowercased() == "json"
        }
        XCTAssertEqual(safetyURLs.count, 1)
        let safetyURL: URL = try XCTUnwrap(safetyURLs.first)

        let safetyPlan: BackupImportPlan = try BackupManager.prepareImport(
            from: safetyURL,
            context: source
        )
        let physical: PhysicalProgressBackupDTO = try XCTUnwrap(safetyPlan.backup.physicalProgress)
        XCTAssertTrue(physical.includesPhotos)
        XCTAssertEqual(physical.entries.count, 2)
        XCTAssertEqual(Set(physical.entries.map(\.id)), Set([firstEntryID, secondEntryID]))

        let photoDTOs: [PhysicalProgressPhotoBackupDTO] = physical.entries.flatMap {
            (entry: PhysicalProgressEntryBackupDTO) -> [PhysicalProgressPhotoBackupDTO] in
            return entry.photos
        }
        XCTAssertEqual(photoDTOs.count, 3)
        XCTAssertEqual(Set(photoDTOs.map(\.id)), photoIDs)
        for photoDTO in photoDTOs {
            XCTAssertEqual(photoDTO.data, try makePhotoData())
            XCTAssertEqual(photoDTO.byteCount, photoDTO.data.count)
            XCTAssertEqual(photoDTO.sha256, BackupManager.sha256Hex(photoDTO.data))
        }

        // La copia debe seguir siendo recuperable después de retirar los
        // archivos originales: los bytes viajan dentro del JSON.
        for fileName in try sourceStorage.storedFileNames() {
            try sourceStorage.remove(fileName: fileName)
        }
        XCTAssertTrue(try sourceStorage.storedFileNames().isEmpty)

        let targetContainer: ModelContainer = try makeContainer()
        let target: ModelContext = makeContext(targetContainer)
        let targetStorage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory, name: "target")
        let targetSafetyDirectory: URL = directory.appendingPathComponent("safety-target", isDirectory: true)

        let restored: BackupImportResult = try BackupManager.restoreBackup(
            from: safetyURL,
            context: target,
            safetyCopyDirectory: targetSafetyDirectory,
            photoStorage: targetStorage
        )
        XCTAssertEqual(restored.importedPhysicalProgressEntryCount, 2)
        XCTAssertEqual(restored.importedPhotoCount, 3)

        let targetEntries: [PhysicalProgressEntry] = try target.fetch(FetchDescriptor<PhysicalProgressEntry>())
        XCTAssertEqual(targetEntries.count, 2)
        XCTAssertEqual(Set(targetEntries.map(\.id)), Set([firstEntryID, secondEntryID]))
        let restoredFirst: PhysicalProgressEntry = try XCTUnwrap(
            targetEntries.first { $0.id == firstEntryID }
        )
        XCTAssertEqual(restoredFirst.notes, "Copia automática completa")
        XCTAssertEqual(restoredFirst.measurements.weightKg, 79.5)
        XCTAssertEqual(restoredFirst.measurements.waistCm, 76.0)
        XCTAssertEqual(restoredFirst.photos.count, 2)
        let restoredSecond: PhysicalProgressEntry = try XCTUnwrap(
            targetEntries.first { $0.id == secondEntryID }
        )
        XCTAssertEqual(restoredSecond.notes, "Medidas parciales")
        XCTAssertEqual(restoredSecond.measurements.hipsCm, 95.0)
        XCTAssertEqual(restoredSecond.photos.count, 1)
        for photo in targetEntries.flatMap(\.photos) {
            XCTAssertTrue(photoIDs.contains(photo.id))
            XCTAssertEqual(try targetStorage.loadData(fileName: photo.fileName), try makePhotoData())
        }

        // La copia automática no se elimina después de restaurarla.
        XCTAssertTrue(FileManager.default.fileExists(atPath: safetyURL.path))

        // Repetir la recuperación no duplica registros ni fotografías.
        _ = try BackupManager.restoreBackup(
            from: safetyURL,
            context: target,
            safetyCopyDirectory: targetSafetyDirectory,
            photoStorage: targetStorage
        )
        XCTAssertEqual(try target.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 2)
        XCTAssertEqual(try target.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 3)
        XCTAssertEqual(try targetStorage.storedFileNames().count, 3)
    }

    func testSafetyCopyFailureCancelsRestoreBeforeChangingData() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let targetContainer: ModelContainer = try makeContainer()
        let target: ModelContext = makeContext(targetContainer)
        let targetStorage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory, name: "target")
        let existing: PhysicalProgressEntry = try makeEntry(
            day: try makeDay(day: 22),
            notes: "No debe cambiar",
            measurements: PhysicalProgressMeasurements(weightKg: 80.0),
            in: target
        )
        let photo: PhysicalProgressPhoto = try addPhoto(
            data: try makePhotoData(),
            category: .back,
            to: existing,
            storage: targetStorage,
            addedAt: Date()
        )
        let destination: BackupExportResult = try BackupManager.createBackup(context: target)
        let destinationURL: URL = try writeBackup(destination.document.data, in: directory)
        let missingFileName: String = photo.fileName
        try FileManager.default.removeItem(at: try targetStorage.fileURL(for: missingFileName))

        let safetyDirectory: URL = directory.appendingPathComponent("safety-failure", isDirectory: true)
        XCTAssertThrowsError(
            try BackupManager.restoreBackup(
                from: destinationURL,
                context: target,
                safetyCopyDirectory: safetyDirectory,
                photoStorage: targetStorage
            )
        )

        XCTAssertEqual(try target.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 1)
        XCTAssertEqual(try target.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 1)
        XCTAssertEqual(try target.fetch(FetchDescriptor<PhysicalProgressEntry>()).first?.notes, "No debe cambiar")
        XCTAssertFalse(targetStorage.fileExists(fileName: missingFileName))
        let safetyFiles: [URL] = (try? FileManager.default.contentsOfDirectory(
            at: safetyDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        XCTAssertTrue(safetyFiles.filter { $0.pathExtension.lowercased() == "json" }.isEmpty)
    }

    func testSafetyCopyWriteFailureCancelsRestore() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let sourceContainer: ModelContainer = try makeContainer()
        let source: ModelContext = makeContext(sourceContainer)
        let targetContainer: ModelContainer = try makeContainer()
        let target: ModelContext = makeContext(targetContainer)
        let routine: Routine = Routine(name: "SIN TOCAR", isTemplate: true, sortOrder: 0, source: .manual)
        source.insert(routine)
        target.insert(
            Routine(name: "DESTINO", isTemplate: true, sortOrder: 0, source: .manual)
        )
        try source.save()
        try target.save()
        let export: BackupExportResult = try BackupManager.createBackup(context: source)
        let url: URL = try writeBackup(export.document.data, in: directory)

        // La ruta de la copia automática es un archivo: crear el directorio
        // debe fallar y la restauración no puede empezar.
        let blockedSafetyPath: URL = directory.appendingPathComponent("blocked-safety", isDirectory: false)
        try Data([0x00]).write(to: blockedSafetyPath)

        XCTAssertThrowsError(
            try BackupManager.restoreBackup(
                from: url,
                context: target,
                safetyCopyDirectory: blockedSafetyPath
            )
        )

        XCTAssertEqual(try target.fetchCount(FetchDescriptor<Routine>()), 1)
        XCTAssertEqual(try target.fetch(FetchDescriptor<Routine>()).first?.name, "DESTINO")
    }

    // MARK: - Rutinas iniciales y política de restauración

    func testRestoreWithSeededRoutineIDsRestoresExactlyThoseRoutines() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let sourceContainer: ModelContainer = try makeContainer()
        let source: ModelContext = makeContext(sourceContainer)
        let targetContainer: ModelContainer = try makeContainer()
        let target: ModelContext = makeContext(targetContainer)
        let seededIDs: [UUID] = MockDataGenerator.seededRoutineIDs.sorted {
            $0.uuidString < $1.uuidString
        }
        XCTAssertEqual(seededIDs.count, 5)
        for (index, id) in seededIDs.enumerated() {
            let routine: Routine = Routine(
                id: id,
                name: "INICIAL \(index + 1)",
                isTemplate: true,
                sortOrder: index,
                source: .automatic
            )
            source.insert(routine)
        }
        let previous: Routine = Routine(
            name: "RUTINA DEL USUARIO",
            isTemplate: true,
            sortOrder: 0,
            source: .manual
        )
        target.insert(previous)
        try source.save()
        try target.save()

        let export: BackupExportResult = try BackupManager.createBackup(context: source)
        let url: URL = try writeBackup(export.document.data, in: directory)
        _ = try BackupManager.restoreBackup(
            from: url,
            context: target,
            safetyCopyDirectory: directory.appendingPathComponent("safety")
        )

        let routines: [Routine] = try target.fetch(FetchDescriptor<Routine>())
        XCTAssertEqual(routines.count, 5)
        XCTAssertEqual(Set(routines.map(\.id)), Set(seededIDs))
        XCTAssertEqual(Set(routines.map(\.name)), Set((1...5).map { "INICIAL \($0)" }))
        XCTAssertFalse(routines.contains { $0.name == "RUTINA DEL USUARIO" })
    }

    func testRestoreWithoutSeededRoutinesDoesNotInsertThem() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let sourceContainer: ModelContainer = try makeContainer()
        let source: ModelContext = makeContext(sourceContainer)
        let targetContainer: ModelContainer = try makeContainer()
        let target: ModelContext = makeContext(targetContainer)
        let userRoutine: Routine = Routine(
            id: UUID(),
            name: "SOLO USUARIO",
            isTemplate: true,
            sortOrder: 0,
            source: .manual
        )
        source.insert(userRoutine)
        for (index, id) in MockDataGenerator.seededRoutineIDs.sorted(by: { $0.uuidString < $1.uuidString }).enumerated() {
            target.insert(
                Routine(
                    id: id,
                    name: "INICIAL \(index + 1)",
                    isTemplate: true,
                    sortOrder: index,
                    source: .automatic
                )
            )
        }
        try source.save()
        try target.save()

        let export: BackupExportResult = try BackupManager.createBackup(context: source)
        let url: URL = try writeBackup(export.document.data, in: directory)
        _ = try BackupManager.restoreBackup(
            from: url,
            context: target,
            safetyCopyDirectory: directory.appendingPathComponent("safety")
        )

        let routines: [Routine] = try target.fetch(FetchDescriptor<Routine>())
        XCTAssertEqual(routines.count, 1)
        XCTAssertEqual(routines.first?.id, userRoutine.id)
        XCTAssertEqual(routines.first?.name, "SOLO USUARIO")
        XCTAssertTrue(routines.allSatisfy { (routine: Routine) -> Bool in
            return !MockDataGenerator.seededRoutineIDs.contains(routine.id)
        })
    }

    func testPhysicalProgressRestoreWithoutRoutinesDoesNotInsertThem() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let sourceContainer: ModelContainer = try makeContainer()
        let source: ModelContext = makeContext(sourceContainer)
        let sourceStorage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory, name: "source")
        let entry: PhysicalProgressEntry = try makeEntry(day: try makeDay(), in: source)
        _ = try addPhoto(
            data: try makePhotoData(),
            category: .lateral,
            to: entry,
            storage: sourceStorage,
            addedAt: Date()
        )
        let targetContainer: ModelContainer = try makeContainer()
        let target: ModelContext = makeContext(targetContainer)
        let targetStorage: PhysicalProgressPhotoStorageService = try makeStorage(in: directory, name: "target")
        for (index, id) in MockDataGenerator.seededRoutineIDs.sorted(by: { $0.uuidString < $1.uuidString }).enumerated() {
            target.insert(
                Routine(
                    id: id,
                    name: "INICIAL \(index + 1)",
                    isTemplate: true,
                    sortOrder: index,
                    source: .automatic
                )
            )
        }
        try source.save()
        try target.save()

        let export: BackupExportResult = try BackupManager.createBackupIncludingPhysicalProgress(
            context: source,
            includePhotos: true,
            storage: sourceStorage
        )
        let url: URL = try writeBackup(export.document.data, in: directory)
        _ = try BackupManager.restoreBackup(
            from: url,
            context: target,
            safetyCopyDirectory: directory.appendingPathComponent("safety"),
            photoStorage: targetStorage
        )

        XCTAssertTrue(try target.fetch(FetchDescriptor<Routine>()).isEmpty)
        XCTAssertEqual(try target.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 1)
        XCTAssertEqual(try target.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 1)
    }

    func testRepeatedRestoreDoesNotDuplicateRoutines() throws {
        let directory: URL = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let sourceContainer: ModelContainer = try makeContainer()
        let source: ModelContext = makeContext(sourceContainer)
        let targetContainer: ModelContainer = try makeContainer()
        let target: ModelContext = makeContext(targetContainer)
        let identifiers: [UUID] = [UUID(), UUID()]
        for (index, id) in identifiers.enumerated() {
            source.insert(
                Routine(
                    id: id,
                    name: "USUARIO \(index + 1)",
                    isTemplate: true,
                    sortOrder: index,
                    source: .manual
                )
            )
        }
        try source.save()
        let export: BackupExportResult = try BackupManager.createBackup(context: source)
        let url: URL = try writeBackup(export.document.data, in: directory)
        let safety = directory.appendingPathComponent("safety")

        _ = try BackupManager.restoreBackup(from: url, context: target, safetyCopyDirectory: safety)
        _ = try BackupManager.restoreBackup(from: url, context: target, safetyCopyDirectory: safety)

        let routines: [Routine] = try target.fetch(FetchDescriptor<Routine>())
        XCTAssertEqual(routines.count, 2)
        XCTAssertEqual(Set(routines.map(\.id)), Set(identifiers))
    }
}
