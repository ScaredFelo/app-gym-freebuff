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
        let entry: PhysicalProgressEntry = try makeEntry()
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
