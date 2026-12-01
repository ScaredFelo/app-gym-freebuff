import XCTest
import Foundation
import SwiftData
import CoreGraphics
import SwiftUI

@testable import AppGym

final class VariantAndExerciseTests: XCTestCase {

    func testVariantAvailabilityComesFromTheCatalog() throws {
        let catalog: ExerciseCatalogStore = try TestResources.catalogStore()

        XCTAssertNotNil(catalog.variant(for: .push, occurrences: 1, suffix: ""))
        XCTAssertNotNil(catalog.variant(for: .arms, occurrences: 2, suffix: "A"))
        XCTAssertNotNil(catalog.variant(for: .arms, occurrences: 2, suffix: "B"))
        XCTAssertNil(catalog.variant(for: .arms, occurrences: 3, suffix: "C"))

        XCTAssertNotNil(catalog.variant(for: .legs, occurrences: 3, suffix: "C"))
        XCTAssertNotNil(catalog.variant(for: .upper, occurrences: 3, suffix: "C"))
        XCTAssertNotNil(catalog.variant(for: .fullBody, occurrences: 3, suffix: "C"))
    }

    func testVariantsAreAssignedChronologically() throws {
        let catalog: ExerciseCatalogStore = try TestResources.catalogStore()
        let proposal = SplitProposal(
            w: 3,
            l: 3,
            u: 0,
            expression: "Legs x3",
            sessions: [.legs, .legs, .legs]
        )

        let week: GeneratedWeek = try RoutineGenerator.generate(proposal: proposal, catalog: catalog)

        XCTAssertEqual(week.sessionNames, ["Legs A", "Legs B", "Legs C"])
        XCTAssertEqual(week.sessions.map { $0.variantSuffix }, ["A", "B", "C"])
    }

    func testMissingVariantStopsGeneration() throws {
        let catalog: ExerciseCatalogStore = try TestResources.catalogStore()
        let proposal = SplitProposal(
            w: 3,
            l: 0,
            u: 3,
            expression: "Arms x3",
            sessions: [.arms, .arms, .arms]
        )

        XCTAssertThrowsError(try RoutineGenerator.generate(proposal: proposal, catalog: catalog))
    }

    func testTooManyOccurrencesStopsGeneration() throws {
        let catalog: ExerciseCatalogStore = try TestResources.catalogStore()
        let proposal = SplitProposal(
            w: 4,
            l: 0,
            u: 4,
            expression: "Upper x4",
            sessions: [.upper, .upper, .upper, .upper]
        )

        XCTAssertThrowsError(try RoutineGenerator.generate(proposal: proposal, catalog: catalog))
    }

    func testExercisesAreCompoundFirstThenAlphabetical() throws {
        let catalog: ExerciseCatalogStore = try TestResources.catalogStore()
        let proposal = SplitProposal(
            w: 1,
            l: 0,
            u: 1,
            expression: "Upper",
            sessions: [.upper]
        )

        let week: GeneratedWeek = try RoutineGenerator.generate(proposal: proposal, catalog: catalog)
        let session: GeneratedSession = try XCTUnwrap(week.sessions.first)

        var isolationStarted: Bool = false
        for exercise in session.exercises {
            if exercise.isCompound && isolationStarted {
                XCTFail("Un ejercicio complejo aparece después de un aislamiento")
            }
            if !exercise.isCompound {
                isolationStarted = true
            }
        }

        let compoundNames: [String] = session.exercises
            .filter { $0.isCompound }
            .map { ExerciseRules.normalizedName($0.name) }
        XCTAssertEqual(compoundNames, compoundNames.sorted())

        let isolationNames: [String] = session.exercises
            .filter { !$0.isCompound }
            .map { ExerciseRules.normalizedName($0.name) }
        XCTAssertEqual(isolationNames, isolationNames.sorted())
    }

    func testCatalogSetsRepsAndRestArePreserved() throws {
        let catalog: ExerciseCatalogStore = try TestResources.catalogStore()
        let proposal = SplitProposal(
            w: 1,
            l: 3,
            u: 0,
            expression: "Legs",
            sessions: [.legs]
        )

        let week: GeneratedWeek = try RoutineGenerator.generate(proposal: proposal, catalog: catalog)
        let session: GeneratedSession = try XCTUnwrap(week.sessions.first)
        let variant: CatalogRoutineVariant = try XCTUnwrap(
            catalog.variant(for: .legs, occurrences: 1, suffix: "")
        )

        XCTAssertEqual(session.exercises.count, variant.exercises.count)

        for generated in session.exercises {
            guard let record = variant.exercises.first(where: { $0.name == generated.name }) else {
                XCTFail("El ejercicio \(generated.name) no pertenece a la variante")
                continue
            }

            XCTAssertEqual(generated.sets, record.sets)
            XCTAssertEqual(generated.repsMin, record.repsMin)
            XCTAssertEqual(generated.repsMax, record.repsMax)
            XCTAssertEqual(generated.restSeconds, record.restSeconds)
            XCTAssertEqual(generated.isCompound, record.isCompound)
            XCTAssertEqual(generated.requiresStraps, record.requiresStraps)
        }
    }

    func testEveryCatalogExerciseHasMappedPrimaryMuscle() throws {
        for record in try allCatalogRecords() {
            XCTAssertFalse(
                ExerciseRules.primaryMuscles(for: record).isEmpty,
                "Sin grupo muscular principal: \(record.name) (\(record.primaryRaw))"
            )
        }
    }

