import XCTest
import Foundation
import SwiftData

@testable import AppGym

// MARK: - EVOLUCIÓN FÍSICA 02

/// Pruebas de la lógica de presentación de Evolución Física.
///
/// No usan cámara, permisos, reloj real ni simulador. La compilación y la
/// ejecución de XCTest no se han podido realizar en el entorno Windows de
/// entrega; este archivo se ha revisado de forma estática.
@MainActor
final class PhysicalProgressUITests: XCTestCase {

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
            .appendingPathComponent("PhysicalProgressUITests-\(UUID().uuidString)", isDirectory: true)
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

    private func noon(on day: PhysicalProgressDay) throws -> Date {
        let start: Date = try XCTUnwrap(day.date(in: PhysicalProgressDay.calendar))
        return start.addingTimeInterval(12 * 60 * 60)
    }

    private func payload(_ value: UInt8) -> Data {
        return Data([0xFF, 0xD8, 0xFF, 0xE0, value])
    }

    private func failingSave(_ context: ModelContext, _ operation: String) -> Bool {
        context.rollback()
        return false
    }

    private func makeEntry(
        day: PhysicalProgressDay,
        notes: String = "",
        measurements: PhysicalProgressMeasurements = .empty
    ) throws -> PhysicalProgressEntry {
        let now: Date = try noon(on: day)
        return try PhysicalProgressService.createEntry(
            for: day,
            notes: notes,
            measurements: measurements,
            now: now,
            in: context
        )
    }

    // MARK: - A. Navegación entre secciones

    func testProgressSectionsExposeRendimientoAndEvolucionFisica() {
        XCTAssertEqual(ProgressSection.allCases, [.performance, .physical])
        XCTAssertEqual(ProgressSection.performance.title, "RENDIMIENTO")
        XCTAssertEqual(ProgressSection.physical.title, "EVOLUCIÓN FÍSICA")
        XCTAssertEqual(ProgressSection.performance.next, .physical)
        XCTAssertEqual(ProgressSection.physical.previous, .performance)
    }

    // MARK: - B. Mes y calendario

    func testMonthBuildsSixRowsStartingOnMonday() throws {
        let day: PhysicalProgressDay = try makeDay(2026, 3, 15)
        let month: PhysicalProgressMonth = PhysicalProgressMonth(containing: day)

        XCTAssertEqual(month.year, 2026)
        XCTAssertEqual(month.month, 3)
        XCTAssertEqual(month.dayCount, 31)
        XCTAssertEqual(month.leadingEmptyCells, 6)
        XCTAssertEqual(month.cells.count, 42)
        XCTAssertEqual(month.cells[6]?.day, 1)
        XCTAssertEqual(month.cells[36]?.day, 31)
        XCTAssertNil(month.cells[0])
        XCTAssertEqual(month.firstDay?.key, 20260301)
        XCTAssertEqual(month.lastDay?.key, 20260331)
    }

    func testMonthWhoseFirstDayIsMondayHasNoLeadingCells() throws {
        let day: PhysicalProgressDay = try makeDay(2026, 6, 1)
        let month: PhysicalProgressMonth = PhysicalProgressMonth(containing: day)

        XCTAssertEqual(month.leadingEmptyCells, 0)
        XCTAssertEqual(month.cells[0]?.day, 1)
        XCTAssertEqual(month.cells[29]?.day, 30)
        XCTAssertNil(month.cells[30])
    }

    func testMonthNavigationCrossesTheYearBoundary() throws {
        let january: PhysicalProgressMonth = PhysicalProgressMonth(year: 2026, month: 1)
        let previous: PhysicalProgressMonth? = january.adding(months: -1)

        XCTAssertEqual(previous, PhysicalProgressMonth(year: 2025, month: 12))
        XCTAssertEqual(previous?.adding(months: 1), january)
        XCTAssertEqual(january.adding(months: 2), PhysicalProgressMonth(year: 2026, month: 3))
    }

    // MARK: - C. Indicadores

