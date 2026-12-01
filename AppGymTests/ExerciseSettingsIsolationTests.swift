import XCTest
import Foundation
import SwiftData

@testable import AppGym

/// Regresiones de SHOULDER 01.4.2: la ficha del ejercicio nunca modifica el
/// objeto persistido mientras se edita.
///
/// La edición vive en `ExerciseSettingsDraft`, un tipo de valor, y el guardado
/// en `ExerciseSettingsSaveService`, que escribe en un contexto propio. Estas
/// pruebas cubren esa lógica y el servicio real sobre un contenedor en memoria.
/// **No** automatizan la interfaz SwiftUI: este repositorio no tiene un entorno
/// de pruebas de vistas, así que la pantalla se ha revisado de forma estática.
///
/// Validación estática: este archivo se ha revisado, pero en el entorno de
/// trabajo (Windows sin Xcode) no se ha compilado ni ejecutado.
@MainActor
final class ExerciseSettingsIsolationTests: XCTestCase {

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

    private func makeExercise(name: String = "Press banca") -> Exercise {
        return Exercise(
            name: name,
            muscleGroup: .chest,
            equipmentType: .olympicBar,
            targetRepsMin: 6,
            targetRepsMax: 8,
            isCompound: true,
            primaryMuscles: [.chest],
            secondaryMuscles: [.shoulder, .triceps],
            catalogPrimaryMusclesText: "Pecho",
            catalogSecondaryMusclesText: "Hombro anterior / lateral, Tríceps"
        )
    }

    @discardableResult
    private func seed(_ exercise: Exercise, in container: ModelContainer) throws -> UUID {
        let context: ModelContext = makeContext(container)
        context.insert(exercise)
        try context.save()
        return exercise.id
    }

    private func stored(_ id: UUID, in container: ModelContainer) throws -> Exercise {
        let context: ModelContext = makeContext(container)
        let all: [Exercise] = try context.fetch(FetchDescriptor<Exercise>())
        return try XCTUnwrap(all.first { (candidate: Exercise) -> Bool in
            return candidate.id == id
        })
    }

    private func storedFlags(for id: UUID, in container: ModelContainer) throws -> MuscleClassificationProvenance {
        return try MuscleProvenanceStore.flags(for: id, in: makeContext(container))
    }

    // MARK: - A. Borrador local

    func testA1EditingTheNameDoesNotTouchThePersistedExercise() throws {
        let container: ModelContainer = try makeContainer()
        let id: UUID = try seed(makeExercise(), in: container)

        var draft: ExerciseSettingsDraft = ExerciseSettingsDraft(exercise: try stored(id, in: container))
        draft.name = "  Press banca con barra  "

        XCTAssertNil(draft.validationError)
        XCTAssertEqual(draft.makeSnapshot().name, "Press banca con barra")
        XCTAssertEqual(try stored(id, in: container).name, "Press banca")
    }

    func testA2EditingTheEquipmentDoesNotTouchThePersistedExercise() throws {
        let container: ModelContainer = try makeContainer()
        let id: UUID = try seed(makeExercise(), in: container)

        var draft: ExerciseSettingsDraft = ExerciseSettingsDraft(exercise: try stored(id, in: container))
        draft.selectEquipment(.dumbbell)

        XCTAssertEqual(draft.equipmentType, .dumbbell)
        XCTAssertTrue(draft.hasCustomEquipment)
        XCTAssertEqual(draft.makeSnapshot().equipmentTypeRaw, EquipmentType.dumbbell.rawValue)

        let persisted: Exercise = try stored(id, in: container)
        XCTAssertEqual(persisted.equipmentType, .olympicBar)
        XCTAssertFalse(persisted.hasCustomEquipment)
    }

    func testA3ChangingTheMuscleGroupDoesNotTouchThePersistedExercise() throws {
        let container: ModelContainer = try makeContainer()
        let id: UUID = try seed(makeExercise(), in: container)

        var draft: ExerciseSettingsDraft = ExerciseSettingsDraft(exercise: try stored(id, in: container))
        draft.selectMuscleGroup(.upperBack)

        XCTAssertEqual(draft.muscleGroup, .upperBack)
        // El grupo objetivo manda como primer músculo principal del borrador.
        XCTAssertEqual(draft.makeSnapshot().primaryMuscles.first, .upperBack)
        XCTAssertEqual(try stored(id, in: container).muscleGroup, .chest)
    }

