import XCTest
import Foundation
import SwiftData

@testable import AppGym

// MARK: - Cálculo del volumen semanal

/// Verifica que la gráfica de volumen separa series objetivo y secundarias a
/// partir de los datos reales de las sesiones (nunca del nombre del ejercicio
/// por sí solo) y que ambas categorías comparten la misma semana.
final class WeeklyMuscleVolumeCalculationTests: XCTestCase {

    private var container: ModelContainer!
    private var context: ModelContext!
    private let referenceDate: Date = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUpWithError() throws {
        try super.setUpWithError()
        let schema: Schema = Schema(versionedSchema: AppSchemaV6.self)
        let configuration: ModelConfiguration = ModelConfiguration(isStoredInMemoryOnly: true)
        container = try ModelContainer(for: schema, configurations: [configuration])
        context = ModelContext(container)
    }

    override func tearDownWithError() throws {
        context = nil
        container = nil
        try super.tearDownWithError()
    }

    // MARK: Utilidades

    private struct PlannedSet {
        let exercise: Exercise
        let reps: Int
        let completed: Bool

        init(_ exercise: Exercise, reps: Int = 8, completed: Bool = true) {
            self.exercise = exercise
            self.reps = reps
            self.completed = completed
        }
    }

    private func exercise(
        _ name: String,
        primary: [MuscleGroup],
        secondary: [MuscleGroup],
        trackingMode: ExerciseTrackingMode = .reps
    ) -> Exercise {
        let created: Exercise = Exercise(
            name: name,
            muscleGroup: primary.first ?? .chest,
            trackingMode: trackingMode
        )
        created.primaryMuscles = primary
        created.secondaryMuscles = secondary
        context.insert(created)
        return created
    }

    @discardableResult
    private func session(endedAt endDate: Date, sets: [PlannedSet]) -> WorkoutSession {
        let created: WorkoutSession = WorkoutSession(
            startDate: endDate.addingTimeInterval(-3600.0),
            endDate: endDate,
            routineName: "Sesión de prueba"
        )
        context.insert(created)

        var logs: [WorkoutSetLog] = []
        for (index, planned) in sets.enumerated() {
            let log: WorkoutSetLog = WorkoutSetLog(
                date: endDate,
                weight: 60.0,
                reps: planned.reps,
                isCompleted: planned.completed,
                setNumber: index + 1,
                exercise: planned.exercise,
                session: created
            )
            context.insert(log)
            logs.append(log)
        }
        created.setsCompleted = logs
        return created
    }

    /// Fixtures: ejercicios creados en memoria, sin filas de procedencia
    /// persistidas. La procedencia vacía se pasa **de forma explícita** para
    /// dejar claro que no se oculta ninguna consulta fallida; las pruebas de
    /// personalización pasan sus propias marcas.
    private func week(from sessions: [WorkoutSession], at date: Date? = nil) -> WeeklyMuscleVolumeSummary {
        return WeeklyMuscleVolumeService.summary(
            sessions: sessions,
            provenance: [:],
            referenceDate: date ?? referenceDate
        )
    }

    // MARK: Series objetivo

    func testPrimaryMuscleSetCountsAsObjectiveVolume() {
        let bench: Exercise = exercise("Press banca", primary: [.chest], secondary: [.triceps])
        let workout: WorkoutSession = session(
            endedAt: referenceDate.addingTimeInterval(-3600.0),
            sets: [PlannedSet(bench)]
        )

        let summary: WeeklyMuscleVolumeSummary = week(from: [workout])

        XCTAssertEqual(summary.volume(for: .chest), MuscleSetVolume(primarySets: 1, secondarySets: 0))
        XCTAssertEqual(summary.volume(for: .chest).totalSets, 1)
        // El nombre no inventa relaciones: el deltoides anterior no participa.
        XCTAssertEqual(summary.volume(for: .deltoidAnterior), MuscleSetVolume.zero)
    }

    // MARK: Series secundarias

    func testSecondaryMuscleSetCountsAsFullSecondaryVolume() {
        let bench: Exercise = exercise("Press banca", primary: [.chest], secondary: [.triceps])
        let workout: WorkoutSession = session(
            endedAt: referenceDate.addingTimeInterval(-3600.0),
            sets: [PlannedSet(bench)]
        )

        let summary: WeeklyMuscleVolumeSummary = week(from: [workout])

        // La serie secundaria vale una serie completa, sin ponderar a 0,5.
        XCTAssertEqual(summary.volume(for: .triceps), MuscleSetVolume(primarySets: 0, secondarySets: 1))
        XCTAssertEqual(summary.volume(for: .triceps).totalSets, 1)
        XCTAssertEqual(summary.volume(for: .biceps), MuscleSetVolume.zero)
    }

    // MARK: Ambas categorías

