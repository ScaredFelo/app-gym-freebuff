import Foundation
import SwiftData

// MARK: - Inicio de una rutina

/// Único punto de creación de una sesión a partir de una rutina.
///
/// La previsualización no crea nada: la sesión nace solo aquí, cuando el
/// usuario confirma «Iniciar entrenamiento». Conserva las protecciones que ya
/// existían frente a sesiones activas y añade una comprobación en la base de
/// datos para que una pulsación repetida no pueda dejar dos sesiones abiertas.
///
/// Desde ROUTINE PREVIEW 01.1 escribe **dos** registros: la sesión y su relación
/// con la rutina (`WorkoutSessionRoutineLink`). `WorkoutSession` recupera su
/// forma histórica de V7 y no gana ninguna propiedad.
///
/// No recrea ejercicios ni series: la sesión vacía es la misma que usaba el
/// flujo anterior y `ActiveWorkoutView` sigue construyendo las series de cada
/// `RoutineExercise.id` como siempre.
enum RoutineWorkoutStarter {

    enum Outcome {
        case started(WorkoutSession)
        /// Ya hay un entrenamiento activo o una sesión sin cerrar.
        case blockedByActiveWorkout
        /// No se pudo comprobar el estado del entrenamiento: no se crea nada.
        case statusUnavailable
        case saveFailed
    }

    /// Operación de guardado de la sesión y su relación.
    ///
    /// Por defecto es `PersistenceService.saveOrRollback`, que guarda y, si
    /// falla, registra el error y **deshace** los cambios pendientes. Se puede
    /// sustituir para comprobar en las pruebas que un guardado fallido no deja
    /// ni una sesión sin relación ni una relación sin sesión; en ese caso
    /// `start` vuelve a deshacer los cambios por si la operación inyectada no lo
    /// hizo.
    typealias PersistOperation = (ModelContext) -> Bool

    static func start(
        routine: Routine,
        context: ModelContext,
        now: Date = Date(),
        isWorkoutActive: Bool = ActiveWorkoutStateStore.hasActiveWorkout,
        persist: PersistOperation = { (context: ModelContext) -> Bool in
            return PersistenceService.saveOrRollback(context, operation: "iniciar el entrenamiento")
        }
    ) -> Outcome {
        guard !isWorkoutActive else { return .blockedByActiveWorkout }

        switch unfinishedSessionExists(in: context) {
        case .failure:
            return .statusUnavailable
        case .success(let exists):
            guard !exists else { return .blockedByActiveWorkout }
        }

        // Misma sesión que creaba el flujo anterior. `routineName` sigue siendo
        // el dato descriptivo del historial; la identidad de la rutina vive en
        // la relación que se inserta justo después.
        let session: WorkoutSession = WorkoutSession(
            startDate: now,
            totalVolumeKg: 0.0,
            routineName: routine.name
        )
        context.insert(session)

        do {
            try WorkoutSessionRoutineLinkStore.record(
                sessionID: session.id,
                routineID: routine.id,
                in: context
            )
        } catch {
            print("[Persistence] No se pudo registrar la rutina de la sesión nueva: \(error)")
            context.rollback()
            return .saveFailed
        }

        guard persist(context) else {
            // `saveOrRollback` ya ha deshecho los cambios; se repite aquí para
            // que el estado quede restaurado también con una operación de
            // guardado inyectada que no lo haga.
            context.rollback()
            return .saveFailed
        }

        return .started(session)
    }

    /// Comprueba si queda alguna sesión sin cerrar. Es una lectura: no cierra,
    /// no borra y no modifica nada. Un error de lectura bloquea el inicio en
    /// lugar de arriesgar una segunda sesión.
    private static func unfinishedSessionExists(in context: ModelContext) -> Result<Bool, Error> {
        do {
            let descriptor: FetchDescriptor<WorkoutSession> = FetchDescriptor<WorkoutSession>(
                predicate: #Predicate<WorkoutSession> { (session: WorkoutSession) -> Bool in
                    return session.endDate == nil
                }
            )
            let unfinished: [WorkoutSession] = try context.fetch(descriptor)
            return .success(!unfinished.isEmpty)
        } catch {
            print("[Persistence] No se pudo comprobar si hay una sesión sin cerrar: \(error)")
            return .failure(error)
        }
    }
}
