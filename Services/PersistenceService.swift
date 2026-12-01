import Foundation
import SwiftData

// MARK: - Guardado con errores visibles

/// Punto único de guardado de la app.
///
/// Antes cada vista usaba `try? modelContext.save()`: si SwiftData fallaba
/// (disco lleno, store bloqueado, migración a medias) la interfaz mostraba la
/// acción como realizada aunque nada se hubiese escrito. Este helper devuelve
/// el resultado y deja el error en el log con la operación que lo provocó.
enum PersistenceService {
    /// Intenta guardar y devuelve si se ha escrito de verdad.
    @discardableResult
    static func save(_ context: ModelContext, operation: String) -> Bool {
        do {
            try context.save()
            return true
        } catch {
            print("[Persistence] No se pudo guardar «\(operation)»: \(error)")
            return false
        }
    }

    /// Guarda y, si falla, deshace los cambios pendientes para que la interfaz
    /// no muestre datos que no están en disco.
    @discardableResult
    static func saveOrRollback(_ context: ModelContext, operation: String) -> Bool {
        if save(context, operation: operation) {
            return true
        }
        context.rollback()
        return false
    }
}

// MARK: - Borrado de ejercicios

/// Borrado seguro de un ejercicio del catálogo.
///
/// `Exercise.logs` usa `deleteRule: .cascade` y los análisis históricos
/// (volumen semanal, series por sesión, récords y ficha del ejercicio) se
/// calculan a partir de esas series. Borrar un ejercicio en uso eliminaría el
/// historial de entrenamientos pasados, así que el borrado solo se permite
/// cuando no hay nada que perder:
///
/// - si el ejercicio pertenece a alguna rutina, no se borra: la rutina se
///   quedaría con un enlace sin ejercicio;
/// - si tiene series registradas, no se borra: el historial cambiaría;
/// - si no está referenciado por nada, se borra y se guarda.
///
/// Ninguna de las comprobaciones modifica datos: cuando se bloquea, la base
/// queda exactamente como estaba.
enum ExerciseDeletionService {
    enum Outcome: Equatable {
        case deleted
        /// Está en uso por una o varias rutinas (se listan sus nombres).
        case blockedByRoutines([String])
        /// Tiene series registradas en el historial.
        case blockedByHistory(Int)
        /// No se pudo comprobar si está en uso: se conserva por seguridad.
        case blockedUnknown
        /// No se pudo leer la marca de procedencia muscular del ejercicio.
        case provenanceUnavailable
        case saveFailed

        /// Mensaje para la alerta de la interfaz. `nil` cuando se ha borrado.
        func message(for exercise: Exercise) -> String? {
            switch self {
            case .deleted:
                return nil
            case .blockedByRoutines(let names):
                let list: String = names.joined(separator: ", ")
                let isSingle: Bool = names.count == 1
                let usedIn: String = isSingle ? "la rutina" : "las rutinas"
                let removeFrom: String = isSingle ? "esa rutina" : "esas rutinas"
                return "«\(exercise.name)» se usa en \(usedIn) \(list). Elimínalo primero de \(removeFrom) para poder borrarlo. No se ha modificado ningún dato."
            case .blockedByHistory(let count):
                let series: String = count == 1 ? "1 serie registrada" : "\(count) series registradas"
                return "«\(exercise.name)» tiene \(series) en el historial. Borrarlo eliminaría esos datos y cambiaría el volumen y las estadísticas de entrenamientos pasados, así que no se ha borrado. Puedes renombrarlo si no quieres usarlo."
            case .blockedUnknown:
                return "No se ha podido comprobar si «\(exercise.name)» está en uso, así que no se ha borrado."
            case .provenanceUnavailable:
                return "No se ha podido leer la marca de procedencia muscular de «\(exercise.name)», así que no se ha borrado. No se ha modificado ningún dato."
            case .saveFailed:
                return "No se ha podido eliminar «\(exercise.name)». Vuelve a intentarlo."
            }
        }
    }

    static func delete(_ exercise: Exercise, context: ModelContext) -> Outcome {
        switch referencingRoutineNames(of: exercise, context: context) {
        case .failure:
            return .blockedUnknown
        case .success(let names):
            if !names.isEmpty {
                return .blockedByRoutines(names)
            }
        }

        let historyCount: Int = exercise.logs.count
        guard historyCount == 0 else { return .blockedByHistory(historyCount) }

        // La marca de procedencia va con el ejercicio: una fila huérfana podría
        // aplicarse por error a un ejercicio restaurado con el mismo UUID. Se
        // resuelve antes de borrar nada, de modo que un fallo de lectura deja el
        // catálogo exactamente como estaba.
        do {
            try MuscleProvenanceStore.setFlags(.none, for: exercise.id, in: context)
        } catch {
            print("[Persistence] No se pudo leer la procedencia de «\(exercise.name)»: \(error)")
            return .provenanceUnavailable
        }

        context.delete(exercise)
        guard PersistenceService.saveOrRollback(context, operation: "eliminar el ejercicio") else {
            return .saveFailed
        }
        return .deleted
    }