    func testSetWithBothCategoriesFeedsYellowAndBlueSegments() {
        let bench: Exercise = exercise("Press banca", primary: [.chest], secondary: [.triceps])
        let triceps: Exercise = exercise("Extensión de tríceps", primary: [.triceps], secondary: [.chest])

        let workout: WorkoutSession = session(
            endedAt: referenceDate.addingTimeInterval(-3600.0),
            sets: [PlannedSet(bench), PlannedSet(bench), PlannedSet(triceps)]
        )

        let summary: WeeklyMuscleVolumeSummary = week(from: [workout])

        XCTAssertEqual(summary.volume(for: .chest), MuscleSetVolume(primarySets: 2, secondarySets: 1))
        XCTAssertEqual(summary.volume(for: .triceps), MuscleSetVolume(primarySets: 1, secondarySets: 2))
        XCTAssertEqual(summary.volume(for: .chest).totalSets, 3)
        XCTAssertEqual(summary.volume(for: .triceps).totalSets, 3)
    }

    func testMuscleInBothClassificationsCountsOnlyAsObjective() {
        let press: Exercise = exercise("Press inclinado", primary: [.chest], secondary: [.chest, .biceps])
        let workout: WorkoutSession = session(
            endedAt: referenceDate.addingTimeInterval(-3600.0),
            sets: [PlannedSet(press)]
        )

        let summary: WeeklyMuscleVolumeSummary = week(from: [workout])

        XCTAssertEqual(summary.volume(for: .chest), MuscleSetVolume(primarySets: 1, secondarySets: 0))
        XCTAssertEqual(summary.volume(for: .chest).totalSets, 1)
        XCTAssertEqual(summary.volume(for: .biceps), MuscleSetVolume(primarySets: 0, secondarySets: 1))
    }

    func testRepeatedCompletedSetsAccumulatePerExercise() {
        let bench: Exercise = exercise("Press banca", primary: [.chest], secondary: [.triceps])
        let workout: WorkoutSession = session(
            endedAt: referenceDate.addingTimeInterval(-3600.0),
            sets: [PlannedSet(bench), PlannedSet(bench), PlannedSet(bench), PlannedSet(bench)]
        )

        let summary: WeeklyMuscleVolumeSummary = week(from: [workout])

        XCTAssertEqual(summary.volume(for: .chest).primarySets, 4)
        XCTAssertEqual(summary.volume(for: .triceps).secondarySets, 4)
    }

    func testUncompletedSetsAreExcluded() {
        let bench: Exercise = exercise("Press banca", primary: [.chest], secondary: [.triceps])
        let workout: WorkoutSession = session(
            endedAt: referenceDate.addingTimeInterval(-3600.0),
            sets: [
                PlannedSet(bench, completed: true),
                PlannedSet(bench, completed: false),
                PlannedSet(bench, completed: false)
            ]
        )

        let summary: WeeklyMuscleVolumeSummary = week(from: [workout])

        XCTAssertEqual(summary.volume(for: .chest).primarySets, 1)
        XCTAssertEqual(summary.volume(for: .triceps).secondarySets, 1)
    }

    // MARK: Cardio

    func testCardioMinutesDoNotAddMuscleSets() {
        let bike: Exercise = exercise(
            "Bici estática",
            primary: [.cardio],
            secondary: [],
            trackingMode: .minutes
        )
        let bench: Exercise = exercise("Press banca", primary: [.chest], secondary: [.triceps])

        let workout: WorkoutSession = session(
            endedAt: referenceDate.addingTimeInterval(-3600.0),
            sets: [PlannedSet(bike, reps: 20), PlannedSet(bike, reps: 15), PlannedSet(bench)]
        )

        let summary: WeeklyMuscleVolumeSummary = week(from: [workout])

        XCTAssertEqual(summary.cardioMinutes, 35)
        XCTAssertEqual(summary.volume(for: .cardio), MuscleSetVolume.zero)
        XCTAssertEqual(summary.volume(for: .chest).totalSets, 1)
        // Las series no se contaminan con los minutos de cardio.
        XCTAssertEqual(summary.maxTotalSets, 1)
    }

    // MARK: Periodos

    func testUnfinishedSessionIsExcluded() {
        let bench: Exercise = exercise("Press banca", primary: [.chest], secondary: [.triceps])
        let open: WorkoutSession = session(
            endedAt: referenceDate.addingTimeInterval(-3600.0),
            sets: [PlannedSet(bench), PlannedSet(bench)]
        )
        open.endDate = nil

        let summary: WeeklyMuscleVolumeSummary = week(from: [open])

        XCTAssertEqual(summary, WeeklyMuscleVolumeSummary())
        XCTAssertEqual(summary.maxTotalSets, 0)
    }