    func testPhotosAndMeasurementsProduceIndependentIndicators() throws {
        let day: PhysicalProgressDay = try makeDay()
        let month: PhysicalProgressMonth = PhysicalProgressMonth(containing: day)

        let withPhoto: PhysicalProgressEntry = PhysicalProgressEntry(day: day)
        withPhoto.photos = [PhysicalProgressPhoto(category: .frontal, fileName: "frontal.jpg")]

        let withMeasurement: PhysicalProgressEntry = PhysicalProgressEntry(
            day: day,
            measurements: PhysicalProgressMeasurements(weightKg: 82.4)
        )

        let indicators: [Int: PhysicalProgressDayIndicator] =
            PhysicalProgressCalendarBuilder.indicators(for: month, entries: [withPhoto, withMeasurement])

        let indicator: PhysicalProgressDayIndicator = try XCTUnwrap(indicators[day.key])
        XCTAssertTrue(indicator.hasPhotos)
        XCTAssertTrue(indicator.hasMeasurements)
        XCTAssertFalse(indicator.hasNote)
    }

    func testNoteOnlyEntryHasANoteIndicatorButNoPhotoOrMeasurement() throws {
        let day: PhysicalProgressDay = try makeDay()
        let month: PhysicalProgressMonth = PhysicalProgressMonth(containing: day)
        let entry: PhysicalProgressEntry = PhysicalProgressEntry(day: day, notes: "Nota del día")

        let indicators: [Int: PhysicalProgressDayIndicator] =
            PhysicalProgressCalendarBuilder.indicators(for: month, entries: [entry])
        let indicator: PhysicalProgressDayIndicator = try XCTUnwrap(indicators[day.key])

        XCTAssertFalse(indicator.hasPhotos)
        XCTAssertFalse(indicator.hasMeasurements)
        XCTAssertTrue(indicator.hasNote)
        XCTAssertTrue(indicator.hasContent)
    }

    func testEntriesOutsideTheVisibleMonthDoNotProduceIndicators() throws {
        let visibleDay: PhysicalProgressDay = try makeDay(2026, 3, 15)
        let otherDay: PhysicalProgressDay = try makeDay(2026, 4, 1)
        let month: PhysicalProgressMonth = PhysicalProgressMonth(containing: visibleDay)

        let visible: PhysicalProgressEntry = PhysicalProgressEntry(
            day: visibleDay,
            measurements: PhysicalProgressMeasurements(waistCm: 80.0)
        )
        let outside: PhysicalProgressEntry = PhysicalProgressEntry(
            day: otherDay,
            measurements: PhysicalProgressMeasurements(waistCm: 81.0)
        )

        let indicators: [Int: PhysicalProgressDayIndicator] =
            PhysicalProgressCalendarBuilder.indicators(for: month, entries: [visible, outside])

        XCTAssertNotNil(indicators[visibleDay.key])
        XCTAssertNil(indicators[otherDay.key])
        XCTAssertEqual(indicators.count, 1)
    }

    func testDuplicateEntriesForTheSameDayMergeTheirIndicators() throws {
        let day: PhysicalProgressDay = try makeDay()
        let month: PhysicalProgressMonth = PhysicalProgressMonth(containing: day)

        let photos: PhysicalProgressEntry = PhysicalProgressEntry(day: day)
        photos.photos = [PhysicalProgressPhoto(category: .lateral, fileName: "lateral.jpg")]

        let notes: PhysicalProgressEntry = PhysicalProgressEntry(day: day, notes: "Texto")

        let indicators: [Int: PhysicalProgressDayIndicator] =
            PhysicalProgressCalendarBuilder.indicators(for: month, entries: [photos, notes])
        let indicator: PhysicalProgressDayIndicator = try XCTUnwrap(indicators[day.key])

        XCTAssertTrue(indicator.hasPhotos)
        XCTAssertTrue(indicator.hasNote)
        XCTAssertFalse(indicator.hasMeasurements)
    }

    func testAnEmptyEntryDoesNotProduceAnIndicator() throws {
        let day: PhysicalProgressDay = try makeDay()
        let month: PhysicalProgressMonth = PhysicalProgressMonth(containing: day)
        let empty: PhysicalProgressEntry = PhysicalProgressEntry(day: day)

        let indicators: [Int: PhysicalProgressDayIndicator] =
            PhysicalProgressCalendarBuilder.indicators(for: month, entries: [empty])
        XCTAssertTrue(indicators.isEmpty)
    }