    /// Rutinas cuyos enlaces apuntan al ejercicio. Se leen las rutinas
    /// completas porque `RoutineExercise` no tiene referencia inversa a su
    /// rutina; el catálogo de rutinas es pequeño y el borrado es una acción
    /// puntual. Ante un error de lectura se devuelve `failure` para no borrar
    /// sobre una comprobación incompleta.
    private static func referencingRoutineNames(
        of exercise: Exercise,
        context: ModelContext
    ) -> Result<[String], Error> {
        do {
            let routines: [Routine] = try context.fetch(FetchDescriptor<Routine>())
            let names: [String] = routines
                .filter { (routine: Routine) -> Bool in
                    return routine.exercises.contains { (link: RoutineExercise) -> Bool in
                        return link.exercise?.id == exercise.id
                    }
                }
                .map(\.name)
            return .success(names)
        } catch {
            print("[Persistence] No se pudieron comprobar las rutinas del ejercicio: \(error)")
            return .failure(error)
        }
    }
}

// MARK: - Borrado de una sesión del historial

/// Único punto que borra una sesión junto con sus series y su relación con la
/// rutina.
///
/// Existe para que las dos rutas que lo hacen (`ActiveWorkoutViewModel` al
/// descartar un entrenamiento y `AnalyticsView` desde Progreso) compartan la
/// misma garantía: **la limpieza de las relaciones va primero y, si falla, no se
/// borra nada**. Así no puede quedar una asociación huérfana apuntando a una
/// sesión que ya no existe, ni una sesión borrada en memoria que después no se
/// persiste.
///
/// No guarda por su cuenta: acepta la operación de guardado del llamante
/// (`saveOrRollback` por defecto) para que la baja siga siendo atómica.
enum WorkoutSessionDeletionService {
    enum Outcome: Equatable {
        case deleted
        /// No se pudieron leer/eliminar las relaciones: la sesión sigue intacta.
        case linksUnavailable
        /// SwiftData no pudo guardar la baja: se ha deshecho (rollback).
        case saveFailed

        /// Mensaje recuperable para la interfaz. `nil` cuando se ha borrado.
        var message: String? {
            switch self {
            case .deleted:
                return nil
            case .linksUnavailable:
                return "No se han podido limpiar las relaciones de la rutina de esta sesión, así que no se ha eliminado nada. La sesión y sus series siguen guardadas; vuelve a intentarlo."
            case .saveFailed:
                return "No se ha podido eliminar la sesión. Vuelve a intentarlo."
            }
        }
    }

    /// Limpieza de las relaciones de una sesión. Se inyecta en las pruebas para
    /// reproducir un fallo de lectura; en la app es la operación real.
    typealias LinkCleaner = (UUID, ModelContext) throws -> Void

    static func delete(
        session: WorkoutSession,
        context: ModelContext,
        operation: String = "eliminar la sesión",
        deleteLinks: LinkCleaner = { (sessionID: UUID, context: ModelContext) throws -> Void in
            try WorkoutSessionRoutineLinkStore.deleteLinks(forSessionID: sessionID, in: context)
        },
        save: (ModelContext, String) -> Bool = { (context: ModelContext, operation: String) -> Bool in
            return PersistenceService.saveOrRollback(context, operation: operation)
        }
    ) -> Outcome {
        // Primero las relaciones: si esta lectura falla, no se ha borrado nada
        // (ni una fila de relación ni la sesión) y la operación se puede
        // reintentar sin dejar rastro.
        do {
            try deleteLinks(session.id, context)
        } catch {
            print("[Persistence] No se pudieron limpiar las relaciones de la sesión \(session.id.uuidString): \(error)")
            return .linksUnavailable
        }

        // Foto de las series antes de mutar la relación inversa.
        let sessionLogs: [WorkoutSetLog] = session.setsCompleted
        for log in sessionLogs {
            context.delete(log)
        }
        context.delete(session)

        guard save(context, operation) else {
            return .saveFailed
        }
        return .deleted
    }
}

// MARK: - Sesiones que quedaron abiertas