    func testPreviousWeekSessionsDoNotLeakIntoCurrentWindow() {
        let bench: Exercise = exercise("Press banca", primary: [.chest], secondary: [.triceps])
        let current: WorkoutSession = session(
            endedAt: referenceDate.addingTimeInterval(-2.0 * 86400.0),
            sets: [PlannedSet(bench), PlannedSet(bench)]
        )
        let previous: WorkoutSession = session(
            endedAt: referenceDate.addingTimeInterval(-9.0 * 86400.0),
            sets: [PlannedSet(bench), PlannedSet(bench), PlannedSet(bench)]
        )

        let summary: WeeklyMuscleVolumeSummary = week(from: [previous, current])

        XCTAssertEqual(summary.volume(for: .chest).primarySets, 2)
        XCTAssertEqual(summary.volume(for: .triceps).secondarySets, 2)
    }

    func testSwitchingWeekUpdatesBothCategories() {
        let bench: Exercise = exercise("Press banca", primary: [.chest], secondary: [.triceps])
        let row: Exercise = exercise("Remo", primary: [.lats], secondary: [.biceps])

        let current: WorkoutSession = session(
            endedAt: referenceDate.addingTimeInterval(-2.0 * 86400.0),
            sets: [PlannedSet(bench), PlannedSet(bench)]
        )
        let previous: WorkoutSession = session(
            endedAt: referenceDate.addingTimeInterval(-9.0 * 86400.0),
            sets: [PlannedSet(row), PlannedSet(row), PlannedSet(row)]
        )

        let currentWeek: WeeklyMuscleVolumeSummary = week(from: [previous, current])
        XCTAssertEqual(currentWeek.volume(for: .chest), MuscleSetVolume(primarySets: 2, secondarySets: 0))
        XCTAssertEqual(currentWeek.volume(for: .triceps), MuscleSetVolume(primarySets: 0, secondarySets: 2))
        XCTAssertEqual(currentWeek.volume(for: .lats), MuscleSetVolume.zero)
        XCTAssertEqual(currentWeek.volume(for: .biceps), MuscleSetVolume.zero)

        // La semana anterior se consulta con la misma ventana móvil: ambas
        // categorías cambian de periodo a la vez.
        let shiftedDate: Date = referenceDate.addingTimeInterval(-7.0 * 86400.0)
        let shiftedWeek: WeeklyMuscleVolumeSummary = week(from: [previous, current], at: shiftedDate)
        XCTAssertEqual(shiftedWeek.volume(for: .lats), MuscleSetVolume(primarySets: 3, secondarySets: 0))
        XCTAssertEqual(shiftedWeek.volume(for: .biceps), MuscleSetVolume(primarySets: 0, secondarySets: 3))
        XCTAssertEqual(shiftedWeek.volume(for: .chest), MuscleSetVolume.zero)
        XCTAssertEqual(shiftedWeek.volume(for: .triceps), MuscleSetVolume.zero)
    }

    // MARK: Escala compartida

    func testMaxScaleUsesCombinedObjectiveAndSecondaryVolume() {
        let bench: Exercise = exercise("Press banca", primary: [.chest], secondary: [.triceps])
        let row: Exercise = exercise("Remo con barra", primary: [.lats], secondary: [.chest])

        var benchSets: [PlannedSet] = []
        for _ in 0..<10 {
            benchSets.append(PlannedSet(bench))
        }
        var rowSets: [PlannedSet] = []
        for _ in 0..<5 {
            rowSets.append(PlannedSet(row))
        }

        let workout: WorkoutSession = session(
            endedAt: referenceDate.addingTimeInterval(-3600.0),
            sets: benchSets + rowSets
        )

        let summary: WeeklyMuscleVolumeSummary = week(from: [workout])

        // Pecho 10 objetivo + 5 secundarias = 15; el máximo combina ambas.
        XCTAssertEqual(summary.volume(for: .chest), MuscleSetVolume(primarySets: 10, secondarySets: 5))
        XCTAssertEqual(summary.maxTotalSets, 15)
        // Ningún grupo supera ese máximo, así que ninguno desborda la pista.
        for group in MuscleGroup.allCases {
            XCTAssertLessThanOrEqual(summary.volume(for: group).totalSets, summary.maxTotalSets)
        }
    }