    // MARK: - D. Borrador de medidas

    func testEmptyMeasurementFieldsBecomeNilAndNeverZero() throws {
        let draft: PhysicalProgressMeasurementsDraft = PhysicalProgressMeasurementsDraft()
        let measurements: PhysicalProgressMeasurements = try draft.measurements()

        XCTAssertTrue(draft.isEmpty)
        XCTAssertTrue(measurements.isEmpty)
        XCTAssertNil(measurements.weightKg)
        XCTAssertNil(measurements.chestCm)
        XCTAssertNil(measurements.leftCalfCm)
        XCTAssertNotEqual(measurements.weightKg, 0.0)
    }

    func testDecimalValuesAcceptCommaAndDot() throws {
        var draft: PhysicalProgressMeasurementsDraft = PhysicalProgressMeasurementsDraft()
        draft.setValue("82,4", for: .weight)
        draft.setValue("80.25", for: .waist)
        draft.setValue("36,10", for: .leftArm)

        let measurements: PhysicalProgressMeasurements = try draft.measurements()

        XCTAssertEqual(measurements.weightKg, 82.4)
        XCTAssertEqual(measurements.waistCm, 80.25)
        XCTAssertEqual(measurements.leftArmCm, 36.1)
        XCTAssertNil(measurements.chestCm)
    }

    func testPartialMeasurementsKeepUnfilledFieldsNil() throws {
        var draft: PhysicalProgressMeasurementsDraft = PhysicalProgressMeasurementsDraft()
        draft.setValue("101", for: .chest)
        draft.setValue("38", for: .leftCalf)

        let measurements: PhysicalProgressMeasurements = try draft.measurements()

        XCTAssertEqual(measurements.chestCm, 101.0)
        XCTAssertEqual(measurements.leftCalfCm, 38.0)
        XCTAssertNil(measurements.hipsCm)
        XCTAssertNil(measurements.rightCalfCm)
    }

    func testNegativeOrNonNumericMeasurementsAreRejected() throws {
        var negative: PhysicalProgressMeasurementsDraft = PhysicalProgressMeasurementsDraft()
        negative.setValue("-1", for: .weight)
        XCTAssertThrowsError(try negative.measurements()) { (error: Error) in
            XCTAssertEqual(
                error as? PhysicalProgressMeasurementsDraftError,
                .invalidValue(field: .weight)
            )
        }

        var text: PhysicalProgressMeasurementsDraft = PhysicalProgressMeasurementsDraft()
        text.setValue("ochenta", for: .chest)
        XCTAssertThrowsError(try text.measurements()) { (error: Error) in
            XCTAssertEqual(
                error as? PhysicalProgressMeasurementsDraftError,
                .invalidValue(field: .chest)
            )
        }
    }