    func testEquipmentAssignmentsAreBackedByTheExerciseName() throws {
        for record in try allCatalogRecords() {
            let normalized: String = ExerciseRules.normalizedName(record.name)
            let equipment: EquipmentType = ExerciseRules.equipment(for: record.name)

            switch equipment {
            case .cable:
                XCTAssertTrue(
                    normalized.contains("polea") || normalized.contains("cable")
                        || normalized.contains("gironda") || normalized.contains("jalon")
                        || normalized.contains("face pull"),
                    "Polea sin evidencia en el nombre: \(record.name)"
                )
            case .plateLoadedMachine:
                XCTAssertTrue(normalized.contains("prensa"), "Disco sin «prensa» en el nombre: \(record.name)")
            case .selectorizedMachine:
                XCTAssertTrue(
                    normalized.contains("maquina") || normalized.contains("curl femoral"),
                    "Selectorizada sin evidencia en el nombre: \(record.name)"
                )
            case .smithMachine:
                XCTAssertTrue(normalized.contains("multipower"), "Multipower sin evidencia: \(record.name)")
            case .dumbbell:
                XCTAssertTrue(normalized.contains("mancuerna"), "Mancuerna sin evidencia: \(record.name)")
            case .ezBar:
                XCTAssertTrue(normalized.contains("barra z"), "Barra EZ sin evidencia: \(record.name)")
            case .olympicBar:
                XCTAssertTrue(normalized.contains("barra olimpica"), "Olímpica sin evidencia: \(record.name)")
            case .standardBar:
                XCTAssertTrue(normalized.contains("barra"), "Barra estándar sin evidencia: \(record.name)")
                XCTAssertFalse(normalized.contains("barra z"), "Una barra Z no es estándar: \(record.name)")
                XCTAssertFalse(normalized.contains("barra olimpica"), "Una olímpica no es estándar: \(record.name)")
            case .fixedBar:
                XCTAssertTrue(normalized.contains("paralelas"), "Barra fija sin evidencia: \(record.name)")
            case .bodyweight:
                XCTAssertTrue(normalized.contains("peso corporal"), "Peso corporal sin evidencia: \(record.name)")
            case .cardioMachine, .pendingClassification:
                break
            }
        }
    }

    func testGenericMachineStaysPending() throws {
        let records: [CatalogExerciseRecord] = try allCatalogRecords()

        XCTAssertEqual(ExerciseRules.equipment(for: "Curl femoral sentado"), .selectorizedMachine)
        XCTAssertEqual(ExerciseRules.equipment(for: "Extensión de cuádriceps en máquina"), .selectorizedMachine)
        XCTAssertEqual(ExerciseRules.equipment(for: "Sentadilla hack en máquina"), .pendingClassification)
        XCTAssertEqual(ExerciseRules.equipment(for: "Sentadilla pendular en máquina"), .pendingClassification)
        XCTAssertEqual(ExerciseRules.equipment(for: "Isolateral reverse fly en máquina"), .pendingClassification)
        XCTAssertEqual(ExerciseRules.equipment(for: "Curl de bíceps en banco Scott en máquina"), .pendingClassification)
        XCTAssertEqual(ExerciseRules.equipment(for: "Hip thrust en máquina"), .pendingClassification)
        XCTAssertEqual(ExerciseRules.equipment(for: "Press plano en máquina convergente"), .pendingClassification)
        XCTAssertEqual(ExerciseRules.equipment(for: "Remo con pecho apoyado en máquina"), .pendingClassification)
        XCTAssertEqual(ExerciseRules.equipment(for: "Encogimientos de trapecio en máquina"), .pendingClassification)
        XCTAssertEqual(ExerciseRules.equipment(for: "Prensa de piernas inclinada"), .plateLoadedMachine)
        XCTAssertEqual(ExerciseRules.equipment(for: "Press banca inclinado en multipower"), .smithMachine)
        XCTAssertEqual(ExerciseRules.equipment(for: "Curl de bíceps con barra Z"), .ezBar)
        XCTAssertEqual(ExerciseRules.equipment(for: "Peso muerto rumano con barra"), .standardBar)
        XCTAssertEqual(ExerciseRules.equipment(for: "Remo libre con barra"), .standardBar)
        XCTAssertEqual(ExerciseRules.equipment(for: "Sentadilla búlgara con mancuernas"), .dumbbell)
        XCTAssertEqual(ExerciseRules.equipment(for: "Fondos en paralelas lastrados"), .pendingClassification)
        XCTAssertEqual(ExerciseRules.equipment(for: "Press banca con barra olímpica"), .olympicBar)

        let pending: [CatalogExerciseRecord] = records.filter {
            ExerciseRules.equipment(for: $0.name) == .pendingClassification
        }
        XCTAssertFalse(pending.isEmpty, "El catálogo debe marcar como pendientes las máquinas no distinguibles")
    }