/// Cierra las sesiones sin `endDate` que ya no tienen forma de reanudarse.
///
/// El entrenamiento crea la sesión en SwiftData al arrancar, antes de abrir la
/// pantalla. Si el usuario mata la app, descarta el entrenamiento o el estado
/// recuperable se pierde, esa sesión queda abierta para siempre y aparece en el
/// historial y en el backup como un entrenamiento sin final.
///
/// Reglas de ROUTINE PREVIEW 01.2:
/// - La consulta de sesiones sin cerrar propaga su error: si falla, no se toca
///   nada y el resultado lo declara (`readFailed`).
/// - Una sesión sin series solo se elimina cuando la limpieza de sus relaciones
///   ha terminado correctamente. Si esa limpieza falla, la sesión se conserva
///   (`preservedSessionIDs`) y la ejecución continúa con las demás.
/// - Las sesiones con series se siguen cerrando igual que antes: esa parte no
///   necesita tocar relaciones y no cambia.
///
/// Reglas de ROUTINE PREVIEW 01.2.1 (atomicidad del guardado):
/// - La limpieza se ejecuta sobre el contexto compartido del arranque, pero con
///   una frontera transaccional explícita. Antes de tocar nada se persisten los
///   cambios que otras tareas del arranque hayan dejado pendientes en ese mismo
///   contexto (`pendingChangesUnpersisted` si no se consiguen guardar).
/// - Los cambios de la limpieza se guardan de una sola vez, con rollback
///   (`saveOrRollback`). Como el contexto ya estaba limpio, ese rollback solo
///   puede deshacer la limpieza: nunca trabajo previo legítimo.
/// - Si el guardado falla se deshace todo lo preparado y el resultado **no**
///   anuncia ninguna sesión eliminada ni cerrada (`revertedSessionIDs`).
///
/// Se elige el contexto compartido (y no un contexto aislado) porque el
/// resultado de la limpieza lo consume `WidgetStreakStore.refresh` sobre el
/// `mainContext` inmediatamente después: con un contexto aislado el contexto
/// compartido conservaría instancias de sesiones ya borradas en disco, y el
/// widget podría publicar una racha calculada con ellas.
enum WorkoutSessionCleanup {

    /// Resultado de la limpieza. Se devuelve para que el arranque pueda dejar
    /// constancia de lo que no se ha podido completar: el error nunca se
    /// convierte en silencio.
    ///
    /// Los cuatro estados de una sesión preparada son excluyentes:
    /// eliminada/cerrada **persistida** (`removedSessionIDs`/`closedSessionIDs`),
    /// preparada y **deshecha** (`revertedSessionIDs`), **preservada** por error
    /// de limpieza de sus relaciones (`preservedSessionIDs`) o intacta porque la
    /// limpieza no llegó a empezar.
    struct Outcome: Equatable {
        /// Sesiones sin series eliminadas y **persistidas** (con su relación ya
        /// borrada).
        var removedSessionIDs: [UUID] = []
        /// Sesiones con series cerradas y **persistidas** en su última marca
        /// real.
        var closedSessionIDs: [UUID] = []
        /// Sesiones que la limpieza había preparado (borrar o cerrar) y que se
        /// han deshecho porque el guardado falló. No están persistidas.
        var revertedSessionIDs: [UUID] = []
        /// Sesiones que se han dejado intactas porque su relación no se pudo
        /// limpiar.
        var preservedSessionIDs: [UUID] = []
        /// La consulta de sesiones sin cerrar falló: no se ha modificado nada.
        var readFailed: Bool = false
        /// Había cambios pendientes de otras tareas del arranque y no se
        /// pudieron persistir: la limpieza **no llegó a empezar**.
        var pendingChangesUnpersisted: Bool = false
        /// El guardado de la limpieza falló: se ha deshecho (rollback) y no hay
        /// ninguna sesión eliminada ni cerrada.
        var saveFailed: Bool = false
        /// El guardado de la limpieza se completó.
        var didSave: Bool = false

        /// `true` si algo impidió completar la limpieza.
        var hasIssues: Bool {
            if readFailed { return true }
            if pendingChangesUnpersisted { return true }
            if saveFailed { return true }
            if !preservedSessionIDs.isEmpty { return true }
            if !didSave && !(removedSessionIDs.isEmpty && closedSessionIDs.isEmpty) { return true }
            return false
        }
    }

    typealias SessionReader = (ModelContext) throws -> [WorkoutSession]
    typealias LinkCleaner = (UUID, ModelContext) throws -> Void

