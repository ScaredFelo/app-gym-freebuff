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

    /// Desempaqueta un guardado que debe haber conservado el registro. Un
    /// resultado de eliminación en estas pruebas sería un fallo del caso.
    private func savedEntry(
        from result: PhysicalProgressEntryEditorSaveResult,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> PhysicalProgressEntry {
        guard case .saved(let entry) = result else {
            XCTFail("Se esperaba un registro guardado, no eliminado", file: file, line: line)
            throw PhysicalProgressEntryEditorError.missingEntry
        }
        return entry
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

        let entry: PhysicalProgressEntry = try savedEntry(
            from: try await editor.save(context: context, storage: storage)
        )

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

    func testEditorTreatsAnUnpersistedDraftAsNoContentForTheRemovalRule() throws {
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

        // El borrador no se ha guardado y no cuenta como contenido: eliminar la
        // última fotografía dejará el registro vacío y la baja la eliminará.
        editor.setMeasurementValue("80,5", for: .weight)
        XCTAssertTrue(PhysicalProgressPhotoRemovalPolicy.removingAPhotoDeletesEntry(entry))
        XCTAssertNotNil(photo.entry)
    }

    func testEditorConvertsAnEmptyMeasurementFieldToNil() async throws {
        let day: PhysicalProgressDay = try makeDay(2020, 3, 14)
        let editor: PhysicalProgressEntryEditorViewModel = PhysicalProgressEntryEditorViewModel(
            mode: .create(day)
        )
        editor.setMeasurementValue("82,5", for: .weight)

        let entry: PhysicalProgressEntry = try savedEntry(
            from: try await editor.save(context: context, storage: storage)
        )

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

    // MARK: - I.2 Gestión completa de registros y fotografías (02.2)

    func testAsyncPhotoReplacementKeepsIdentityAndRemovesThePreviousFile() async throws {
        let day: PhysicalProgressDay = try makeDay(2020, 3, 20)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            now: now,
            in: context
        )
        let photo: PhysicalProgressPhoto = try await PhysicalProgressService.addPhotoAsync(
            data: payload(1),
            category: .lateral,
            to: entry,
            storage: storage,
            addedAt: now,
            in: context
        )
        let photoID: UUID = photo.id
        let previousName: String = photo.fileName

        let replacement: PhysicalProgressPhotoReplacement = try await PhysicalProgressService.replacePhotoAsync(
            photo,
            data: payload(9),
            storage: storage,
            now: now,
            in: context
        )

        XCTAssertEqual(replacement.photoID, photoID)
        XCTAssertEqual(photo.id, photoID)
        XCTAssertEqual(photo.category, .lateral)
        XCTAssertEqual(photo.addedAt, now)
        XCTAssertEqual(photo.entry?.id, entry.id)
        XCTAssertEqual(photo.fileName, replacement.newFileName)
        XCTAssertTrue(replacement.previousFileIsGone)
        XCTAssertFalse(storage.fileExists(fileName: previousName))
        XCTAssertEqual(try storage.loadData(fileName: replacement.newFileName), payload(9))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 1)
    }

    func testAsyncEntryDeletionRemovesMetadataAndFiles() async throws {
        let day: PhysicalProgressDay = try makeDay(2020, 3, 21)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            notes: "Se borra",
            now: now,
            in: context
        )
        let photo: PhysicalProgressPhoto = try await PhysicalProgressService.addPhotoAsync(
            data: payload(2),
            category: .back,
            to: entry,
            storage: storage,
            in: context
        )
        let fileName: String = photo.fileName

        let result: PhysicalProgressEntryDeletion = try await PhysicalProgressService.deleteEntryAsync(
            entry,
            storage: storage,
            in: context
        )

        XCTAssertEqual(result.dayKey, day.key)
        XCTAssertEqual(result.removedFileNames, [fileName])
        XCTAssertTrue(result.orphanedFileNames.isEmpty)
        XCTAssertTrue(try storage.storedFileNames().isEmpty)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 0)
    }

    func testEditorReplacementPreservesPhotoIdentityAndCategory() async throws {
        let day: PhysicalProgressDay = try makeDay(2020, 3, 22)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            now: now,
            in: context
        )
        let photo: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(3),
            category: .frontal,
            to: entry,
            storage: storage,
            addedAt: now,
            in: context
        )
        let photoID: UUID = photo.id
        let previousName: String = photo.fileName
        let editor: PhysicalProgressEntryEditorViewModel = PhysicalProgressEntryEditorViewModel(
            mode: .edit(entry)
        )

        let replacement: PhysicalProgressPhotoReplacement = try await editor.replacePhoto(
            photo,
            data: payload(8),
            fileExtension: "jpg",
            storage: storage,
            context: context
        )

        XCTAssertEqual(replacement.photoID, photoID)
        XCTAssertEqual(editor.existingPhotos.count, 1)
        XCTAssertEqual(editor.existingPhotos.first?.id, photoID)
        XCTAssertEqual(editor.existingPhotos.first?.category, .frontal)
        XCTAssertEqual(editor.existingPhotos.first?.addedAt, now)
        XCTAssertEqual(editor.existingPhotos.first?.fileName, replacement.newFileName)
        XCTAssertEqual(editor.operationState.current, .idle)
        XCTAssertFalse(storage.fileExists(fileName: previousName))
    }

    func testOperationStateSerialisesReplacementAndEntryDeletion() {
        var state: PhysicalProgressOperationState = PhysicalProgressOperationState()
        let photoID: UUID = UUID()

        XCTAssertTrue(state.begin(.replacingPhoto(photoID)))
        XCTAssertTrue(state.isBusy)
        XCTAssertTrue(state.isChangingPhoto)
        XCTAssertFalse(state.begin(.deletingEntry))

        // Una finalización antigua no desbloquea la operación actual.
        state.finish(.removingPhoto(photoID))
        XCTAssertEqual(state.current, .replacingPhoto(photoID))

        state.finish(.replacingPhoto(photoID))
        XCTAssertEqual(state.current, .idle)

        XCTAssertTrue(state.begin(.deletingEntry))
        XCTAssertTrue(state.isBusy)
        XCTAssertFalse(state.isChangingPhoto)
        XCTAssertFalse(state.begin(.saving))
        state.finish(.deletingEntry)
        XCTAssertEqual(state.current, .idle)
    }

    func testEditorClearsOneMeasurementAndAllMeasurementsInTheDraft() async throws {
        let day: PhysicalProgressDay = try makeDay(2020, 3, 23)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            notes: "Nota que se conserva",
            measurements: PhysicalProgressMeasurements(weightKg: 80.5, waistCm: 84.0),
            now: now,
            in: context
        )
        let editor: PhysicalProgressEntryEditorViewModel = PhysicalProgressEntryEditorViewModel(
            mode: .edit(entry)
        )

        XCTAssertTrue(editor.hasStoredMeasurements)
        XCTAssertTrue(editor.canClearMeasurements)

        editor.clearMeasurement(.weight)
        XCTAssertTrue(editor.measurementDraft.value(for: .weight).isEmpty)
        XCTAssertFalse(editor.measurementDraft.value(for: .waist).isEmpty)

        editor.clearAllMeasurements()
        XCTAssertTrue(editor.measurementDraft.isEmpty)
        XCTAssertFalse(editor.canClearMeasurements)
        XCTAssertTrue(editor.hasContent)

        let saved: PhysicalProgressEntry = try savedEntry(
            from: try await editor.save(context: context, storage: storage)
        )
        XCTAssertTrue(saved.measurements.isEmpty)
        XCTAssertNil(saved.weightKg)
        XCTAssertNil(saved.waistCm)
        XCTAssertEqual(saved.notes, "Nota que se conserva")
        XCTAssertTrue(saved.photos.isEmpty)
        XCTAssertEqual(editor.operationState.current, .idle)

        let reopened: ModelContext = ModelContext(container)
        let stored: PhysicalProgressEntry = try XCTUnwrap(
            PhysicalProgressService.entry(for: day, in: reopened)
        )
        XCTAssertTrue(stored.measurements.isEmpty)
        XCTAssertEqual(stored.notes, "Nota que se conserva")
    }

    func testViewModelReloadAfterEntryDeletionClearsIndicatorsAndGallery() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 3, 24)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntryWithPhotos(
            for: day,
            notes: "Con foto",
            photos: [PhysicalProgressPendingPhoto(data: payload(1), category: .frontal)],
            storage: storage,
            now: now,
            in: context
        )
        let viewModel: PhysicalProgressViewModel = PhysicalProgressViewModel(now: now)
        viewModel.configure(context: context, storage: storage)

        XCTAssertEqual(viewModel.loadState, .loaded)
        XCTAssertEqual(viewModel.galleryItems.count, 1)
        XCTAssertNotNil(viewModel.entry(for: day))
        XCTAssertTrue(viewModel.indicator(for: day).hasPhotos)
        XCTAssertTrue(viewModel.indicator(for: day).hasNote)
        let month: PhysicalProgressMonth = viewModel.month

        _ = try PhysicalProgressService.deleteEntry(entry, storage: storage, in: context)
        viewModel.reload()

        XCTAssertEqual(viewModel.loadState, .loaded)
        XCTAssertTrue(viewModel.galleryItems.isEmpty)
        XCTAssertNil(viewModel.entry(for: day))
        XCTAssertEqual(viewModel.indicator(for: day), .empty)
        XCTAssertEqual(viewModel.month, month)
        XCTAssertTrue(try storage.storedFileNames().isEmpty)
    }

    func testViewModelReloadAfterReplacementUsesTheNewFile() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 3, 25)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            now: now,
            in: context
        )
        let photo: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(1),
            category: .back,
            to: entry,
            storage: storage,
            in: context
        )
        let previousName: String = photo.fileName
        let viewModel: PhysicalProgressViewModel = PhysicalProgressViewModel(now: now)
        viewModel.configure(context: context, storage: storage)

        XCTAssertEqual(viewModel.galleryItems.count, 1)
        XCTAssertEqual(viewModel.galleryItems.first?.fileName, previousName)

        let replacement: PhysicalProgressPhotoReplacement = try PhysicalProgressService.replacePhoto(
            photo,
            data: payload(9),
            storage: storage,
            now: now,
            in: context
        )
        viewModel.reload()

        XCTAssertEqual(viewModel.loadState, .loaded)
        XCTAssertEqual(viewModel.galleryItems.count, 1)
        XCTAssertEqual(viewModel.galleryItems.first?.id, photo.id)
        XCTAssertEqual(viewModel.galleryItems.first?.fileName, replacement.newFileName)
        XCTAssertEqual(viewModel.galleryItems.first?.category, .back)
        XCTAssertEqual(try storage.loadData(fileName: replacement.newFileName), payload(9))
        XCTAssertFalse(storage.fileExists(fileName: previousName))
    }

    // MARK: - I.3 Galería masonry y navegación (02.3)

    func testMasonryPlannerBalancesTwoColumnsAndPreservesChronology() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 4, 1)
        let photos: [PhysicalProgressPhoto] = (0..<5).map { (index: Int) -> PhysicalProgressPhoto in
            return PhysicalProgressPhoto(
                category: .frontal,
                fileName: "masonry-\(index).jpg",
                addedAt: Date(timeIntervalSince1970: Double(500 - index * 100))
            )
        }
        let entry: PhysicalProgressEntry = PhysicalProgressEntry(day: day, photos: photos)
        let items: [PhysicalProgressGalleryItem] = PhysicalProgressGalleryBuilder.items(from: [entry])

        XCTAssertEqual(items.count, 5)
        XCTAssertEqual(
            items.map { (item: PhysicalProgressGalleryItem) -> Date in item.addedAt },
            [500, 400, 300, 200, 100].map { (seconds: Int) -> Date in
                Date(timeIntervalSince1970: Double(seconds))
            }
        )

        let emptyColumns: [[PhysicalProgressGalleryItem]] = PhysicalProgressMasonryPlanner.columns(for: [])
        XCTAssertEqual(emptyColumns.count, 2)
        XCTAssertEqual(emptyColumns.map { (column: [PhysicalProgressGalleryItem]) -> Int in column.count }, [0, 0])

        let columns: [[PhysicalProgressGalleryItem]] = PhysicalProgressMasonryPlanner.columns(for: items)
        XCTAssertEqual(columns.count, 2)
        XCTAssertEqual(columns[0].count, 3)
        XCTAssertEqual(columns[1].count, 2)
        XCTAssertEqual(columns[0].map { (item: PhysicalProgressGalleryItem) -> UUID in item.id }, [items[0].id, items[2].id, items[4].id])
        XCTAssertEqual(columns[1].map { (item: PhysicalProgressGalleryItem) -> UUID in item.id }, [items[1].id, items[3].id])
        XCTAssertEqual(
            Set(columns[0].map { (item: PhysicalProgressGalleryItem) -> UUID in item.id }
                + columns[1].map { (item: PhysicalProgressGalleryItem) -> UUID in item.id }).count,
            5
        )

        var interleaved: [UUID] = []
        for index in 0..<max(columns[0].count, columns[1].count) {
            if index < columns[0].count {
                interleaved.append(columns[0][index].id)
            }
            if index < columns[1].count {
                interleaved.append(columns[1][index].id)
            }
        }
        XCTAssertEqual(interleaved, items.map { (item: PhysicalProgressGalleryItem) -> UUID in item.id })
    }

    func testMasonryPlannerKeepsSameDayPhotosAndTheirEntryIdentity() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 4, 2)
        let frontal: PhysicalProgressPhoto = PhysicalProgressPhoto(
            category: .frontal,
            fileName: "front.jpg",
            addedAt: Date(timeIntervalSince1970: 300)
        )
        let lateral: PhysicalProgressPhoto = PhysicalProgressPhoto(
            category: .lateral,
            fileName: "side.jpg",
            addedAt: Date(timeIntervalSince1970: 200)
        )
        let back: PhysicalProgressPhoto = PhysicalProgressPhoto(
            category: .back,
            fileName: "back.jpg",
            addedAt: Date(timeIntervalSince1970: 100)
        )
        let entry: PhysicalProgressEntry = PhysicalProgressEntry(day: day, photos: [frontal, lateral, back])
        let items: [PhysicalProgressGalleryItem] = PhysicalProgressGalleryBuilder.items(from: [entry])
        let columns: [[PhysicalProgressGalleryItem]] = PhysicalProgressMasonryPlanner.columns(for: items)

        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(Set(items.map { (item: PhysicalProgressGalleryItem) -> UUID in item.entry.id }), Set([entry.id]))
        XCTAssertTrue(items.allSatisfy { (item: PhysicalProgressGalleryItem) -> Bool in item.day == day })
        XCTAssertEqual(columns[0].count + columns[1].count, 3)
        XCTAssertEqual(Set((columns[0] + columns[1]).map { (item: PhysicalProgressGalleryItem) -> UUID in item.id }).count, 3)
    }

    func testMasonryPlannerKeepsExistingColumnsAfterADeletionAndBalancesNewOnes() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 4, 9)
        let photos: [PhysicalProgressPhoto] = (0..<4).map { (index: Int) -> PhysicalProgressPhoto in
            return PhysicalProgressPhoto(
                category: .free,
                fileName: "stable-\(index).jpg",
                addedAt: Date(timeIntervalSince1970: Double(400 - index * 100))
            )
        }
        let entry: PhysicalProgressEntry = PhysicalProgressEntry(day: day, photos: photos)
        let items: [PhysicalProgressGalleryItem] = PhysicalProgressGalleryBuilder.items(from: [entry])
        XCTAssertEqual(items.count, 4)

        let initialColumns: [[PhysicalProgressGalleryItem]] = PhysicalProgressMasonryPlanner.columns(for: items)
        var assignments: [UUID: Int] = [:]
        for item in initialColumns[0] {
            assignments[item.id] = 0
        }
        for item in initialColumns[1] {
            assignments[item.id] = 1
        }
        XCTAssertEqual(assignments.count, 4)

        // Se elimina la segunda fotografía, que estaba en la columna 1. Las
        // demás conservan su columna y no se reflota la galería.
        let remaining: [PhysicalProgressGalleryItem] = [items[0], items[2], items[3]]
        let kept: [UUID: Int] = PhysicalProgressMasonryPlanner.assignments(for: remaining, keeping: assignments)
        XCTAssertEqual(kept[items[0].id], 0)
        XCTAssertEqual(kept[items[2].id], 0)
        XCTAssertEqual(kept[items[3].id], 1)
        XCTAssertNil(kept[items[1].id])

        let columnsAfterDeletion: [[PhysicalProgressGalleryItem]] = PhysicalProgressMasonryPlanner.columns(
            for: remaining,
            assignments: kept
        )
        XCTAssertEqual(columnsAfterDeletion[0].map { (item: PhysicalProgressGalleryItem) -> UUID in item.id }, [items[0].id, items[2].id])
        XCTAssertEqual(columnsAfterDeletion[1].map { (item: PhysicalProgressGalleryItem) -> UUID in item.id }, [items[3].id])

        // Una fotografía nueva va a la columna más corta sin mover las demás.
        let addedPhoto: PhysicalProgressPhoto = PhysicalProgressPhoto(
            category: .back,
            fileName: "stable-new.jpg",
            addedAt: Date(timeIntervalSince1970: 500)
        )
        let addedEntry: PhysicalProgressEntry = PhysicalProgressEntry(day: day, photos: [addedPhoto])
        let addedItem: PhysicalProgressGalleryItem = try XCTUnwrap(
            PhysicalProgressGalleryBuilder.items(from: [addedEntry]).first
        )
        let withNew: [PhysicalProgressGalleryItem] = [addedItem] + remaining
        let balanced: [UUID: Int] = PhysicalProgressMasonryPlanner.assignments(for: withNew, keeping: kept)
        XCTAssertEqual(balanced[items[0].id], 0)
        XCTAssertEqual(balanced[items[2].id], 0)
        XCTAssertEqual(balanced[items[3].id], 1)
        XCTAssertEqual(balanced[addedItem.id], 1)
    }

    func testPhotoRemovalPolicyKeepsTheEntryWhileAnyContentRemains() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 4, 10)

        // La última fotografía de un registro sin nota ni medidas: la baja
        // también elimina el registro vacío (nunca se bloquea).
        let onlyPhoto: PhysicalProgressEntry = PhysicalProgressEntry(
            day: day,
            photos: [PhysicalProgressPhoto(category: .free, fileName: "only.jpg")]
        )
        XCTAssertTrue(PhysicalProgressPhotoRemovalPolicy.removingAPhotoDeletesEntry(onlyPhoto))

        let withNote: PhysicalProgressEntry = PhysicalProgressEntry(
            day: day,
            notes: "Nota que conserva el registro",
            photos: [PhysicalProgressPhoto(category: .free, fileName: "with-note.jpg")]
        )
        XCTAssertFalse(PhysicalProgressPhotoRemovalPolicy.removingAPhotoDeletesEntry(withNote))

        let withMeasurement: PhysicalProgressEntry = PhysicalProgressEntry(
            day: day,
            measurements: PhysicalProgressMeasurements(weightKg: 80.0),
            photos: [PhysicalProgressPhoto(category: .free, fileName: "with-measure.jpg")]
        )
        XCTAssertFalse(PhysicalProgressPhotoRemovalPolicy.removingAPhotoDeletesEntry(withMeasurement))

        let withAnotherPhoto: PhysicalProgressEntry = PhysicalProgressEntry(
            day: day,
            photos: [
                PhysicalProgressPhoto(category: .free, fileName: "one.jpg"),
                PhysicalProgressPhoto(category: .frontal, fileName: "two.jpg")
            ]
        )
        XCTAssertFalse(PhysicalProgressPhotoRemovalPolicy.removingAPhotoDeletesEntry(withAnotherPhoto))

        // Una nota o una lista de medidas vacía elegida a mano no cuentan como
        // contenido; un valor ausente es `nil`, no cero.
        let blankNote: PhysicalProgressEntry = PhysicalProgressEntry(
            day: day,
            notes: "   ",
            photos: [PhysicalProgressPhoto(category: .free, fileName: "blank-note.jpg")]
        )
        XCTAssertTrue(PhysicalProgressPhotoRemovalPolicy.removingAPhotoDeletesEntry(blankNote))
    }

    // MARK: - J. Eliminación de Evolución Física (02.4.4)

    func testEditorDeletesTheEntryWhenItsLastPhotoIsRemoved() async throws {
        let day: PhysicalProgressDay = try makeDay(2020, 4, 11)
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
        let entryID: UUID = entry.id
        let fileName: String = photo.fileName
        let editor: PhysicalProgressEntryEditorViewModel = PhysicalProgressEntryEditorViewModel(
            mode: .edit(entry)
        )

        let removal: PhysicalProgressPhotoRemoval = try await editor.removePhoto(
            photo,
            storage: storage,
            context: context
        )

        XCTAssertEqual(removal.deletedEntryID, entryID)
        XCTAssertTrue(removal.deletedEmptyEntry)
        XCTAssertTrue(removal.fileIsGone)
        XCTAssertFalse(storage.fileExists(fileName: fileName))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressPhoto>()), 0)
        XCTAssertEqual(editor.operationState.current, .idle)

        let reopened: ModelContext = ModelContext(container)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 0)
    }

    func testEditorReportsDeletionWhenTheLastMeasurementsAreCleared() async throws {
        let day: PhysicalProgressDay = try makeDay(2020, 4, 12)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            measurements: PhysicalProgressMeasurements(weightKg: 80.5, waistCm: 84.0),
            now: now,
            in: context
        )
        let editor: PhysicalProgressEntryEditorViewModel = PhysicalProgressEntryEditorViewModel(
            mode: .edit(entry)
        )

        editor.clearAllMeasurements()
        XCTAssertTrue(editor.canSave)

        let result: PhysicalProgressEntryEditorSaveResult = try await editor.save(
            context: context,
            storage: storage
        )
        guard case .deleted(let dayKey) = result else {
            XCTFail("Borrar todas las medidas de un día sin fotos ni nota debe eliminar el registro")
            return
        }

        XCTAssertEqual(dayKey, day.key)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PhysicalProgressEntry>()), 0)
        XCTAssertEqual(editor.operationState.current, .idle)
    }

    func testMasonryMetricsKeepPortraitAndLandscapeProportions() {
        let portrait: CGFloat = PhysicalProgressMasonryMetrics.normalizedAspectRatio(width: 1_200, height: 1_600)
        let landscape: CGFloat = PhysicalProgressMasonryMetrics.normalizedAspectRatio(width: 1_600, height: 1_200)

        XCTAssertEqual(portrait, 0.75, accuracy: 0.0001)
        XCTAssertEqual(landscape, 1.333333, accuracy: 0.0001)
        XCTAssertEqual(
            PhysicalProgressMasonryMetrics.cellHeight(width: 180.0, aspectRatio: portrait),
            240.0,
            accuracy: 0.001
        )
        XCTAssertEqual(
            PhysicalProgressMasonryMetrics.cellHeight(width: 180.0, aspectRatio: landscape),
            135.0,
            accuracy: 0.001
        )
    }

    func testMasonryMetricsClampExtremeProportionsWithoutInvertingThem() {
        let tall: CGFloat = PhysicalProgressMasonryMetrics.normalizedAspectRatio(width: 1_000, height: 4_000)
        let wide: CGFloat = PhysicalProgressMasonryMetrics.normalizedAspectRatio(width: 4_000, height: 1_000)

        XCTAssertEqual(tall, PhysicalProgressMasonryMetrics.minimumAspectRatio, accuracy: 0.0001)
        XCTAssertEqual(wide, PhysicalProgressMasonryMetrics.maximumAspectRatio, accuracy: 0.0001)
        XCTAssertEqual(
            PhysicalProgressMasonryMetrics.cellHeight(width: 200.0, aspectRatio: 0.25),
            200.0 / PhysicalProgressMasonryMetrics.minimumAspectRatio,
            accuracy: 0.001
        )
        XCTAssertEqual(
            PhysicalProgressMasonryMetrics.cellHeight(width: 200.0, aspectRatio: 4.0),
            200.0 / PhysicalProgressMasonryMetrics.maximumAspectRatio,
            accuracy: 0.001
        )
        XCTAssertGreaterThan(tall, 0.0)
        XCTAssertGreaterThan(wide, 0.0)
    }

    func testMasonryMetricsFallBackToTheDefaultForInvalidDimensions() {
        XCTAssertEqual(
            PhysicalProgressMasonryMetrics.normalizedAspectRatio(width: 0.0, height: 100.0),
            PhysicalProgressMasonryMetrics.defaultAspectRatio,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            PhysicalProgressMasonryMetrics.normalizedAspectRatio(width: 100.0, height: 0.0),
            PhysicalProgressMasonryMetrics.defaultAspectRatio,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            PhysicalProgressMasonryMetrics.normalizedAspectRatio(width: .nan, height: 100.0),
            PhysicalProgressMasonryMetrics.defaultAspectRatio,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            PhysicalProgressMasonryMetrics.normalizedAspectRatio(width: 100.0, height: .infinity),
            PhysicalProgressMasonryMetrics.defaultAspectRatio,
            accuracy: 0.0001
        )
        XCTAssertEqual(PhysicalProgressMasonryMetrics.cellHeight(width: 0.0, aspectRatio: 0.75), 0.0, accuracy: 0.0001)
        XCTAssertEqual(
            PhysicalProgressMasonryMetrics.cellHeight(width: 150.0, aspectRatio: 0.0),
            150.0 / PhysicalProgressMasonryMetrics.defaultAspectRatio,
            accuracy: 0.001
        )
    }

    func testImageLoaderKeepsTheLastValidAspectRatioForAMasonryCell() throws {
        let fileName: String = "masonry-cache-\(UUID().uuidString).jpg"
        XCTAssertNil(PhysicalProgressImageLoader.cachedAspectRatio(fileName: fileName))

        PhysicalProgressImageLoader.storeAspectRatio(0.8, fileName: fileName)
        XCTAssertEqual(
            try XCTUnwrap(PhysicalProgressImageLoader.cachedAspectRatio(fileName: fileName)),
            0.8,
            accuracy: 0.0001
        )

        // Una proporción inválida no borra la última proporción válida.
        PhysicalProgressImageLoader.storeAspectRatio(0.0, fileName: fileName)
        PhysicalProgressImageLoader.storeAspectRatio(.nan, fileName: fileName)
        XCTAssertEqual(
            try XCTUnwrap(PhysicalProgressImageLoader.cachedAspectRatio(fileName: fileName)),
            0.8,
            accuracy: 0.0001
        )
    }

    func testGalleryBuilderKeepsMultiplePhotosOfTheSameCategoryWithoutDuplicates() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 4, 3)
        let first: PhysicalProgressPhoto = PhysicalProgressPhoto(
            category: .frontal,
            fileName: "frontal-1.jpg",
            addedAt: Date(timeIntervalSince1970: 300)
        )
        let second: PhysicalProgressPhoto = PhysicalProgressPhoto(
            category: .frontal,
            fileName: "frontal-2.jpg",
            addedAt: Date(timeIntervalSince1970: 200)
        )
        let third: PhysicalProgressPhoto = PhysicalProgressPhoto(
            category: .back,
            fileName: "back-1.jpg",
            addedAt: Date(timeIntervalSince1970: 100)
        )
        let entry: PhysicalProgressEntry = PhysicalProgressEntry(day: day, photos: [first, second, third])
        let items: [PhysicalProgressGalleryItem] = PhysicalProgressGalleryBuilder.items(from: [entry])

        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(items.map { (item: PhysicalProgressGalleryItem) -> String in item.fileName }, ["frontal-1.jpg", "frontal-2.jpg", "back-1.jpg"])
        XCTAssertEqual(items.filter { (item: PhysicalProgressGalleryItem) -> Bool in item.category == .frontal }.count, 2)
        XCTAssertEqual(Set(items.map { (item: PhysicalProgressGalleryItem) -> UUID in item.id }).count, 3)
        XCTAssertEqual(Set(items.map { (item: PhysicalProgressGalleryItem) -> UUID in item.photo.id }).count, 3)
    }

    func testGalleryBuilderKeepsDifferentCategoriesAndTheirRealEntries() throws {
        let currentDay: PhysicalProgressDay = try makeDay(2020, 4, 4)
        let oldDay: PhysicalProgressDay = try makeDay(2019, 12, 31)
        let front: PhysicalProgressPhoto = PhysicalProgressPhoto(
            category: .frontal,
            fileName: "front.jpg",
            addedAt: Date(timeIntervalSince1970: 400)
        )
        let side: PhysicalProgressPhoto = PhysicalProgressPhoto(
            category: .lateral,
            fileName: "side.jpg",
            addedAt: Date(timeIntervalSince1970: 300)
        )
        let back: PhysicalProgressPhoto = PhysicalProgressPhoto(
            category: .back,
            fileName: "back.jpg",
            addedAt: Date(timeIntervalSince1970: 200)
        )
        let free: PhysicalProgressPhoto = PhysicalProgressPhoto(
            category: .free,
            fileName: "free.jpg",
            addedAt: Date(timeIntervalSince1970: 100)
        )
        let current: PhysicalProgressEntry = PhysicalProgressEntry(day: currentDay, photos: [front, side])
        let old: PhysicalProgressEntry = PhysicalProgressEntry(day: oldDay, photos: [back, free])
        let items: [PhysicalProgressGalleryItem] = PhysicalProgressGalleryBuilder.items(from: [current, old])

        XCTAssertEqual(items.count, 4)
        let categories: [PhysicalProgressPhotoCategory] = items.compactMap { (item: PhysicalProgressGalleryItem) -> PhysicalProgressPhotoCategory? in
            item.category
        }
        XCTAssertEqual(categories.count, 4)
        XCTAssertTrue(PhysicalProgressPhotoCategory.allCases.allSatisfy { (category: PhysicalProgressPhotoCategory) -> Bool in
            categories.contains(category)
        })
        XCTAssertEqual(Set(items.map { (item: PhysicalProgressGalleryItem) -> UUID in item.entry.id }), Set([current.id, old.id]))

        for item in items {
            if ["back.jpg", "free.jpg"].contains(item.fileName) {
                XCTAssertEqual(item.entry.id, old.id)
                XCTAssertEqual(item.day, oldDay)
            } else {
                XCTAssertEqual(item.entry.id, current.id)
                XCTAssertEqual(item.day, currentDay)
            }
        }
    }

    func testGalleryNavigationOpensTheEntryRelationshipWithMeasurementsAndNotes() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 4, 5)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            notes: "Nota del día",
            measurements: PhysicalProgressMeasurements(weightKg: 78.5, waistCm: 81.0),
            now: now,
            in: context
        )
        _ = try PhysicalProgressService.addPhoto(
            data: payload(1),
            category: .frontal,
            to: entry,
            storage: storage,
            addedAt: now,
            in: context
        )
        _ = try PhysicalProgressService.addPhoto(
            data: payload(2),
            category: .lateral,
            to: entry,
            storage: storage,
            addedAt: now.addingTimeInterval(60),
            in: context
        )

        let storedEntries: [PhysicalProgressEntry] = try PhysicalProgressService.entries(in: context)
        let items: [PhysicalProgressGalleryItem] = PhysicalProgressGalleryBuilder.items(from: storedEntries)

        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(Set(items.map { (item: PhysicalProgressGalleryItem) -> UUID in item.entry.id }), Set([entry.id]))

        for item in items {
            XCTAssertTrue(PhysicalProgressGalleryNavigation.isEntryAvailable(for: item))
            XCTAssertEqual(item.day.key, day.key)
            XCTAssertEqual(item.day.year, 2020)
            XCTAssertEqual(item.entry.id, entry.id)
            XCTAssertEqual(item.entry.notes, "Nota del día")
            XCTAssertEqual(item.entry.measurements.weightKg, 78.5)
            XCTAssertEqual(item.entry.measurements.waistCm, 81.0)
            XCTAssertEqual(item.entry.photos.count, 2)
        }
    }

    func testGalleryNavigationRejectsADeletedEntry() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 4, 6)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            notes: "Se elimina",
            now: now,
            in: context
        )
        _ = try PhysicalProgressService.addPhoto(
            data: payload(1),
            category: .free,
            to: entry,
            storage: storage,
            addedAt: now,
            in: context
        )
        let items: [PhysicalProgressGalleryItem] = PhysicalProgressGalleryBuilder.items(
            from: try PhysicalProgressService.entries(in: context)
        )
        let item: PhysicalProgressGalleryItem = try XCTUnwrap(items.first)

        XCTAssertTrue(PhysicalProgressGalleryNavigation.isEntryAvailable(for: item))

        // Se elimina exactamente el registro que la fotografía referencia.
        _ = try PhysicalProgressService.deleteEntry(item.entry, storage: storage, in: context)

        XCTAssertTrue(item.entry.isDeleted)
        XCTAssertFalse(PhysicalProgressGalleryNavigation.isEntryAvailable(for: item))
    }

    func testGalleryReloadAfterReplacementKeepsThePhotoAndUpdatesTheMasonryFile() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 4, 7)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            now: now,
            in: context
        )
        let photo: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(1),
            category: .back,
            to: entry,
            storage: storage,
            addedAt: now,
            in: context
        )
        let photoID: UUID = photo.id
        let previousName: String = photo.fileName
        let viewModel: PhysicalProgressViewModel = PhysicalProgressViewModel(now: now)
        viewModel.configure(context: context, storage: storage)

        XCTAssertEqual(viewModel.galleryItems.count, 1)
        XCTAssertEqual(viewModel.galleryItems.first?.fileName, previousName)
        let before: [[PhysicalProgressGalleryItem]] = PhysicalProgressMasonryPlanner.columns(for: viewModel.galleryItems)
        XCTAssertEqual(before[0].first?.id, photoID)

        let replacement: PhysicalProgressPhotoReplacement = try PhysicalProgressService.replacePhoto(
            photo,
            data: payload(9),
            storage: storage,
            now: now,
            in: context
        )
        viewModel.reload()

        let after: [[PhysicalProgressGalleryItem]] = PhysicalProgressMasonryPlanner.columns(for: viewModel.galleryItems)
        XCTAssertEqual(after[0].count + after[1].count, 1)
        XCTAssertEqual(after[0].first?.id, photoID)
        XCTAssertEqual(after[0].first?.fileName, replacement.newFileName)
        XCTAssertEqual(after[0].first?.category, .back)
        XCTAssertNotEqual(replacement.newFileName, previousName)
        XCTAssertFalse(storage.fileExists(fileName: previousName))
    }

    func testGalleryReloadAfterRemovalRemovesThePhotoFromTheMasonry() throws {
        let day: PhysicalProgressDay = try makeDay(2020, 4, 8)
        let now: Date = try noon(on: day)
        let entry: PhysicalProgressEntry = try PhysicalProgressService.createEntry(
            for: day,
            notes: "Se conserva",
            now: now,
            in: context
        )
        let first: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(1),
            category: .frontal,
            to: entry,
            storage: storage,
            addedAt: now,
            in: context
        )
        let second: PhysicalProgressPhoto = try PhysicalProgressService.addPhoto(
            data: payload(2),
            category: .lateral,
            to: entry,
            storage: storage,
            addedAt: now.addingTimeInterval(60),
            in: context
        )
        let firstID: UUID = first.id
        let viewModel: PhysicalProgressViewModel = PhysicalProgressViewModel(now: now)
        viewModel.configure(context: context, storage: storage)

        XCTAssertEqual(viewModel.galleryItems.count, 2)

        _ = try PhysicalProgressService.removePhoto(first, in: context, storage: storage)
        viewModel.reload()

        XCTAssertEqual(viewModel.galleryItems.count, 1)
        XCTAssertEqual(viewModel.galleryItems.first?.id, second.id)
        let columns: [[PhysicalProgressGalleryItem]] = PhysicalProgressMasonryPlanner.columns(for: viewModel.galleryItems)
        let remaining: [PhysicalProgressGalleryItem] = columns[0] + columns[1]
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining.first?.id, second.id)
        XCTAssertFalse(remaining.contains { (item: PhysicalProgressGalleryItem) -> Bool in item.id == firstID })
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