    func testSelectorizedMachinesAreAnExplicitSubset() throws {
        let selectorized: [String] = [
            "Abducción de cadera en máquina",
            "Aductores en máquina",
            "Aperturas en máquina contractora (Peck deck)",
            "Curl femoral sentado",
            "Curl femoral tumbado",
            "Elevaciones laterales en máquina",
            "Elevación de talones de pie en máquina",
            "Elevación de talones sentado en máquina",
            "Extensión de cuádriceps en máquina",
            "Press de hombro en máquina"
        ]

        for name in selectorized {
            XCTAssertEqual(ExerciseRules.equipment(for: name), .selectorizedMachine, name)
        }

        XCTAssertFalse(EquipmentType.selectorizedMachine.usesPlates)
        XCTAssertEqual(EquipmentType.selectorizedMachine.baseWeight, 0.0)
        XCTAssertTrue(EquipmentType.standardBar.usesPlates)
        XCTAssertNotEqual(EquipmentType.standardBar, .olympicBar)
        XCTAssertNotEqual(EquipmentType.standardBar, .ezBar)

        let selectorizedResult = PlateCalculatorService.calculate(
            totalWeight: 60.0,
            equipmentType: .selectorizedMachine,
            availablePlates: [20.0, 10.0, 5.0]
        )
        XCTAssertFalse(selectorizedResult.usesPlates)
        XCTAssertTrue(selectorizedResult.platesPerSide.isEmpty)
        XCTAssertEqual(selectorizedResult.achievedTotalWeight, 60.0)

        let standardBar = PlateCalculatorService.calculate(
            totalWeight: 60.0,
            equipmentType: .standardBar,
            availablePlates: [20.0, 10.0, 5.0]
        )
        XCTAssertTrue(standardBar.usesPlates)
        XCTAssertEqual(standardBar.barWeight, UserSettingsManager.standardBarWeight)
    }

    func testStandardBarWeightIsConfigurableAndKeepsPlateMath() throws {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: UserSettingsManager.standardBarWeightKey)
        defer {
            if let previous {
                defaults.set(previous, forKey: UserSettingsManager.standardBarWeightKey)
            } else {
                defaults.removeObject(forKey: UserSettingsManager.standardBarWeightKey)
            }
        }

        defaults.set(12.0, forKey: UserSettingsManager.standardBarWeightKey)
        XCTAssertEqual(EquipmentType.standardBar.baseWeight, 12.0)

        let result = PlateCalculatorService.calculate(
            totalWeight: 32.0,
            equipmentType: .standardBar,
            availablePlates: [10.0, 5.0, 2.5, 1.25]
        )
        XCTAssertEqual(result.barWeight, 12.0)
        XCTAssertEqual(result.platesPerSide.reduce(0.0) { $0 + $1 }, 10.0)
        XCTAssertEqual(result.achievedTotalWeight, 32.0)
    }

    func testUniqueSheetPreservesNotationsAndBiomechanics() throws {
        let catalog: ExerciseCatalogStore = try TestResources.catalogStore()

        XCTAssertEqual(catalog.file.uniqueExercises.count, 47)

        let exercise = try XCTUnwrap(catalog.file.uniqueExercises.first)
        XCTAssertFalse(exercise.notations.isEmpty)
        XCTAssertFalse(exercise.whyGood.isEmpty)
        XCTAssertFalse(exercise.whyBad.isEmpty)
        XCTAssertFalse(exercise.whenRecommended.isEmpty)
        XCTAssertFalse(exercise.whenNotRecommended.isEmpty)
    }

    func testMuscleSourceTextAndUnmappedTokensArePreserved() throws {
        let records: [CatalogExerciseRecord] = try allCatalogRecords()

        guard let record = records.first(where: { $0.secondaryRaw.contains("Manguito") }) else {
            return XCTFail("El catálogo debe conservar el token «Manguito»")
        }

        let unmapped: [String] = ExerciseRules.unmappedMuscles(in: record.secondaryRaw)
        XCTAssertTrue(unmapped.contains("Manguito"))
    }

    func testDorsalAndMediaAreBothPreserved() {
        let groups: [MuscleGroup] = ExerciseRules.muscleList(from: "Espalda (Dorsal/Media)")
        XCTAssertTrue(groups.contains(.lats))
        XCTAssertTrue(groups.contains(.upperBack))
    }

    func testGeneratedExerciseKeepsCatalogMuscleText() throws {
        let catalog: ExerciseCatalogStore = try TestResources.catalogStore()
        let proposal = SplitProposal(
            w: 1,
            l: 0,
            u: 1,
            expression: "Upper",
            sessions: [.upper]
        )

        let week: GeneratedWeek = try RoutineGenerator.generate(proposal: proposal, catalog: catalog)
        let variant: CatalogRoutineVariant = try XCTUnwrap(catalog.variant(for: .upper, occurrences: 1, suffix: ""))

        for generated in week.sessions.flatMap({ $0.exercises }) {
            guard let record = variant.exercises.first(where: { $0.name == generated.name }) else {
                XCTFail("Ejercicio fuera de la variante: \(generated.name)")
                continue
            }

            XCTAssertEqual(generated.primaryMuscleText, record.primaryRaw)
            XCTAssertEqual(generated.secondaryMuscleText, record.secondaryRaw)
        }
    }

    private func allCatalogRecords() throws -> [CatalogExerciseRecord] {
        let catalog: ExerciseCatalogStore = try TestResources.catalogStore()
        return catalog.file.levels.single.flatMap { $0.exercises }
            + catalog.file.levels.double.flatMap { $0.exercises }
            + catalog.file.levels.triple.flatMap { $0.exercises }
    }

    func testWeekSessionCountMatchesW() throws {
        let catalog: ExerciseCatalogStore = try TestResources.catalogStore()
        let proposal = SplitProposal(
            w: 5,
            l: 3,
            u: 2,
            expression: "(Push/Pull) x2/Legs",
            sessions: [.push, .pull, .push, .pull, .legs]
        )

        let week: GeneratedWeek = try RoutineGenerator.generate(proposal: proposal, catalog: catalog)

        XCTAssertEqual(week.sessions.count, 5)
        XCTAssertEqual(week.restDays, 2)
        XCTAssertEqual(week.sessionNames, ["Push A", "Pull A", "Push B", "Pull B", "Legs"])
    }
}

