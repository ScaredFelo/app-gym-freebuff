import XCTest
import Foundation
import SwiftData

@testable import AppGym

// MARK: - Robustez de la procedencia muscular

/// Pruebas de regresión de SHOULDER 01.4 sobre el sistema de procedencia.
///
/// Reglas que se comprueban:
/// - un error de lectura **nunca** equivale a `.none` ni a un diccionario
///   vacío: las migraciones se detienen y su bandera no se marca;
/// - `setFlags` no crea filas duplicadas y consolida las históricas sin perder
///   ninguna marca `primary` o `secondary`;
/// - las dos listas son independientes y una lista vacía elegida a mano no se
///   vuelve a rellenar;
/// - el volumen semanal usa la clasificación efectiva, no la inferida;
/// - la procedencia sobrevive a una exportación y restauración, y una copia
///   antigua sin marcas sigue siendo compatible;
/// - el borrado de un ejercicio se lleva su fila de procedencia.
@MainActor
final class MuscleProvenanceRobustnessTests: XCTestCase {

    private struct SimulatedReadError: Error {}

    private let referenceDate: Date = Date(timeIntervalSince1970: 1_700_000_000)

    // MARK: - Ayudas

    private func makeContainer() throws -> ModelContainer {
        return try ModelContainer(
            for: Schema(versionedSchema: AppSchemaV7.self),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
    }

    /// Dominio propio de `UserDefaults` por prueba: el estado de las banderas
    /// no depende de lo que haya ejecutado la app ni otra prueba.
    private func makeDefaults() -> UserDefaults {
        let suiteName: String = "MuscleProvenanceRobustnessTests.\(UUID().uuidString)"
        guard let defaults: UserDefaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("No se pudo crear el dominio de preferencias de la prueba")
            return .standard
        }
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    private func makeContext(_ container: ModelContainer) -> ModelContext {
        let context: ModelContext = ModelContext(container)
        context.autosaveEnabled = false
        return context
    }

    @discardableResult
    private func seed(_ exercise: Exercise, in container: ModelContainer) throws -> ModelContext {
        let context: ModelContext = makeContext(container)
        context.insert(exercise)
        try context.save()
        return context
    }

    private func storedExercise(id: UUID, in container: ModelContainer) throws -> Exercise {
        let exercises: [Exercise] = try makeContext(container).fetch(FetchDescriptor<Exercise>())
        return try XCTUnwrap(exercises.first { (exercise: Exercise) -> Bool in
            return exercise.id == id
        })
    }

    private func provenanceRowCount(in container: ModelContainer) throws -> Int {
        return try makeContext(container).fetchCount(FetchDescriptor<ExerciseMuscleProvenance>())
    }

    private func failingReader() -> ExerciseKnowledgeService.MuscleProvenanceBatchReader {
        return { (_: ModelContext) throws -> [UUID: MuscleClassificationProvenance] in
            throw SimulatedReadError()
        }
    }

    /// Ejercicio oficial con el secundario inferido borrado a mano: es el caso
    /// de la prueba funcional pedida (pectoral principal, deltoides quitado).
    private func makePressBancaWithRemovedSecondary() -> Exercise {
        let exercise: Exercise = Exercise(
            name: "Press banca inclinado",
            muscleGroup: .chest,
            equipmentType: .olympicBar,
            primaryMuscles: [.chest],
            catalogPrimaryMusclesText: "Pecho",
            catalogSecondaryMusclesText: "Hombro anterior / lateral, Tríceps"
        )
        exercise.primaryMuscles = [.chest]
        exercise.secondaryMusclesRaw = ""
        return exercise
    }

    /// Fila oficial con la codificación antigua del hombro, igual que la dejaba
    /// la versión anterior del catálogo.
    private func makeLegacyOfficialRow() -> Exercise {
        let exercise: Exercise = Exercise(
            name: "Elevaciones laterales en polea",
            muscleGroup: .shoulder,
            equipmentType: .cable,
            targetRepsMin: 8,
            targetRepsMax: 12,
            catalogPrimaryMusclesText: "Hombro lateral",
            catalogSecondaryMusclesText: "Espalda alta"
        )
        exercise.primaryMusclesRaw = "Deltoides anterior / lateral"
        exercise.secondaryMusclesRaw = "Espalda alta / Trapecio"
        return exercise
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url: URL = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppGymProvenance-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func writeBackupData(_ data: Data, in directory: URL) throws -> URL {
        let url: URL = directory.appendingPathComponent("AppGym_Backup.json")
        try data.write(to: url, options: .atomic)
        return url
    }

    // MARK: - A. Errores de lectura

    func testSuccessfulEmptyQueryIsTheOnlySourceOfNone() throws {
        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)

        let single: MuscleClassificationProvenance = try MuscleProvenanceStore.flags(for: UUID(), in: context)
        XCTAssertEqual(single, .none)

        // Una consulta correcta sin filas devuelve un diccionario vacío, pero
        // solo después de haber podido leer: el error se propaga aparte.
        let all: [UUID: MuscleClassificationProvenance] = try MuscleProvenanceStore.flagsByExerciseID(in: context)
        XCTAssertTrue(all.isEmpty)
    }

    func testBackfillStopsWhenTheProvenanceReadFails() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()
        let exercise: Exercise = makePressBancaWithRemovedSecondary()
        let identity: UUID = exercise.id
        try seed(exercise, in: container)

        let finished: Bool = ExerciseKnowledgeService.backfillMuscleProvenanceIfNeeded(
            container: container,
            defaults: defaults,
            readProvenance: failingReader()
        )

        XCTAssertFalse(finished)
        XCTAssertNil(defaults.object(forKey: ExerciseKnowledgeService.muscleProvenanceFlagKey))
        // Un fallo de lectura no inserta ninguna fila.
        XCTAssertEqual(try provenanceRowCount(in: container), 0)

        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertEqual(stored.primaryMuscles, [.chest])
        XCTAssertEqual(stored.secondaryMuscles, [])
    }

