import XCTest
import Foundation
import SwiftData

@testable import AppGym

// MARK: - Mapa corporal de músculos trabajados

/// Verifica que el mapa de Progreso ilumina únicamente los músculos cuya
/// categoría efectiva es principal dentro de la ventana de siete días, que las
/// personalizaciones se respetan y que las dos vistas reutilizan las
/// geometrías anatómicas existentes.
final class ProgressMuscleMapTests: XCTestCase {

    private var container: ModelContainer!
    private var context: ModelContext!

    private let referenceDate: Date = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUpWithError() throws {
        try super.setUpWithError()
        let schema: Schema = Schema(versionedSchema: AppSchemaV7.self)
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

    private func makeExercise(
        _ name: String,
        primary: [MuscleGroup],
        secondary: [MuscleGroup] = []
    ) -> Exercise {
        let created: Exercise = Exercise(name: name, muscleGroup: primary.first ?? .chest)
        created.primaryMuscles = primary
        created.secondaryMuscles = secondary
        context.insert(created)
        return created
    }

    /// Sesión cerrada con series completadas en las fechas indicadas.
    private func makeSession(
        endedAt endDate: Date,
        logDates: [Date],
        exercises: [Exercise?]
    ) -> WorkoutSession {
        let session: WorkoutSession = WorkoutSession(
            startDate: endDate.addingTimeInterval(-3600.0),
            endDate: endDate,
            routineName: "TEST"
        )
        context.insert(session)

        var logs: [WorkoutSetLog] = []
        for (index, date) in logDates.enumerated() {
            let exercise: Exercise? = index < exercises.count ? exercises[index] : nil
            let log: WorkoutSetLog = WorkoutSetLog(
                date: date,
                weight: 60.0,
                reps: 8,
                isCompleted: true,
                setNumber: index + 1,
                exercise: exercise,
                session: session
            )
            context.insert(log)
            logs.append(log)
        }
        session.setsCompleted = logs
        return session
    }

    private func result(
        sessions: [WorkoutSession],
        at date: Date? = nil,
        provenance: [UUID: MuscleClassificationProvenance] = [:]
    ) -> ProgressMuscleMapService.Result {
        return ProgressMuscleMapService.result(
            sessions: sessions,
            provenance: provenance,
            referenceDate: date ?? referenceDate
        )
    }

    // MARK: Iluminación principal

    func testPrimaryMuscleLightsUp() {
        let bench: Exercise = makeExercise("Press banca", primary: [.chest], secondary: [.triceps])
        let session: WorkoutSession = makeSession(
            endedAt: referenceDate,
            logDates: [referenceDate.addingTimeInterval(-3600.0)],
            exercises: [bench]
        )

        let resolved: ProgressMuscleMapService.Result = result(sessions: [session])

        XCTAssertEqual(resolved.highlightedMuscles, [.chest])
        XCTAssertEqual(
            ProgressMuscleMapService.role(for: .chest, highlightedMuscles: resolved.highlightedMuscles),
            .primary
        )
    }

    func testSecondaryMuscleStaysUnlit() {
        let bench: Exercise = makeExercise("Press banca", primary: [.chest], secondary: [.triceps, .deltoidAnterior])
        let session: WorkoutSession = makeSession(
            endedAt: referenceDate,
            logDates: [referenceDate.addingTimeInterval(-3600.0)],
            exercises: [bench]
        )

        let resolved: ProgressMuscleMapService.Result = result(sessions: [session])

        XCTAssertFalse(resolved.highlightedMuscles.contains(.triceps))
        XCTAssertFalse(resolved.highlightedMuscles.contains(.deltoidAnterior))
        XCTAssertEqual(
            ProgressMuscleMapService.role(for: .triceps, highlightedMuscles: resolved.highlightedMuscles),
            .inactive
        )
        XCTAssertEqual(
            ProgressMuscleMapService.role(for: .deltoidAnterior, highlightedMuscles: resolved.highlightedMuscles),
            .inactive
        )
        // La serie secundaria sí cuenta en la gráfica: no se pierde el dato.
        XCTAssertEqual(resolved.summary.volume(for: .triceps).secondarySets, 1)
    }

    func testExpiredPrimaryMuscleStopsLightingUp() {
        let bench: Exercise = makeExercise("Press banca", primary: [.chest])
        let session: WorkoutSession = makeSession(
            endedAt: referenceDate,
            logDates: [referenceDate.addingTimeInterval(-8.0 * 86400.0)],
            exercises: [bench]
        )

        let resolved: ProgressMuscleMapService.Result = result(sessions: [session])

        XCTAssertTrue(resolved.highlightedMuscles.isEmpty)
        XCTAssertEqual(
            ProgressMuscleMapService.role(for: .chest, highlightedMuscles: resolved.highlightedMuscles),
            .inactive
        )
    }

    func testRecentSecondaryMuscleStillStaysUnlit() {
        let bench: Exercise = makeExercise("Press banca", primary: [.chest], secondary: [.biceps])
        let session: WorkoutSession = makeSession(
            endedAt: referenceDate,
            logDates: [referenceDate.addingTimeInterval(-60.0)],
            exercises: [bench]
        )

        let resolved: ProgressMuscleMapService.Result = result(sessions: [session])

        XCTAssertEqual(resolved.summary.volume(for: .biceps).secondarySets, 1)
        XCTAssertEqual(
            ProgressMuscleMapService.role(for: .biceps, highlightedMuscles: resolved.highlightedMuscles),
            .inactive
        )
    }

    func testSeveralPrimaryMusclesLightUp() {
        let bench: Exercise = makeExercise("Press banca", primary: [.chest])
        let row: Exercise = makeExercise("Remo", primary: [.lats])
        let squat: Exercise = makeExercise("Sentadilla", primary: [.quads])
        let session: WorkoutSession = makeSession(
            endedAt: referenceDate,
            logDates: [
                referenceDate.addingTimeInterval(-3000.0),
                referenceDate.addingTimeInterval(-1800.0),
                referenceDate.addingTimeInterval(-600.0)
            ],
            exercises: [bench, row, squat]
        )

        let resolved: ProgressMuscleMapService.Result = result(sessions: [session])

        XCTAssertEqual(resolved.highlightedMuscles, [.chest, .lats, .quads])
        for muscle in resolved.highlightedMuscles {
            XCTAssertEqual(
                ProgressMuscleMapService.role(for: muscle, highlightedMuscles: resolved.highlightedMuscles),
                .primary
            )
        }
    }

    // MARK: Deltoides

    func testAnteriorDeltoidIsDistinguishedFromLateralAndPosterior() {
        let raise: Exercise = makeExercise("Elevaciones frontales", primary: [.deltoidAnterior], secondary: [.upperBack])
        let session: WorkoutSession = makeSession(
            endedAt: referenceDate,
            logDates: [referenceDate.addingTimeInterval(-3600.0)],
            exercises: [raise]
        )

        let resolved: ProgressMuscleMapService.Result = result(sessions: [session])
        let highlighted: [MuscleGroup] = resolved.highlightedMuscles

        XCTAssertTrue(highlighted.contains(.deltoidAnterior))
        XCTAssertFalse(highlighted.contains(.deltoidLateral))
        XCTAssertFalse(highlighted.contains(.deltoidPosterior))

        XCTAssertEqual(ProgressMuscleMapService.role(for: .deltoidAnterior, highlightedMuscles: highlighted), .primary)
        XCTAssertEqual(ProgressMuscleMapService.role(for: .deltoidLateral, highlightedMuscles: highlighted), .inactive)
        XCTAssertEqual(ProgressMuscleMapService.role(for: .deltoidPosterior, highlightedMuscles: highlighted), .inactive)
    }

    // MARK: Geometrías reutilizadas

    func testFrontMapUsesFrontMuscles() {
        let bench: Exercise = makeExercise("Press banca", primary: [.chest])
        let session: WorkoutSession = makeSession(
            endedAt: referenceDate,
            logDates: [referenceDate.addingTimeInterval(-3600.0)],
            exercises: [bench]
        )
        let highlighted: [MuscleGroup] = result(sessions: [session]).highlightedMuscles

        let frontMuscles: Set<MuscleGroup> = Set(
            FrontHumanSilhouetteView.muscleItems.map { (item: AnatomicalMuscleItem) -> MuscleGroup in item.muscle }
        )

        XCTAssertTrue(frontMuscles.contains(.chest))
        XCTAssertTrue(frontMuscles.contains(.quads))
        XCTAssertTrue(frontMuscles.contains(.abs))
        // La espalda no se dibuja en la vista frontal.
        XCTAssertFalse(frontMuscles.contains(.lats))
        XCTAssertFalse(frontMuscles.contains(.upperBack))

        let chestItems: [AnatomicalMuscleItem] = FrontHumanSilhouetteView.muscleItems.filter {
            (item: AnatomicalMuscleItem) -> Bool in return item.muscle == .chest
        }
        XCTAssertFalse(chestItems.isEmpty)
        for item in chestItems {
            XCTAssertEqual(ProgressMuscleMapService.role(for: item.muscle, highlightedMuscles: highlighted), .primary)
        }
    }

    func testBackMapUsesBackMuscles() {
        let row: Exercise = makeExercise("Remo", primary: [.lats])
        let session: WorkoutSession = makeSession(
            endedAt: referenceDate,
            logDates: [referenceDate.addingTimeInterval(-3600.0)],
            exercises: [row]
        )
        let highlighted: [MuscleGroup] = result(sessions: [session]).highlightedMuscles

        let backMuscles: Set<MuscleGroup> = Set(
            BackHumanSilhouetteView.muscleItems.map { (item: AnatomicalMuscleItem) -> MuscleGroup in item.muscle }
        )

        XCTAssertTrue(backMuscles.contains(.lats))
        XCTAssertTrue(backMuscles.contains(.upperBack))
        XCTAssertTrue(backMuscles.contains(.triceps))
        XCTAssertTrue(backMuscles.contains(.glutes))
        XCTAssertTrue(backMuscles.contains(.hamstrings))
        // El pectoral y el cuádriceps no se dibujan en la vista posterior.
        XCTAssertFalse(backMuscles.contains(.chest))
        XCTAssertFalse(backMuscles.contains(.quads))

        let latItems: [AnatomicalMuscleItem] = BackHumanSilhouetteView.muscleItems.filter {
            (item: AnatomicalMuscleItem) -> Bool in return item.muscle == .lats
        }
        XCTAssertFalse(latItems.isEmpty)
        for item in latItems {
            XCTAssertEqual(ProgressMuscleMapService.role(for: item.muscle, highlightedMuscles: highlighted), .primary)
        }
    }

    // MARK: Procedencia

    func testCustomPrimaryClassificationIsRespected() {
        let custom: Exercise = makeExercise("Press banca", primary: [.lats])
        let session: WorkoutSession = makeSession(
            endedAt: referenceDate,
            logDates: [referenceDate.addingTimeInterval(-3600.0)],
            exercises: [custom]
        )
        let flags: MuscleClassificationProvenance = MuscleClassificationProvenance(hasCustomPrimary: true)

        let resolved: ProgressMuscleMapService.Result = result(
            sessions: [session],
            provenance: [custom.id: flags]
        )

        XCTAssertTrue(resolved.highlightedMuscles.contains(.lats))
        XCTAssertFalse(resolved.highlightedMuscles.contains(.chest))
    }

    func testCustomEmptyPrimaryListLightsNoInferredMuscle() {
        // Sin listas guardadas, el nombre del catálogo inferiría pectoral.
        let empty: Exercise = makeExercise("Press banca", primary: [])
        let session: WorkoutSession = makeSession(
            endedAt: referenceDate,
            logDates: [referenceDate.addingTimeInterval(-3600.0)],
            exercises: [empty]
        )
        let flags: MuscleClassificationProvenance = MuscleClassificationProvenance(hasCustomPrimary: true)

        let withProvenance: ProgressMuscleMapService.Result = result(
            sessions: [session],
            provenance: [empty.id: flags]
        )
        let withoutProvenance: ProgressMuscleMapService.Result = result(
            sessions: [session],
            provenance: [:]
        )

        XCTAssertTrue(withProvenance.highlightedMuscles.isEmpty)
        XCTAssertEqual(
            ProgressMuscleMapService.role(for: .chest, highlightedMuscles: withProvenance.highlightedMuscles),
            .inactive
        )
        // La inferencia solo aparece cuando no hay una elección manual vacía:
        // demuestra que el mapa respeta la lista personalizada.
        XCTAssertTrue(withoutProvenance.highlightedMuscles.contains(.chest))
    }

    // MARK: Sin clasificación

    func testSecondaryExerciseDoesNotActivateMapMuscles() {
        let row: Exercise = makeExercise(
            "Remo",
            primary: [.lats],
            secondary: [.biceps, .forearms, .lowerBack]
        )
        let session: WorkoutSession = makeSession(
            endedAt: referenceDate,
            logDates: [referenceDate.addingTimeInterval(-3600.0)],
            exercises: [row]
        )

        let resolved: ProgressMuscleMapService.Result = result(sessions: [session])

        XCTAssertEqual(resolved.highlightedMuscles, [.lats])
        for secondary in [MuscleGroup.biceps, .forearms, .lowerBack] {
            XCTAssertEqual(
                ProgressMuscleMapService.role(for: secondary, highlightedMuscles: resolved.highlightedMuscles),
                .inactive
            )
        }
    }

    func testLogWithoutExerciseLightsNoInventedMuscle() {
        let session: WorkoutSession = makeSession(
            endedAt: referenceDate,
            logDates: [referenceDate.addingTimeInterval(-3600.0)],
            exercises: [nil]
        )

        let resolved: ProgressMuscleMapService.Result = result(sessions: [session])

        XCTAssertTrue(resolved.highlightedMuscles.isEmpty)
        XCTAssertEqual(resolved.summary, WeeklyMuscleVolumeSummary())
    }
}

// MARK: - Gráfica de volumen y ventana compartida

/// Verifica que la gráfica de volumen contabiliza solo las series dentro de la
/// ventana móvil, mantiene la separación principal/secundaria, no duplica
/// registros y usa exactamente la misma referencia temporal que el mapa.
final class ProgressChartWindowTests: XCTestCase {