// MARK: - Deltoides: un músculo, tres porciones

/// Verifica el modelo del hombro, la clasificación de los ejercicios del
/// catálogo y la actualización compatible de los datos ya persistidos.
final class DeltoidClassificationTests: XCTestCase {

    // MARK: Modelo

    func testShoulderIsOneGroupWithThreeSubdivisions() {
        XCTAssertEqual(
            MuscleGroup.deltoidSubdivisions,
            [.deltoidAnterior, .deltoidLateral, .deltoidPosterior]
        )

        for portion in MuscleGroup.deltoidSubdivisions {
            XCTAssertTrue(portion.isDeltoidSubdivision)
            XCTAssertEqual(portion.anatomicalGroup, .shoulder)
            XCTAssertTrue(portion.isShoulder)
        }

        XCTAssertEqual(MuscleGroup.shoulder.anatomicalGroup, .shoulder)
        XCTAssertFalse(MuscleGroup.shoulder.isDeltoidSubdivision)
        XCTAssertEqual(MuscleGroup.shoulderRowCategories, MuscleGroup.deltoidSubdivisions + [.shoulder])
    }

    func testShoulderDoesNotAppearAsThreeIndependentGroups() {
        let shoulderEntries: [MuscleGroup] = MuscleGroup.allCases.filter { (group: MuscleGroup) -> Bool in
            return group.isShoulder
        }

        // Identidad general + tres porciones, todas del mismo músculo.
        XCTAssertEqual(shoulderEntries.count, 4)
        XCTAssertEqual(Set(shoulderEntries.map { $0.anatomicalGroup }), [.shoulder])

        // En Progreso el hombro es una sola fila.
        XCTAssertEqual(MuscleGroup.progressRows.filter { $0.isShoulder }, [.shoulder])
        // Como principal se elige por porción; como secundario, sin subdivisiones.
        XCTAssertFalse(MuscleGroup.primarySelectionCases.contains(.shoulder))
        XCTAssertTrue(MuscleGroup.secondarySelectionCases.contains(.shoulder))
        XCTAssertFalse(MuscleGroup.secondarySelectionCases.contains(.deltoidLateral))
    }

    func testMusclesWithoutSubdivisionsKeepTheirIdentity() {
        for group in [MuscleGroup.chest, .upperBack, .lats, .lowerBack, .quads, .calves] {
            XCTAssertEqual(group.anatomicalGroup, group)
            XCTAssertFalse(group.isDeltoidSubdivision)
        }
    }

    func testOldDeltoidValuesAreReadWithTheNewStructure() {
        XCTAssertEqual(MuscleGroup.mappedValue(for: "Deltoides anterior / lateral"), .deltoidAnterior)
        XCTAssertEqual(MuscleGroup.mappedValue(for: "Deltoides posterior"), .deltoidPosterior)
        XCTAssertEqual(MuscleGroup.mappedValue(for: "Hombros"), .shoulder)
        XCTAssertEqual(MuscleGroup.fromStoredRawValue("Deltoides anterior / lateral"), .deltoidAnterior)
        XCTAssertEqual(
            MuscleGroup.decodeList("Deltoides anterior / lateral|Espalda"),
            [.deltoidAnterior, .upperBack]
        )
    }

    func testCatalogMuscleTokensResolveEachPortion() {
        XCTAssertEqual(ExerciseRules.muscle(for: "Hombro anterior"), .deltoidAnterior)
        XCTAssertEqual(ExerciseRules.muscle(for: "Hombro lateral"), .deltoidLateral)
        XCTAssertEqual(ExerciseRules.muscle(for: "Hombro posterior"), .deltoidPosterior)
        XCTAssertEqual(ExerciseRules.muscle(for: "Hombro"), .shoulder)
        XCTAssertEqual(ExerciseRules.muscle(for: "Deltoides anterior / lateral"), .deltoidAnterior)
    }

    // MARK: Clasificación

    func testLateralRaiseIsClassifiedAsLateralDeltoid() {
        for name in [
            "Elevaciones laterales",
            "Elevaciones laterales mancuerna",
            "Elevaciones laterales en máquina",
            "Elevaciones laterales en polea"
        ] {
            let info: ResolvedExerciseInfo = ExerciseKnowledgeService.inferredInfo(
                named: name,
                fallbackGroup: .shoulder,
                equipmentType: .dumbbell
            )
            XCTAssertEqual(info.primaryMuscles, [.deltoidLateral], name)
        }
    }

    func testFrontRaiseIsClassifiedAsAnteriorDeltoid() {
        let info: ResolvedExerciseInfo = ExerciseKnowledgeService.inferredInfo(
            named: "Elevaciones frontales",
            fallbackGroup: .shoulder,
            equipmentType: .dumbbell
        )

        XCTAssertEqual(info.primaryMuscles, [.deltoidAnterior])
    }

    func testReverseFlyIsClassifiedAsPosteriorDeltoid() {
        for name in [
            "Aperturas inversas en polea",
            "Aperturas inversas en maquina",
            "Pajaros con mancuernas"
        ] {
            let info: ResolvedExerciseInfo = ExerciseKnowledgeService.inferredInfo(
                named: name,
                fallbackGroup: .shoulder,
                equipmentType: .cable
            )
            XCTAssertEqual(info.primaryMuscles, [.deltoidPosterior], name)
        }
    }