    func testDraftRoundTripsAllMeasurementFields() throws {
        let original: PhysicalProgressMeasurements = PhysicalProgressMeasurements(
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

        let draft: PhysicalProgressMeasurementsDraft = PhysicalProgressMeasurementsDraft(measurements: original)
        XCTAssertFalse(draft.isEmpty)
        XCTAssertEqual(try draft.measurements(), original)
        XCTAssertEqual(PhysicalProgressMeasurementField.allCases.count, 10)
    }

    // MARK: - E. Galería

    func testGalleryShowsTheMostRecentPhotographsFirst() throws {
        let day: PhysicalProgressDay = try makeDay()
        let older: PhysicalProgressPhoto = PhysicalProgressPhoto(
            category: .frontal,
            fileName: "older.jpg",
            addedAt: Date(timeIntervalSince1970: 100)
        )
        let newer: PhysicalProgressPhoto = PhysicalProgressPhoto(
            category: .lateral,
            fileName: "newer.jpg",
            addedAt: Date(timeIntervalSince1970: 200)
        )
        let entry: PhysicalProgressEntry = PhysicalProgressEntry(day: day, photos: [older, newer])

        let items: [PhysicalProgressGalleryItem] = PhysicalProgressGalleryBuilder.items(from: [entry])

        XCTAssertEqual(items.map { (item: PhysicalProgressGalleryItem) -> String in
            return item.fileName
        }, ["newer.jpg", "older.jpg"])
        XCTAssertEqual(items.first?.day, day)
        XCTAssertEqual(items.first?.category, .lateral)
        XCTAssertEqual(items.last?.category, .frontal)
    }

    func testGalleryKeepsAnUnknownCategoryAsUnknown() throws {
        let day: PhysicalProgressDay = try makeDay()
        let photo: PhysicalProgressPhoto = PhysicalProgressPhoto(
            category: .free,
            fileName: "unknown.jpg",
            addedAt: Date(timeIntervalSince1970: 300)
        )
        photo.categoryRaw = "categoria_futura"
        let entry: PhysicalProgressEntry = PhysicalProgressEntry(day: day, photos: [photo])

        let items: [PhysicalProgressGalleryItem] = PhysicalProgressGalleryBuilder.items(from: [entry])

        XCTAssertEqual(items.count, 1)
        XCTAssertNil(items.first?.category)
    }

    func testGalleryIsEmptyWhenThereAreNoPhotographs() throws {
        let day: PhysicalProgressDay = try makeDay()
        let entry: PhysicalProgressEntry = PhysicalProgressEntry(
            day: day,
            measurements: PhysicalProgressMeasurements(weightKg: 80.0)
        )

        XCTAssertTrue(PhysicalProgressGalleryBuilder.items(from: [entry]).isEmpty)
    }

    // MARK: - F. ViewModel

    func testViewModelLoadsCalendarAndGalleryWithOneReadAndDoesNotQueryPerMonth() throws {
        let day: PhysicalProgressDay = try makeDay(2026, 3, 15)
        let now: Date = try noon(on: day)

        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            measurements: PhysicalProgressMeasurements(weightKg: 82.0),
            now: now,
            in: context
        )
        _ = try PhysicalProgressService.addPhoto(
            data: payload(1),
            category: .frontal,
            to: entry,
            storage: storage,
            in: context
        )

        var loadCount: Int = 0
        let viewModel: PhysicalProgressViewModel = PhysicalProgressViewModel(
            now: now,
            entriesLoader: { (context: ModelContext) throws -> [PhysicalProgressEntry] in
                loadCount += 1
                return try PhysicalProgressService.entries(in: context)
            }
        )

        viewModel.configure(context: context, storage: storage)

        XCTAssertEqual(viewModel.loadState, .loaded)
        XCTAssertEqual(loadCount, 1)
        XCTAssertEqual(viewModel.galleryItems.count, 1)
        XCTAssertTrue(viewModel.indicator(for: day).hasPhotos)
        XCTAssertTrue(viewModel.indicator(for: day).hasMeasurements)

        viewModel.shiftMonth(by: 1)
        XCTAssertEqual(loadCount, 1)
        XCTAssertTrue(viewModel.indicators.isEmpty)

        viewModel.showCurrentMonth()
        XCTAssertEqual(loadCount, 1)
        XCTAssertTrue(viewModel.indicator(for: day).hasPhotos)
    }

    func testViewModelPublishesAReadFailureInsteadOfAnEmptyList() throws {
        let day: PhysicalProgressDay = try makeDay()
        let now: Date = try noon(on: day)
        let viewModel: PhysicalProgressViewModel = PhysicalProgressViewModel(
            now: now,
            entriesLoader: { (_: ModelContext) throws -> [PhysicalProgressEntry] in
                throw PhysicalProgressError.readFailed("fallo controlado de prueba")
            }
        )

        viewModel.configure(context: context, storage: storage)

        guard case .failed(let message) = viewModel.loadState else {
            XCTFail("Una lectura fallida debe publicar .failed")
            return
        }
        XCTAssertTrue(message.contains("fallo controlado de prueba"))
        XCTAssertTrue(viewModel.galleryItems.isEmpty)
        XCTAssertTrue(viewModel.indicators.isEmpty)
    }

