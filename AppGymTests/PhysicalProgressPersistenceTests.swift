import XCTest
import Foundation
import SwiftData

@testable import AppGym

// MARK: - EVOLUCIÓN FÍSICA 01

/// Modelo diario, medidas, fotografías, coordinación archivo ↔ SwiftData y
/// esquema V9 de Evolución Física.
///
/// Validación estática: este archivo se ha revisado, pero en el entorno de
/// trabajo (Windows sin Xcode) no se ha compilado ni ejecutado.
final class PhysicalProgressPersistenceTests: XCTestCase {

    private var container: ModelContainer!
    private var context: ModelContext!
    private var storage: PhysicalProgressPhotoStorageService!
    private var storageDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()

        let schema: Schema = Schema(versionedSchema: AppSchemaV9.self)
        let configuration: ModelConfiguration = ModelConfiguration(isStoredInMemoryOnly: true)
        container = try ModelContainer(for: schema, configurations: [configuration])
        context = ModelContext(container)
        context.autosaveEnabled = false

        storageDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhysicalProgressTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        storage = PhysicalProgressPhotoStorageService(rootDirectory: storageDirectory)
    }

    override func tearDownWithError() throws {
        if let storageDirectory {
            try? FileManager.default.removeItem(at: storageDirectory)
        }
        storage = nil
        storageDirectory = nil
        context = nil
        container = nil
        try super.tearDownWithError()
    }

    // MARK: - Andamiaje

    private func makeDay(_ year: Int = 2026, _ month: Int = 3, _ day: Int = 15) throws -> PhysicalProgressDay {
        return try XCTUnwrap(PhysicalProgressDay(year: year, month: month, day: day))
    }

    private func makeEntry(notes: String = "") throws -> PhysicalProgressEntry {
        return try PhysicalProgressService.createEntry(
            for: try makeDay(),
            notes: notes,
            in: context
        )
    }

    /// Mediodía del día indicado en el calendario de Evolución Física. Se usa
    /// como `now` controlado para que la validación de fechas no dependa del
    /// reloj real ni de un borde de medianoche.
    private func noon(on day: PhysicalProgressDay) throws -> Date {
        let start: Date = try XCTUnwrap(day.date(in: PhysicalProgressDay.calendar))
        return start.addingTimeInterval(12 * 60 * 60)
    }

    private func payload(_ value: UInt8) -> Data {
        return Data([0xFF, 0xD8, 0xFF, 0xE0, value])
    }

    /// Fallo de guardado con el mismo contrato que
    /// `PersistenceService.saveOrRollback`: deshace lo pendiente y devuelve
    /// `false`.
    private func failingSave(_ context: ModelContext, _ operation: String) -> Bool {
        context.rollback()
        return false
    }

    private func reopenedEntry() throws -> PhysicalProgressEntry {
        let reopened: ModelContext = ModelContext(container)
        return try XCTUnwrap(PhysicalProgressService.entry(for: try makeDay(), in: reopened))
    }

    // MARK: - A. Registro diario

    func testCreatingADailyEntryStoresItsDay() throws {
        let day: PhysicalProgressDay = try makeDay()
        let now: Date = Date(timeIntervalSince1970: 1_780_000_000)

        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            now: now,
            in: context
        )

        XCTAssertEqual(entry.dayKey, 20260315)
        XCTAssertEqual(entry.day, day)
        XCTAssertEqual(entry.day?.year, 2026)
        XCTAssertEqual(entry.day?.month, 3)
        XCTAssertEqual(entry.day?.day, 15)
        XCTAssertEqual(entry.createdAt, now)
        XCTAssertEqual(entry.updatedAt, now)
        XCTAssertEqual(entry.notes, "")
        XCTAssertTrue(entry.measurements.isEmpty)
        XCTAssertTrue(entry.photos.isEmpty)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 1)
    }

    func testEntrySurvivesAReopenedContext() throws {
        let day: PhysicalProgressDay = try makeDay()
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            notes: "Primera toma",
            in: context
        )
        let entryID: UUID = entry.id

        let reopened: ModelContext = ModelContext(container)
        let stored: PhysicalProgressEntry = try XCTUnwrap(
            PhysicalProgressService.entry(for: day, in: reopened)
        )

        XCTAssertEqual(stored.id, entryID)
        XCTAssertEqual(stored.day, day)
        XCTAssertEqual(stored.notes, "Primera toma")
        XCTAssertTrue(stored.photos.isEmpty)
    }

    func testReadingADayNeverCreatesAnEntry() throws {
        let day: PhysicalProgressDay = try makeDay()

        XCTAssertNil(try PhysicalProgressService.entry(for: day, in: context))
        XCTAssertTrue(try PhysicalProgressService.entries(for: day, in: context).isEmpty)
        XCTAssertTrue(try PhysicalProgressService.entries(in: context).isEmpty)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 0)
    }

    func testASecondEntryForTheSameDayIsRejected() throws {
        let day: PhysicalProgressDay = try makeDay()
        _ = try PhysicalProgressService.createEntry(for: day, notes: "Primera", in: context)

        XCTAssertThrowsError(
            try PhysicalProgressService.createEntry(for: day, notes: "Segunda", in: context)
        ) { (error: Error) in
            XCTAssertEqual(error as? PhysicalProgressError, .duplicateEntry(dayKey: day.key))
        }

        // No se sobrescribe el existente ni se crea otro.
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 1)
        XCTAssertEqual(try reopenedEntry().notes, "Primera")
    }

    func testConflictingEntriesForADayAreReported() throws {
        let day: PhysicalProgressDay = try makeDay()
        // Dos filas para el mismo día solo pueden venir de datos manipulados.
        context.insert(PhysicalProgressEntry(day: day))
        context.insert(PhysicalProgressEntry(day: day))
        try context.save()

        XCTAssertThrowsError(try PhysicalProgressService.entry(for: day, in: context)) { (error: Error) in
            XCTAssertEqual(
                error as? PhysicalProgressError,
                .conflictingEntries(dayKey: day.key, count: 2)
            )
        }
        // Las dos filas se conservan: no se elige una arbitrariamente.
        XCTAssertEqual(try PhysicalProgressService.entries(for: day, in: context).count, 2)
    }

    // MARK: - A.2 Fechas futuras

    func testCreateEntryAllowsAPastDay() throws {
        let today: PhysicalProgressDay = try makeDay()
        let past: PhysicalProgressDay = try makeDay(2026, 3, 14)
        let now: Date = try noon(on: today)

        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: past,
            now: now,
            in: context
        )

        XCTAssertEqual(entry.day, past)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 1)
    }

    func testCreateEntryAllowsToday() throws {
        let today: PhysicalProgressDay = try makeDay()
        let now: Date = try noon(on: today)

        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: today,
            now: now,
            in: context
        )

        XCTAssertEqual(entry.day, today)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 1)
    }

    func testCreateEntryRejectsAFutureDay() throws {
        let today: PhysicalProgressDay = try makeDay()
        let future: PhysicalProgressDay = try makeDay(2026, 3, 16)
        let now: Date = try noon(on: today)

        XCTAssertThrowsError(
            try PhysicalProgressService.createEntry(for: future, now: now, in: context)
        ) { (error: Error) in
            XCTAssertEqual(
                error as? PhysicalProgressError,
                .futureDateNotAllowed(dayKey: future.key)
            )
        }
    }

    func testFutureDayDoesNotInsertAnyEntity() throws {
        let today: PhysicalProgressDay = try makeDay()
        let future: PhysicalProgressDay = try makeDay(2026, 3, 16)
        let now: Date = try noon(on: today)

        XCTAssertThrowsError(
            try PhysicalProgressService.createEntry(for: future, now: now, in: context)
        )

        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 0)
        XCTAssertFalse(context.hasChanges)
    }

    func testFutureDayDoesNotSaveTheContext() throws {
        let today: PhysicalProgressDay = try makeDay()
        let future: PhysicalProgressDay = try makeDay(2026, 3, 16)
        let now: Date = try noon(on: today)
        var saveCount: Int = 0

        XCTAssertThrowsError(
            try PhysicalProgressService.createEntry(
                for: future,
                now: now,
                in: context,
                save: { _, _ in
                    saveCount += 1
                    return true
                }
            )
        ) { (error: Error) in
            XCTAssertEqual(
                error as? PhysicalProgressError,
                .futureDateNotAllowed(dayKey: future.key)
            )
        }

        XCTAssertEqual(saveCount, 0)
        XCTAssertFalse(context.hasChanges)
    }

    func testCreationDayValidationRejectsAnUndeterminedCurrentDay() throws {
        let day: PhysicalProgressDay = try makeDay()

        XCTAssertThrowsError(
            try PhysicalProgressService.ensureCreationDayIsNotFuture(day, currentDay: nil)
        ) { (error: Error) in
            XCTAssertEqual(
                error as? PhysicalProgressError,
                .unableToDetermineCurrentDay
            )
            XCTAssertEqual(
                (error as? PhysicalProgressError)?.errorDescription,
                "No se pudo determinar el día actual del dispositivo. Por seguridad, no se ha creado el registro."
            )
        }
    }

    func testCreationDayValidationAllowsPastAndToday() throws {
        let today: PhysicalProgressDay = try makeDay()
        let past: PhysicalProgressDay = try makeDay(2026, 3, 14)

        XCTAssertNoThrow(
            try PhysicalProgressService.ensureCreationDayIsNotFuture(past, currentDay: today)
        )
        XCTAssertNoThrow(
            try PhysicalProgressService.ensureCreationDayIsNotFuture(today, currentDay: today)
        )
    }

    func testEntriesAreListedInDayOrder() throws {
        _ = try PhysicalProgressService.createEntry(for: try makeDay(2026, 3, 15), in: context)
        _ = try PhysicalProgressService.createEntry(for: try makeDay(2026, 3, 13), in: context)
        _ = try PhysicalProgressService.createEntry(for: try makeDay(2026, 3, 14), in: context)

        let keys: [Int] = try PhysicalProgressService.entries(in: context).map { (entry: PhysicalProgressEntry) -> Int in
            return entry.dayKey
        }

        XCTAssertEqual(keys, [20260313, 20260314, 20260315])
    }

    func testDayIdentityDoesNotShiftWithTheTimeZone() throws {
        let madrid: TimeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Madrid"))
        let tokyo: TimeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))

        var madridCalendar: Calendar = Calendar(identifier: .gregorian)
        madridCalendar.timeZone = madrid
        var tokyoCalendar: Calendar = Calendar(identifier: .gregorian)
        tokyoCalendar.timeZone = tokyo

        let instants: [Date] = [
            try XCTUnwrap(madridCalendar.date(from: DateComponents(year: 2026, month: 3, day: 15, hour: 0, minute: 5))),
            try XCTUnwrap(madridCalendar.date(from: DateComponents(year: 2026, month: 3, day: 15, hour: 12, minute: 0))),
            try XCTUnwrap(madridCalendar.date(from: DateComponents(year: 2026, month: 3, day: 15, hour: 23, minute: 55)))
        ]

        for instant in instants {
            let day: PhysicalProgressDay = try XCTUnwrap(
                PhysicalProgressDay(date: instant, calendar: madridCalendar)
            )
            XCTAssertEqual(day.key, 20260315)
            XCTAssertEqual(day.keyText, "20260315")

            // El mismo día, reconstruido en otra zona, conserva su identidad.
            let tokyoDate: Date = try XCTUnwrap(day.date(in: tokyoCalendar))
            let roundTrip: PhysicalProgressDay = try XCTUnwrap(
                PhysicalProgressDay(date: tokyoDate, calendar: tokyoCalendar)
            )
            XCTAssertEqual(roundTrip, day)
            XCTAssertEqual(roundTrip.key, 20260315)
        }
    }

    func testDayUsesTheSameCalendarConventionAsProgress() throws {
        let instant: Date = Date(timeIntervalSince1970: 1_700_000_000)
        let components: DateComponents = WorkoutDayCalendar.calendar
            .dateComponents([.year, .month, .day], from: instant)
        let year: Int = try XCTUnwrap(components.year)
        let month: Int = try XCTUnwrap(components.month)
        let dayValue: Int = try XCTUnwrap(components.day)

        let day: PhysicalProgressDay = try XCTUnwrap(PhysicalProgressDay(date: instant))

        XCTAssertEqual(day.year, year)
        XCTAssertEqual(day.month, month)
        XCTAssertEqual(day.day, dayValue)
        XCTAssertEqual(day.key, year * 10_000 + month * 100 + dayValue)
    }

    func testInvalidCalendarDaysCannotBeConstructed() {
        XCTAssertNil(PhysicalProgressDay(year: 2026, month: 2, day: 30))
        XCTAssertNil(PhysicalProgressDay(year: 2025, month: 2, day: 29))
        XCTAssertNil(PhysicalProgressDay(year: 2026, month: 13, day: 1))
        XCTAssertNil(PhysicalProgressDay(year: 2026, month: 0, day: 10))
        XCTAssertNil(PhysicalProgressDay(year: 2026, month: 4, day: 31))
        XCTAssertNil(PhysicalProgressDay(key: 20260230))
        XCTAssertNil(PhysicalProgressDay(key: 0))
        XCTAssertNotNil(PhysicalProgressDay(year: 2024, month: 2, day: 29))
    }

    // MARK: - B. Nota

    func testNotesStartEmptyAndCanBeModifiedAndPersisted() throws {
        let entry: PhysicalProgressEntry = try makeEntry()
        XCTAssertEqual(entry.notes, "")

        let now: Date = Date(timeIntervalSince1970: 1_780_000_500)
        try PhysicalProgressService.setNotes("Semana 1 · inicio", on: entry, now: now, in: context)

        XCTAssertEqual(entry.notes, "Semana 1 · inicio")
        XCTAssertEqual(entry.updatedAt, now)
        XCTAssertEqual(try reopenedEntry().notes, "Semana 1 · inicio")

        // La nota también se puede borrar.
        try PhysicalProgressService.setNotes("", on: entry, in: context)
        XCTAssertEqual(try reopenedEntry().notes, "")
    }

    // MARK: - C. Medidas corporales

    func testPartialMeasurementsKeepEmptyFieldsEmpty() throws {
        var measurements: PhysicalProgressMeasurements = PhysicalProgressMeasurements()
        measurements.weightKg = 82.4
        measurements.waistCm = 80.25

        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: try makeDay(),
            measurements: measurements,
            in: context
        )

        XCTAssertEqual(entry.weightKg, 82.4)
        XCTAssertEqual(entry.waistCm, 80.25)
        XCTAssertNil(entry.chestCm)
        XCTAssertNil(entry.leftCalfCm)
        XCTAssertFalse(entry.measurements.isEmpty)

        let stored: PhysicalProgressEntry = try reopenedEntry()
        XCTAssertEqual(stored.measurements, measurements)
        XCTAssertNil(stored.chestCm)
        // Un campo vacío no se convierte en cero.
        XCTAssertNotEqual(stored.chestCm, 0.0)
        XCTAssertNil(stored.leftThighCm)
    }

    func testAllMeasurementFieldsArePersistedWithDecimals() throws {
        let measurements: PhysicalProgressMeasurements = PhysicalProgressMeasurements(
            weightKg: 82.45,
            chestCm: 101.5,
            waistCm: 80.2,
            hipsCm: 95.35,
            leftArmCm: 36.1,
            rightArmCm: 36.4,
            leftThighCm: 58.3,
            rightThighCm: 58.65,
            leftCalfCm: 38.2,
            rightCalfCm: 38.4
        )

        _ = try PhysicalProgressService.createEntry(
            for: try makeDay(),
            measurements: measurements,
            in: context
        )

        let stored: PhysicalProgressEntry = try reopenedEntry()
        XCTAssertEqual(stored.measurements, measurements)
        XCTAssertEqual(stored.weightKg, 82.45)
        XCTAssertEqual(stored.rightThighCm, 58.65)
    }

    func testAnEntryCanContainOnlyMeasurements() throws {
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: try makeDay(),
            measurements: PhysicalProgressMeasurements(weightKg: 80.0),
            in: context
        )

        XCTAssertEqual(entry.notes, "")
        XCTAssertTrue(entry.photos.isEmpty)
        XCTAssertFalse(entry.measurements.isEmpty)
        XCTAssertEqual(entry.measurements.weightKg, 80.0)
        XCTAssertNil(entry.measurements.chestCm)

        let stored: PhysicalProgressEntry = try reopenedEntry()
        XCTAssertEqual(stored.measurements, PhysicalProgressMeasurements(weightKg: 80.0))
    }

    func testMeasurementsCanBeClearedBackToEmpty() throws {
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: try makeDay(),
            measurements: PhysicalProgressMeasurements(weightKg: 82.5, chestCm: 101.0),
            in: context
        )

        try PhysicalProgressService.setMeasurements(.empty, on: entry, in: context)

        let stored: PhysicalProgressEntry = try reopenedEntry()
        XCTAssertTrue(stored.measurements.isEmpty)
        XCTAssertNil(stored.weightKg)
        XCTAssertNil(stored.chestCm)
        XCTAssertNotEqual(stored.weightKg, 0.0)
    }

    func testInvalidMeasurementsAreRejectedAndNothingIsCreated() throws {
        var measurements: PhysicalProgressMeasurements = PhysicalProgressMeasurements()
        measurements.weightKg = .nan

        XCTAssertThrowsError(
            try PhysicalProgressService.createEntry(
                for: try makeDay(),
                measurements: measurements,
                in: context
            )
        ) { (error: Error) in
            XCTAssertEqual(error as? PhysicalProgressError, .invalidMeasurements(["weightKg"]))
        }

        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 0)
    }

    func testInvalidMeasurementsDoNotModifyAnExistingEntry() throws {
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: try makeDay(),
            measurements: PhysicalProgressMeasurements(weightKg: 80.0),
            in: context
        )

        var invalid: PhysicalProgressMeasurements = PhysicalProgressMeasurements()
        invalid.weightKg = 80.0
        invalid.waistCm = -2.0

        XCTAssertThrowsError(
            try PhysicalProgressService.setMeasurements(invalid, on: entry, in: context)
        ) { (error: Error) in
            XCTAssertEqual(error as? PhysicalProgressError, .invalidMeasurements(["waistCm"]))
        }

        let stored: PhysicalProgressEntry = try reopenedEntry()
        XCTAssertEqual(stored.weightKg, 80.0)
        XCTAssertNil(stored.waistCm)
    }

    // MARK: - D. Guardados fallidos

    func testAFailedSaveDoesNotLeaveAnEntry() throws {
        XCTAssertThrowsError(
            try PhysicalProgressService.createEntry(
                for: try makeDay(),
                in: context,
                save: failingSave
            )
        ) { (error: Error) in
            XCTAssertEqual(error as? PhysicalProgressError, .saveFailed)
        }

        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 0)
    }

    func testAFailedNotesSaveKeepsTheStoredNote() throws {
        let entry: PhysicalProgressEntry = try makeEntry(notes: "Original")

        XCTAssertThrowsError(
            try PhysicalProgressService.setNotes("Otra", on: entry, in: context, save: failingSave)
        ) { (error: Error) in
            XCTAssertEqual(error as? PhysicalProgressError, .saveFailed)
        }

        XCTAssertEqual(try reopenedEntry().notes, "Original")
        XCTAssertFalse(context.hasChanges)
    }

    func testNotesAndMeasurementsAreSavedTogether() throws {
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: try makeDay(),
            notes: "Original",
            measurements: PhysicalProgressMeasurements(weightKg: 80.0),
            in: context
        )
        let now: Date = Date(timeIntervalSince1970: 1_780_001_000)

        try PhysicalProgressService.setNotesAndMeasurements(
            "Actualizada",
            measurements: PhysicalProgressMeasurements(weightKg: 81.5, waistCm: 79.0),
            on: entry,
            now: now,
            in: context
        )

        let stored: PhysicalProgressEntry = try reopenedEntry()
        XCTAssertEqual(stored.notes, "Actualizada")
        XCTAssertEqual(stored.weightKg, 81.5)
        XCTAssertEqual(stored.waistCm, 79.0)
        XCTAssertNil(stored.chestCm)
        XCTAssertEqual(stored.updatedAt, now)
    }

    func testAFailedCombinedSaveKeepsBothStoredValues() throws {
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: try makeDay(),
            notes: "Original",
            measurements: PhysicalProgressMeasurements(weightKg: 80.0),
            in: context
        )

        XCTAssertThrowsError(
            try PhysicalProgressService.setNotesAndMeasurements(
                "No debe quedar",
                measurements: PhysicalProgressMeasurements(weightKg: 99.0),
                on: entry,
                in: context,
                save: failingSave
            )
        ) { (error: Error) in
            XCTAssertEqual(error as? PhysicalProgressError, .saveFailed)
        }

        let stored: PhysicalProgressEntry = try reopenedEntry()
        XCTAssertEqual(stored.notes, "Original")
        XCTAssertEqual(stored.weightKg, 80.0)
        XCTAssertNil(stored.waistCm)
        XCTAssertFalse(context.hasChanges)
    }

    // MARK: - E. Fotografías

    func testAnEntryCanHoldSeveralPhotos() throws {
        let entry: PhysicalProgressEntry = try makeEntry()

        for (index, category) in [
            (UInt8(1), PhysicalProgressPhotoCategory.frontal),
            (UInt8(2), PhysicalProgressPhotoCategory.lateral),
            (UInt8(3), PhysicalProgressPhotoCategory.back)
        ] {
            _ = try PhysicalProgressService.addPhoto(
                data: payload(index),
                category: category,
                to: entry,
                storage: storage,
                in: context
            )
        }

        let stored: PhysicalProgressEntry = try reopenedEntry()
        XCTAssertEqual(stored.photos.count, 3)
        XCTAssertEqual(try storage.storedFileNames().count, 3)

        // La relación es bidireccional y cada fotografía apunta a su registro.
        for photo in stored.photos {
            XCTAssertEqual(photo.entry?.id, stored.id)
            XCTAssertTrue(storage.fileExists(fileName: photo.fileName))
        }
    }

    func testSeveralPhotosOfTheSameCategoryAreAllowed() throws {
        let entry: PhysicalProgressEntry = try makeEntry()

        for index in [UInt8(1), UInt8(2)] {
            _ = try PhysicalProgressService.addPhoto(
                data: payload(index),
                category: .frontal,
                to: entry,
                storage: storage,
                in: context
            )
        }
        _ = try PhysicalProgressService.addPhoto(
            data: payload(3),
            category: .lateral,
            to: entry,
            storage: storage,
            in: context
        )

        let stored: PhysicalProgressEntry = try reopenedEntry()
        XCTAssertEqual(stored.photos.count, 3)
        XCTAssertEqual(stored.photosOfCategory(.frontal).count, 2)
        XCTAssertEqual(stored.photosOfCategory(.lateral).count, 1)
        XCTAssertTrue(stored.photosOfCategory(.back).isEmpty)
    }

    func testPhotosHaveIndependentIdentityAndFileName() throws {
        let entry: PhysicalProgressEntry = try makeEntry()

        let first: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(1),
            category: .frontal,
            to: entry,
            storage: storage,
            in: context
        )
        let second: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(1),
            category: .frontal,
            to: entry,
            storage: storage,
            in: context
        )

        XCTAssertNotEqual(first.id, second.id)
        XCTAssertNotEqual(first.fileName, second.fileName)
        XCTAssertEqual(try storage.storedFileNames().count, 2)
    }

    func testPhotoMetadataSurvivesAReopenedContext() throws {
        let entry: PhysicalProgressEntry = try makeEntry()
        let addedAt: Date = Date(timeIntervalSince1970: 1_780_001_000)

        let frontal: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(1),
            category: .frontal,
            to: entry,
            storage: storage,
            addedAt: addedAt,
            in: context
        )
        let back: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(2),
            category: .back,
            to: entry,
            storage: storage,
            in: context
        )
        let frontalID: UUID = frontal.id
        let frontalName: String = frontal.fileName
        let backID: UUID = back.id

        let stored: PhysicalProgressEntry = try reopenedEntry()
        XCTAssertEqual(stored.photos.count, 2)
        XCTAssertEqual(Set(stored.photos.map { (photo: PhysicalProgressPhoto) -> UUID in return photo.id }), Set([frontalID, backID]))

        let storedFrontal: PhysicalProgressPhoto = try XCTUnwrap(
            stored.photos.first { (photo: PhysicalProgressPhoto) -> Bool in
                return photo.id == frontalID
            }
        )
        XCTAssertEqual(storedFrontal.category, .frontal)
        XCTAssertEqual(storedFrontal.categoryRaw, "frontal")
        XCTAssertEqual(storedFrontal.fileName, frontalName)
        XCTAssertEqual(storedFrontal.addedAt, addedAt)
        XCTAssertEqual(storedFrontal.entry?.id, stored.id)
        XCTAssertEqual(try storage.loadData(fileName: frontalName), payload(1))
    }

    func testTheRequiredCategoriesAreAvailable() {
        XCTAssertEqual(
            PhysicalProgressPhotoCategory.allCases.map { (category: PhysicalProgressPhotoCategory) -> String in
                return category.title
            },
            ["FRONTAL", "LATERAL", "ESPALDA", "LIBRE"]
        )
        XCTAssertEqual(
            Set(PhysicalProgressPhotoCategory.allCases.map { (category: PhysicalProgressPhotoCategory) -> String in
                return category.rawValue
            }),
            Set(["frontal", "lateral", "back", "free"])
        )
    }

    func testAnUnknownCategoryIsNotSilentlyReclassified() throws {
        let entry: PhysicalProgressEntry = try makeEntry()
        let photo: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(1),
            category: .free,
            to: entry,
            storage: storage,
            in: context
        )

        photo.categoryRaw = "categoria_futura"
        try context.save()

        XCTAssertNil(photo.category)

        let reopened: ModelContext = ModelContext(container)
        let stored: PhysicalProgressPhoto = try XCTUnwrap(
            try reopened.fetch(FetchDescriptor<PhysicalProgressPhoto>()).first
        )
        XCTAssertEqual(stored.categoryRaw, "categoria_futura")
        XCTAssertNil(stored.category)
    }

    func testAFailedPhotoSaveLeavesNoFileAndNoMetadata() throws {
        let entry: PhysicalProgressEntry = try makeEntry()
        XCTAssertTrue(try storage.storedFileNames().isEmpty)

        XCTAssertThrowsError(
            try PhysicalProgressService.addPhoto(
                data: payload(1),
                category: .frontal,
                to: entry,
                storage: storage,
                in: context,
                save: failingSave
            )
        ) { (error: Error) in
            XCTAssertEqual(error as? PhysicalProgressError, .saveFailed)
        }

        XCTAssertTrue(try storage.storedFileNames().isEmpty)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 0)
        XCTAssertFalse(context.hasChanges)
    }

    func testRemovingAPhotoKeepsTheOtherPhotos() throws {
        let entry: PhysicalProgressEntry = try makeEntry()
        let first: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(1),
            category: .frontal,
            to: entry,
            storage: storage,
            in: context
        )
        let second: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(2),
            category: .lateral,
            to: entry,
            storage: storage,
            in: context
        )
        let firstID: UUID = first.id
        let firstName: String = first.fileName
        let secondID: UUID = second.id
        let secondName: String = second.fileName

        let removal: PhysicalProgressPhotoRemoval = try PhysicalProgressService.removePhoto(
            first,
            in: context,
            storage: storage
        )

        XCTAssertEqual(removal.photoID, firstID)
        XCTAssertEqual(removal.fileName, firstName)
        XCTAssertTrue(removal.fileIsGone)
        XCTAssertFalse(removal.hasOrphanedFile)
        XCTAssertNil(removal.fileRemovalFailure)
        XCTAssertFalse(storage.fileExists(fileName: firstName))
        XCTAssertTrue(storage.fileExists(fileName: secondName))

        let stored: PhysicalProgressEntry = try reopenedEntry()
        XCTAssertEqual(stored.photos.count, 1)
        XCTAssertEqual(stored.photos.first?.id, secondID)
    }

    func testRemovingAPhotoWhoseFileIsMissingRemovesOnlyMetadata() throws {
        // El registro conserva una nota: la baja ya no lo deja vacío y el
        // registro sigue existiendo tras eliminar su única fotografía.
        let entry: PhysicalProgressEntry = try makeEntry(notes: "Se conserva")
        let photo: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(1),
            category: .frontal,
            to: entry,
            storage: storage,
            in: context
        )
        let photoID: UUID = photo.id
        try storage.remove(fileName: photo.fileName)

        let removal: PhysicalProgressPhotoRemoval = try PhysicalProgressService.removePhoto(
            photo,
            in: context,
            storage: storage
        )

        XCTAssertEqual(removal.photoID, photoID)
        XCTAssertTrue(removal.fileIsGone)
        XCTAssertNil(removal.fileRemovalFailure)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 0)
        XCTAssertEqual(try reopenedEntry().photos.count, 0)
    }

    func testAFailedPhotoRemovalSaveKeepsPhotoAndFile() throws {
        let entry: PhysicalProgressEntry = try makeEntry()
        let photo: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(1),
            category: .frontal,
            to: entry,
            storage: storage,
            in: context
        )
        let photoID: UUID = photo.id
        let fileName: String = photo.fileName

        XCTAssertThrowsError(
            try PhysicalProgressService.removePhoto(
                photo,
                in: context,
                storage: storage,
                save: failingSave
            )
        ) { (error: Error) in
            XCTAssertEqual(error as? PhysicalProgressError, .saveFailed)
        }

        // La fotografía y su archivo siguen exactamente igual.
        XCTAssertTrue(storage.fileExists(fileName: fileName))
        let reopened: ModelContext = ModelContext(container)
        let stored: [PhysicalProgressPhoto] = try reopened.fetch(FetchDescriptor<PhysicalProgressPhoto>())
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored.first?.id, photoID)
        XCTAssertEqual(stored.first?.fileName, fileName)
        XCTAssertFalse(context.hasChanges)
    }

    func testRemovingAPhotoNeverDeletesAFileUsedByAnotherPhoto() throws {
        let entry: PhysicalProgressEntry = try makeEntry()
        let first: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(1),
            category: .frontal,
            to: entry,
            storage: storage,
            in: context
        )
        let sharedFileName: String = first.fileName

        // Fila manipulada a mano que comparte el mismo archivo: borrar una
        // fotografía no puede romper la otra.
        context.insert(
            PhysicalProgressPhoto(
                entry: entry,
                category: .free,
                fileName: sharedFileName,
                addedAt: Date()
            )
        )
        try context.save()

        let removal: PhysicalProgressPhotoRemoval = try PhysicalProgressService.removePhoto(
            first,
            in: context,
            storage: storage
        )

        XCTAssertFalse(removal.fileIsGone)
        XCTAssertTrue(removal.hasOrphanedFile)
        XCTAssertNotNil(removal.fileRemovalFailure)
        XCTAssertTrue(storage.fileExists(fileName: sharedFileName))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 1)
    }

    // MARK: - Eliminación sin restricciones (02.4.4)

    func testRemovingTheLastPhotoKeepsAnEntryWithAMeasurement() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 5, 1)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            measurements: PhysicalProgressMeasurements(weightKg: 82.5),
            now: now,
            in: context
        )
        let entryID: UUID = entry.id
        let photo: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(1),
            category: .frontal,
            to: entry,
            storage: storage,
            in: context
        )

        let removal: PhysicalProgressPhotoRemoval = try PhysicalProgressService.removePhoto(
            photo,
            in: context,
            storage: storage
        )

        XCTAssertNil(removal.deletedEntryID)
        XCTAssertFalse(removal.deletedEmptyEntry)
        XCTAssertTrue(removal.fileIsGone)
        XCTAssertTrue(try storage.storedFileNames().isEmpty)

        let stored: PhysicalProgressEntry = try reopenedEntry()
        XCTAssertEqual(stored.id, entryID)
        XCTAssertEqual(stored.photos.count, 0)
        XCTAssertEqual(stored.weightKg, 82.5)
        XCTAssertNil(stored.chestCm)
        // Una medida ausente es nil, nunca cero.
        XCTAssertNotEqual(stored.chestCm, 0.0)
    }

    func testRemovingTheLastPhotoKeepsAnEntryWithANote() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 5, 2)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            notes: "La nota conserva el día",
            now: now,
            in: context
        )
        let photo: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(2),
            category: .lateral,
            to: entry,
            storage: storage,
            in: context
        )

        let removal: PhysicalProgressPhotoRemoval = try PhysicalProgressService.removePhoto(
            photo,
            in: context,
            storage: storage
        )

        XCTAssertNil(removal.deletedEntryID)
        XCTAssertTrue(try storage.storedFileNames().isEmpty)

        let stored: PhysicalProgressEntry = try reopenedEntry()
        XCTAssertEqual(stored.notes, "La nota conserva el día")
        XCTAssertTrue(stored.photos.isEmpty)
        XCTAssertTrue(stored.measurements.isEmpty)
    }

    func testRemovingTheLastPhotoOfAnEntryWithoutOtherContentDeletesTheEntry() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 5, 3)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            now: now,
            in: context
        )
        let entryID: UUID = entry.id
        let photo: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(3),
            category: .back,
            to: entry,
            storage: storage,
            in: context
        )
        let fileName: String = photo.fileName

        let removal: PhysicalProgressPhotoRemoval = try PhysicalProgressService.removePhoto(
            photo,
            in: context,
            storage: storage
        )

        XCTAssertEqual(removal.deletedEntryID, entryID)
        XCTAssertTrue(removal.deletedEmptyEntry)
        XCTAssertTrue(removal.fileIsGone)
        XCTAssertFalse(storage.fileExists(fileName: fileName))
        XCTAssertTrue(try storage.storedFileNames().isEmpty)

        let reopened: ModelContext = ModelContext(container)
        XCTAssertNil(try PhysicalProgressService.entry(for: day, in: reopened))
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 0)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 0)

        // El día queda libre: no se conserva un registro vacío que impida
        // volver a registrar contenido en esa fecha.
        let recreated: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            notes: "Nuevo contenido",
            now: now,
            in: reopened
        )
        XCTAssertEqual(recreated.dayKey, day.key)
    }

    func testAFailedLastPhotoRemovalKeepsTheEntryThePhotoAndTheFile() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 5, 4)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            now: now,
            in: context
        )
        let entryID: UUID = entry.id
        let photo: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(4),
            category: .frontal,
            to: entry,
            storage: storage,
            in: context
        )
        let photoID: UUID = photo.id
        let fileName: String = photo.fileName

        XCTAssertThrowsError(
            try PhysicalProgressService.removePhoto(
                photo,
                in: context,
                storage: storage,
                save: failingSave
            )
        ) { (error: Error) in
            XCTAssertEqual(error as? PhysicalProgressError, .saveFailed)
        }

        // La baja del registro vacío y la de la fotografía comparten guardado:
        // si falla, no queda ni un archivo huérfano ni una referencia rota.
        XCTAssertFalse(context.hasChanges)
        XCTAssertTrue(storage.fileExists(fileName: fileName))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 1)

        let reopened: ModelContext = ModelContext(container)
        let stored: PhysicalProgressEntry = try XCTUnwrap(
            PhysicalProgressService.entry(for: day, in: reopened)
        )
        XCTAssertEqual(stored.id, entryID)
        XCTAssertEqual(stored.photos.count, 1)
        XCTAssertEqual(stored.photos.first?.id, photoID)
        XCTAssertEqual(stored.photos.first?.fileName, fileName)
    }

    func testSavingClearedMeasurementsOnAnEntryWithoutPhotosOrNoteDeletesTheEntry() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 5, 5)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            measurements: PhysicalProgressMeasurements(weightKg: 80.0, waistCm: 84.0),
            now: now,
            in: context
        )

        let update: PhysicalProgressEntryUpdate = try PhysicalProgressService.saveNotesAndMeasurements(
            "",
            measurements: .empty,
            on: entry,
            in: context
        )

        XCTAssertTrue(update.deletedBecauseEmpty)
        XCTAssertEqual(update.dayKey, day.key)

        let reopened: ModelContext = ModelContext(container)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 0)
        XCTAssertNil(try PhysicalProgressService.entry(for: day, in: reopened))
    }

    func testSavingClearedMeasurementsKeepsAnEntryWithAPhoto() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 5, 6)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            measurements: PhysicalProgressMeasurements(weightKg: 81.0, chestCm: 101.0),
            now: now,
            in: context
        )
        let photo: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(6),
            category: .frontal,
            to: entry,
            storage: storage,
            in: context
        )
        let photoID: UUID = photo.id

        let update: PhysicalProgressEntryUpdate = try PhysicalProgressService.saveNotesAndMeasurements(
            "",
            measurements: .empty,
            on: entry,
            in: context
        )

        XCTAssertFalse(update.deletedBecauseEmpty)

        let stored: PhysicalProgressEntry = try reopenedEntry()
        XCTAssertTrue(stored.measurements.isEmpty)
        XCTAssertNil(stored.weightKg)
        XCTAssertNotEqual(stored.weightKg, 0.0)
        XCTAssertNil(stored.chestCm)
        XCTAssertEqual(stored.photos.count, 1)
        XCTAssertEqual(stored.photos.first?.id, photoID)
        XCTAssertEqual(try storage.storedFileNames().count, 1)
    }

    func testSavingClearedMeasurementsKeepsAnEntryWithANote() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 5, 7)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            notes: "Nota que sigue",
            measurements: PhysicalProgressMeasurements(weightKg: 79.0),
            now: now,
            in: context
        )

        let update: PhysicalProgressEntryUpdate = try PhysicalProgressService.saveNotesAndMeasurements(
            "Nota que sigue",
            measurements: .empty,
            on: entry,
            in: context
        )

        XCTAssertFalse(update.deletedBecauseEmpty)

        let stored: PhysicalProgressEntry = try reopenedEntry()
        XCTAssertEqual(stored.notes, "Nota que sigue")
        XCTAssertTrue(stored.measurements.isEmpty)
        XCTAssertNil(stored.weightKg)
        XCTAssertNotEqual(stored.weightKg, 0.0)
    }

    func testSavingAClearedMeasurementKeepsTheOtherFieldsWithoutInventingZero() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 5, 8)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            measurements: PhysicalProgressMeasurements(weightKg: 80.5, waistCm: 84.0),
            now: now,
            in: context
        )
        _ = try PhysicalProgressService.addPhoto(
            data: payload(8),
            category: .frontal,
            to: entry,
            storage: storage,
            in: context
        )

        var cleared: PhysicalProgressMeasurements = entry.measurements
        cleared.weightKg = nil

        let update: PhysicalProgressEntryUpdate = try PhysicalProgressService.saveNotesAndMeasurements(
            entry.notes,
            measurements: cleared,
            on: entry,
            in: context
        )

        XCTAssertFalse(update.deletedBecauseEmpty)

        let stored: PhysicalProgressEntry = try reopenedEntry()
        XCTAssertNil(stored.weightKg)
        XCTAssertNotEqual(stored.weightKg, 0.0)
        XCTAssertEqual(stored.waistCm, 84.0)
        XCTAssertNil(stored.chestCm)
        XCTAssertNotEqual(stored.chestCm, 0.0)
        XCTAssertEqual(stored.photos.count, 1)
    }

    func testRemovingEveryPhotoAndMeasurementLeavesNoEmptyEntry() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 5, 9)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            measurements: PhysicalProgressMeasurements(weightKg: 80.0),
            now: now,
            in: context
        )
        let first: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(9),
            category: .frontal,
            to: entry,
            storage: storage,
            in: context
        )
        let second: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(10),
            category: .back,
            to: entry,
            storage: storage,
            in: context
        )

        // Con dos fotografías, la primera baja conserva el registro.
        let firstRemoval: PhysicalProgressPhotoRemoval = try PhysicalProgressService.removePhoto(
            first,
            in: context,
            storage: storage
        )
        XCTAssertNil(firstRemoval.deletedEntryID)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 1)

        let secondRemoval: PhysicalProgressPhotoRemoval = try PhysicalProgressService.removePhoto(
            second,
            in: context,
            storage: storage
        )
        XCTAssertNil(secondRemoval.deletedEntryID)

        // La medida todavía conserva el día; al vaciarla, el registro se
        // elimina porque ya no queda ningún contenido.
        let update: PhysicalProgressEntryUpdate = try PhysicalProgressService.saveNotesAndMeasurements(
            "",
            measurements: .empty,
            on: entry,
            in: context
        )
        XCTAssertTrue(update.deletedBecauseEmpty)

        let reopened: ModelContext = ModelContext(container)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 0)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 0)
        XCTAssertTrue(try storage.storedFileNames().isEmpty)
    }

    func testAFailedEmptyEntrySaveKeepsTheMeasurementsAndTheEntry() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 5, 10)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            notes: "Original",
            measurements: PhysicalProgressMeasurements(weightKg: 80.5),
            now: now,
            in: context
        )

        XCTAssertThrowsError(
            try PhysicalProgressService.saveNotesAndMeasurements(
                "",
                measurements: .empty,
                on: entry,
                in: context,
                save: failingSave
            )
        ) { (error: Error) in
            XCTAssertEqual(error as? PhysicalProgressError, .saveFailed)
        }

        XCTAssertFalse(context.hasChanges)

        let stored: PhysicalProgressEntry = try reopenedEntry()
        XCTAssertEqual(stored.notes, "Original")
        XCTAssertEqual(stored.weightKg, 80.5)
        XCTAssertNil(stored.waistCm)
    }

    // MARK: - F. Coherencia archivos ↔ metadatos

    func testAuditReportsAConsistentEntry() throws {
        let entry: PhysicalProgressEntry = try makeEntry()
        for index in [UInt8(1), UInt8(2)] {
            _ = try PhysicalProgressService.addPhoto(
                data: payload(index),
                category: .frontal,
                to: entry,
                storage: storage,
                in: context
            )
        }

        let audit: PhysicalProgressStorageAudit = try PhysicalProgressService.auditFiles(
            in: context,
            storage: storage
        )

        XCTAssertTrue(audit.isConsistent)
        XCTAssertTrue(audit.missingFiles.isEmpty)
        XCTAssertTrue(audit.orphanedFileNames.isEmpty)
    }

    func testAuditDetectsMissingAndOrphanedFiles() throws {
        let entry: PhysicalProgressEntry = try makeEntry()
        let photo: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(1),
            category: .frontal,
            to: entry,
            storage: storage,
            in: context
        )
        let photoID: UUID = photo.id
        let fileName: String = photo.fileName

        // Metadato sin archivo.
        try storage.remove(fileName: fileName)
        // Archivo sin metadato.
        let orphanName: String = try storage.save(data: payload(9), fileExtension: "jpg")

        let audit: PhysicalProgressStorageAudit = try PhysicalProgressService.auditFiles(
            in: context,
            storage: storage
        )

        XCTAssertFalse(audit.isConsistent)
        XCTAssertEqual(
            audit.missingFiles,
            [PhysicalProgressMissingPhotoFile(photoID: photoID, fileName: fileName)]
        )
        XCTAssertEqual(audit.orphanedFileNames, [orphanName])
    }

    // MARK: - H. Gestión completa de registros y fotografías (02.2)

    // MARK: Sustitución de una fotografía

    func testReplacingAPhotoKeepsItsIdentityCategoryEntryAndDate() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 3, 10)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            notes: "Nota del día",
            now: now,
            in: context
        )
        let addedAt: Date = Date(timeIntervalSince1970: 1_700_000_000)
        let photo: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(1),
            category: .lateral,
            to: entry,
            storage: storage,
            addedAt: addedAt,
            in: context
        )
        let photoID: UUID = photo.id
        let previousName: String = photo.fileName

        let replacement: PhysicalProgressPhotoReplacement = try PhysicalProgressService.replacePhoto(
            photo,
            data: payload(9),
            storage: storage,
            now: now,
            in: context
        )

        XCTAssertEqual(replacement.photoID, photoID)
        XCTAssertEqual(replacement.previousFileName, previousName)
        XCTAssertNotEqual(replacement.newFileName, previousName)
        XCTAssertTrue(replacement.previousFileIsGone)
        XCTAssertFalse(replacement.previousFileRetainedBecauseReferenced)
        XCTAssertNil(replacement.previousFileCleanupFailure)
        XCTAssertFalse(replacement.hasOrphanedFile)

        // Identidad, categoría, fecha de incorporación y registro intactos.
        XCTAssertEqual(photo.id, photoID)
        XCTAssertEqual(photo.category, .lateral)
        XCTAssertEqual(photo.categoryRaw, "lateral")
        XCTAssertEqual(photo.addedAt, addedAt)
        XCTAssertEqual(photo.entry?.id, entry.id)
        XCTAssertEqual(photo.fileName, replacement.newFileName)
        XCTAssertEqual(entry.day, day)
        XCTAssertEqual(entry.notes, "Nota del día")

        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 1)
        XCTAssertEqual(try storage.storedFileNames(), [replacement.newFileName])
        XCTAssertEqual(try storage.loadData(fileName: replacement.newFileName), payload(9))
        XCTAssertFalse(storage.fileExists(fileName: previousName))
    }

    func testReplacingAPhotoWritesTheNewFileBeforeTouchingThePreviousOne() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 3, 11)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            now: now,
            in: context
        )
        let photo: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(1),
            category: .frontal,
            to: entry,
            storage: storage,
            in: context
        )
        let previousName: String = photo.fileName

        var previousExistedDuringSave: Bool = false
        var newExistedDuringSave: Bool = false
        var savedName: String? = nil

        let replacement: PhysicalProgressPhotoReplacement = try PhysicalProgressService.replacePhoto(
            photo,
            data: payload(7),
            storage: storage,
            now: now,
            in: context,
            save: { (context: ModelContext, operation: String) -> Bool in
                previousExistedDuringSave = storage.fileExists(fileName: previousName)
                newExistedDuringSave = storage.fileExists(fileName: photo.fileName)
                savedName = photo.fileName
                return PersistenceService.saveOrRollback(context, operation: operation)
            }
        )

        // Al guardar, las dos imágenes existen y la entidad ya apunta a la nueva.
        XCTAssertTrue(previousExistedDuringSave)
        XCTAssertTrue(newExistedDuringSave)
        XCTAssertEqual(savedName, replacement.newFileName)

        // El archivo anterior solo desaparece después del guardado confirmado.
        XCTAssertFalse(storage.fileExists(fileName: previousName))
        XCTAssertTrue(storage.fileExists(fileName: replacement.newFileName))
    }

    func testReplacingAPhotoKeepsThePreviousFileWhenTheNewWriteFails() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 3, 12)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            now: now,
            in: context
        )
        let photo: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(2),
            category: .back,
            to: entry,
            storage: storage,
            in: context
        )
        let previousName: String = photo.fileName

        // Una raíz que es un archivo: el servicio no puede preparar el directorio.
        let brokenPath: URL = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhysicalProgressBrokenRoot-\(UUID().uuidString)", isDirectory: false)
        try Data([0x00]).write(to: brokenPath)
        defer { try? FileManager.default.removeItem(at: brokenPath) }
        let brokenStorage: PhysicalProgressPhotoStorageService = PhysicalProgressPhotoStorageService(
            rootDirectory: brokenPath
        )

        XCTAssertThrowsError(
            try PhysicalProgressService.replacePhoto(
                photo,
                data: payload(9),
                storage: brokenStorage,
                now: now,
                in: context
            )
        ) { (error: Error) in
            guard let storageError = error as? PhysicalProgressPhotoStorageError,
                  case .directoryCreationFailed = storageError else {
                return XCTFail("Se esperaba un fallo al preparar el directorio, no \(error).")
            }
        }

        XCTAssertEqual(photo.fileName, previousName)
        XCTAssertEqual(photo.category, .back)
        XCTAssertTrue(storage.fileExists(fileName: previousName))
        XCTAssertEqual(try storage.loadData(fileName: previousName), payload(2))
        XCTAssertEqual(try storage.storedFileNames(), [previousName])
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 1)
        XCTAssertFalse(context.hasChanges)
    }

    func testReplacingAPhotoRestoresThePreviousFileWhenSavingFails() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 3, 13)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            now: now,
            in: context
        )
        let photo: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(3),
            category: .lateral,
            to: entry,
            storage: storage,
            in: context
        )
        let photoID: UUID = photo.id
        let previousName: String = photo.fileName

        XCTAssertThrowsError(
            try PhysicalProgressService.replacePhoto(
                photo,
                data: payload(8),
                storage: storage,
                now: now,
                in: context,
                save: failingSave
            )
        ) { (error: Error) in
            XCTAssertEqual(error as? PhysicalProgressError, .saveFailed)
        }

        // La fotografía anterior y su archivo siguen exactamente igual.
        XCTAssertEqual(try storage.storedFileNames(), [previousName])
        XCTAssertTrue(storage.fileExists(fileName: previousName))
        XCTAssertEqual(try storage.loadData(fileName: previousName), payload(3))

        let reopened: ModelContext = ModelContext(container)
        let stored: PhysicalProgressPhoto = try XCTUnwrap(
            try reopened.fetch(FetchDescriptor<PhysicalProgressPhoto>()).first
        )
        XCTAssertEqual(stored.id, photoID)
        XCTAssertEqual(stored.fileName, previousName)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 1)
        XCTAssertFalse(context.hasChanges)
    }

    func testReplacingAPhotoLeavesOtherPhotosUntouched() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 3, 14)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            now: now,
            in: context
        )
        let first: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(1),
            category: .frontal,
            to: entry,
            storage: storage,
            in: context
        )
        let second: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(2),
            category: .back,
            to: entry,
            storage: storage,
            in: context
        )
        let secondID: UUID = second.id
        let secondName: String = second.fileName

        _ = try PhysicalProgressService.replacePhoto(
            first,
            data: payload(9),
            storage: storage,
            now: now,
            in: context
        )

        XCTAssertEqual(second.id, secondID)
        XCTAssertEqual(second.category, .back)
        XCTAssertEqual(second.fileName, secondName)
        XCTAssertEqual(try storage.loadData(fileName: secondName), payload(2))
        XCTAssertEqual(try storage.storedFileNames().count, 2)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 2)
        XCTAssertEqual(entry.photos.count, 2)
    }

    func testReplacingAPhotoReportsAnOldFileThatCannotBeRemoved() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 3, 15)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            now: now,
            in: context
        )
        let photo: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(4),
            category: .free,
            to: entry,
            storage: storage,
            in: context
        )
        let previousName: String = photo.fileName

        let replacement: PhysicalProgressPhotoReplacement = try PhysicalProgressService.replacePhoto(
            photo,
            data: payload(9),
            storage: storage,
            now: now,
            in: context,
            removeFile: { (_: PhysicalProgressPhotoStorageService, _: String) throws -> Bool in
                throw NSError(
                    domain: "PhysicalProgressPersistenceTests",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Limpieza simulada"]
                )
            }
        )

        // La sustitución queda guardada; solo falla la limpieza del anterior.
        XCTAssertEqual(photo.fileName, replacement.newFileName)
        XCTAssertFalse(replacement.previousFileIsGone)
        XCTAssertFalse(replacement.previousFileRetainedBecauseReferenced)
        XCTAssertNotNil(replacement.previousFileCleanupFailure)
        XCTAssertTrue(replacement.hasOrphanedFile)
        XCTAssertTrue(storage.fileExists(fileName: previousName))
        XCTAssertTrue(storage.fileExists(fileName: replacement.newFileName))
        XCTAssertEqual(try storage.loadData(fileName: replacement.newFileName), payload(9))
    }

    func testReplacingAPhotoKeepsAFileSharedWithAnotherPhoto() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 3, 16)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            now: now,
            in: context
        )
        let photo: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(5),
            category: .frontal,
            to: entry,
            storage: storage,
            in: context
        )
        let sharedName: String = photo.fileName

        // Fila manipulada que comparte el archivo: no se puede borrar.
        context.insert(
            PhysicalProgressPhoto(
                entry: entry,
                category: .free,
                fileName: sharedName,
                addedAt: now
            )
        )
        try context.save()

        let replacement: PhysicalProgressPhotoReplacement = try PhysicalProgressService.replacePhoto(
            photo,
            data: payload(9),
            storage: storage,
            now: now,
            in: context
        )

        XCTAssertFalse(replacement.previousFileIsGone)
        XCTAssertTrue(replacement.previousFileRetainedBecauseReferenced)
        XCTAssertNil(replacement.previousFileCleanupFailure)
        XCTAssertFalse(replacement.hasOrphanedFile)
        XCTAssertTrue(storage.fileExists(fileName: sharedName))
        XCTAssertEqual(try storage.storedFileNames().count, 2)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 2)
    }

    // MARK: Eliminación individual (contenido conservado)

    func testRemovingAPhotoKeepsMeasurementsNotesAndTheEntry() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 3, 9)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            notes: "Nota que sigue",
            measurements: PhysicalProgressMeasurements(weightKg: 80.0, waistCm: 83.5),
            now: now,
            in: context
        )
        let entryID: UUID = entry.id
        let photo: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(1),
            category: .frontal,
            to: entry,
            storage: storage,
            in: context
        )
        let photoID: UUID = photo.id

        let removal: PhysicalProgressPhotoRemoval = try PhysicalProgressService.removePhoto(
            photo,
            in: context,
            storage: storage
        )

        XCTAssertEqual(removal.photoID, photoID)
        XCTAssertTrue(removal.fileIsGone)
        XCTAssertTrue(try storage.storedFileNames().isEmpty)

        let stored: PhysicalProgressEntry = try reopenedEntry()
        XCTAssertEqual(stored.id, entryID)
        XCTAssertEqual(stored.notes, "Nota que sigue")
        XCTAssertEqual(stored.weightKg, 80.0)
        XCTAssertEqual(stored.waistCm, 83.5)
        XCTAssertEqual(stored.photos.count, 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 0)
    }

    // MARK: Borrado completo de un registro

    func testDeletingAnEntryRemovesItsPhotosMeasurementsNotesAndFiles() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 3, 10)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            notes: "Se elimina",
            measurements: PhysicalProgressMeasurements(weightKg: 80.0, waistCm: 82.0),
            now: now,
            in: context
        )
        let entryID: UUID = entry.id
        let first: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(1),
            category: .frontal,
            to: entry,
            storage: storage,
            in: context
        )
        let second: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(2),
            category: .back,
            to: entry,
            storage: storage,
            in: context
        )
        let names: Set<String> = Set([first.fileName, second.fileName])

        let result: PhysicalProgressEntryDeletion = try PhysicalProgressService.deleteEntry(
            entry,
            storage: storage,
            in: context
        )

        XCTAssertEqual(result.entryID, entryID)
        XCTAssertEqual(result.dayKey, day.key)
        XCTAssertEqual(result.photoIDs.count, 2)
        XCTAssertEqual(Set(result.fileNames), names)
        XCTAssertEqual(Set(result.removedFileNames), names)
        XCTAssertTrue(result.retainedFileNames.isEmpty)
        XCTAssertTrue(result.orphanedFileNames.isEmpty)
        XCTAssertFalse(result.hasOrphanedFiles)
        XCTAssertTrue(try storage.storedFileNames().isEmpty)

        let reopened: ModelContext = ModelContext(container)
        XCTAssertNil(try PhysicalProgressService.entry(for: day, in: reopened))
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 0)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 0)
    }

    func testDeletingAnEntryWithoutPhotosNeedsNoStorageAndKeepsOtherDays() throws {
        let firstDay: PhysicalProgressDay = try makeDay(2020, 3, 10)
        let secondDay: PhysicalProgressDay = try makeDay(2020, 3, 11)
        let first: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: firstDay,
            notes: "Primero",
            now: try noon(on: firstDay),
            in: context
        )
        let second: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: secondDay,
            notes: "Segundo",
            measurements: PhysicalProgressMeasurements(weightKg: 79.0),
            now: try noon(on: secondDay),
            in: context
        )
        let secondID: UUID = second.id

        let result: PhysicalProgressEntryDeletion = try PhysicalProgressService.deleteEntry(
            first,
            storage: nil,
            in: context
        )

        XCTAssertEqual(result.photoIDs.count, 0)
        XCTAssertTrue(result.fileNames.isEmpty)
        XCTAssertTrue(result.removedFileNames.isEmpty)
        XCTAssertTrue(result.orphanedFileNames.isEmpty)

        let reopened: ModelContext = ModelContext(container)
        XCTAssertNil(try PhysicalProgressService.entry(for: firstDay, in: reopened))
        let stored: PhysicalProgressEntry = try XCTUnwrap(
            PhysicalProgressService.entry(for: secondDay, in: reopened)
        )
        XCTAssertEqual(stored.id, secondID)
        XCTAssertEqual(stored.notes, "Segundo")
        XCTAssertEqual(stored.weightKg, 79.0)
    }

    func testDeletingAnEntryKeepsAFileReferencedByAnotherEntry() throws {
        let firstDay: PhysicalProgressDay = try makeDay(2020, 3, 10)
        let secondDay: PhysicalProgressDay = try makeDay(2020, 3, 11)
        let first: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: firstDay,
            now: try noon(on: firstDay),
            in: context
        )
        let second: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: secondDay,
            now: try noon(on: secondDay),
            in: context
        )
        let photo: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(1),
            category: .frontal,
            to: first,
            storage: storage,
            in: context
        )
        let sharedName: String = photo.fileName

        // Fila manipulada de otro registro que comparte el archivo.
        context.insert(
            PhysicalProgressPhoto(
                entry: second,
                category: .free,
                fileName: sharedName,
                addedAt: Date()
            )
        )
        try context.save()

        let result: PhysicalProgressEntryDeletion = try PhysicalProgressService.deleteEntry(
            first,
            storage: storage,
            in: context
        )

        XCTAssertEqual(result.retainedFileNames, [sharedName])
        XCTAssertTrue(result.removedFileNames.isEmpty)
        XCTAssertTrue(result.orphanedFileNames.isEmpty)
        XCTAssertTrue(storage.fileExists(fileName: sharedName))

        let reopened: ModelContext = ModelContext(container)
        let stored: PhysicalProgressEntry = try XCTUnwrap(
            PhysicalProgressService.entry(for: secondDay, in: reopened)
        )
        XCTAssertEqual(stored.photos.count, 1)
        XCTAssertEqual(stored.photos.first?.fileName, sharedName)
    }

    func testDeletingAnEntryRollsBackWhenSavingFails() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 3, 12)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            notes: "Conservar",
            now: now,
            in: context
        )
        let entryID: UUID = entry.id
        let photo: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(2),
            category: .lateral,
            to: entry,
            storage: storage,
            in: context
        )
        let fileName: String = photo.fileName

        XCTAssertThrowsError(
            try PhysicalProgressService.deleteEntry(
                entry,
                storage: storage,
                in: context,
                save: failingSave
            )
        ) { (error: Error) in
            XCTAssertEqual(error as? PhysicalProgressError, .saveFailed)
        }

        XCTAssertTrue(storage.fileExists(fileName: fileName))
        XCTAssertEqual(try storage.loadData(fileName: fileName), payload(2))
        XCTAssertFalse(context.hasChanges)

        let reopened: ModelContext = ModelContext(container)
        let stored: PhysicalProgressEntry = try XCTUnwrap(
            PhysicalProgressService.entry(for: day, in: reopened)
        )
        XCTAssertEqual(stored.id, entryID)
        XCTAssertEqual(stored.notes, "Conservar")
        XCTAssertEqual(stored.photos.count, 1)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 1)
    }

    func testDeletingAnEntryReportsAFileThatCannotBeRemoved() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 3, 13)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            now: now,
            in: context
        )
        let photo: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(3),
            category: .back,
            to: entry,
            storage: storage,
            in: context
        )
        let fileName: String = photo.fileName

        let result: PhysicalProgressEntryDeletion = try PhysicalProgressService.deleteEntry(
            entry,
            storage: storage,
            in: context,
            removeFile: { (_: PhysicalProgressPhotoStorageService, _: String) throws -> Bool in
                throw NSError(
                    domain: "PhysicalProgressPersistenceTests",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Limpieza simulada"]
                )
            }
        )

        // La baja de los metadatos ya está guardada; el archivo queda declarado.
        XCTAssertEqual(result.orphanedFileNames, [fileName])
        XCTAssertTrue(result.hasOrphanedFiles)
        XCTAssertTrue(result.removedFileNames.isEmpty)
        XCTAssertTrue(storage.fileExists(fileName: fileName))

        let reopened: ModelContext = ModelContext(container)
        XCTAssertNil(try PhysicalProgressService.entry(for: day, in: reopened))
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 0)
    }

    func testDeletingAnEntryDoesNotTouchOtherEntriesFiles() throws {
        let firstDay: PhysicalProgressDay = try makeDay(2020, 3, 10)
        let secondDay: PhysicalProgressDay = try makeDay(2020, 3, 11)
        let first: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: firstDay,
            now: try noon(on: firstDay),
            in: context
        )
        let second: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: secondDay,
            now: try noon(on: secondDay),
            in: context
        )
        let firstPhoto: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(1),
            category: .frontal,
            to: first,
            storage: storage,
            in: context
        )
        let secondPhoto: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(2),
            category: .lateral,
            to: second,
            storage: storage,
            in: context
        )
        let firstFileName: String = firstPhoto.fileName
        let secondID: UUID = secondPhoto.id
        let secondFileName: String = secondPhoto.fileName

        _ = try PhysicalProgressService.deleteEntry(first, storage: storage, in: context)

        XCTAssertFalse(storage.fileExists(fileName: firstFileName))
        XCTAssertTrue(storage.fileExists(fileName: secondFileName))
        XCTAssertEqual(try storage.loadData(fileName: secondFileName), payload(2))

        let reopened: ModelContext = ModelContext(container)
        let stored: PhysicalProgressEntry = try XCTUnwrap(
            PhysicalProgressService.entry(for: secondDay, in: reopened)
        )
        XCTAssertEqual(stored.photos.count, 1)
        XCTAssertEqual(stored.photos.first?.id, secondID)
        XCTAssertEqual(stored.photos.first?.fileName, secondFileName)
    }

    func testDeletingAnEntryWithPhotosWithoutStorageKeepsEverything() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 3, 14)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            now: now,
            in: context
        )
        let entryID: UUID = entry.id
        let photo: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(4),
            category: .free,
            to: entry,
            storage: storage,
            in: context
        )
        let fileName: String = photo.fileName

        XCTAssertThrowsError(
            try PhysicalProgressService.deleteEntry(entry, storage: nil, in: context)
        ) { (error: Error) in
            XCTAssertEqual(error as? PhysicalProgressError, .photoStorageUnavailable)
        }

        XCTAssertTrue(storage.fileExists(fileName: fileName))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 1)
        XCTAssertFalse(context.hasChanges)

        let reopened: ModelContext = ModelContext(container)
        let stored: PhysicalProgressEntry = try XCTUnwrap(
            PhysicalProgressService.entry(for: day, in: reopened)
        )
        XCTAssertEqual(stored.id, entryID)
        XCTAssertEqual(stored.photos.count, 1)
    }

    // MARK: Borrado de medidas

    func testClearingOneMeasurementKeepsPhotosNotesAndTheOtherMeasurements() throws {
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: try makeDay(),
            notes: "Nota intacta",
            measurements: PhysicalProgressMeasurements(weightKg: 80.5, waistCm: 84.0),
            in: context
        )
        _ = try PhysicalProgressService.addPhoto(
            data: payload(1),
            category: .frontal,
            to: entry,
            storage: storage,
            in: context
        )

        var cleared: PhysicalProgressMeasurements = entry.measurements
        cleared.weightKg = nil
        try PhysicalProgressService.setMeasurements(cleared, on: entry, in: context)

        let stored: PhysicalProgressEntry = try reopenedEntry()
        XCTAssertNil(stored.weightKg)
        XCTAssertEqual(stored.waistCm, 84.0)
        XCTAssertEqual(stored.notes, "Nota intacta")
        XCTAssertEqual(stored.photos.count, 1)
        XCTAssertEqual(try storage.storedFileNames().count, 1)
    }

    func testClearingAllMeasurementsKeepsPhotosAndUpdatesTheCalendarIndicator() throws {
        let day: PhysicalProgressDay = try makeDay()
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            notes: "Nota",
            measurements: PhysicalProgressMeasurements(weightKg: 81.0, chestCm: 100.0),
            in: context
        )
        _ = try PhysicalProgressService.addPhoto(
            data: payload(1),
            category: .lateral,
            to: entry,
            storage: storage,
            in: context
        )

        let month: PhysicalProgressMonth = PhysicalProgressMonth(containing: day)
        let before: PhysicalProgressDayIndicator = try XCTUnwrap(
            PhysicalProgressCalendarBuilder.indicators(for: month, entries: [entry])[day.key]
        )
        XCTAssertTrue(before.hasPhotos)
        XCTAssertTrue(before.hasMeasurements)
        XCTAssertTrue(before.hasNote)

        try PhysicalProgressService.setMeasurements(.empty, on: entry, in: context)

        let after: PhysicalProgressDayIndicator = try XCTUnwrap(
            PhysicalProgressCalendarBuilder.indicators(for: month, entries: [entry])[day.key]
        )
        XCTAssertTrue(after.hasPhotos)
        XCTAssertFalse(after.hasMeasurements)
        XCTAssertTrue(after.hasNote)

        let stored: PhysicalProgressEntry = try reopenedEntry()
        XCTAssertTrue(stored.measurements.isEmpty)
        XCTAssertNil(stored.weightKg)
        XCTAssertNotEqual(stored.weightKg, 0.0)
        XCTAssertEqual(stored.notes, "Nota")
        XCTAssertEqual(stored.photos.count, 1)
        XCTAssertEqual(try storage.storedFileNames().count, 1)
    }

    // MARK: - G. Esquema V9 y migración

    func testSchemaV9AddsOnlyThePhysicalProgressEntities() {
        XCTAssertEqual(AppSchemaV8.models.count, 9)
        XCTAssertEqual(AppSchemaV9.models.count, 11)
        XCTAssertEqual(AppSchemaV9.versionIdentifier, Schema.Version(9, 0, 0))
        XCTAssertEqual(AppSchemaV8.versionIdentifier, Schema.Version(8, 0, 0))

        let names: Set<String> = Set(AppSchemaV9.models.map { (model: any PersistentModel.Type) -> String in
            return String(describing: model)
        })
        XCTAssertTrue(names.contains(String(describing: PhysicalProgressEntry.self)))
        XCTAssertTrue(names.contains(String(describing: PhysicalProgressPhoto.self)))

        XCTAssertEqual(AppMigrationPlan.schemas.count, 6)
        XCTAssertEqual(AppMigrationPlan.stages.count, 5)
        XCTAssertEqual(
            AppMigrationPlan.schemas.last.map { (schema: any VersionedSchema.Type) -> String in
                return String(describing: schema)
            },
            Optional(String(describing: AppSchemaV9.self))
        )
    }

    func testSchemaV9ContainerInitialisesAndStoresAnEntry() throws {
        let directory: URL = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhysicalProgressStore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let outcome: StoreBootstrap.Outcome = StoreBootstrap.makeContainer(
            storeURL: directory.appendingPathComponent("default.store")
        )
        let container: ModelContainer = try XCTUnwrap(outcome.container)
        let context: ModelContext = ModelContext(container)
        context.autosaveEnabled = false

        let day: PhysicalProgressDay = try makeDay()
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            notes: "Creado con V9",
            in: context
        )
        XCTAssertEqual(entry.dayKey, day.key)

        let reopened: ModelContext = ModelContext(container)
        let stored: PhysicalProgressEntry = try XCTUnwrap(
            PhysicalProgressService.entry(for: day, in: reopened)
        )
        XCTAssertEqual(stored.id, entry.id)
        XCTAssertEqual(stored.notes, "Creado con V9")
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 1)
    }

    func testV8StoreMigratesToV9WithoutLosingHistory() throws {
        let migrated: MigratedV8Store = try migrateV8StoreToV9()
        defer { try? FileManager.default.removeItem(at: migrated.directory) }

        let context: ModelContext = ModelContext(migrated.container)

        let routines: [Routine] = try context.fetch(FetchDescriptor<Routine>())
        let routine: Routine = try XCTUnwrap(routines.first)
        XCTAssertEqual(routines.count, 1)
        XCTAssertEqual(routine.id, migrated.routineID)
        XCTAssertEqual(routine.name, "PUSH")
        XCTAssertEqual(routine.exercises.count, 1)

        let sessions: [WorkoutSession] = try context.fetch(FetchDescriptor<WorkoutSession>())
        let session: WorkoutSession = try XCTUnwrap(sessions.first)
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(session.id, migrated.sessionID)
        XCTAssertEqual(session.routineName, "PUSH")
        XCTAssertEqual(session.totalVolumeKg, 1_600.0)
        XCTAssertNotNil(session.endDate)

        let logs: [WorkoutSetLog] = try context.fetch(FetchDescriptor<WorkoutSetLog>())
        let log: WorkoutSetLog = try XCTUnwrap(logs.first)
        XCTAssertEqual(logs.count, 1)
        XCTAssertEqual(log.id, migrated.logID)
        XCTAssertEqual(log.weight, 80.0)
        XCTAssertEqual(log.reps, 5)
        XCTAssertEqual(log.exercise?.id, migrated.exerciseID)

        // La identidad rutina ↔ sesión de V8 sobrevive intacta y la
        // funcionalidad nueva empieza vacía.
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<WorkoutSessionRoutineLink>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 0)
    }

    func testAfterMigrationANewEntryCanBeStored() throws {
        let migrated: MigratedV8Store = try migrateV8StoreToV9()
        defer { try? FileManager.default.removeItem(at: migrated.directory) }

        let context: ModelContext = ModelContext(migrated.container)
        context.autosaveEnabled = false
        let day: PhysicalProgressDay = try makeDay(2026, 12, 2)

        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            notes: "Después de migrar",
            measurements: PhysicalProgressMeasurements(weightKg: 81.2),
            in: context
        )

        let reopened: ModelContext = ModelContext(migrated.container)
        let stored: PhysicalProgressEntry = try XCTUnwrap(
            PhysicalProgressService.entry(for: day, in: reopened)
        )
        XCTAssertEqual(stored.id, entry.id)
        XCTAssertEqual(stored.notes, "Después de migrar")
        XCTAssertEqual(stored.weightKg, 81.2)
    }

    // MARK: - Utilidades de migración

    private struct MigratedV8Store {
        let container: ModelContainer
        let directory: URL
        let routineID: UUID
        let sessionID: UUID
        let logID: UUID
        let exerciseID: UUID
    }

    /// Crea un store real con la definición histórica de V8, lo cierra y lo
    /// vuelve a abrir con el contenedor de la app (`AppSchemaV9` + plan de
    /// migración), que es el camino de una instalación existente.
    private func migrateV8StoreToV9() throws -> MigratedV8Store {
        let directory: URL = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhysicalProgressMigration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let storeURL: URL = directory.appendingPathComponent("default.store")

        var routineID: UUID = UUID()
        var sessionID: UUID = UUID()
        var logID: UUID = UUID()
        var exerciseID: UUID = UUID()

        do {
            let schema: Schema = Schema(versionedSchema: AppSchemaV8.self)
            let configuration: ModelConfiguration = ModelConfiguration(url: storeURL)
            let container: ModelContainer = try ModelContainer(
                for: schema,
                configurations: [configuration]
            )
            let context: ModelContext = ModelContext(container)

            let exercise: Exercise = Exercise(name: "Press banca", muscleGroup: .chest)
            context.insert(exercise)

            let routine: Routine = Routine(name: "PUSH", isTemplate: true, exercises: [])
            context.insert(routine)

            let appearance: RoutineExercise = RoutineExercise(
                exercise: exercise,
                defaultSets: 4,
                targetRepsMin: 6,
                targetRepsMax: 8,
                sortOrder: 0,
                defaultWeight: 80.0,
                restSeconds: 120
            )
            context.insert(appearance)
            routine.exercises = [appearance]

            let session: WorkoutSession = WorkoutSession(
                startDate: Date(timeIntervalSince1970: 1_700_000_000),
                endDate: Date(timeIntervalSince1970: 1_700_003_600),
                totalVolumeKg: 1_600.0,
                routineName: "PUSH"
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

            context.insert(
                WorkoutSessionRoutineLink(sessionID: session.id, routineID: routine.id)
            )

            try context.save()

            routineID = routine.id
            sessionID = session.id
            logID = log.id
            exerciseID = exercise.id
        }

        let outcome: StoreBootstrap.Outcome = StoreBootstrap.makeContainer(storeURL: storeURL)
        do {
            let container: ModelContainer = try XCTUnwrap(outcome.container)
            return MigratedV8Store(
                container: container,
                directory: directory,
                routineID: routineID,
                sessionID: sessionID,
                logID: logID,
                exerciseID: exerciseID
            )
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }
}