    func testWeekScaleFeedsBothSegmentsProportionally() {
        let bench: Exercise = exercise("Press banca", primary: [.chest], secondary: [.triceps])
        let row: Exercise = exercise("Remo con barra", primary: [.lats], secondary: [.chest])

        var benchSets: [PlannedSet] = []
        for _ in 0..<10 {
            benchSets.append(PlannedSet(bench))
        }
        var rowSets: [PlannedSet] = []
        for _ in 0..<5 {
            rowSets.append(PlannedSet(row))
        }

        let workout: WorkoutSession = session(
            endedAt: referenceDate.addingTimeInterval(-3600.0),
            sets: benchSets + rowSets
        )
        let summary: WeeklyMuscleVolumeSummary = week(from: [workout])

        let available: CGFloat = 240.0
        let chest: WeeklyMuscleVolumeBarWidths = WeeklyMuscleVolumeBarWidths.widths(
            available: available,
            primarySets: summary.volume(for: .chest).primarySets,
            secondarySets: summary.volume(for: .chest).secondarySets,
            maxTotalSets: summary.maxTotalSets
        )
        let lats: WeeklyMuscleVolumeBarWidths = WeeklyMuscleVolumeBarWidths.widths(
            available: available,
            primarySets: summary.volume(for: .lats).primarySets,
            secondarySets: summary.volume(for: .lats).secondarySets,
            maxTotalSets: summary.maxTotalSets
        )

        // Pecho tiene el máximo combinado: ocupa toda la pista.
        XCTAssertEqual(chest.total, available, accuracy: 0.001)
        XCTAssertEqual(chest.primary, available * 10.0 / 15.0, accuracy: 0.001)
        XCTAssertEqual(chest.secondary, available * 5.0 / 15.0, accuracy: 0.001)
        // Dorsal se mide con la misma referencia, no con su propio máximo.
        XCTAssertEqual(lats.primary, available * 5.0 / 15.0, accuracy: 0.001)
        XCTAssertEqual(lats.total, available * 5.0 / 15.0, accuracy: 0.001)
    }

    func testWeekWithoutVolumeReportsZero() {
        let summary: WeeklyMuscleVolumeSummary = week(from: [])

        XCTAssertEqual(summary.maxTotalSets, 0)
        XCTAssertEqual(summary.cardioMinutes, 0)
        for group in MuscleGroup.allCases {
            XCTAssertEqual(summary.volume(for: group), MuscleSetVolume.zero)
        }
    }
}

// MARK: - Escala y representación

/// Comprueba la geometría de la barra segmentada y los casos límite que no
/// dependen de una semana concreta.
final class WeeklyMuscleVolumeBarGeometryTests: XCTestCase {

    func testZeroScaleProducesEmptyBars() {
        let widths: WeeklyMuscleVolumeBarWidths = WeeklyMuscleVolumeBarWidths.widths(
            available: 220.0,
            primarySets: 6,
            secondarySets: 3,
            maxTotalSets: 0
        )

        XCTAssertEqual(widths, WeeklyMuscleVolumeBarWidths.zero)
        XCTAssertEqual(widths.total, 0.0)
    }

    func testZeroOrNegativeAvailableWidthProducesNoBars() {
        let noSpace: WeeklyMuscleVolumeBarWidths = WeeklyMuscleVolumeBarWidths.widths(
            available: 0.0,
            primarySets: 8,
            secondarySets: 2,
            maxTotalSets: 10
        )
        let negativeSpace: WeeklyMuscleVolumeBarWidths = WeeklyMuscleVolumeBarWidths.widths(
            available: -40.0,
            primarySets: 8,
            secondarySets: 2,
            maxTotalSets: 10
        )

        XCTAssertEqual(noSpace, WeeklyMuscleVolumeBarWidths.zero)
        XCTAssertEqual(negativeSpace, WeeklyMuscleVolumeBarWidths.zero)
    }

    func testNegativeCountsAreClamped() {
        let widths: WeeklyMuscleVolumeBarWidths = WeeklyMuscleVolumeBarWidths.widths(
            available: 100.0,
            primarySets: -3,
            secondarySets: -2,
            maxTotalSets: 10
        )

        XCTAssertEqual(widths, WeeklyMuscleVolumeBarWidths.zero)
    }

    func testBothZeroCountsProduceNoLabelPlacement() {
        let widths: WeeklyMuscleVolumeBarWidths = WeeklyMuscleVolumeBarWidths.widths(
            available: 180.0,
            primarySets: 0,
            secondarySets: 0,
            maxTotalSets: 12
        )
        let placement: WeeklyMuscleVolumeLabelPlacement = WeeklyMuscleVolumeLabelLayout.placement(
            available: 180.0,
            widths: widths,
            primaryValue: 0,
            secondaryValue: 0
        )

        XCTAssertEqual(widths, WeeklyMuscleVolumeBarWidths.zero)
        XCTAssertNil(placement.primaryOffset)
        XCTAssertNil(placement.secondaryOffset)
    }

    func testNarrowSecondaryKeepsTrueWidthAndMovesLabelOutside() throws {
        let available: CGFloat = 200.0
        let widths: WeeklyMuscleVolumeBarWidths = WeeklyMuscleVolumeBarWidths.widths(
            available: available,
            primarySets: 60,
            secondarySets: 1,
            maxTotalSets: 100
        )
        let placement: WeeklyMuscleVolumeLabelPlacement = WeeklyMuscleVolumeLabelLayout.placement(
            available: available,
            widths: widths,
            primaryValue: 60,
            secondaryValue: 1
        )

        // La geometría no se infla para que el número quepa.
        XCTAssertEqual(widths.secondary, available * 1.0 / 100.0, accuracy: 0.001)
        XCTAssertEqual(widths.total, available * 61.0 / 100.0, accuracy: 0.001)

        XCTAssertTrue(placement.primaryInside)
        XCTAssertEqual(placement.primaryOffset, WeeklyMuscleVolumeLabelLayout.inset)

        let secondaryOffset: CGFloat = try XCTUnwrap(placement.secondaryOffset)
        XCTAssertFalse(placement.secondaryInside)
        XCTAssertEqual(secondaryOffset, widths.total + WeeklyMuscleVolumeLabelLayout.gap, accuracy: 0.001)
        XCTAssertGreaterThan(secondaryOffset, widths.primary)
    }