    func testViewModelTreatsTheCurrentDayAsSelectableButNotFutureDays() throws {
        let today: PhysicalProgressDay = try makeDay(2026, 3, 15)
        let now: Date = try noon(on: today)
        let viewModel: PhysicalProgressViewModel = PhysicalProgressViewModel(now: now)

        XCTAssertFalse(viewModel.isFuture(today))
        XCTAssertFalse(viewModel.isFuture(try makeDay(2026, 3, 14)))
        XCTAssertTrue(viewModel.isFuture(try makeDay(2026, 3, 16)))
        XCTAssertTrue(viewModel.isToday(today))
    }

    func testViewModelReportsConflictingEntriesForADay() throws {
        let day: PhysicalProgressDay = try makeDay(2026, 3, 15)
        let now: Date = try noon(on: day)

        context.insert(PhysicalProgressEntry(day: day))
        context.insert(PhysicalProgressEntry(day: day))
        try context.save()

        let viewModel: PhysicalProgressViewModel = PhysicalProgressViewModel(now: now)
        viewModel.configure(context: context, storage: storage)

        XCTAssertNil(viewModel.entry(for: day))
        XCTAssertEqual(viewModel.conflictingEntryCount(for: day), 2)
    }

    // MARK: - G. Creación con fotos y editor

    func testCreatingAnEntryWithPhotosWritesMetadataAndFiles() throws {
        let day: PhysicalProgressDay = try makeDay(2026, 3, 14)
        let now: Date = try noon(on: day)

        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntryWithPhotos(
            for: day,
            notes: "Primera toma",
            measurements: PhysicalProgressMeasurements(weightKg: 81.0),
            photos: [
                PhysicalProgressPendingPhoto(data: payload(1), category: .frontal),
                PhysicalProgressPendingPhoto(data: payload(2), category: .lateral)
            ],
            storage: storage,
            now: now,
            in: context
        )

        XCTAssertEqual(entry.day, day)
        XCTAssertEqual(entry.photos.count, 2)
        XCTAssertEqual(entry.notes, "Primera toma")
        XCTAssertEqual(entry.weightKg, 81.0)
        XCTAssertEqual(try storage.storedFileNames().count, 2)
        XCTAssertEqual(
            entry.photos.compactMap { (photo: PhysicalProgressPhoto) -> String? in
                return photo.categoryRaw
            }.sorted(),
            ["frontal", "lateral"]
        )
    }