    func testV1StopsWhenTheProvenanceReadFailsAndLeavesTheRowUntouched() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()
        let exercise: Exercise = makeLegacyOfficialRow()
        let identity: UUID = exercise.id
        try seed(exercise, in: container)

        let finished: Bool = ExerciseKnowledgeService.migrateExistingExercisesIfNeeded(
            container: container,
            defaults: defaults,
            readProvenance: failingReader()
        )

        XCTAssertFalse(finished)
        XCTAssertNil(defaults.object(forKey: ExerciseKnowledgeService.migrationFlagKey))

        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertEqual(stored.primaryMusclesRaw, "Deltoides anterior / lateral")
        XCTAssertEqual(stored.targetRepsMax, 12)
    }

    func testV2StopsWhenTheProvenanceReadFails() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()
        let exercise: Exercise = makeLegacyOfficialRow()
        let identity: UUID = exercise.id
        try seed(exercise, in: container)

        let finished: Bool = ExerciseKnowledgeService.migrateDeltoidSubdivisionsIfNeeded(
            container: container,
            defaults: defaults,
            readProvenance: failingReader()
        )

        XCTAssertFalse(finished)
        XCTAssertNil(defaults.object(forKey: ExerciseKnowledgeService.deltoidSubdivisionMigrationFlagKey))
        XCTAssertEqual(try storedExercise(id: identity, in: container).primaryMusclesRaw, "Deltoides anterior / lateral")
    }

    func testSequenceStopsBeforeV1WhenTheProvenanceReadFails() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()
        let exercise: Exercise = makeLegacyOfficialRow()
        try seed(exercise, in: container)

        var saveCalls: Int = 0
        ExerciseKnowledgeService.runCatalogMigrationsIfNeeded(
            container: container,
            defaults: defaults,
            readProvenance: failingReader(),
            save: { (_: ModelContext) in saveCalls += 1 }
        )

        XCTAssertEqual(saveCalls, 0)
        XCTAssertNil(defaults.object(forKey: ExerciseKnowledgeService.muscleProvenanceFlagKey))
        XCTAssertNil(defaults.object(forKey: ExerciseKnowledgeService.migrationFlagKey))
        XCTAssertNil(defaults.object(forKey: ExerciseKnowledgeService.deltoidSubdivisionMigrationFlagKey))
    }

    // MARK: - B. Duplicados

    func testSetFlagsNeverInsertsDuplicateRows() throws {
        let container: ModelContainer = try makeContainer()
        let identity: UUID = UUID()

        let first: ModelContext = makeContext(container)
        try MuscleProvenanceStore.setFlags(
            MuscleClassificationProvenance(hasCustomPrimary: true, hasCustomSecondary: true),
            for: identity,
            in: first
        )
        try first.save()

        let second: ModelContext = makeContext(container)
        try MuscleProvenanceStore.setFlags(
            MuscleClassificationProvenance(hasCustomSecondary: true),
            for: identity,
            in: second
        )
        try second.save()

        XCTAssertEqual(try provenanceRowCount(in: container), 1)

        // La fila viva sí puede retirar una de las dos marcas.
        let flags: MuscleClassificationProvenance = try MuscleProvenanceStore.flags(
            for: identity,
            in: makeContext(container)
        )
        XCTAssertFalse(flags.hasCustomPrimary)
        XCTAssertTrue(flags.hasCustomSecondary)
    }

    func testHistoricalDuplicateRowsAreConsolidatedWithoutLosingMarks() throws {
        let container: ModelContainer = try makeContainer()
        let identity: UUID = UUID()
        let context: ModelContext = makeContext(container)
        context.insert(
            ExerciseMuscleProvenance(
                exerciseID: identity,
                hasCustomPrimaryMuscles: true,
                hasCustomSecondaryMuscles: true
            )
        )
        context.insert(
            ExerciseMuscleProvenance(
                exerciseID: identity,
                hasCustomPrimaryMuscles: true,
                hasCustomSecondaryMuscles: false
            )
        )
        try context.save()

        XCTAssertEqual(try provenanceRowCount(in: container), 2)
        let combined: MuscleClassificationProvenance = try MuscleProvenanceStore.flags(
            for: identity,
            in: makeContext(container)
        )
        XCTAssertTrue(combined.hasCustomPrimary)
        XCTAssertTrue(combined.hasCustomSecondary)

        let writer: ModelContext = makeContext(container)
        try MuscleProvenanceStore.setFlags(
            MuscleClassificationProvenance(hasCustomPrimary: false, hasCustomSecondary: true),
            for: identity,
            in: writer
        )
        try writer.save()

        // Una sola fila, y ninguna marca de la fila descartada se ha perdido.
        XCTAssertEqual(try provenanceRowCount(in: container), 1)
        let flags: MuscleClassificationProvenance = try MuscleProvenanceStore.flags(
            for: identity,
            in: makeContext(container)
        )
        XCTAssertTrue(flags.hasCustomPrimary)
        XCTAssertTrue(flags.hasCustomSecondary)
    }

    func testMergeFlagsKeepsTheMarksOfBothExercises() throws {
        let container: ModelContainer = try makeContainer()
        let keeper: UUID = UUID()
        let duplicate: UUID = UUID()

        let context: ModelContext = makeContext(container)
        try MuscleProvenanceStore.setFlags(
            MuscleClassificationProvenance(hasCustomPrimary: true),
            for: keeper,
            in: context
        )
        try MuscleProvenanceStore.setFlags(
            MuscleClassificationProvenance(hasCustomSecondary: true),
            for: duplicate,
            in: context
        )
        try MuscleProvenanceStore.mergeFlags(from: duplicate, into: keeper, in: context)
        try context.save()

        let flags: MuscleClassificationProvenance = try MuscleProvenanceStore.flags(
            for: keeper,
            in: makeContext(container)
        )
        XCTAssertTrue(flags.hasCustomPrimary)
        XCTAssertTrue(flags.hasCustomSecondary)
        XCTAssertEqual(try provenanceRowCount(in: container), 1)
        XCTAssertEqual(
            try MuscleProvenanceStore.flags(for: duplicate, in: makeContext(container)),
            .none
        )
    }

    // MARK: - C. Personalización de las dos listas

    func testCustomEmptySecondaryIsNotRefilledByTheMigrationChain() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()
        let exercise: Exercise = makePressBancaWithRemovedSecondary()
        let identity: UUID = exercise.id
        try seed(exercise, in: container)

        ExerciseKnowledgeService.runCatalogMigrationsIfNeeded(container: container, defaults: defaults)

        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertEqual(stored.primaryMuscles, [.chest])
        XCTAssertEqual(stored.secondaryMuscles, [])

        let flags: MuscleClassificationProvenance = try MuscleProvenanceStore.flags(
            for: identity,
            in: makeContext(container)
        )
        XCTAssertFalse(flags.hasCustomPrimary)
        XCTAssertTrue(flags.hasCustomSecondary)
    }

    func testCustomEmptyPrimaryStaysEmptyWhileSecondaryKeepsItsCatalogList() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()

        let exercise: Exercise = Exercise(
            name: "Press banca inclinado",
            muscleGroup: .chest,
            equipmentType: .olympicBar,
            catalogPrimaryMusclesText: "Pecho",
            catalogSecondaryMusclesText: "Hombro anterior / lateral, Tríceps"
        )
        // El usuario vació el principal y dejó el secundario del catálogo.
        exercise.primaryMusclesRaw = ""
        let reference: ExerciseKnowledgeService.CatalogClassificationReference =
            ExerciseKnowledgeService.catalogClassificationReference(for: exercise)
        exercise.secondaryMuscles = reference.secondary ?? []
        let identity: UUID = exercise.id
        try seed(exercise, in: container)

        ExerciseKnowledgeService.runCatalogMigrationsIfNeeded(container: container, defaults: defaults)

        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertEqual(stored.primaryMuscles, [])
        XCTAssertFalse(stored.secondaryMuscles.isEmpty)

        let flags: MuscleClassificationProvenance = try MuscleProvenanceStore.flags(
            for: identity,
            in: makeContext(container)
        )
        XCTAssertTrue(flags.hasCustomPrimary)
        XCTAssertFalse(flags.hasCustomSecondary)
    }

    // MARK: - D. Volumen semanal

    /// Caso funcional pedido: pectoral principal, deltoides anterior quitado a
    /// mano. La serie cuenta para el pectoral y no para el hombro, incluso
    /// después de releer todo desde SwiftData.
    func testWeeklyVolumeIgnoresAManuallyRemovedSecondary() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = makePressBancaWithRemovedSecondary()

        let context: ModelContext = makeContext(container)
        context.insert(exercise)
        let session: WorkoutSession = WorkoutSession(
            startDate: referenceDate.addingTimeInterval(-3600.0),
            endDate: referenceDate,
            routineName: "PECHO"
        )
        context.insert(session)
        let log: WorkoutSetLog = WorkoutSetLog(
            date: referenceDate,
            weight: 60.0,
            reps: 8,
            isCompleted: true,
            setNumber: 1,
            exercise: exercise,
            session: session
        )
        context.insert(log)
        session.setsCompleted = [log]
        try MuscleProvenanceStore.setFlags(
            MuscleClassificationProvenance(hasCustomSecondary: true),
            for: exercise.id,
            in: context
        )
        try context.save()

        // Lectura independiente: lo que hay en el store, no el objeto en memoria.
        let readContext: ModelContext = makeContext(container)
        let stored: Exercise = try XCTUnwrap(try readContext.fetch(FetchDescriptor<Exercise>()).first)
        let sessions: [WorkoutSession] = try readContext.fetch(FetchDescriptor<WorkoutSession>())
        let provenance: [UUID: MuscleClassificationProvenance] =
            try MuscleProvenanceStore.flagsByExerciseID(in: readContext)

        let summary: WeeklyMuscleVolumeSummary = WeeklyMuscleVolumeService.summary(
            sessions: sessions,
            provenance: provenance,
            referenceDate: referenceDate
        )

        XCTAssertEqual(summary.volume(for: .chest), MuscleSetVolume(primarySets: 1, secondarySets: 0))
        XCTAssertEqual(summary.volume(for: .shoulder).secondarySets, 0)
        XCTAssertEqual(summary.volume(for: .deltoidAnterior).secondarySets, 0)
        XCTAssertEqual(summary.volume(for: .deltoidAnterior).primarySets, 0)

        // La ficha y el volumen muestran la misma clasificación efectiva.
        let resolved: ResolvedExerciseInfo = ExerciseKnowledgeService.resolvedInfo(
            for: stored,
            provenance: provenance[stored.id] ?? .none
        )
        XCTAssertEqual(resolved.primaryMuscles, [.chest])
        XCTAssertEqual(resolved.secondaryMuscles, [])

        // Sin la procedencia se contaría el secundario inferido: es exactamente
        // la regresión que esta prueba protege.
        // Procedencia vacía explícita: es el fixture «sin marcas guardadas» que
        // demuestra la diferencia con la lectura real.
        let withoutProvenance: WeeklyMuscleVolumeSummary = WeeklyMuscleVolumeService.summary(
            sessions: sessions,
            provenance: [:],
            referenceDate: referenceDate
        )
        XCTAssertEqual(withoutProvenance.volume(for: .shoulder).secondarySets, 1)
    }

    func testWeeklyVolumeKeepsCountingACustomizedPrimaryList() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = Exercise(
            name: "Press banca inclinado",
            muscleGroup: .chest,
            equipmentType: .olympicBar,
            primaryMuscles: [.chest, .triceps],
            catalogPrimaryMusclesText: "Pecho",
            catalogSecondaryMusclesText: "Hombro anterior / lateral, Tríceps"
        )
        exercise.primaryMuscles = [.chest, .triceps]
        exercise.secondaryMusclesRaw = ""

        let context: ModelContext = makeContext(container)
        context.insert(exercise)
        let session: WorkoutSession = WorkoutSession(
            startDate: referenceDate.addingTimeInterval(-3600.0),
            endDate: referenceDate,
            routineName: "PECHO"
        )
        context.insert(session)
        let log: WorkoutSetLog = WorkoutSetLog(
            date: referenceDate,
            weight: 60.0,
            reps: 8,
            isCompleted: true,
            setNumber: 1,
            exercise: exercise,
            session: session
        )
        context.insert(log)
        session.setsCompleted = [log]
        try MuscleProvenanceStore.setFlags(
            MuscleClassificationProvenance(hasCustomPrimary: true, hasCustomSecondary: true),
            for: exercise.id,
            in: context
        )
        try context.save()

        let readContext: ModelContext = makeContext(container)
        let sessions: [WorkoutSession] = try readContext.fetch(FetchDescriptor<WorkoutSession>())
        let provenance: [UUID: MuscleClassificationProvenance] =
            try MuscleProvenanceStore.flagsByExerciseID(in: readContext)
        let summary: WeeklyMuscleVolumeSummary = WeeklyMuscleVolumeService.summary(
            sessions: sessions,
            provenance: provenance,
            referenceDate: referenceDate
        )

        XCTAssertEqual(summary.volume(for: .chest).primarySets, 1)
        XCTAssertEqual(summary.volume(for: .triceps).primarySets, 1)
        XCTAssertEqual(summary.volume(for: .shoulder).secondarySets, 0)
    }

    // MARK: - E. Copias de seguridad

    func testProvenanceSurvivesBackupExportAndRestore() throws {
        let sourceContainer: ModelContainer = try makeContainer()
        let source: ModelContext = makeContext(sourceContainer)
        let exercise: Exercise = makePressBancaWithRemovedSecondary()
        let identity: UUID = exercise.id
        source.insert(exercise)

        let routine: Routine = Routine(name: "PECHO", isTemplate: true)
        source.insert(routine)
        let link: RoutineExercise = RoutineExercise(
            exercise: exercise,
            defaultSets: 3,
            targetRepsMin: 8,
            targetRepsMax: 10,
            sortOrder: 0,
            restSeconds: 90
        )
        source.insert(link)
        routine.exercises = [link]
        try MuscleProvenanceStore.setFlags(
            MuscleClassificationProvenance(hasCustomSecondary: true),
            for: identity,
            in: source
        )
        try source.save()

        let export: BackupExportResult = try BackupManager.createBackup(context: source)
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url: URL = try writeBackupData(export.document.data, in: directory)

        let targetContainer: ModelContainer = try makeContainer()
        let target: ModelContext = makeContext(targetContainer)
        _ = try BackupManager.restoreBackup(
            from: url,
            context: target,
            safetyCopyDirectory: directory.appendingPathComponent("safety", isDirectory: true)
        )

        let restored: [Exercise] = try makeContext(targetContainer).fetch(FetchDescriptor<Exercise>())
        let restoredExercise: Exercise = try XCTUnwrap(restored.first { (candidate: Exercise) -> Bool in
            return candidate.id == identity
        })
        XCTAssertEqual(restoredExercise.secondaryMuscles, [])

        let flags: MuscleClassificationProvenance = try MuscleProvenanceStore.flags(
            for: identity,
            in: makeContext(targetContainer)
        )
        XCTAssertFalse(flags.hasCustomPrimary)
        XCTAssertTrue(flags.hasCustomSecondary)
        XCTAssertEqual(try provenanceRowCount(in: targetContainer), 1)
    }

    func testBackupWithoutProvenanceFieldsStaysCompatible() throws {
        let sourceContainer: ModelContainer = try makeContainer()
        let source: ModelContext = makeContext(sourceContainer)
        let exercise: Exercise = makePressBancaWithRemovedSecondary()
        let identity: UUID = exercise.id
        source.insert(exercise)
        let routine: Routine = Routine(name: "PECHO", isTemplate: true)
        source.insert(routine)
        let link: RoutineExercise = RoutineExercise(exercise: exercise, sortOrder: 0)
        source.insert(link)
        routine.exercises = [link]
        try MuscleProvenanceStore.setFlags(
            MuscleClassificationProvenance(hasCustomSecondary: true),
            for: identity,
            in: source
        )
        try source.save()

        let export: BackupExportResult = try BackupManager.createBackup(context: source)
        let object: Any = try JSONSerialization.jsonObject(with: export.document.data)
        let legacyData: Data = try JSONSerialization.data(withJSONObject: strippingProvenanceKeys(from: object))

        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url: URL = try writeBackupData(legacyData, in: directory)

        let targetContainer: ModelContainer = try makeContainer()
        let target: ModelContext = makeContext(targetContainer)
        _ = try BackupManager.restoreBackup(
            from: url,
            context: target,
            safetyCopyDirectory: directory.appendingPathComponent("safety", isDirectory: true)
        )

        // Una copia antigua no lleva marcas: no se inventan ni se rechaza el
        // archivo, y el ejercicio se restaura igual.
        let restored: [Exercise] = try makeContext(targetContainer).fetch(FetchDescriptor<Exercise>())
        XCTAssertEqual(restored.count, 1)
        XCTAssertEqual(try provenanceRowCount(in: targetContainer), 0)
    }

    /// Elimina los campos de procedencia de un JSON de copia, como el archivo
    /// que generaba la versión anterior de la app.
    private func strippingProvenanceKeys(from value: Any) -> Any {
        if let dictionary = value as? [String: Any] {
            var cleaned: [String: Any] = dictionary
            cleaned.removeValue(forKey: "hasCustomPrimaryMuscles")
            cleaned.removeValue(forKey: "hasCustomSecondaryMuscles")
            for key in dictionary.keys {
                cleaned[key] = dictionary[key].map { (item: Any) -> Any in
                    return strippingProvenanceKeys(from: item)
                }
            }
            return cleaned
        }
        if let array = value as? [Any] {
            return array.map { (item: Any) -> Any in
                return strippingProvenanceKeys(from: item)
            }
        }
        return value
    }

    func testDeletingAnExerciseRemovesItsProvenanceRow() throws {
        let container: ModelContainer = try makeContainer()
        let context: ModelContext = makeContext(container)
        let exercise: Exercise = Exercise(
            name: "Press banca",
            muscleGroup: .chest,
            primaryMuscles: [.chest]
        )
        context.insert(exercise)
        try MuscleProvenanceStore.setFlags(
            MuscleClassificationProvenance(hasCustomPrimary: true),
            for: exercise.id,
            in: context
        )
        try context.save()

        let outcome: ExerciseDeletionService.Outcome = ExerciseDeletionService.delete(
            exercise,
            context: context
        )

        XCTAssertEqual(outcome, .deleted)
        XCTAssertEqual(try provenanceRowCount(in: container), 0)
    }

    // MARK: - F. Reintento tras un fallo de lectura

    func testRetryAfterAFailedProvenanceReadStillProtectsTheManualList() throws {
        let container: ModelContainer = try makeContainer()
        let defaults: UserDefaults = makeDefaults()
        let exercise: Exercise = makePressBancaWithRemovedSecondary()
        let identity: UUID = exercise.id
        try seed(exercise, in: container)

        ExerciseKnowledgeService.runCatalogMigrationsIfNeeded(
            container: container,
            defaults: defaults,
            readProvenance: failingReader()
        )
        XCTAssertEqual(try provenanceRowCount(in: container), 0)

        // El reintento real sí protege la lista vacía elegida a mano.
        ExerciseKnowledgeService.runCatalogMigrationsIfNeeded(container: container, defaults: defaults)

        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertEqual(stored.secondaryMuscles, [])
        XCTAssertTrue(
            try XCTUnwrap(defaults.object(forKey: ExerciseKnowledgeService.muscleProvenanceFlagKey) as? Bool)
        )
        XCTAssertTrue(try XCTUnwrap(defaults.object(forKey: ExerciseKnowledgeService.migrationFlagKey) as? Bool))
        XCTAssertTrue(
            try XCTUnwrap(defaults.object(forKey: ExerciseKnowledgeService.deltoidSubdivisionMigrationFlagKey) as? Bool)
        )
    }
}