    func testSmallSegmentLabelsDoNotOverlap() throws {
        let available: CGFloat = 160.0
        let widths: WeeklyMuscleVolumeBarWidths = WeeklyMuscleVolumeBarWidths.widths(
            available: available,
            primarySets: 3,
            secondarySets: 40,
            maxTotalSets: 43
        )
        let placement: WeeklyMuscleVolumeLabelPlacement = WeeklyMuscleVolumeLabelLayout.placement(
            available: available,
            widths: widths,
            primaryValue: 3,
            secondaryValue: 40
        )

        XCTAssertFalse(placement.primaryInside)

        let primaryOffset: CGFloat = try XCTUnwrap(placement.primaryOffset)
        let secondaryOffset: CGFloat = try XCTUnwrap(placement.secondaryOffset)
        let primaryLabelWidth: CGFloat = WeeklyMuscleVolumeLabelLayout.labelWidth(for: 3)

        XCTAssertGreaterThanOrEqual(
            secondaryOffset,
            primaryOffset + primaryLabelWidth + WeeklyMuscleVolumeLabelLayout.gap - 0.001
        )
        XCTAssertLessThanOrEqual(
            secondaryOffset + WeeklyMuscleVolumeLabelLayout.labelWidth(for: 40),
            available + 0.001
        )
    }
}

// MARK: - Fila única de hombro

/// Verifica la fila de hombro de Progreso: un solo músculo con cuatro
/// categorías (anterior, lateral, posterior y trabajo general) medidas con la
/// misma escala que el resto de grupos y sin doble contabilización.
final class ShoulderMuscleVolumeTests: XCTestCase {

    private var container: ModelContainer!
    private var context: ModelContext!
    private let referenceDate: Date = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUpWithError() throws {
        try super.setUpWithError()
        let schema: Schema = Schema(versionedSchema: AppSchemaV6.self)
        let configuration: ModelConfiguration = ModelConfiguration(isStoredInMemoryOnly: true)
        container = try ModelContainer(for: schema, configurations: [configuration])
        context = ModelContext(container)
    }

    override func tearDownWithError() throws {
        context = nil
        container = nil
        try super.tearDownWithError()
    }

    // MARK: Utilidades

    private func exercise(
        _ name: String,
        primary: [MuscleGroup],
        secondary: [MuscleGroup],
        trackingMode: ExerciseTrackingMode = .reps
    ) -> Exercise {
        let created: Exercise = Exercise(
            name: name,
            muscleGroup: primary.first ?? .chest,
            trackingMode: trackingMode
        )
        created.primaryMuscles = primary
        created.secondaryMuscles = secondary
        context.insert(created)
        return created
    }

    @discardableResult
    private func session(endedAt endDate: Date, sets: [(Exercise, Bool)]) -> WorkoutSession {
        let created: WorkoutSession = WorkoutSession(
            startDate: endDate.addingTimeInterval(-3600.0),
            endDate: endDate,
            routineName: "Sesión de prueba"
        )
        context.insert(created)

        var logs: [WorkoutSetLog] = []
        for (index, item) in sets.enumerated() {
            let log: WorkoutSetLog = WorkoutSetLog(
                date: endDate,
                weight: 40.0,
                reps: 10,
                isCompleted: item.1,
                setNumber: index + 1,
                exercise: item.0,
                session: created
            )
            context.insert(log)
            logs.append(log)
        }
        created.setsCompleted = logs
        return created
    }

    /// Repite un ejercicio tantas series completadas como indique el número.
    private func completed(_ count: Int, of exercise: Exercise) -> [(Exercise, Bool)] {
        var sets: [(Exercise, Bool)] = []
        for _ in 0..<count {
            sets.append((exercise, true))
        }
        return sets
    }

    /// Fixtures: ejercicios creados en memoria, sin filas de procedencia
    /// persistidas. La procedencia vacía se pasa **de forma explícita** para
    /// dejar claro que no se oculta ninguna consulta fallida; las pruebas de
    /// personalización pasan sus propias marcas.
    private func week(from sessions: [WorkoutSession], at date: Date? = nil) -> WeeklyMuscleVolumeSummary {
        return WeeklyMuscleVolumeService.summary(
            sessions: sessions,
            provenance: [:],
            referenceDate: date ?? referenceDate
        )
    }

