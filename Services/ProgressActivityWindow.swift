import Foundation

// MARK: - Ventana móvil de actividad

/// Ventana temporal única de la pestaña Progreso.
///
/// Se define con un intervalo absoluto de 7 × 24 horas y **no** con el inicio
/// de semana del calendario: cada registro tiene su propia fecha de caducidad y
/// deja de contar exactamente siete días después de haberse realizado, sea cual
/// sea el día de la semana y sea cual sea la configuración regional.
///
/// El intervalo es semiabierto por la izquierda: `(referenceDate − 7 días,
/// referenceDate]`. El instante de caducidad queda excluido y el registro más
/// reciente todavía cuenta.
///
/// La ventana solo decide qué se **cuenta** en los indicadores. No borra nada:
/// las sesiones y sus series se conservan siempre en SwiftData.
struct ProgressActivityWindow: Equatable {

    /// Longitud exacta de la ventana: siete días de veinticuatro horas.
    static let length: TimeInterval = 7.0 * 86400.0

    /// Final de la ventana. Siempre se inyecta desde fuera para que los
    /// cálculos y las pruebas no dependan del reloj del sistema.
    let referenceDate: Date

    init(referenceDate: Date = Date()) {
        self.referenceDate = referenceDate
    }

    /// Instante de caducidad del registro más antiguo que todavía cuenta.
    var start: Date {
        return referenceDate.addingTimeInterval(-Self.length)
    }

    /// `true` si la fecha está dentro de la ventana activa.
    ///
    /// El límite superior incluye el propio `referenceDate` y el inferior lo
    /// excluye, así que un registro de exactamente siete días ya ha caducado y
    /// uno de siete días menos un segundo sigue contando.
    func contains(_ date: Date) -> Bool {
        return date > start && date <= referenceDate
    }
}

// MARK: - Mapa de músculos trabajados

/// Resolución del mapa corporal de Progreso: qué músculos principales se han
/// trabajado dentro de la ventana móvil.
///
/// Solo la categoría **principal** puede iluminar el cuerpo. Un músculo que
/// aparece únicamente en la lista secundaria cuenta para la gráfica pero no se
/// enciende en el mapa, y un registro caducado no ilumina nada.
enum ProgressMuscleMapService {

    /// Resultado compartido por la gráfica y el mapa corporal: ambos trabajan
    /// con la misma ventana y el mismo resumen, así que no pueden discrepar.
    struct Result: Equatable {
        /// Ventana que representa el mapa.
        let window: ProgressActivityWindow
        /// Resumen de volumen de esa misma ventana.
        let summary: WeeklyMuscleVolumeSummary
        /// Músculos con al menos una serie principal completada y no caducada.
        let highlightedMuscles: [MuscleGroup]
    }

    /// Único punto de cálculo del apartado: las sesiones ya cargadas por la
    /// vista y una sola lectura de procedencia alimentan gráfica y mapa con la
    /// misma fecha de referencia.
    static func result(
        sessions: [WorkoutSession],
        provenance: [UUID: MuscleClassificationProvenance],
        referenceDate: Date
    ) -> Result {
        let summary: WeeklyMuscleVolumeSummary = WeeklyMuscleVolumeService.summary(
            sessions: sessions,
            provenance: provenance,
            referenceDate: referenceDate
        )

        return Result(
            window: ProgressActivityWindow(referenceDate: referenceDate),
            summary: summary,
            highlightedMuscles: highlightedMuscles(in: summary)
        )
    }

    /// Músculos principales de la ventana, en el orden estable de `allCases`.
    ///
    /// La clasificación efectiva ya la ha aplicado `WeeklyMuscleVolumeService`
    /// con la procedencia, así que una lista primaria vacía elegida a mano no
    /// reaparece aquí como músculo inferido.
    static func highlightedMuscles(in summary: WeeklyMuscleVolumeSummary) -> [MuscleGroup] {
        return MuscleGroup.allCases.filter { (group: MuscleGroup) -> Bool in
            return summary.volume(for: group).primarySets > 0
        }
    }

    /// Rol de una forma del mapa. La lista secundaria se pasa siempre vacía:
    /// el mapa de Progreso nunca ilumina trabajo secundario.
    ///
    /// Se reutiliza `MuscleHighlightResolver`, el mismo resolutor de la ficha
    /// técnica, para que la identidad anatómica (incluidas las tres porciones
    /// del deltoides) sea exactamente la misma en las dos pantallas.
    static func role(
        for shapeMuscle: MuscleGroup,
        highlightedMuscles: [MuscleGroup]
    ) -> MuscleHighlightRole {
        return MuscleHighlightResolver.role(
            for: shapeMuscle,
            primaryMuscles: highlightedMuscles,
            secondaryMuscles: []
        )
    }

    /// Proveedor de roles que consumen `FrontHumanSilhouetteView` y
    /// `BackHumanSilhouetteView`.
    static func roleProvider(
        highlightedMuscles: [MuscleGroup]
    ) -> (MuscleGroup) -> MuscleHighlightRole {
        return { (muscle: MuscleGroup) -> MuscleHighlightRole in
            return role(for: muscle, highlightedMuscles: highlightedMuscles)
        }
    }
}