    func testOverheadPressKeepsTheAnteriorPortionAfterReview() {
        for name in ["Press militar", "Press Arnold", "Press de hombros en maquina"] {
            let info: ResolvedExerciseInfo = ExerciseKnowledgeService.inferredInfo(
                named: name,
                fallbackGroup: .shoulder,
                equipmentType: .dumbbell
            )
            XCTAssertEqual(info.primaryMuscles, [.deltoidAnterior], name)
            XCTAssertTrue(info.isCompound, name)
        }
    }

    func testFacePullKeepsItsPosteriorClassification() {
        let info: ResolvedExerciseInfo = ExerciseKnowledgeService.inferredInfo(
            named: "Jalón a la cara",
            fallbackGroup: .shoulder,
            equipmentType: .cable
        )

        XCTAssertEqual(info.primaryMuscles, [.deltoidPosterior])
        XCTAssertTrue(info.secondaryMuscles.contains(.upperBack))
    }

    func testCompoundChestKeepsItsMusclesAndGroupsShoulderSecondary() {
        let info: ResolvedExerciseInfo = ExerciseKnowledgeService.inferredInfo(
            named: "Press banca plano",
            fallbackGroup: .chest,
            equipmentType: .olympicBar
        )

        XCTAssertEqual(info.primaryMuscles, [.chest])
        XCTAssertTrue(info.secondaryMuscles.contains(.shoulder))
        XCTAssertTrue(info.secondaryMuscles.contains(.triceps))
        XCTAssertFalse(info.secondaryMuscles.contains { (muscle: MuscleGroup) -> Bool in
            return muscle.isDeltoidSubdivision
        })
    }

    func testOnlyOnePrimaryDeltoidPortionIsKept() {
        let normalized: [MuscleGroup] = MuscleGroup.normalizedPrimaryList(
            [.deltoidLateral, .deltoidAnterior, .chest, .deltoidPosterior]
        )

        XCTAssertEqual(normalized, [.deltoidLateral, .chest])
    }

    func testShoulderSecondaryIsDeduplicatedAgainstThePrimaryPortion() {
        XCTAssertEqual(
            MuscleGroup.normalizedSecondaryList([.shoulder, .triceps], excluding: [.deltoidAnterior]),
            [.triceps]
        )
        // Una subdivisión secundaria se agrupa bajo la identidad general.
        XCTAssertEqual(
            MuscleGroup.normalizedSecondaryList([.deltoidLateral], excluding: []),
            [.shoulder]
        )
    }

    // MARK: Identidad, persistencia y migración

