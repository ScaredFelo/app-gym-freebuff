import XCTest
import Foundation
import SwiftData

@testable import AppGym

// MARK: - EXERCISE EDITOR 01

/// Estados de la lectura de procedencia muscular en la ficha del ejercicio.
///
/// Reproduce el recorrido que producía el aviso `AVS.00 // PROCEDENCIA NO
/// DISPONIBLE`: distinguir una ausencia legítima de fila de un fallo real de
/// consulta, no convertir un error de lectura en una escritura y recuperar el
/// estado editable al reintentar.
///
/// Validación estática: este archivo se ha revisado, pero en el entorno de
/// trabajo (Windows sin Xcode) no se ha compilado ni ejecutado.
@MainActor
final class ExerciseEditorProvenanceTests: XCTestCase {

    private struct SimulatedReadError: Error {}
    private struct SimulatedSaveError: Error {}

    // MARK: - Andamiaje

    private func makeContainer() throws -> ModelContainer {
        let schema: Schema = Schema(versionedSchema: AppSchemaV7.self)
        let configuration: ModelConfiguration = ModelConfiguration(isStoredInMemoryOnly: true)
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    private func makeContext(_ container: ModelContainer) -> ModelContext {
        let context: ModelContext = ModelContext(container)
        context.autosaveEnabled = false
        return context
    }

    private func makeDefaults() -> UserDefaults {
        let suiteName: String = "ExerciseEditorProvenanceTests.\(UUID().uuidString)"
        let defaults: UserDefaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url: URL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExerciseEditorProvenance-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Ejercicio con los mismos campos que la ficha permite editar.
    private func makeExercise(
        name: String = "Press banca",
        muscleGroup: MuscleGroup = .chest,
        primary: [MuscleGroup] = [.chest],
        secondary: [MuscleGroup] = [.triceps],
        catalogPrimary: String = "Pecho",
        catalogSecondary: String = "Tríceps"
    ) -> Exercise {
        return Exercise(
            name: name,
            muscleGroup: muscleGroup,
            equipmentType: .olympicBar,
            targetRepsMin: 6,
            targetRepsMax: 8,
            isCompound: true,
            primaryMuscles: primary,
            secondaryMuscles: secondary,
            catalogPrimaryMusclesText: catalogPrimary,
            catalogSecondaryMusclesText: catalogSecondary
        )
    }

    @discardableResult
    private func seed(
        _ exercise: Exercise,
        flags: MuscleClassificationProvenance? = nil,
        in container: ModelContainer
    ) throws -> UUID {
        let context: ModelContext = makeContext(container)
        context.insert(exercise)
        if let flags {
            try MuscleProvenanceStore.setFlags(flags, for: exercise.id, in: context)
        }
        try context.save()
        return exercise.id
    }

    private func stored(_ id: UUID, in container: ModelContainer) throws -> Exercise {
        let all: [Exercise] = try makeContext(container).fetch(FetchDescriptor<Exercise>())
        return try XCTUnwrap(all.first { (candidate: Exercise) -> Bool in
            return candidate.id == id
        })
    }

    private func storedFlags(for id: UUID, in container: ModelContainer) throws -> MuscleClassificationProvenance {
        return try MuscleProvenanceStore.flags(for: id, in: makeContext(container))
    }

    private func provenanceRowCount(in container: ModelContainer) throws -> Int {
        return try makeContext(container).fetchCount(FetchDescriptor<ExerciseMuscleProvenance>())
    }

    private func load(
        _ id: UUID,
        in container: ModelContainer
    ) -> ExerciseSettingsProvenanceLoadState {
        return ExerciseSettingsProvenanceLoader.load(for: id, in: makeContext(container))
    }

    private func failingReader(
        _ error: Error = SimulatedReadError()
    ) -> ExerciseSettingsProvenanceLoader.RowsReader {
        return { (_: ModelContext, _: UUID) throws -> [ExerciseMuscleProvenance] in
            throw error
        }
    }

    // MARK: - G.1 Lectura normal

    func testG01AValidProvenanceLoadsItsFlags() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = makeExercise()
        let id: UUID = try seed(
            exercise,
            flags: MuscleClassificationProvenance(hasCustomPrimary: true, hasCustomSecondary: false),
            in: container
        )

        let state: ExerciseSettingsProvenanceLoadState = load(id, in: container)

        XCTAssertTrue(state.isLoaded)
        XCTAssertNil(state.failure)
        XCTAssertEqual(state.flags, MuscleClassificationProvenance(hasCustomPrimary: true))
    }

    func testG02PrimaryAndSecondaryMusclesAreRecovered() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = makeExercise(
            name: "Remo libre con barra",
            muscleGroup: .lats,
            primary: [.lats],
            secondary: [.biceps, .forearms],
            catalogPrimary: "Dorsal ancho",
            catalogSecondary: "Bíceps, Antebrazos"
        )
        let id: UUID = try seed(
            exercise,
            flags: MuscleClassificationProvenance(hasCustomPrimary: true, hasCustomSecondary: true),
            in: container
        )

        let state: ExerciseSettingsProvenanceLoadState = load(id, in: container)
        let flags: MuscleClassificationProvenance = try XCTUnwrap(state.flags)
        let resolved: ResolvedExerciseInfo = ExerciseKnowledgeService.resolvedInfo(
            for: try stored(id, in: container),
            provenance: flags
        )

        XCTAssertEqual(resolved.primaryMuscles, [.lats])
        XCTAssertEqual(resolved.secondaryMuscles, [.biceps, .forearms])
        XCTAssertEqual(resolved.targetRepsText, "6-8")
    }