    // MARK: Categorías

    func testLateralDeltoidPrimaryCountsOnlyInItsOwnCategory() {
        let raise: Exercise = exercise("Elevaciones laterales", primary: [.deltoidLateral], secondary: [.upperBack])
        let workout: WorkoutSession = session(
            endedAt: referenceDate.addingTimeInterval(-3600.0),
            sets: completed(3, of: raise)
        )

        let summary: WeeklyMuscleVolumeSummary = week(from: [workout])
        let shoulder: ShoulderDeltoidVolume = summary.shoulderVolume

        XCTAssertEqual(shoulder.lateralSets, 3)
        XCTAssertEqual(shoulder.anteriorSets, 0)
        XCTAssertEqual(shoulder.posteriorSets, 0)
        XCTAssertEqual(shoulder.secondarySets, 0)
        XCTAssertEqual(shoulder.totalSets, 3)
        XCTAssertEqual(summary.volume(for: .deltoidLateral), MuscleSetVolume(primarySets: 3, secondarySets: 0))
        XCTAssertEqual(summary.volume(for: .deltoidAnterior), MuscleSetVolume.zero)
        XCTAssertEqual(summary.volume(for: .deltoidPosterior), MuscleSetVolume.zero)
    }

    func testAnteriorDeltoidPrimaryDoesNotLightTheOtherPortions() {
        let raise: Exercise = exercise("Elevaciones frontales", primary: [.deltoidAnterior], secondary: [.upperBack])
        let workout: WorkoutSession = session(
            endedAt: referenceDate.addingTimeInterval(-3600.0),
            sets: completed(2, of: raise)
        )

        let shoulder: ShoulderDeltoidVolume = week(from: [workout]).shoulderVolume

        XCTAssertEqual(shoulder.anteriorSets, 2)
        XCTAssertEqual(shoulder.lateralSets, 0)
        XCTAssertEqual(shoulder.posteriorSets, 0)
    }

    func testPosteriorDeltoidPrimaryDoesNotLightTheOtherPortions() {
        let fly: Exercise = exercise("Aperturas inversas", primary: [.deltoidPosterior], secondary: [.upperBack])
        let workout: WorkoutSession = session(
            endedAt: referenceDate.addingTimeInterval(-3600.0),
            sets: completed(4, of: fly)
        )

        let shoulder: ShoulderDeltoidVolume = week(from: [workout]).shoulderVolume

        XCTAssertEqual(shoulder.posteriorSets, 4)
        XCTAssertEqual(shoulder.anteriorSets, 0)
        XCTAssertEqual(shoulder.lateralSets, 0)
    }

    func testSecondaryShoulderCountsUnderGeneralIdentityWithoutSubdivision() {
        let bench: Exercise = exercise("Press banca", primary: [.chest], secondary: [.shoulder, .triceps])
        let workout: WorkoutSession = session(
            endedAt: referenceDate.addingTimeInterval(-3600.0),
            sets: completed(2, of: bench)
        )

        let summary: WeeklyMuscleVolumeSummary = week(from: [workout])
        let shoulder: ShoulderDeltoidVolume = summary.shoulderVolume

        XCTAssertEqual(shoulder.secondarySets, 2)
        XCTAssertEqual(shoulder.anteriorSets, 0)
        XCTAssertEqual(shoulder.lateralSets, 0)
        XCTAssertEqual(shoulder.posteriorSets, 0)
        // No se inventa una subdivisión secundaria.
        XCTAssertNil(summary.sets[.deltoidAnterior])
        XCTAssertNil(summary.sets[.deltoidLateral])
        XCTAssertNil(summary.sets[.deltoidPosterior])
    }

    func testShoulderRowTotalCombinesTheFourCategories() {
        let anterior: Exercise = exercise("Elevaciones frontales", primary: [.deltoidAnterior], secondary: [])
        let lateral: Exercise = exercise("Elevaciones laterales", primary: [.deltoidLateral], secondary: [])
        let posterior: Exercise = exercise("Aperturas inversas", primary: [.deltoidPosterior], secondary: [])
        let bench: Exercise = exercise("Press banca", primary: [.chest], secondary: [.shoulder])

        let workout: WorkoutSession = session(
            endedAt: referenceDate.addingTimeInterval(-3600.0),
            sets: completed(1, of: anterior)
                + completed(2, of: lateral)
                + completed(3, of: posterior)
                + completed(4, of: bench)
        )

        let summary: WeeklyMuscleVolumeSummary = week(from: [workout])

        XCTAssertEqual(summary.shoulderVolume.anteriorSets, 1)
        XCTAssertEqual(summary.shoulderVolume.lateralSets, 2)
        XCTAssertEqual(summary.shoulderVolume.posteriorSets, 3)
        XCTAssertEqual(summary.shoulderVolume.secondarySets, 4)
        XCTAssertEqual(summary.shoulderVolume.totalSets, 10)
        XCTAssertEqual(summary.rowTotalSets(for: .shoulder), 10)
    }