    func testA4EditingTheRepRangesDoesNotTouchThePersistedExercise() throws {
        let container: ModelContainer = try makeContainer()
        let id: UUID = try seed(makeExercise(), in: container)

        var draft: ExerciseSettingsDraft = ExerciseSettingsDraft(exercise: try stored(id, in: container))
        draft.targetRepsMin = 10
        draft.targetRepsMax = 12

        let snapshot: ExerciseSettingsSnapshot = draft.makeSnapshot()
        XCTAssertEqual(snapshot.targetRepsMin, 10)
        XCTAssertEqual(snapshot.targetRepsMax, 12)

        let persisted: Exercise = try stored(id, in: container)
        XCTAssertEqual(persisted.targetRepsMin, 6)
        XCTAssertEqual(persisted.targetRepsMax, 8)
    }

    func testA5EditingBothMuscleListsDoesNotTouchThePersistedExercise() throws {
        let container: ModelContainer = try makeContainer()
        let id: UUID = try seed(makeExercise(), in: container)

        let persistedBefore: Exercise = try stored(id, in: container)
        var draft: ExerciseSettingsDraft = ExerciseSettingsDraft(exercise: persistedBefore)
        draft.primaryMuscles = [.chest, .triceps]
        draft.secondaryMuscles = [.shoulder]

        let snapshot: ExerciseSettingsSnapshot = draft.makeSnapshot()
        XCTAssertEqual(snapshot.primaryMuscles, [.chest, .triceps])
        XCTAssertEqual(snapshot.secondaryMuscles, [.shoulder])

        let persisted: Exercise = try stored(id, in: container)
        XCTAssertEqual(persisted.primaryMuscles, [.chest])
        XCTAssertEqual(persisted.secondaryMuscles, [.shoulder, .triceps])
    }

    func testA6DiscardingTheDraftPersistsNothing() throws {
        let container: ModelContainer = try makeContainer()
        let id: UUID = try seed(makeExercise(), in: container)

        // Contexto compartido simulado: es el que leería la pantalla.
        let sharedContext: ModelContext = makeContext(container)
        let fetched: [Exercise] = try sharedContext.fetch(FetchDescriptor<Exercise>())
        let sharedExercise: Exercise = try XCTUnwrap(fetched.first)

        var draft: ExerciseSettingsDraft = ExerciseSettingsDraft(exercise: sharedExercise)
        draft.name = "Nombre descartado"
        draft.notes = "Nota descartada"
        draft.selectEquipment(.dumbbell)
        draft.requiresStraps = true

        // Cancelar = descartar el borrador: ni save ni rollback.
        XCTAssertFalse(sharedContext.hasChanges)

        let persisted: Exercise = try stored(id, in: container)
        XCTAssertEqual(persisted.name, "Press banca")
        XCTAssertEqual(persisted.notes, "")
        XCTAssertEqual(persisted.equipmentType, .olympicBar)
        XCTAssertFalse(persisted.requiresStraps)
    }

    func testA7SaveFailureLeavesThePersistedExerciseIntact() throws {
        let container: ModelContainer = try makeContainer()
        let id: UUID = try seed(makeExercise(), in: container)

        var draft: ExerciseSettingsDraft = ExerciseSettingsDraft(exercise: try stored(id, in: container))
        draft.name = "Press banca editado"
        draft.notes = "borrador"
        draft.selectEquipment(.dumbbell)

        XCTAssertThrowsError(
            try ExerciseSettingsSaveService.save(
                draft.makeSnapshot(),
                for: draft.exerciseID,
                container: container,
                save: { (_: ModelContext) throws -> Void in throw SimulatedSaveError() }
            )
        )

        let persisted: Exercise = try stored(id, in: container)
        XCTAssertEqual(persisted.name, "Press banca")
        XCTAssertEqual(persisted.notes, "")
        XCTAssertEqual(persisted.equipmentType, .olympicBar)
        XCTAssertEqual(try storedFlags(for: id, in: container), .none)

        // El borrador no se ha tocado: se puede reintentar tal cual.
        XCTAssertEqual(draft.name, "Press banca editado")
        XCTAssertEqual(draft.notes, "borrador")
    }