    func testCreatingAnEntryWithPhotosAndAFailedSaveLeavesNoEntityOrFile() throws {
        let day: PhysicalProgressDay = try makeDay(2026, 3, 14)
        let now: Date = try noon(on: day)

        XCTAssertThrowsError(
            try PhysicalProgressService.createEntryWithPhotos(
                for: day,
                photos: [PhysicalProgressPendingPhoto(data: payload(1), category: .frontal)],
                storage: storage,
                now: now,
                in: context,
                save: failingSave
            )
        ) { (error: Error) in
            XCTAssertEqual(error as? PhysicalProgressError, .saveFailed)
        }

        XCTAssertTrue(try storage.storedFileNames().isEmpty)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 0)
        XCTAssertFalse(context.hasChanges)
    }

    func testEditorCreatesAPhotoOnlyEntryFromItsStagedDraft() async throws {
        let day: PhysicalProgressDay = try makeDay(2020, 3, 14)
        let editor: PhysicalProgressEntryEditorViewModel = PhysicalProgressEntryEditorViewModel(
            mode: .create(day)
        )

        try editor.stagePhoto(data: payload(1), fileExtension: "jpg", category: .back)
        XCTAssertTrue(editor.hasContent)
        XCTAssertTrue(editor.canSave)

        let entry: PhysicalProgressEntry = try await editor.save(context: context, storage: storage)

        XCTAssertEqual(entry.day, day)
        XCTAssertEqual(entry.photos.count, 1)
        XCTAssertEqual(entry.photos.first?.category, PhysicalProgressPhotoCategory.back)
        XCTAssertEqual(try storage.storedFileNames().count, 1)
    }

    func testEditorRejectsAnEmptyRecord() async throws {
        let day: PhysicalProgressDay = try makeDay(2026, 3, 14)
        let editor: PhysicalProgressEntryEditorViewModel = PhysicalProgressEntryEditorViewModel(
            mode: .create(day)
        )

        XCTAssertFalse(editor.hasContent)
        XCTAssertFalse(editor.canSave)
        do {
            _ = try await editor.save(context: context, storage: storage)
            XCTFail("Un registro vacío no debe guardarse")
        } catch {
            XCTAssertEqual(error as? PhysicalProgressEntryEditorError, .emptyRecord)
        }
        XCTAssertTrue(try storage.storedFileNames().isEmpty)
    }

    func testEditorProtectsTheLastPhotoWhenDraftContentIsNotPersisted() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 3, 15)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntryWithPhotos(
            for: day,
            photos: [PhysicalProgressPendingPhoto(data: payload(3), category: .frontal)],
            storage: storage,
            now: now,
            in: context
        )
        let photo: PhysicalProgressPhoto = try XCTUnwrap(entry.photos.first)
        let editor: PhysicalProgressEntryEditorViewModel = PhysicalProgressEntryEditorViewModel(
            mode: .edit(entry)
        )

        // El borrador no se ha guardado: no debe contar como contenido que
        // impida dejar el registro persistido vacío al borrar la última foto.
        editor.setMeasurementValue("80,5", for: .weight)
        XCTAssertTrue(editor.deletingPhotoWouldLeaveEmptyRecord(photo))
    }

    func testEditorConvertsAnEmptyMeasurementFieldToNil() async throws {
        let day: PhysicalProgressDay = try makeDay(2020, 3, 14)
        let editor: PhysicalProgressEntryEditorViewModel = PhysicalProgressEntryEditorViewModel(
            mode: .create(day)
        )
        editor.setMeasurementValue("82,5", for: .weight)

        let entry: PhysicalProgressEntry = try await editor.save(context: context, storage: storage)

        XCTAssertEqual(entry.weightKg, 82.5)
        XCTAssertNil(entry.chestCm)
        XCTAssertNil(entry.waistCm)
        XCTAssertFalse(entry.measurements.isEmpty)
    }

    // MARK: - H. Actualización del día actual

    func testRefreshingTodayWithinTheSameMonthUpdatesSelectability() throws {
        let oldToday: PhysicalProgressDay = try makeDay(2026, 3, 15)
        let newToday: PhysicalProgressDay = try makeDay(2026, 3, 16)
        let future: PhysicalProgressDay = try makeDay(2026, 3, 17)
        let viewModel: PhysicalProgressViewModel = PhysicalProgressViewModel(
            now: try noon(on: oldToday)
        )

        XCTAssertTrue(viewModel.isToday(oldToday))
        XCTAssertFalse(viewModel.isFuture(newToday))

        XCTAssertTrue(viewModel.refreshToday(now: try noon(on: newToday)))
        XCTAssertEqual(viewModel.today, newToday)
        XCTAssertEqual(viewModel.month, PhysicalProgressMonth(year: 2026, month: 3))
        XCTAssertFalse(viewModel.isToday(oldToday))
        XCTAssertFalse(viewModel.isFuture(oldToday))
        XCTAssertTrue(viewModel.isToday(newToday))
        XCTAssertFalse(viewModel.isFuture(newToday))
        XCTAssertTrue(viewModel.isFuture(future))
    }

    func testRefreshingTodayAcrossMonthsKeepsTheVisibleMonthAndTodayButtonUsesTheNewDay() throws {
        let march: PhysicalProgressDay = try makeDay(2026, 3, 31)
        let april: PhysicalProgressDay = try makeDay(2026, 4, 1)
        let viewModel: PhysicalProgressViewModel = PhysicalProgressViewModel(
            now: try noon(on: march)
        )

        viewModel.shiftMonth(by: -1)
        XCTAssertEqual(viewModel.month, PhysicalProgressMonth(year: 2026, month: 2))

        XCTAssertTrue(viewModel.refreshToday(now: try noon(on: april)))
        // La actualización no fuerza un cambio de mes visible.
        XCTAssertEqual(viewModel.month, PhysicalProgressMonth(year: 2026, month: 2))
        XCTAssertEqual(viewModel.today, april)

        viewModel.showCurrentMonth()
        XCTAssertEqual(viewModel.month, PhysicalProgressMonth(year: 2026, month: 4))
    }

    func testRefreshingTodayAcrossAYearBoundaryUsesTheNewYear() throws {
        let december: PhysicalProgressDay = try makeDay(2026, 12, 31)
        let january: PhysicalProgressDay = try makeDay(2027, 1, 1)
        let viewModel: PhysicalProgressViewModel = PhysicalProgressViewModel(
            now: try noon(on: december)
        )

        XCTAssertTrue(viewModel.refreshToday(now: try noon(on: january)))
        XCTAssertEqual(viewModel.today, january)
        XCTAssertEqual(viewModel.month, PhysicalProgressMonth(year: 2026, month: 12))

        viewModel.showCurrentMonth()
        XCTAssertEqual(viewModel.month, PhysicalProgressMonth(year: 2027, month: 1))
    }

    func testRefreshingTodayWithTheSameDayDoesNothing() throws {
        let today: PhysicalProgressDay = try makeDay(2026, 3, 15)
        let viewModel: PhysicalProgressViewModel = PhysicalProgressViewModel(
            now: try noon(on: today)
        )

        XCTAssertFalse(viewModel.refreshToday(now: try noon(on: today)))
        XCTAssertEqual(viewModel.today, today)
    }

    // MARK: - I. Operaciones de fotografía asíncronas

    func testAsyncPhotoOperationsKeepFilesAndMetadataConsistent() async throws {
        let day: PhysicalProgressDay = try makeDay(2020, 3, 14)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            notes: "Prueba async",
            now: now,
            in: context
        )

        let first: PhysicalProgressPhoto = try await PhysicalProgressService.addPhotoAsync(
            data: payload(1),
            category: .frontal,
            to: entry,
            storage: storage,
            addedAt: now,
            in: context
        )
        let second: PhysicalProgressPhoto = try await PhysicalProgressService.addPhotoAsync(
            data: payload(2),
            category: .lateral,
            to: entry,
            storage: storage,
            addedAt: now,
            in: context
        )

        XCTAssertEqual(try storage.storedFileNames().count, 2)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 2)
        XCTAssertTrue(storage.fileExists(fileName: first.fileName))
        XCTAssertTrue(storage.fileExists(fileName: second.fileName))

        let removal: PhysicalProgressPhotoRemoval = try await PhysicalProgressService.removePhotoAsync(
            first,
            in: context,
            storage: storage
        )

        XCTAssertTrue(removal.fileIsGone)
        XCTAssertFalse(storage.fileExists(fileName: first.fileName))
        XCTAssertTrue(storage.fileExists(fileName: second.fileName))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 1)
    }

    func testAsyncPhotoAddFailureLeavesNoFileOrMetadata() async throws {
        let day: PhysicalProgressDay = try makeDay(2020, 3, 14)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            notes: "Sin foto",
            now: now,
            in: context
        )

        do {
            _ = try await PhysicalProgressService.addPhotoAsync(
                data: payload(1),
                category: .frontal,
                to: entry,
                storage: storage,
                in: context,
                save: failingSave
            )
            XCTFail("El guardado fallido debe propagarse")
        } catch {
            XCTAssertEqual(error as? PhysicalProgressError, .saveFailed)
        }

        XCTAssertTrue(try storage.storedFileNames().isEmpty)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 0)
        XCTAssertFalse(context.hasChanges)
    }

    func testAsyncPhotoRemovalFailureKeepsPhotoAndFile() async throws {
        let day: PhysicalProgressDay = try makeDay(2020, 3, 14)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            notes: "Conservar",
            now: now,
            in: context
        )
        let photo: PhysicalProgressPhoto = try await PhysicalProgressService.addPhotoAsync(
            data: payload(1),
            category: .frontal,
            to: entry,
            storage: storage,
            in: context
        )
        let fileName: String = photo.fileName

        do {
            _ = try await PhysicalProgressService.removePhotoAsync(
                photo,
                in: context,
                storage: storage,
                save: failingSave
            )
            XCTFail("El guardado fallido debe propagarse")
        } catch {
            XCTAssertEqual(error as? PhysicalProgressError, .saveFailed)
        }

        XCTAssertTrue(storage.fileExists(fileName: fileName))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 1)
        XCTAssertFalse(context.hasChanges)
    }

    func testEditorAddsAndRemovesAnExistingPhotoAsynchronously() async throws {
        let day: PhysicalProgressDay = try makeDay(2020, 3, 14)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            notes: "Editor async",
            now: now,
            in: context
        )
        let editor: PhysicalProgressEntryEditorViewModel = PhysicalProgressEntryEditorViewModel(
            mode: .edit(entry)
        )

        let photo: PhysicalProgressPhoto = try await editor.addPhoto(
            data: payload(1),
            fileExtension: "jpg",
            category: .back,
            storage: storage,
            context: context
        )
        XCTAssertEqual(editor.existingPhotos.count, 1)
        XCTAssertEqual(editor.operationState.current, .idle)

        let removal: PhysicalProgressPhotoRemoval = try await editor.removePhoto(
            photo,
            storage: storage,
            context: context
        )
        XCTAssertTrue(removal.fileIsGone)
        XCTAssertTrue(editor.existingPhotos.isEmpty)
        XCTAssertEqual(editor.operationState.current, .idle)
    }

    func testOperationStatePreventsDuplicatesAndIgnoresAStaleFinish() {
        var state: PhysicalProgressOperationState = PhysicalProgressOperationState()

        XCTAssertTrue(state.begin(.addingPhoto))
        XCTAssertTrue(state.isBusy)
        XCTAssertTrue(state.isChangingPhoto)
        XCTAssertFalse(state.begin(.saving))
        XCTAssertEqual(state.current, .addingPhoto)

        // Una finalización antigua no desbloquea la operación actual.
        state.finish(.removingPhoto(UUID()))
        XCTAssertEqual(state.current, .addingPhoto)

        state.finish(.addingPhoto)
        XCTAssertFalse(state.isBusy)
        XCTAssertFalse(state.isChangingPhoto)
        XCTAssertEqual(state.current, .idle)

        XCTAssertTrue(state.begin(.saving))
        XCTAssertTrue(state.isBusy)
        XCTAssertFalse(state.isChangingPhoto)
        state.finish(.saving)
        XCTAssertEqual(state.current, .idle)
    }

    // MARK: - J. Controles del calendario de Rendimiento

    func testMonthlyCalendarNavigationUsesControlsAndKeepsSupportedBounds() {
        XCTAssertEqual(MonthlyCalendarNavigation.shiftedOffset(0, by: -1), -1)
        XCTAssertEqual(MonthlyCalendarNavigation.shiftedOffset(0, by: 1), 1)
        XCTAssertEqual(MonthlyCalendarNavigation.shiftedOffset(119, by: 1), 120)
        XCTAssertEqual(MonthlyCalendarNavigation.shiftedOffset(-119, by: -1), -120)
        XCTAssertNil(MonthlyCalendarNavigation.shiftedOffset(120, by: 1))
        XCTAssertNil(MonthlyCalendarNavigation.shiftedOffset(-120, by: -1))
        XCTAssertNil(MonthlyCalendarNavigation.shiftedOffset(0, by: 0))
    }

    func testProgressNavigationKeepsSectionAndCalendarMonthIndependent() {
        var navigation: ProgressNavigationState = ProgressNavigationState()
        XCTAssertEqual(navigation.selectedSection, .performance)
        XCTAssertEqual(navigation.monthlyCalendarOffset, 0)

        navigation.monthlyCalendarOffset = -2
        navigation.selectedSection = .physical

        XCTAssertEqual(navigation.selectedSection, .physical)
        XCTAssertEqual(navigation.monthlyCalendarOffset, -2)

        var other: ProgressNavigationState = ProgressNavigationState()
        other.selectedSection = .physical
        XCTAssertEqual(other.monthlyCalendarOffset, 0)
        other.selectedSection = .performance
        XCTAssertEqual(other.monthlyCalendarOffset, 0)
        other.monthlyCalendarOffset = 3
        XCTAssertEqual(other.selectedSection, .performance)
    }
}