    func testShoulderPrimaryAndSecondaryNeverDoubleCount() {
        let raise: Exercise = Exercise(name: "Elevaciones laterales", muscleGroup: .deltoidLateral)
        raise.primaryMuscles = [.deltoidLateral]
        raise.secondaryMuscles = [.shoulder]
        context.insert(raise)

        // El modelo agrupa el hombro secundario y descarta el que ya es
        // principal, así que la serie solo puede contarse una vez.
        XCTAssertEqual(raise.secondaryMuscles, [])

        let workout: WorkoutSession = session(
            endedAt: referenceDate.addingTimeInterval(-3600.0),
            sets: completed(1, of: raise)
        )
        let shoulder: ShoulderDeltoidVolume = week(from: [workout]).shoulderVolume

        XCTAssertEqual(shoulder.lateralSets, 1)
        XCTAssertEqual(shoulder.secondarySets, 0)
        XCTAssertEqual(shoulder.totalSets, 1)
    }

    // MARK: Fila única y escala

    func testShoulderOccupiesASingleProgressRow() {
        let rows: [MuscleGroup] = MuscleGroup.progressRows

        XCTAssertEqual(rows.filter { (group: MuscleGroup) -> Bool in group == .shoulder }.count, 1)
        XCTAssertFalse(rows.contains(.deltoidAnterior))
        XCTAssertFalse(rows.contains(.deltoidLateral))
        XCTAssertFalse(rows.contains(.deltoidPosterior))
        XCTAssertEqual(rows.count, MuscleGroup.allCases.count - MuscleGroup.deltoidSubdivisions.count)
    }

    func testMaxScaleUsesCombinedShoulderVolume() {
        let anterior: Exercise = exercise("Elevaciones frontales", primary: [.deltoidAnterior], secondary: [])
        let lateral: Exercise = exercise("Elevaciones laterales", primary: [.deltoidLateral], secondary: [])
        let posterior: Exercise = exercise("Aperturas inversas", primary: [.deltoidPosterior], secondary: [])
        let bench: Exercise = exercise("Press banca", primary: [.chest], secondary: [.shoulder])
        let row: Exercise = exercise("Remo", primary: [.lats], secondary: [.biceps])

        let workout: WorkoutSession = session(
            endedAt: referenceDate.addingTimeInterval(-3600.0),
            sets: completed(2, of: anterior)
                + completed(4, of: lateral)
                + completed(1, of: posterior)
                + completed(3, of: bench)
                + completed(7, of: row)
        )

        let summary: WeeklyMuscleVolumeSummary = week(from: [workout])

        // Hombro 2 + 4 + 1 + 3 = 10; dorsal 7. La escala global es 10.
        XCTAssertEqual(summary.shoulderVolume.totalSets, 10)
        XCTAssertEqual(summary.volume(for: .lats).totalSets, 7)
        XCTAssertEqual(summary.maxTotalSets, 10)
    }

    func testShoulderRowWidthsShareTheGlobalMaximum() {
        let anterior: Exercise = exercise("Elevaciones frontales", primary: [.deltoidAnterior], secondary: [])
        let lateral: Exercise = exercise("Elevaciones laterales", primary: [.deltoidLateral], secondary: [])
        let posterior: Exercise = exercise("Aperturas inversas", primary: [.deltoidPosterior], secondary: [])
        let bench: Exercise = exercise("Press banca", primary: [.chest], secondary: [.shoulder])

        let workout: WorkoutSession = session(
            endedAt: referenceDate.addingTimeInterval(-3600.0),
            sets: completed(1, of: anterior)
                + completed(2, of: lateral)
                + completed(3, of: posterior)
                + completed(4, of: bench)
        )

        let summary: WeeklyMuscleVolumeSummary = week(from: [workout])
        let available: CGFloat = 240.0
        let widths: WeeklyMuscleVolumeSegmentedWidths = WeeklyMuscleVolumeSegmentedWidths.widths(
            available: available,
            values: summary.shoulderVolume.segments,
            maxTotalSets: summary.maxTotalSets
        )

        XCTAssertEqual(widths.segmentWidths.count, 4)
        XCTAssertEqual(widths.segmentWidths[0], available * 1.0 / 10.0, accuracy: 0.001)
        XCTAssertEqual(widths.segmentWidths[1], available * 2.0 / 10.0, accuracy: 0.001)
        XCTAssertEqual(widths.segmentWidths[2], available * 3.0 / 10.0, accuracy: 0.001)
        XCTAssertEqual(widths.segmentWidths[3], available * 4.0 / 10.0, accuracy: 0.001)
        // La suma de los cuatro segmentos es proporcional al volumen total del
        // hombro con la misma referencia que el resto de grupos.
        XCTAssertEqual(widths.total, available * 10.0 / 10.0, accuracy: 0.001)
    }