    func testA8RetryingTheSaveCompletesTheOperation() throws {
        let container: ModelContainer = try makeContainer()
        let id: UUID = try seed(makeExercise(), in: container)

        var draft: ExerciseSettingsDraft = ExerciseSettingsDraft(exercise: try stored(id, in: container))
        draft.name = "Press banca retomado"
        draft.notes = "nota definitiva"
        let snapshot: ExerciseSettingsSnapshot = draft.makeSnapshot()

        XCTAssertThrowsError(
            try ExerciseSettingsSaveService.save(
                snapshot,
                for: draft.exerciseID,
                container: container,
                save: { (_: ModelContext) throws -> Void in throw SimulatedSaveError() }
            )
        )

        let result: ExerciseSettingsSaveResult = try ExerciseSettingsSaveService.save(
            snapshot,
            for: draft.exerciseID,
            container: container
        )

        XCTAssertEqual(result.primaryMuscles, snapshot.primaryMuscles)
        let persisted: Exercise = try stored(id, in: container)
        XCTAssertEqual(persisted.name, "Press banca retomado")
        XCTAssertEqual(persisted.notes, "nota definitiva")
    }

    func testA9PendingChangesOfAnotherExerciseSurviveTheSave() throws {
        let container: ModelContainer = try makeContainer()
        let editedID: UUID = try seed(makeExercise(name: "Press banca"), in: container)
        let pendingID: UUID = try seed(makeExercise(name: "Remo libre"), in: container)

        // Cambio pendiente de otra pantalla en el contexto compartido.
        let sharedContext: ModelContext = makeContext(container)
        let all: [Exercise] = try sharedContext.fetch(FetchDescriptor<Exercise>())
        let pending: Exercise = try XCTUnwrap(all.first { (candidate: Exercise) -> Bool in
            return candidate.id == pendingID
        })
        pending.notes = "cambio pendiente de otra pantalla"
        XCTAssertTrue(sharedContext.hasChanges)

        let edited: Exercise = try XCTUnwrap(all.first { (candidate: Exercise) -> Bool in
            return candidate.id == editedID
        })
        var draft: ExerciseSettingsDraft = ExerciseSettingsDraft(exercise: edited)
        draft.name = "Press banca plano"

        _ = try ExerciseSettingsSaveService.save(
            draft.makeSnapshot(),
            for: draft.exerciseID,
            container: container
        )

        // El guardado aislado no ha descartado el contexto compartido.
        XCTAssertTrue(sharedContext.hasChanges)
        XCTAssertEqual(pending.notes, "cambio pendiente de otra pantalla")
        XCTAssertEqual(try stored(pendingID, in: container).notes, "")
        // Y el ejercicio editado sí se ha guardado.
        XCTAssertEqual(try stored(editedID, in: container).name, "Press banca plano")
    }

    func testA10NoSimultaneousSavesOfTheSameDraft() {
        var state: ExerciseSettingsSaveState = ExerciseSettingsSaveState()
        XCTAssertFalse(state.isSaving)
        XCTAssertTrue(state.begin())
        XCTAssertTrue(state.isSaving)
        // Un segundo intento mientras se guarda no arranca otra operación.
        XCTAssertFalse(state.begin())
        XCTAssertTrue(state.isSaving)

        state.fail("No se pudo guardar")
        XCTAssertFalse(state.isSaving)
        XCTAssertEqual(state.message, "No se pudo guardar")

        // El reintento vuelve a empezar desde un estado limpio.
        XCTAssertTrue(state.begin())
        state.succeed()
        XCTAssertFalse(state.isSaving)
        XCTAssertNil(state.message)
    }

    func testA11BlankNameIsRejectedBeforeSaving() throws {
        let container: ModelContainer = try makeContainer()
        let id: UUID = try seed(makeExercise(), in: container)

        var draft: ExerciseSettingsDraft = ExerciseSettingsDraft(exercise: try stored(id, in: container))
        draft.name = "   "

        XCTAssertNotNil(draft.validationError)
        XCTAssertEqual(try stored(id, in: container).name, "Press banca")
    }
}