    func testExerciseKeepsItsIdentityWhenClassificationChanges() throws {
        let container: ModelContainer = try ModelContainer(
            for: Schema(versionedSchema: AppSchemaV6.self),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        let context: ModelContext = ModelContext(container)

        let exercise: Exercise = Exercise(
            name: "Elevaciones laterales en polea",
            muscleGroup: .shoulder,
            equipmentType: .cable
        )
        exercise.primaryMuscles = [.deltoidAnterior]
        context.insert(exercise)

        let identity: UUID = exercise.id
        exercise.primaryMuscles = [.deltoidLateral]

        XCTAssertEqual(exercise.id, identity)
        XCTAssertEqual(exercise.muscleGroup, .deltoidLateral)
        XCTAssertEqual(exercise.primaryMuscles, [.deltoidLateral])

        // El valor persistido y el exportado conservan la subdivisión exacta:
        // la rutina compartida guarda `muscleGroupRaw` tal cual.
        XCTAssertEqual(exercise.primaryMusclesRaw, MuscleGroup.deltoidLateral.rawValue)
        XCTAssertEqual(MuscleGroup.decodeList(exercise.primaryMusclesRaw), [.deltoidLateral])
        XCTAssertEqual(MuscleGroup.mappedValue(for: exercise.muscleGroupRaw), .deltoidLateral)
    }

    // MARK: Ayudas de la migración

    private func makeMigrationContainer() throws -> ModelContainer {
        return try ModelContainer(
            for: Schema(versionedSchema: AppSchemaV7.self),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
    }

    /// Guarda el estado de partida desde un contexto propio: la migración abre
    /// otro y solo ve lo ya persistido.
    @MainActor
    private func seedForMigration(_ exercises: [Exercise], in container: ModelContainer) throws {
        let context: ModelContext = ModelContext(container)
        context.autosaveEnabled = false
        for exercise in exercises {
            context.insert(exercise)
        }
        try context.save()
    }

    /// Lee el estado persistido del ejercicio desde un contexto nuevo.
    @MainActor
    private func storedExercise(id: UUID, in container: ModelContainer) throws -> Exercise {
        let context: ModelContext = ModelContext(container)
        let exercises: [Exercise] = try context.fetch(FetchDescriptor<Exercise>())
        return try XCTUnwrap(exercises.first { (exercise: Exercise) -> Bool in
            return exercise.id == id
        })
    }

    /// Ejecuta la migración real (no un mock) con la bandera limpia y la
    /// devuelve a su estado neutro al terminar.
    @MainActor
    private func runDeltoidMigration(on container: ModelContainer) {
        let flagKey: String = ExerciseKnowledgeService.deltoidSubdivisionMigrationFlagKey
        UserDefaults.standard.removeObject(forKey: flagKey)
        defer { UserDefaults.standard.removeObject(forKey: flagKey) }

        _ = ExerciseKnowledgeService.migrateDeltoidSubdivisionsIfNeeded(container: container)
    }

    // MARK: Migración desde la estructura antigua

    @MainActor
    func testUntouchedOfficialRowReceivesTheNewLateralClassification() throws {
        let container: ModelContainer = try makeMigrationContainer()

        let exercise: Exercise = Exercise(
            name: "Elevaciones laterales en polea",
            muscleGroup: .shoulder,
            equipmentType: .cable,
            catalogPrimaryMusclesText: "Hombro lateral",
            catalogSecondaryMusclesText: "Espalda alta"
        )
        // Exactamente lo que guardaba la versión anterior del catálogo.
        exercise.primaryMusclesRaw = "Deltoides anterior / lateral"
        exercise.secondaryMusclesRaw = "Espalda alta / Trapecio"
        let identity: UUID = exercise.id
        try seedForMigration([exercise], in: container)

        runDeltoidMigration(on: container)

        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertEqual(stored.primaryMuscles, [.deltoidLateral])
        XCTAssertEqual(stored.muscleGroup, .deltoidLateral)
        XCTAssertEqual(stored.secondaryMuscles, [.upperBack])
    }

    @MainActor
    func testOfficialRowWithCustomPrimaryKeepsTheUserSelection() throws {
        let container: ModelContainer = try makeMigrationContainer()

        let exercise: Exercise = Exercise(
            name: "Elevaciones laterales en polea",
            muscleGroup: .deltoidAnterior,
            equipmentType: .cable,
            catalogPrimaryMusclesText: "Hombro lateral",
            catalogSecondaryMusclesText: "Espalda alta"
        )
        // Elección hecha con la interfaz nueva: el texto no es ambiguo.
        exercise.primaryMuscles = [.deltoidAnterior]
        exercise.secondaryMuscles = [.upperBack]
        let identity: UUID = exercise.id
        try seedForMigration([exercise], in: container)

        runDeltoidMigration(on: container)

        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertEqual(stored.primaryMuscles, [.deltoidAnterior])
        XCTAssertEqual(stored.muscleGroup, .deltoidAnterior)
    }

    @MainActor
    func testOfficialRowWithCustomSecondaryKeepsTheUserSelection() throws {
        let container: ModelContainer = try makeMigrationContainer()

        let exercise: Exercise = Exercise(
            name: "Press banca inclinado en multipower",
            muscleGroup: .chest,
            equipmentType: .olympicBar,
            catalogPrimaryMusclesText: "Pecho",
            catalogSecondaryMusclesText: "Hombro anterior / lateral, Tríceps"
        )
        exercise.primaryMuscles = [.chest]
        // El usuario quitó el hombro de los secundarios y añadió bíceps.
        exercise.secondaryMusclesRaw = "Bíceps"
        let identity: UUID = exercise.id
        try seedForMigration([exercise], in: container)

        runDeltoidMigration(on: container)

        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertEqual(stored.primaryMuscles, [.chest])
        XCTAssertEqual(stored.secondaryMuscles, [.biceps])
    }

    @MainActor
    func testOfficialRowWithBothListsCustomizedKeepsBoth() throws {
        let container: ModelContainer = try makeMigrationContainer()

        let exercise: Exercise = Exercise(
            name: "Elevaciones laterales en polea",
            muscleGroup: .deltoidPosterior,
            equipmentType: .cable,
            catalogPrimaryMusclesText: "Hombro lateral",
            catalogSecondaryMusclesText: "Espalda alta"
        )
        exercise.primaryMuscles = [.deltoidPosterior]
        exercise.secondaryMusclesRaw = "Antebrazos"
        let identity: UUID = exercise.id
        try seedForMigration([exercise], in: container)

        runDeltoidMigration(on: container)

        let stored: Exercise = try storedExercise(id: identity, in: container)
        XCTAssertEqual(stored.primaryMuscles, [.deltoidPosterior])
        XCTAssertEqual(stored.secondaryMuscles, [.forearms])
    }

    @MainActor
    func testCustomExercisesAreNeverReclassified() throws {
        let container: ModelContainer = try makeMigrationContainer()

        // Ejercicio propio con nombre propio: solo se normaliza el texto.
        let own: Exercise = Exercise(
            name: "Mi elevación casera",
            muscleGroup: .shoulder,
            equipmentType: .cable
        )
        own.primaryMusclesRaw = "Deltoides anterior / lateral"

        // Ejercicio propio que se llama igual que uno del catálogo, sin el texto
        // de procedencia: el caso es ambiguo y se conservan sus datos.
        let lookalike: Exercise = Exercise(
            name: "Elevaciones laterales en polea",
            muscleGroup: .shoulder,
            equipmentType: .cable
        )
        lookalike.primaryMusclesRaw = "Deltoides anterior / lateral"

        // Fila oficial antigua pero sin metadato de procedencia: tampoco se
        // reclasifica por inferencia (§5.1, se prioriza el dato guardado).
        let ambiguous: Exercise = Exercise(
            name: "Elevaciones laterales en máquina",
            muscleGroup: .shoulder,
            equipmentType: .selectorizedMachine
        )
        ambiguous.primaryMusclesRaw = "Deltoides anterior / lateral"

        let ownID: UUID = own.id
        let lookalikeID: UUID = lookalike.id
        let ambiguousID: UUID = ambiguous.id

        try seedForMigration([own, lookalike, ambiguous], in: container)

        runDeltoidMigration(on: container)

        let storedOwn: Exercise = try storedExercise(id: ownID, in: container)
        let storedLookalike: Exercise = try storedExercise(id: lookalikeID, in: container)
        let storedAmbiguous: Exercise = try storedExercise(id: ambiguousID, in: container)

        XCTAssertEqual(storedOwn.primaryMuscles, [.deltoidAnterior])
        XCTAssertEqual(storedOwn.id, ownID)
        XCTAssertEqual(storedLookalike.primaryMuscles, [.deltoidAnterior])
        XCTAssertEqual(storedLookalike.id, lookalikeID)
        XCTAssertEqual(storedAmbiguous.primaryMuscles, [.deltoidAnterior])
        XCTAssertEqual(storedAmbiguous.id, ambiguousID)
        // Sin evidencia suficiente el `raw` ambiguo tampoco se reescribe.
        XCTAssertEqual(storedOwn.primaryMusclesRaw, "Deltoides anterior / lateral")
        XCTAssertEqual(storedAmbiguous.primaryMusclesRaw, "Deltoides anterior / lateral")

        let verify: ModelContext = ModelContext(container)
        XCTAssertEqual(try verify.fetchCount(FetchDescriptor<Exercise>()), 3)
    }

    @MainActor
    func testDeltoidMigrationIsIdempotentAndPreservesHistory() throws {
        let container: ModelContainer = try makeMigrationContainer()

        let official: Exercise = Exercise(
            name: "Elevaciones laterales en polea",
            muscleGroup: .shoulder,
            equipmentType: .cable,
            catalogPrimaryMusclesText: "Hombro lateral"
        )
        official.primaryMusclesRaw = "Deltoides anterior / lateral"
        let officialID: UUID = official.id

        // Historial asociado al ejercicio oficial: la migración no lo toca.
        let workout: WorkoutSession = WorkoutSession(
            startDate: Date(timeIntervalSince1970: 1_700_000_000),
            endDate: Date(timeIntervalSince1970: 1_700_003_600),
            routineName: "PUSH"
        )
        let log: WorkoutSetLog = WorkoutSetLog(
            date: Date(timeIntervalSince1970: 1_700_001_000),
            weight: 12.5,
            reps: 10,
            isCompleted: true,
            setNumber: 1,
            exercise: official,
            session: workout
        )
        workout.setsCompleted = [log]
        let logID: UUID = log.id

        // Todo en un mismo contexto: SwiftData no admite relaciones entre
        // objetos de contextos distintos.
        let seedContext: ModelContext = ModelContext(container)
        seedContext.autosaveEnabled = false
        seedContext.insert(official)
        seedContext.insert(workout)
        seedContext.insert(log)
        try seedContext.save()

        runDeltoidMigration(on: container)

        let stored: Exercise = try storedExercise(id: officialID, in: container)
        XCTAssertEqual(stored.primaryMuscles, [.deltoidLateral])
        XCTAssertEqual(stored.id, officialID)
        XCTAssertEqual(stored.secondaryMuscles, [.upperBack])

        let verify: ModelContext = ModelContext(container)
        XCTAssertEqual(try verify.fetchCount(FetchDescriptor<Exercise>()), 1)
        XCTAssertEqual(try verify.fetchCount(FetchDescriptor<WorkoutSession>()), 1)

        let storedLog: WorkoutSetLog = try XCTUnwrap(try verify.fetch(FetchDescriptor<WorkoutSetLog>()).first)
        XCTAssertEqual(storedLog.id, logID)
        XCTAssertEqual(storedLog.exercise?.id, officialID)
        XCTAssertEqual(storedLog.weight, 12.5, accuracy: 0.0001)
        XCTAssertEqual(storedLog.reps, 10)
        XCTAssertTrue(storedLog.isCompleted)

        // Idempotente de verdad: una segunda pasada con la bandera limpia deja
        // la clasificación ya migrada exactamente igual.
        runDeltoidMigration(on: container)
        XCTAssertEqual(try storedExercise(id: officialID, in: container).primaryMuscles, [.deltoidLateral])
        XCTAssertEqual(try verify.fetchCount(FetchDescriptor<Exercise>()), 1)

        // Y con la bandera puesta la migración no vuelve a tocar nada.
        let flagKey: String = ExerciseKnowledgeService.deltoidSubdivisionMigrationFlagKey
        let editContext: ModelContext = ModelContext(container)
        let edited: Exercise = try XCTUnwrap(
            try editContext.fetch(FetchDescriptor<Exercise>()).first { (exercise: Exercise) -> Bool in
                return exercise.id == officialID
            }
        )
        edited.primaryMusclesRaw = "Deltoides anterior / lateral"
        try editContext.save()

        UserDefaults.standard.set(true, forKey: flagKey)
        defer { UserDefaults.standard.removeObject(forKey: flagKey) }
        _ = ExerciseKnowledgeService.migrateDeltoidSubdivisionsIfNeeded(container: container)
        XCTAssertEqual(try storedExercise(id: officialID, in: container).primaryMusclesRaw, "Deltoides anterior / lateral")
    }

    // MARK: Mapa anatómico

    func testBothViewsKeepTheirOriginalMuscleShapes() {
        let front: [AnatomicalMuscleItem] = FrontHumanSilhouetteView.muscleItems
        let back: [AnatomicalMuscleItem] = BackHumanSilhouetteView.muscleItems

        XCTAssertEqual(front.filter { $0.muscle == .chest }.count, 2)
        XCTAssertEqual(front.filter { $0.muscle == .deltoidAnterior }.count, 2)
        XCTAssertEqual(front.filter { $0.muscle == .biceps }.count, 2)
        XCTAssertEqual(front.filter { $0.muscle == .quads }.count, 2)

        XCTAssertEqual(back.filter { $0.muscle == .deltoidPosterior }.count, 2)
        XCTAssertEqual(back.filter { $0.muscle == .upperBack }.count, 1)
        XCTAssertEqual(back.filter { $0.muscle == .lats }.count, 2)
        XCTAssertEqual(back.filter { $0.muscle == .glutes }.count, 2)
    }

    func testLateralDeltoidShapeExistsInBothViewsAsTheSameSubdivision() {
        let front: [AnatomicalMuscleItem] = FrontHumanSilhouetteView.muscleItems.filter { $0.muscle == .deltoidLateral }
        let back: [AnatomicalMuscleItem] = BackHumanSilhouetteView.muscleItems.filter { $0.muscle == .deltoidLateral }

        XCTAssertEqual(front.count, 2)
        XCTAssertEqual(back.count, 2)
        // La misma subdivisión en las dos vistas, no dos músculos.
        XCTAssertEqual(Set(front.map { $0.muscle }), [.deltoidLateral])
        XCTAssertEqual(Set(back.map { $0.muscle }), [.deltoidLateral])
        XCTAssertEqual(front.map { $0.id }.sorted(), ["lateral-delt-l", "lateral-delt-r"])
        XCTAssertEqual(back.map { $0.id }.sorted(), front.map { $0.id }.sorted())
    }

    func testLateralShapeUsesTheOuterShoulderContour() {
        let lateral: CGRect = DeltoidMapGeometry.lateralDeltoidRect(mirrored: false)
        let anterior: CGRect = CGRect(x: 24.0, y: 42.0, width: 22.0, height: 20.0)

        // Ocupa el borde exterior del hombro, fuera de la elipse anterior.
        XCTAssertLessThan(lateral.minX, anterior.minX)
        XCTAssertLessThanOrEqual(lateral.maxX, anterior.minX + 1.5)
        XCTAssertGreaterThan(lateral.height, anterior.height)

        let mirrored: CGRect = DeltoidMapGeometry.lateralDeltoidRect(mirrored: true)
        XCTAssertEqual(mirrored.minX, 120.0 - lateral.maxX, accuracy: 0.001)
        XCTAssertEqual(mirrored.width, lateral.width, accuracy: 0.001)
    }

    func testLateralPolygonIsMirroredButRepresentsOneMuscle() {
        let left: [CGPoint] = DeltoidMapGeometry.lateralDeltoidPoints(mirrored: false)
        let right: [CGPoint] = DeltoidMapGeometry.lateralDeltoidPoints(mirrored: true)

        XCTAssertFalse(left.isEmpty)
        XCTAssertEqual(left.count, right.count)
        for (index, point) in left.enumerated() {
            XCTAssertEqual(right[index].x, 1.0 - point.x, accuracy: 0.0001)
            XCTAssertEqual(right[index].y, point.y, accuracy: 0.0001)
        }
    }

    func testLateralSelectionDoesNotLightAnteriorOrPosterior() {
        XCTAssertEqual(
            MuscleHighlightResolver.role(for: .deltoidLateral, primaryMuscles: [.deltoidLateral], secondaryMuscles: []),
            .primary
        )
        XCTAssertEqual(
            MuscleHighlightResolver.role(for: .deltoidAnterior, primaryMuscles: [.deltoidLateral], secondaryMuscles: []),
            .inactive
        )
        XCTAssertEqual(
            MuscleHighlightResolver.role(for: .deltoidPosterior, primaryMuscles: [.deltoidLateral], secondaryMuscles: []),
            .inactive
        )
    }

    func testAnteriorAndPosteriorSelectionsKeepTheirOwnRegions() {
        XCTAssertEqual(
            MuscleHighlightResolver.role(for: .deltoidAnterior, primaryMuscles: [.deltoidAnterior], secondaryMuscles: []),
            .primary
        )
        XCTAssertEqual(
            MuscleHighlightResolver.role(for: .deltoidLateral, primaryMuscles: [.deltoidAnterior], secondaryMuscles: []),
            .inactive
        )
        XCTAssertEqual(
            MuscleHighlightResolver.role(for: .deltoidPosterior, primaryMuscles: [.deltoidPosterior], secondaryMuscles: []),
            .primary
        )
        XCTAssertEqual(
            MuscleHighlightResolver.role(for: .deltoidAnterior, primaryMuscles: [.deltoidPosterior], secondaryMuscles: []),
            .inactive
        )
    }

    func testSecondaryShoulderLightsTheWholeMuscleAsSecondary() {
        for shape in MuscleGroup.deltoidSubdivisions {
            XCTAssertEqual(
                MuscleHighlightResolver.role(
                    for: shape,
                    primaryMuscles: [.chest],
                    secondaryMuscles: [.shoulder]
                ),
                .secondary,
                shape.rawValue
            )
        }

        XCTAssertEqual(
            MuscleHighlightResolver.role(for: .chest, primaryMuscles: [.chest], secondaryMuscles: [.shoulder]),
            .primary
        )
    }
}