    func testG03ACustomClassificationIsPreserved() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = makeExercise(
            name: "Remo libre con barra",
            muscleGroup: .lats,
            primary: [.lats, .upperBack],
            secondary: [.biceps],
            catalogPrimary: "Dorsal ancho",
            catalogSecondary: "Bíceps"
        )
        let id: UUID = try seed(
            exercise,
            flags: MuscleClassificationProvenance(hasCustomPrimary: true),
            in: container
        )

        let flags: MuscleClassificationProvenance = try XCTUnwrap(load(id, in: container).flags)
        let resolved: ResolvedExerciseInfo = ExerciseKnowledgeService.resolvedInfo(
            for: try stored(id, in: container),
            provenance: flags
        )

        XCTAssertEqual(resolved.primaryMuscles, [.lats, .upperBack])
        XCTAssertEqual(resolved.secondaryMuscles, [.biceps])
        XCTAssertTrue(flags.hasCustomPrimary)
        XCTAssertFalse(flags.hasCustomSecondary)
    }

    func testG04AManuallyEmptyListIsPreserved() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = makeExercise(
            name: "Remo libre con barra",
            muscleGroup: .lats,
            primary: [],
            secondary: [],
            catalogPrimary: "Dorsal ancho",
            catalogSecondary: "Bíceps"
        )
        let id: UUID = try seed(
            exercise,
            flags: MuscleClassificationProvenance(hasCustomPrimary: true, hasCustomSecondary: true),
            in: container
        )

        let flags: MuscleClassificationProvenance = try XCTUnwrap(load(id, in: container).flags)
        let resolved: ResolvedExerciseInfo = ExerciseKnowledgeService.resolvedInfo(
            for: try stored(id, in: container),
            provenance: flags
        )

        // La lista vacía elegida a mano no se vuelve a rellenar con la inferida.
        XCTAssertEqual(resolved.primaryMuscles, [])
        XCTAssertEqual(resolved.secondaryMuscles, [])
    }

    func testG05AnAutomaticClassificationIsIdentified() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = makeExercise(primary: [], secondary: [])
        let id: UUID = try seed(exercise, in: container)

        let state: ExerciseSettingsProvenanceLoadState = load(id, in: container)
        let flags: MuscleClassificationProvenance = try XCTUnwrap(state.flags)
        let resolved: ResolvedExerciseInfo = ExerciseKnowledgeService.resolvedInfo(
            for: try stored(id, in: container),
            provenance: flags
        )

        XCTAssertEqual(flags, MuscleClassificationProvenance.none)
        XCTAssertFalse(flags.isCustomized)
        // Sin personalización la clasificación del catálogo sigue aplicándose.
        XCTAssertFalse(resolved.primaryMuscles.isEmpty)
        XCTAssertEqual(try provenanceRowCount(in: container), 0)
    }

    func testG06AnotherExerciseDoesNotReceiveTheProvenanceOfTheFirst() throws {
        let container: ModelContainer = try makeContainer()
        let customized: Exercise = makeExercise(name: "Press banca")
        let other: Exercise = makeExercise(name: "Remo libre con barra", muscleGroup: .lats, primary: [.lats])
        let customizedID: UUID = try seed(
            customized,
            flags: MuscleClassificationProvenance(hasCustomPrimary: true, hasCustomSecondary: true),
            in: container
        )
        let otherID: UUID = try seed(other, in: container)

        XCTAssertEqual(
            load(customizedID, in: container).flags,
            MuscleClassificationProvenance(hasCustomPrimary: true, hasCustomSecondary: true)
        )
        // La consulta usa el UUID real del ejercicio abierto.
        XCTAssertEqual(load(otherID, in: container).flags, MuscleClassificationProvenance.none)
        XCTAssertNotEqual(customizedID, otherID)
    }

    // MARK: - G.2 Ausencia de procedencia

    func testG07ALegitimateAbsenceIsDistinguishedFromAReadFailure() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = makeExercise()
        let id: UUID = try seed(exercise, in: container)

        let absent: ExerciseSettingsProvenanceLoadState = load(id, in: container)
        XCTAssertTrue(absent.isLoaded)
        XCTAssertNil(absent.failure)
        XCTAssertEqual(absent.flags, MuscleClassificationProvenance.none)

        let failed: ExerciseSettingsProvenanceLoadState = ExerciseSettingsProvenanceLoader.load(
            for: id,
            in: makeContext(container),
            read: failingReader()
        )
        XCTAssertFalse(failed.isLoaded)
        XCTAssertNil(failed.flags)
        XCTAssertNotNil(failed.failure)
        // Los dos estados no se confunden: ausencia ≠ error de consulta.
        XCTAssertNotEqual(absent.phase, failed.phase)
    }

    func testG08WritingNoFlagsNeverMaterialisesARow() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = makeExercise()
        let id: UUID = try seed(exercise, in: container)
        _ = load(id, in: container)

        let context: ModelContext = makeContext(container)
        try MuscleProvenanceStore.setFlags(.none, for: id, in: context)
        try context.save()

        // Regla histórica: solo existe fila cuando alguna lista está
        // personalizada.
        XCTAssertEqual(try provenanceRowCount(in: container), 0)
        XCTAssertFalse(context.hasChanges)
    }

    func testG09OpeningTheEditorReadDoesNotModifyTheExercise() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = makeExercise(primary: [.chest], secondary: [.triceps])
        let id: UUID = try seed(exercise, in: container)
        let before: Exercise = try stored(id, in: container)

        let state: ExerciseSettingsProvenanceLoadState = load(id, in: container)
        let after: Exercise = try stored(id, in: container)

        XCTAssertTrue(state.isLoaded)
        XCTAssertEqual(after.name, before.name)
        XCTAssertEqual(after.primaryMuscles, before.primaryMuscles)
        XCTAssertEqual(after.secondaryMuscles, before.secondaryMuscles)
        XCTAssertEqual(after.primaryMusclesRaw, before.primaryMusclesRaw)
        XCTAssertEqual(after.secondaryMusclesRaw, before.secondaryMusclesRaw)
        XCTAssertEqual(after.requiresStraps, before.requiresStraps)
        XCTAssertEqual(after.targetRepsMin, before.targetRepsMin)
        XCTAssertEqual(after.notes, before.notes)
    }

    func testG10AReadWithoutChangesInsertsNoRows() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = makeExercise()
        let id: UUID = try seed(exercise, in: container)
        let context: ModelContext = makeContext(container)

        _ = ExerciseSettingsProvenanceLoader.load(for: id, in: context)
        _ = ExerciseSettingsProvenanceLoader.load(for: id, in: context)
        XCTAssertFalse(context.hasChanges)
        try context.save()

        XCTAssertEqual(try provenanceRowCount(in: container), 0)
    }

    // MARK: - G.3 Fallos de lectura

    func testG11AReadFailureProducesTheAVS00State() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = makeExercise()
        let id: UUID = try seed(exercise, in: container)

        let state: ExerciseSettingsProvenanceLoadState = ExerciseSettingsProvenanceLoader.load(
            for: id,
            in: makeContext(container),
            read: failingReader()
        )

        XCTAssertFalse(state.isLoaded)
        XCTAssertNil(state.flags)
        let message: String = try XCTUnwrap(state.failure)
        XCTAssertTrue(message.contains("No se pudo leer la personalización muscular"))
    }

    func testG12AReadFailureDoesNotModifyTheExercise() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = makeExercise(primary: [.chest], secondary: [.triceps])
        let id: UUID = try seed(exercise, in: container)
        let before: Exercise = try stored(id, in: container)

        _ = ExerciseSettingsProvenanceLoader.load(
            for: id,
            in: makeContext(container),
            read: failingReader()
        )

        let after: Exercise = try stored(id, in: container)
        XCTAssertEqual(after.primaryMuscles, before.primaryMuscles)
        XCTAssertEqual(after.secondaryMuscles, before.secondaryMuscles)
        XCTAssertEqual(after.primaryMusclesRaw, before.primaryMusclesRaw)
        XCTAssertEqual(after.secondaryMusclesRaw, before.secondaryMusclesRaw)
    }

    func testG13AReadFailureDoesNotModifyTheProvenanceRows() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = makeExercise()
        let id: UUID = try seed(
            exercise,
            flags: MuscleClassificationProvenance(hasCustomSecondary: true),
            in: container
        )
        let context: ModelContext = makeContext(container)

        _ = ExerciseSettingsProvenanceLoader.load(
            for: id,
            in: context,
            read: failingReader()
        )

        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(try provenanceRowCount(in: container), 1)
        XCTAssertEqual(
            try storedFlags(for: id, in: container),
            MuscleClassificationProvenance(hasCustomSecondary: true)
        )
    }

    func testG14RetryingWithAGoodReadRecoversTheEditableState() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = makeExercise()
        let id: UUID = try seed(
            exercise,
            flags: MuscleClassificationProvenance(hasCustomPrimary: true),
            in: container
        )

        var state: ExerciseSettingsProvenanceLoadState = ExerciseSettingsProvenanceLoader.load(
            for: id,
            in: makeContext(container),
            read: failingReader()
        )
        XCTAssertFalse(state.isLoaded)

        // REINTENTAR LECTURA: nueva consulta con la identidad real.
        XCTAssertTrue(state.begin())
        let retried: ExerciseSettingsProvenanceLoadState = load(id, in: container)
        if let flags: MuscleClassificationProvenance = retried.flags {
            state.succeed(flags)
        } else {
            state.fail(retried.failure ?? "sin detalle")
        }

        XCTAssertTrue(state.isLoaded)
        XCTAssertEqual(state.flags, MuscleClassificationProvenance(hasCustomPrimary: true))
    }

    func testG15RetryingAndFailingAgainKeepsTheStoredMusclesAndTheDraft() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = makeExercise(
            name: "Remo libre con barra",
            muscleGroup: .lats,
            primary: [.lats],
            secondary: [.biceps]
        )
        let id: UUID = try seed(exercise, in: container)

        var draft: ExerciseSettingsDraft = ExerciseSettingsDraft(exercise: try stored(id, in: container))
        draft.notes = "Serie de aproximación"
        draft.targetRepsMin = 8
        draft.secondaryMuscles = [.forearms]
        let draftBefore: ExerciseSettingsDraft = draft

        var state: ExerciseSettingsProvenanceLoadState = ExerciseSettingsProvenanceLoader.load(
            for: id,
            in: makeContext(container),
            read: failingReader()
        )
        XCTAssertNil(state.flags)

        XCTAssertTrue(state.begin())
        let retried: ExerciseSettingsProvenanceLoadState = ExerciseSettingsProvenanceLoader.load(
            for: id,
            in: makeContext(container),
            read: failingReader()
        )
        if let flags: MuscleClassificationProvenance = retried.flags {
            state.succeed(flags)
        } else {
            state.fail(retried.failure ?? "sin detalle")
        }

        XCTAssertFalse(state.isLoaded)
        XCTAssertNotNil(state.failure)
        // El borrador y los músculos guardados siguen exactamente igual.
        XCTAssertEqual(draft, draftBefore)
        XCTAssertEqual(try stored(id, in: container).primaryMuscles, [.lats])
        XCTAssertEqual(try stored(id, in: container).secondaryMuscles, [.biceps])
    }

    func testG16RapidRetriesDoNotStartConcurrentReads() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = makeExercise()
        let id: UUID = try seed(exercise, in: container)

        var state: ExerciseSettingsProvenanceLoadState = ExerciseSettingsProvenanceLoadState()
        var reads: Int = 0
        let countingReader: ExerciseSettingsProvenanceLoader.RowsReader = { (context: ModelContext, exerciseID: UUID) throws -> [ExerciseMuscleProvenance] in
            reads += 1
            return try MuscleProvenanceStore.rows(for: exerciseID, in: context)
        }

        // Primera pulsación: la consulta se ejecuta.
        XCTAssertTrue(state.begin())
        let first: ExerciseSettingsProvenanceLoadState = ExerciseSettingsProvenanceLoader.load(
            for: id,
            in: makeContext(container),
            read: countingReader
        )
        state = first
        XCTAssertEqual(reads, 1)

        // Mientras hay una consulta en curso, una segunda pulsación no arranca
        // otra: el portero devuelve `false` sin tocar el estado.
        XCTAssertTrue(state.begin())
        XCTAssertFalse(state.begin())
        XCTAssertEqual(reads, 1)
    }

    func testG17ContradictoryRowsProduceAnExplicitConflict() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = makeExercise()
        let id: UUID = try seed(exercise, in: container)

        let context: ModelContext = makeContext(container)
        context.insert(
            ExerciseMuscleProvenance(exerciseID: id, hasCustomPrimaryMuscles: true)
        )
        context.insert(
            ExerciseMuscleProvenance(exerciseID: id, hasCustomPrimaryMuscles: false, hasCustomSecondaryMuscles: true)
        )
        try context.save()
        XCTAssertEqual(try provenanceRowCount(in: container), 2)

        let state: ExerciseSettingsProvenanceLoadState = load(id, in: container)

        XCTAssertFalse(state.isLoaded)
        XCTAssertNil(state.flags)
        XCTAssertEqual(state.failure, ExerciseSettingsProvenanceLoader.conflictingRowsMessage)

        // Dos filas idénticas no son un conflicto: representan el mismo hecho
        // repetido y ninguna marca se pierde.
        let identicalContainer: ModelContainer = try makeContainer()
        let identicalExercise: Exercise = makeExercise()
        let identicalID: UUID = try seed(identicalExercise, in: identicalContainer)
        let identicalContext: ModelContext = makeContext(identicalContainer)
        identicalContext.insert(ExerciseMuscleProvenance(exerciseID: identicalID, hasCustomPrimaryMuscles: true))
        identicalContext.insert(ExerciseMuscleProvenance(exerciseID: identicalID, hasCustomPrimaryMuscles: true))
        try identicalContext.save()

        let identical: ExerciseSettingsProvenanceLoadState = load(identicalID, in: identicalContainer)
        XCTAssertTrue(identical.isLoaded)
        XCTAssertEqual(identical.flags, MuscleClassificationProvenance(hasCustomPrimary: true))
    }

    // MARK: - G.4 Edición y persistencia

    func testG18EditingAndCancellingKeepsTheOriginal() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = makeExercise(primary: [.chest], secondary: [.triceps])
        let id: UUID = try seed(exercise, in: container)

        var draft: ExerciseSettingsDraft = ExerciseSettingsDraft(exercise: try stored(id, in: container))
        draft.primaryMuscles = [.chest, .triceps]
        draft.secondaryMuscles = []
        draft.name = "Press banca con barra"

        // Cancelar solo descarta el borrador: nunca se llamó al servicio.
        XCTAssertEqual(try stored(id, in: container).name, "Press banca")
        XCTAssertEqual(try stored(id, in: container).primaryMuscles, [.chest])
        XCTAssertEqual(try stored(id, in: container).secondaryMuscles, [.triceps])
        XCTAssertEqual(try storedFlags(for: id, in: container), MuscleClassificationProvenance.none)
        XCTAssertEqual(try provenanceRowCount(in: container), 0)
    }

    func testG19SavingACustomPrimaryUpdatesOnlyItsProvenance() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = makeExercise(primary: [.chest], secondary: [.triceps])
        let id: UUID = try seed(exercise, in: container)

        var draft: ExerciseSettingsDraft = ExerciseSettingsDraft(exercise: try stored(id, in: container))
        draft.primaryMuscles = [.chest, .triceps]
        let snapshot: ExerciseSettingsSnapshot = draft.makeSnapshot()

        let result: ExerciseSettingsSaveResult = try ExerciseSettingsSaveService.save(
            snapshot,
            for: id,
            container: container
        )

        XCTAssertEqual(result.primaryMuscles, [.chest, .triceps])
        XCTAssertEqual(result.provenance, MuscleClassificationProvenance(hasCustomPrimary: true))
        XCTAssertEqual(try storedFlags(for: id, in: container), MuscleClassificationProvenance(hasCustomPrimary: true))
        XCTAssertEqual(try provenanceRowCount(in: container), 1)
    }

    func testG20SavingACustomSecondaryDoesNotAlterThePrimary() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = makeExercise(
            name: "Remo libre con barra",
            muscleGroup: .lats,
            primary: [.lats],
            secondary: [.biceps]
        )
        let id: UUID = try seed(exercise, in: container)

        var draft: ExerciseSettingsDraft = ExerciseSettingsDraft(exercise: try stored(id, in: container))
        draft.secondaryMuscles = [.forearms]
        let snapshot: ExerciseSettingsSnapshot = draft.makeSnapshot()

        let result: ExerciseSettingsSaveResult = try ExerciseSettingsSaveService.save(
            snapshot,
            for: id,
            container: container
        )

        XCTAssertEqual(result.primaryMuscles, [.lats])
        XCTAssertEqual(result.secondaryMuscles, [.forearms])
        XCTAssertEqual(result.provenance, MuscleClassificationProvenance(hasCustomSecondary: true))
        XCTAssertEqual(try storedFlags(for: id, in: container), MuscleClassificationProvenance(hasCustomSecondary: true))
    }

    func testG21ManuallyEmptyListsSurviveSaveAndReopen() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = makeExercise(
            name: "Remo libre con barra",
            muscleGroup: .lats,
            primary: [.lats],
            secondary: [.biceps]
        )
        let id: UUID = try seed(exercise, in: container)

        var draft: ExerciseSettingsDraft = ExerciseSettingsDraft(exercise: try stored(id, in: container))
        draft.secondaryMuscles = []
        _ = try ExerciseSettingsSaveService.save(
            draft.makeSnapshot(),
            for: id,
            container: container
        )

        // Cerrar y volver a abrir: la ficha lee la marca persistida.
        let reopened: ExerciseSettingsProvenanceLoadState = load(id, in: container)
        let flags: MuscleClassificationProvenance = try XCTUnwrap(reopened.flags)
        let resolved: ResolvedExerciseInfo = ExerciseKnowledgeService.resolvedInfo(
            for: try stored(id, in: container),
            provenance: flags
        )

        XCTAssertTrue(flags.hasCustomSecondary)
        XCTAssertEqual(try stored(id, in: container).secondaryMuscles, [])
        XCTAssertEqual(resolved.secondaryMuscles, [])
        XCTAssertEqual(resolved.primaryMuscles, [.lats])
    }

    func testG22MergingExercisesKeepsTheDestinationProvenance() throws {
        let container: ModelContainer = try makeContainer()
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let keeper: Exercise = makeExercise(
            name: "Press banca",
            primary: [.chest],
            secondary: [.triceps],
            catalogPrimary: "Pecho",
            catalogSecondary: "Hombro anterior / lateral, Tríceps"
        )
        let duplicate: Exercise = makeExercise(
            name: "Bench press",
            primary: [.chest],
            secondary: [.shoulder, .triceps],
            catalogPrimary: "Pecho",
            catalogSecondary: "Hombro anterior / lateral, Tríceps"
        )
        let keeperID: UUID = keeper.id
        try seed(
            keeper,
            flags: MuscleClassificationProvenance(hasCustomPrimary: true),
            in: container
        )
        try seed(duplicate, in: container)

        let report: ExerciseDuplicateService.DuplicateMergeReport = ExerciseDuplicateService.mergeIfNeeded(
            container: container,
            defaults: makeDefaults(),
            backupDirectory: directory
        )

        XCTAssertNil(report.failure)
        XCTAssertEqual(try makeContext(container).fetchCount(FetchDescriptor<Exercise>()), 1)
        // El destino conserva su identidad y su clasificación personalizada.
        XCTAssertEqual(try stored(keeperID, in: container).primaryMuscles, [.chest])
        XCTAssertTrue(try storedFlags(for: keeperID, in: container).hasCustomPrimary)
    }

    func testG23RestoringABackupKeepsMuscleProvenance() throws {
        let sourceContainer: ModelContainer = try makeContainer()
        let source: ModelContext = makeContext(sourceContainer)
        let exercise: Exercise = makeExercise(
            name: "Remo libre con barra",
            muscleGroup: .lats,
            primary: [.lats, .upperBack],
            secondary: []
        )
        source.insert(exercise)
        try MuscleProvenanceStore.setFlags(
            MuscleClassificationProvenance(hasCustomPrimary: true, hasCustomSecondary: true),
            for: exercise.id,
            in: source
        )
        try source.save()
        let exerciseID: UUID = exercise.id

        let exported: BackupExportResult = try BackupManager.createBackup(context: source)
        let directory: URL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url: URL = directory.appendingPathComponent("copia.json")
        try exported.document.data.write(to: url)

        let targetContainer: ModelContainer = try makeContainer()
        _ = try BackupManager.restoreBackup(
            from: url,
            context: makeContext(targetContainer),
            safetyCopyDirectory: directory.appendingPathComponent("seguridad", isDirectory: true)
        )

        XCTAssertEqual(
            try storedFlags(for: exerciseID, in: targetContainer),
            MuscleClassificationProvenance(hasCustomPrimary: true, hasCustomSecondary: true)
        )
        XCTAssertEqual(try stored(exerciseID, in: targetContainer).primaryMuscles, [.lats, .upperBack])
        XCTAssertEqual(try stored(exerciseID, in: targetContainer).secondaryMuscles, [])
    }

    func testG24AFailedSaveLeavesNoPartialModification() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = makeExercise(primary: [.chest], secondary: [.triceps])
        let id: UUID = try seed(exercise, in: container)

        var draft: ExerciseSettingsDraft = ExerciseSettingsDraft(exercise: try stored(id, in: container))
        draft.primaryMuscles = [.chest, .triceps]
        draft.secondaryMuscles = []
        draft.name = "Press banca con barra"
        let snapshot: ExerciseSettingsSnapshot = draft.makeSnapshot()

        XCTAssertThrowsError(
            try ExerciseSettingsSaveService.save(
                snapshot,
                for: id,
                container: container,
                save: { (_: ModelContext) throws -> Void in throw SimulatedSaveError() }
            )
        )

        // Ni la clasificación ni la procedencia se han escrito a medias.
        XCTAssertEqual(try stored(id, in: container).name, "Press banca")
        XCTAssertEqual(try stored(id, in: container).primaryMuscles, [.chest])
        XCTAssertEqual(try stored(id, in: container).secondaryMuscles, [.triceps])
        XCTAssertEqual(try storedFlags(for: id, in: container), MuscleClassificationProvenance.none)
        XCTAssertEqual(try provenanceRowCount(in: container), 0)
    }

    // MARK: - F. Bloqueo del editor (EXERCISE EDITOR 01.1)

    func testF01WithoutAnyReadTheEditorIsReadOnly() {
        let state: ExerciseSettingsProvenanceLoadState = ExerciseSettingsProvenanceLoadState()
        let access: ExerciseSettingsEditorAccess = ExerciseSettingsEditorAccess(state: state)

        XCTAssertFalse(access.allowsEditing)
        XCTAssertFalse(access.allowsSave)
        // Sin error no hay nada que reintentar: «no consultado» no es un fallo.
        XCTAssertFalse(access.allowsRetry)
    }

    func testF02WhileTheReadIsInFlightTheEditorIsReadOnly() {
        var state: ExerciseSettingsProvenanceLoadState = ExerciseSettingsProvenanceLoadState()
        XCTAssertTrue(state.begin())
        XCTAssertTrue(state.isLoading)

        let access: ExerciseSettingsEditorAccess = ExerciseSettingsEditorAccess(state: state)
        XCTAssertFalse(access.allowsEditing)
        XCTAssertFalse(access.allowsSave)
        XCTAssertFalse(access.allowsRetry)
    }

    func testF03AFailedReadLeavesTheEditorReadOnlyAndRetryAvailable() {
        var state: ExerciseSettingsProvenanceLoadState = ExerciseSettingsProvenanceLoadState()
        XCTAssertTrue(state.begin())
        state.fail("No se pudo leer la personalización muscular de este ejercicio.")

        let access: ExerciseSettingsEditorAccess = ExerciseSettingsEditorAccess(state: state)
        XCTAssertFalse(access.allowsEditing)
        XCTAssertFalse(access.allowsSave)
        // El botón de reintento no queda bloqueado por el modo de solo lectura.
        XCTAssertTrue(access.allowsRetry)
        XCTAssertNotNil(state.failure)
    }

    func testF04ALegitimateAbsenceOfRowEnablesTheEditor() {
        var state: ExerciseSettingsProvenanceLoadState = ExerciseSettingsProvenanceLoadState()
        XCTAssertTrue(state.begin())
        state.succeed(.none)

        let access: ExerciseSettingsEditorAccess = ExerciseSettingsEditorAccess(state: state)
        XCTAssertTrue(access.allowsEditing)
        XCTAssertTrue(access.allowsSave)
        XCTAssertFalse(access.allowsRetry)
        XCTAssertNil(state.failure)
    }

    func testF05ACustomClassificationEnablesTheEditor() {
        var state: ExerciseSettingsProvenanceLoadState = ExerciseSettingsProvenanceLoadState()
        XCTAssertTrue(state.begin())
        state.succeed(MuscleClassificationProvenance(hasCustomPrimary: true, hasCustomSecondary: false))

        let access: ExerciseSettingsEditorAccess = ExerciseSettingsEditorAccess(state: state)
        XCTAssertTrue(access.allowsEditing)
        XCTAssertTrue(access.allowsSave)
        XCTAssertEqual(state.flags?.hasCustomPrimary, true)
        XCTAssertEqual(state.flags?.hasCustomSecondary, false)
    }

    func testF06AFailedReadAcceptsANewReadWithoutLeavingTheFailureState() {
        var state: ExerciseSettingsProvenanceLoadState = ExerciseSettingsProvenanceLoadState()
        XCTAssertTrue(state.begin())
        state.fail("fallo")
        XCTAssertNotNil(state.failure)

        // Pulsar REINTENTAR sale del estado fallido: el bloqueo del formulario no
        // bloquea la recuperación.
        XCTAssertTrue(state.begin())
        XCTAssertTrue(state.isLoading)
        XCTAssertNil(state.failure)
        // Y una segunda pulsación mientras la consulta está en curso no lanza
        // otra lectura.
        XCTAssertFalse(state.begin())
    }

    func testF07ASuccessfulRetryEnablesEditing() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = makeExercise()
        let id: UUID = try seed(exercise, flags: MuscleClassificationProvenance(hasCustomPrimary: true), in: container)

        let failed: ExerciseSettingsProvenanceLoadState = ExerciseSettingsProvenanceLoader.load(
            for: id,
            in: makeContext(container),
            read: failingReader()
        )
        XCTAssertFalse(ExerciseSettingsEditorAccess(state: failed).allowsEditing)
        XCTAssertTrue(ExerciseSettingsEditorAccess(state: failed).allowsRetry)

        let retried: ExerciseSettingsProvenanceLoadState = ExerciseSettingsProvenanceLoader.load(
            for: id,
            in: makeContext(container)
        )
        let access: ExerciseSettingsEditorAccess = ExerciseSettingsEditorAccess(state: retried)
        XCTAssertTrue(access.allowsEditing)
        XCTAssertTrue(access.allowsSave)
        XCTAssertFalse(access.allowsRetry)
        XCTAssertEqual(retried.flags?.hasCustomPrimary, true)
    }

    func testF08AFailedRetryKeepsTheEditorLocked() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = makeExercise()
        let id: UUID = try seed(exercise, in: container)

        let first: ExerciseSettingsProvenanceLoadState = ExerciseSettingsProvenanceLoader.load(
            for: id,
            in: makeContext(container),
            read: failingReader()
        )
        let second: ExerciseSettingsProvenanceLoadState = ExerciseSettingsProvenanceLoader.load(
            for: id,
            in: makeContext(container),
            read: failingReader()
        )

        for state in [first, second] {
            let access: ExerciseSettingsEditorAccess = ExerciseSettingsEditorAccess(state: state)
            XCTAssertFalse(access.allowsEditing)
            XCTAssertFalse(access.allowsSave)
            XCTAssertTrue(access.allowsRetry)
            XCTAssertNil(state.flags)
        }
    }

    func testF09AFailedReadLosesNoSavedCustomization() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = makeExercise(primary: [.chest, .triceps], secondary: [])
        let flags: MuscleClassificationProvenance = MuscleClassificationProvenance(
            hasCustomPrimary: true,
            hasCustomSecondary: true
        )
        let id: UUID = try seed(exercise, flags: flags, in: container)

        let state: ExerciseSettingsProvenanceLoadState = ExerciseSettingsProvenanceLoader.load(
            for: id,
            in: makeContext(container),
            read: failingReader()
        )

        // El estado no entrega marcas (nada que precargar ni sobrescribir) y el
        // ejercicio conserva exactamente lo guardado.
        XCTAssertNil(state.flags)
        let storedExercise: Exercise = try stored(id, in: container)
        XCTAssertEqual(storedExercise.primaryMuscles, [.chest, .triceps])
        XCTAssertEqual(storedExercise.secondaryMuscles, [])
        XCTAssertEqual(try storedFlags(for: id, in: container), flags)
        XCTAssertEqual(try provenanceRowCount(in: container), 1)
    }

    func testF10NoClassificationCanBePreparedWhileTheProvenanceIsNotLoaded() throws {
        let container: ModelContainer = try makeContainer()
        let exercise: Exercise = makeExercise(primary: [.chest], secondary: [.triceps])
        let id: UUID = try seed(exercise, in: container)

        var states: [ExerciseSettingsProvenanceLoadState] = []
        states.append(ExerciseSettingsProvenanceLoadState())
        var loading: ExerciseSettingsProvenanceLoadState = ExerciseSettingsProvenanceLoadState()
        XCTAssertTrue(loading.begin())
        states.append(loading)
        states.append(
            ExerciseSettingsProvenanceLoader.load(for: id, in: makeContext(container), read: failingReader())
        )

        for state in states {
            let access: ExerciseSettingsEditorAccess = ExerciseSettingsEditorAccess(state: state)
            XCTAssertFalse(access.allowsEditing)
            XCTAssertFalse(access.allowsSave)
        }

        // Y no se ha escrito nada: ni clasificación, ni procedencia, ni filas.
        XCTAssertEqual(try stored(id, in: container).primaryMuscles, [.chest])
        XCTAssertEqual(try stored(id, in: container).secondaryMuscles, [.triceps])
        XCTAssertEqual(try storedFlags(for: id, in: container), MuscleClassificationProvenance.none)
        XCTAssertEqual(try provenanceRowCount(in: container), 0)
    }
}
