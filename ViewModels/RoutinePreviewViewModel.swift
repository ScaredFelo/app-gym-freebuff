import Foundation
import SwiftData
import Combine

// MARK: - Estado de la previsualización

/// Carga el contenido de la previsualización de una rutina.
///
/// La lectura del historial se hace al construir la hoja, que se presenta con
/// una identidad nueva en cada apertura: la estimación nunca es una cifra
/// cacheada de antes de completar un entrenamiento. Es una operación de solo
/// lectura (no inserta, no guarda y no modifica el contexto) y la vista se
/// limita a mostrar `content`.
///
/// Lee las sesiones finalizadas y las relaciones sesión ↔ rutina en **una
/// consulta cada una**, y construye el índice en memoria: la estimación no hace
/// una lectura por sesión.
///
/// Un fallo de lectura no se convierte en «sin historial»: se publica
/// `.unavailable` para no presentar como cierto un dato que no se ha podido
/// consultar.
final class RoutinePreviewViewModel: ObservableObject {
    let routine: Routine
    let content: RoutinePreviewContent

    init(routine: Routine, context: ModelContext, routines: [Routine]) {
        self.routine = routine
        self.content = Self.makeContent(
            routine: routine,
            context: context,
            routines: routines
        )
    }

    private static func makeContent(
        routine: Routine,
        context: ModelContext,
        routines: [Routine]
    ) -> RoutinePreviewContent {
        do {
            let sessions: [WorkoutSession] = try finishedSessions(in: context)
            let links: [WorkoutSessionRoutineLink] = try WorkoutSessionRoutineLinkStore.links(in: context)
            let resolver: RoutineHistoryResolver = RoutineHistoryResolver(
                routines: routines,
                links: links
            )
            return RoutinePreviewBuilder.content(
                for: routine,
                sessions: sessions,
                resolver: resolver
            )
        } catch {
            // Sin el historial no se puede afirmar nada: se publica el estado de
            // error y no una media inventada ni un «sin historial».
            print("[RoutinePreview] No se pudo leer el historial de la rutina: \(error)")
            return RoutinePreviewBuilder.content(
                for: routine,
                sessions: [],
                resolver: RoutineHistoryResolver(routines: routines),
                historyUnavailable: true
            )
        }
    }

    /// Solo sesiones cerradas: una sesión activa nunca forma parte del
    /// historial ni de la media.
    private static func finishedSessions(in context: ModelContext) throws -> [WorkoutSession] {
        let descriptor: FetchDescriptor<WorkoutSession> = FetchDescriptor<WorkoutSession>(
            predicate: #Predicate<WorkoutSession> { (session: WorkoutSession) -> Bool in
                return session.endDate != nil
            }
        )
        return try context.fetch(descriptor)
    }
}