    func testZeroShoulderVolumeProducesNoSegments() {
        let widths: WeeklyMuscleVolumeSegmentedWidths = WeeklyMuscleVolumeSegmentedWidths.widths(
            available: 200.0,
            values: [0, 0, 0, 0],
            maxTotalSets: 0
        )
        let labels: [WeeklyMuscleVolumeSegmentLabel] = WeeklyMuscleVolumeSegmentLabelLayout.labels(
            available: 200.0,
            widths: widths.segmentWidths,
            values: [0, 0, 0, 0]
        )

        XCTAssertEqual(widths, WeeklyMuscleVolumeSegmentedWidths.zero)
        XCTAssertEqual(widths.total, 0.0)
        XCTAssertTrue(labels.isEmpty)
    }

    func testExtremeSegmentKeepsTheSharedScale() {
        let widths: WeeklyMuscleVolumeSegmentedWidths = WeeklyMuscleVolumeSegmentedWidths.widths(
            available: 200.0,
            values: [1, 40, 0, 0],
            maxTotalSets: 41
        )

        XCTAssertEqual(widths.segmentWidths[0], 200.0 * 1.0 / 41.0, accuracy: 0.001)
        XCTAssertEqual(widths.segmentWidths[1], 200.0 * 40.0 / 41.0, accuracy: 0.001)
        XCTAssertEqual(widths.segmentWidths[2], 0.0, accuracy: 0.001)
        XCTAssertEqual(widths.segmentWidths[3], 0.0, accuracy: 0.001)
        XCTAssertEqual(widths.total, 200.0, accuracy: 0.001)
    }

    func testSegmentLabelsStayInsideTheirSegmentsWhenTheyFit() {
        let widths: [CGFloat] = [60.0, 90.0, 50.0, 40.0]
        let labels: [WeeklyMuscleVolumeSegmentLabel] = WeeklyMuscleVolumeSegmentLabelLayout.labels(
            available: 240.0,
            widths: widths,
            values: [3, 6, 2, 5]
        )

        XCTAssertEqual(labels.count, 4)
        XCTAssertTrue(labels.allSatisfy { (label: WeeklyMuscleVolumeSegmentLabel) -> Bool in
            return label.isInside
        })
        XCTAssertEqual(labels.map { $0.offset }, [6.0, 66.0, 156.0, 206.0])
    }

    // MARK: Periodo y cardio

    func testShoulderVolumeFollowsTheWeekWindow() {
        let lateral: Exercise = exercise("Elevaciones laterales", primary: [.deltoidLateral], secondary: [])
        let posterior: Exercise = exercise("Aperturas inversas", primary: [.deltoidPosterior], secondary: [])

        let current: WorkoutSession = session(
            endedAt: referenceDate.addingTimeInterval(-2.0 * 86400.0),
            sets: completed(3, of: lateral)
        )
        let previous: WorkoutSession = session(
            endedAt: referenceDate.addingTimeInterval(-9.0 * 86400.0),
            sets: completed(2, of: posterior)
        )

        let currentWeek: WeeklyMuscleVolumeSummary = week(from: [previous, current])
        XCTAssertEqual(currentWeek.shoulderVolume.lateralSets, 3)
        XCTAssertEqual(currentWeek.shoulderVolume.posteriorSets, 0)

        let shiftedDate: Date = referenceDate.addingTimeInterval(-7.0 * 86400.0)
        let shiftedWeek: WeeklyMuscleVolumeSummary = week(from: [previous, current], at: shiftedDate)
        XCTAssertEqual(shiftedWeek.shoulderVolume.posteriorSets, 2)
        XCTAssertEqual(shiftedWeek.shoulderVolume.lateralSets, 0)
    }

    func testShoulderAggregationKeepsCardioMinutesSeparate() {
        let bike: Exercise = exercise("Bici estática", primary: [.cardio], secondary: [], trackingMode: .minutes)
        let lateral: Exercise = exercise("Elevaciones laterales", primary: [.deltoidLateral], secondary: [])

        let workout: WorkoutSession = session(
            endedAt: referenceDate.addingTimeInterval(-3600.0),
            sets: completed(20, of: bike) + completed(2, of: lateral)
        )

        let summary: WeeklyMuscleVolumeSummary = week(from: [workout])

        XCTAssertEqual(summary.cardioMinutes, 200)
        XCTAssertEqual(summary.shoulderVolume.lateralSets, 2)
        XCTAssertEqual(summary.shoulderVolume.totalSets, 2)
        XCTAssertEqual(summary.volume(for: .cardio), MuscleSetVolume.zero)
        // El cardio no contamina la escala de series.
        XCTAssertEqual(summary.maxTotalSets, 2)
    }
}