    @discardableResult
    static func closeStaleSessions(
        context: ModelContext,
        keeping activeID: UUID?,
        readUnfinishedSessions: SessionReader = { (context: ModelContext) throws -> [WorkoutSession] in
            let descriptor: FetchDescriptor<WorkoutSession> = FetchDescriptor<WorkoutSession>(
                predicate: #Predicate<WorkoutSession> { (session: WorkoutSession) -> Bool in
                    return session.endDate == nil
                }
            )
            return try context.fetch(descriptor)
        },
        deleteLinks: LinkCleaner = { (sessionID: UUID, context: ModelContext) throws -> Void in
            try WorkoutSessionRoutineLinkStore.deleteLinks(forSessionID: sessionID, in: context)
        },
        hasPendingChanges: (ModelContext) -> Bool = { (context: ModelContext) -> Bool in
            return context.hasChanges
        },
        savePendingChanges: (ModelContext) -> Bool = { (context: ModelContext) -> Bool in
            return PersistenceService.save(context, operation: "guardar los cambios pendientes del arranque")
        },
        saveCleanup: (ModelContext) -> Bool = { (context: ModelContext) -> Bool in
            return PersistenceService.saveOrRollback(context, operation: "cerrar sesiones sin finalizar")
        }
    ) -> Outcome {
        var outcome: Outcome = Outcome()

        let sessions: [WorkoutSession]
        do {
            sessions = try readUnfinishedSessions(context)
        } catch {
            // Un fallo de lectura no puede parecer «no hay sesiones abiertas»:
            // se declara y no se modifica nada.
            print("[Persistence] No se pudieron leer las sesiones sin cerrar: \(error)")
            outcome.readFailed = true
            return outcome
        }

        guard !sessions.isEmpty else { return outcome }

        // Frontera transaccional. El arranque ejecuta otras tareas sobre este
        // mismo contexto antes de limpiar sesiones: si alguna dejó cambios
        // pendientes, se persisten aquí, **antes** de tocar una sola fila. Si no
        // se consiguen guardar, la limpieza no empieza (y no se descarta nada).
        if hasPendingChanges(context) {
            guard savePendingChanges(context) else {
                print("[Persistence] No se pudieron persistir los cambios pendientes del arranque: la limpieza de sesiones no se ha ejecutado.")
                outcome.pendingChangesUnpersisted = true
                return outcome
            }
        }

        // Lo que la limpieza ha preparado. Solo pasa a `removed`/`closed` cuando
        // el guardado confirma que está en disco.
        var pendingRemovals: [UUID] = []
        var pendingClosures: [UUID] = []

        for session in sessions {
            if let activeID, session.id == activeID {
                // Es el entrenamiento que la app va a reanudar.
                continue
            }

            if session.setsCompleted.isEmpty {
                // No llegó a registrar ninguna serie: no aporta historial. Su
                // relación con la rutina se elimina también para no dejar una
                // asociación huérfana, y solo se borra la sesión si esa
                // limpieza ha terminado bien.
                do {
                    try deleteLinks(session.id, context)
                } catch {
                    print("[Persistence] Se conserva la sesión \(session.id.uuidString) porque no se pudieron limpiar sus relaciones: \(error)")
                    outcome.preservedSessionIDs.append(session.id)
                    continue
                }
                context.delete(session)
                pendingRemovals.append(session.id)
            } else {
                // Tenía series registradas: se cierra en la última marca real
                // para conservar el volumen ya conseguido.
                let lastSetDate = session.setsCompleted.map { $0.date }.max() ?? session.startDate
                session.endDate = max(lastSetDate, session.startDate)
                session.exerciseRecords = WorkoutMetricsCalculator.buildExerciseRecords(for: session)
                pendingClosures.append(session.id)
            }
        }

        guard !pendingRemovals.isEmpty || !pendingClosures.isEmpty else {
            return outcome
        }

        if saveCleanup(context) {
            outcome.removedSessionIDs = pendingRemovals
            outcome.closedSessionIDs = pendingClosures
            outcome.didSave = true
            return outcome
        }

        // El guardado no se ha completado: se deshace todo lo preparado para que
        // el contexto en memoria no represente una limpieza que no está en el
        // disco. `saveOrRollback` ya lo hace; se repite aquí para que el estado
        // quede restaurado también con una operación inyectada que no lo haga.
        context.rollback()
        outcome.revertedSessionIDs = pendingRemovals + pendingClosures
        outcome.saveFailed = true
        print("[Persistence] No se pudo guardar la limpieza de sesiones sin finalizar: se ha deshecho, ninguna sesión se ha eliminado ni cerrado.")
        return outcome
    }
}