    private var container: ModelContainer!
    private var context: ModelContext!

    private let referenceDate: Date = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUpWithError() throws {
        try super.setUpWithError()
        let schema: Schema = Schema(versionedSchema: AppSchemaV7.self)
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

    private func makeExercise(
        _ name: String = "Press banca",
        primary: [MuscleGroup] = [.chest],
        secondary: [MuscleGroup] = [.triceps]
    ) -> Exercise {
        let created: Exercise = Exercise(name: name, muscleGroup: primary.first ?? .chest)
        created.primaryMuscles = primary
        created.secondaryMuscles = secondary
        context.insert(created)
        return created
    }

    private func makeSession(
        endedAt endDate: Date? = nil,
        logDates: [Date],
        exercise: Exercise
    ) -> WorkoutSession {
        let end: Date = endDate ?? referenceDate
        let session: WorkoutSession = WorkoutSession(
            startDate: end.addingTimeInterval(-3600.0),
            endDate: end,
            routineName: "TEST"
        )
        context.insert(session)

        var logs: [WorkoutSetLog] = []
        for (index, date) in logDates.enumerated() {
            let log: WorkoutSetLog = WorkoutSetLog(
                date: date,
                weight: 60.0,
                reps: 8,
                isCompleted: true,
                setNumber: index + 1,
                exercise: exercise,
                session: session
            )
            context.insert(log)
            logs.append(log)
        }
        session.setsCompleted = logs
        return session
    }

    private func summary(
        sessions: [WorkoutSession],
        at date: Date? = nil
    ) -> WeeklyMuscleVolumeSummary {
        return WeeklyMuscleVolumeService.summary(
            sessions: sessions,
            provenance: [:],
            referenceDate: date ?? referenceDate
        )
    }

    // MARK: Ventana

    func testChartCountsOnlyRecordsInsideSevenDays() {
        let bench: Exercise = makeExercise()
        let session: WorkoutSession = makeSession(
            logDates: [
                referenceDate.addingTimeInterval(-2.0 * 86400.0),
                referenceDate.addingTimeInterval(-9.0 * 86400.0)
            ],
            exercise: bench
        )

        let week: WeeklyMuscleVolumeSummary = summary(sessions: [session])

        XCTAssertEqual(week.volume(for: .chest), MuscleSetVolume(primarySets: 1, secondarySets: 0))
        XCTAssertEqual(week.volume(for: .triceps), MuscleSetVolume(primarySets: 0, secondarySets: 1))
    }

    func testExpiredSetsStopAddingVolume() {
        let bench: Exercise = makeExercise()
        let expired: WorkoutSession = makeSession(
            logDates: [referenceDate.addingTimeInterval(-7.0 * 86400.0)],
            exercise: bench
        )
        let fresh: WorkoutSession = makeSession(
            logDates: [referenceDate.addingTimeInterval(-7.0 * 86400.0 + 1.0)],
            exercise: bench
        )

        XCTAssertEqual(summary(sessions: [expired]).volume(for: .chest), MuscleSetVolume.zero)
        XCTAssertEqual(summary(sessions: [fresh]).volume(for: .chest).primarySets, 1)
    }

    func testPrimaryAndSecondarySeparationIsKept() {
        let bench: Exercise = makeExercise()
        let session: WorkoutSession = makeSession(
            logDates: [
                referenceDate.addingTimeInterval(-3600.0),
                referenceDate.addingTimeInterval(-1800.0)
            ],
            exercise: bench
        )

        let week: WeeklyMuscleVolumeSummary = summary(sessions: [session])

        XCTAssertEqual(week.volume(for: .chest), MuscleSetVolume(primarySets: 2, secondarySets: 0))
        XCTAssertEqual(week.volume(for: .triceps), MuscleSetVolume(primarySets: 0, secondarySets: 2))
        XCTAssertEqual(week.maxTotalSets, 2)
    }

    func testChartDoesNotSumDuplicatedRecords() {
        let bench: Exercise = makeExercise()
        let session: WorkoutSession = makeSession(
            logDates: [
                referenceDate.addingTimeInterval(-3600.0),
                referenceDate.addingTimeInterval(-1800.0),
                referenceDate.addingTimeInterval(-600.0)
            ],
            exercise: bench
        )

        // El mismo registro aparece dos veces en la relación (es alcanzable
        // por más de una vía): la gráfica lo cuenta una sola vez.
        let logs: [WorkoutSetLog] = session.setsCompleted
        XCTAssertEqual(logs.count, 3)
        session.setsCompleted = [logs[0], logs[1], logs[2], logs[1]]

        XCTAssertEqual(summary(sessions: [session]).volume(for: .chest).primarySets, 3)
    }

    func testEmptyWeekProducesZeroSummary() {
        let week: WeeklyMuscleVolumeSummary = summary(sessions: [])

        XCTAssertEqual(week, WeeklyMuscleVolumeSummary())
        XCTAssertEqual(week.maxTotalSets, 0)
        XCTAssertEqual(week.cardioMinutes, 0)
        for group in MuscleGroup.allCases {
            XCTAssertEqual(week.volume(for: group), MuscleSetVolume.zero)
        }
    }

    func testChartAndMapShareReferenceDate() {
        let bench: Exercise = makeExercise()
        let session: WorkoutSession = makeSession(
            logDates: [referenceDate.addingTimeInterval(-2.0 * 86400.0)],
            exercise: bench
        )

        let map: ProgressMuscleMapService.Result = ProgressMuscleMapService.result(
            sessions: [session],
            provenance: [:],
            referenceDate: referenceDate
        )
        let week: WeeklyMuscleVolumeSummary = summary(sessions: [session])

        // Misma referencia temporal: la gráfica y el mapa leen el mismo resumen.
        XCTAssertEqual(map.window.referenceDate, referenceDate)
        XCTAssertEqual(map.summary, week)
        XCTAssertEqual(map.highlightedMuscles, [.chest])

        // Al desplazar la referencia siete días, las dos representaciones
        // pierden el registro a la vez.
        let shifted: Date = referenceDate.addingTimeInterval(7.0 * 86400.0)
        let shiftedMap: ProgressMuscleMapService.Result = ProgressMuscleMapService.result(
            sessions: [session],
            provenance: [:],
            referenceDate: shifted
        )
        XCTAssertEqual(summary(sessions: [session], at: shifted), WeeklyMuscleVolumeSummary())
        XCTAssertTrue(shiftedMap.highlightedMuscles.isEmpty)
    }
}
