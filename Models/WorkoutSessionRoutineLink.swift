import Foundation
import SwiftData

// MARK: - Identidad de la rutina de una sesión

/// Relación persistente entre una sesión de entrenamiento y la rutina desde la
/// que se inició.
///
/// Decisión de persistencia (auditoría ROUTINE PREVIEW 01.1):
///
/// - Las dos identidades se guardan como **UUID**, no como relaciones
///   SwiftData. Una relación con `WorkoutSession` o `Routine` obligaría a
///   modificar la forma de esos dos modelos, y en este proyecto las versiones
///   de esquema comparten las clases vivas: tocar `WorkoutSession` cambiaría a
///   la vez el checksum de `AppSchemaV1`…`V7` y el contenedor no podría
///   distinguir la versión nueva de las anteriores (`Duplicate version
///   checksums across stages`). Es el mismo criterio con el que se añadieron
///   `AssistedWeekPlan` (V5), `RoutineFolder` (V6) y `ExerciseMuscleProvenance`
///   (V7): la migración V7 → V8 solo **añade una tabla**.
/// - Tampoco hay `@Attribute(.unique)`: el índice único de SwiftData inserta o
///   actualiza filas al guardar y puede convertir un duplicado en una
///   sobrescritura silenciosa, justo lo que la fase prohíbe. La unicidad se
///   valida en `WorkoutSessionRoutineLinkStore.record`, que rechaza una segunda
///   rutina para la misma sesión y nunca elige una relación de forma arbitraria.
/// - La fila no lleva identificador propio (igual que
///   `ExerciseMuscleProvenance`): la pareja `sessionID` + `routineID` ya es la
///   identidad del hecho que se guarda.
///
/// El registro sobrevive a cerrar y reabrir la app, a leer el historial y a
/// exportar y restaurar una copia de seguridad. Borrar una rutina del catálogo
/// **no** borra la fila: es historial de un entrenamiento ya realizado.
@Model
public final class WorkoutSessionRoutineLink {
    /// `WorkoutSession.id` de la sesión.
    public var sessionID: UUID
    /// `Routine.id` de la rutina con la que se inició la sesión.
    public var routineID: UUID

    public init(sessionID: UUID, routineID: UUID) {
        self.sessionID = sessionID
        self.routineID = routineID
    }
}

// MARK: - Errores de acceso

/// Error controlado del registro de relaciones.
///
/// Existe para que un fallo de lectura o un conflicto no se confundan con «la
/// sesión no tiene rutina»: quien llama tiene que decidir con el error delante.
public enum WorkoutSessionRoutineLinkError: Error, LocalizedError, Equatable, CustomStringConvertible {
    /// SwiftData no pudo leer las filas.
    case readFailed(String)
    /// La sesión ya tenía una relación válida con otra rutina.
    case conflictingLink(sessionID: UUID, existingRoutineID: UUID, requestedRoutineID: UUID)

    public var errorDescription: String? {
        return description
    }

    public var description: String {
        switch self {
        case .readFailed(let details):
            return "No se pudieron leer las relaciones entre sesión y rutina: \(details)"
        case .conflictingLink(let sessionID, let existing, let requested):
            return "La sesión \(sessionID.uuidString) ya está relacionada con la rutina \(existing.uuidString); no se sustituye por \(requested.uuidString)."
        }
    }
}

// MARK: - Acceso a las relaciones

/// Lectura, validación y limpieza de las relaciones sesión ↔ rutina.
///
/// No guarda por su cuenta: la escritura vive en el llamante para que la
/// sesión y su relación formen una única operación lógica
/// (`RoutineWorkoutStarter`) y la restauración conserve su rollback.
public enum WorkoutSessionRoutineLinkStore {

    // MARK: Lectura

    /// Nombre de la entidad tal y como SwiftData la registra en el esquema.
    static var linkEntityName: String {
        return String(describing: WorkoutSessionRoutineLink.self)
    }

    /// `true` si el contenedor de este contexto tiene la tabla de relaciones.
    ///
    /// Una base de un esquema anterior (V1…V7) o un store de prueba sin la
    /// entidad no tiene nada que leer: eso es «no hay filas», no un fallo de
    /// consulta. Se comprueba en el esquema del contenedor y no con otro
    /// `fetch`, para no confundir las dos situaciones.
    ///
    /// El nombre se acepta tal cual y con prefijo de módulo: el registro es el
    /// mismo en ambos casos.
    static func storesLinkEntity(in context: ModelContext) -> Bool {
        let name: String = linkEntityName
        let registered: [String] = Array(context.container.schema.entitiesByName.keys)
        return registered.contains(name) || registered.contains { (candidate: String) -> Bool in
            return candidate.hasSuffix("." + name)
        }
    }

    /// Todas las relaciones en **una sola** consulta. El historial se indexa en
    /// memoria: la estimación de duración no hace una lectura por sesión.
    ///
    /// - Throws: `WorkoutSessionRoutineLinkError.readFailed` si SwiftData no
    ///   puede leer. Nunca devuelve una lista vacía para representar un error.
    ///
    /// Única excepción, documentada: si el contenedor **no registra la tabla**
    /// (esquema anterior o store de prueba), no existen filas que leer y se
    /// devuelve una lista vacía. La ausencia de la tabla se comprueba en el
    /// esquema, así que un error real de consulta sigue propagándose.
    public static func links(in context: ModelContext) throws -> [WorkoutSessionRoutineLink] {
        do {
            return try context.fetch(FetchDescriptor<WorkoutSessionRoutineLink>())
        } catch {
            guard storesLinkEntity(in: context) else { return [] }
            throw WorkoutSessionRoutineLinkError.readFailed(String(describing: error))
        }
    }

    /// Relaciones de una sesión concreta.
    ///
    /// Devuelve lo que hay, incluidos los duplicados: quien llama decide si son
    /// un conflicto. No se queda con la primera fila.
    public static func links(
        forSessionID sessionID: UUID,
        in context: ModelContext
    ) throws -> [WorkoutSessionRoutineLink] {
        let descriptor: FetchDescriptor<WorkoutSessionRoutineLink> = FetchDescriptor<WorkoutSessionRoutineLink>(
            predicate: #Predicate<WorkoutSessionRoutineLink> { (link: WorkoutSessionRoutineLink) -> Bool in
                return link.sessionID == sessionID
            }
        )

        do {
            return try context.fetch(descriptor)
        } catch {
            guard storesLinkEntity(in: context) else { return [] }
            throw WorkoutSessionRoutineLinkError.readFailed(String(describing: error))
        }
    }

    // MARK: Índices en memoria

    /// Rutinas declaradas por cada sesión. Un conjunto con más de un elemento
    /// significa que la sesión tiene relaciones contradictorias.
    public static func routineIDsBySession(
        _ links: [WorkoutSessionRoutineLink]
    ) -> [UUID: Set<UUID>] {
        var index: [UUID: Set<UUID>] = [:]
        for link in links {
            index[link.sessionID, default: []].insert(link.routineID)
        }
        return index
    }

    /// Sesiones que se pueden atribuir sin ambigüedad: exactamente una rutina.
    public static func uniqueRoutineIDBySession(
        _ links: [WorkoutSessionRoutineLink]
    ) -> [UUID: UUID] {
        var unique: [UUID: UUID] = [:]
        for (sessionID, routineIDs) in routineIDsBySession(links) where routineIDs.count == 1 {
            unique[sessionID] = routineIDs.first
        }
        return unique
    }

    /// Sesiones con más de una rutina declarada. Se excluyen del historial en
    /// lugar de resolverlas con la primera fila.
    public static func ambiguousSessionIDs(
        _ links: [WorkoutSessionRoutineLink]
    ) -> Set<UUID> {
        var ambiguous: Set<UUID> = Set<UUID>()
        for (sessionID, routineIDs) in routineIDsBySession(links) where routineIDs.count > 1 {
            ambiguous.insert(sessionID)
        }
        return ambiguous
    }

    // MARK: Escritura (sin guardar)

    /// Añade la relación de la sesión con la rutina.
    ///
    /// - Una sesión sin relación recibe exactamente una fila.
    /// - Repetir la misma pareja no crea otra fila (la operación es idempotente).
    /// - Una sesión que ya declara otra rutina es un conflicto de integridad: no
    ///   se inserta nada y se lanza `conflictingLink`.
    ///
    /// No modifica filas existentes y no guarda: el llamante decide cuándo se
    /// persiste el conjunto.
    public static func record(
        sessionID: UUID,
        routineID: UUID,
        in context: ModelContext
    ) throws {
        let existing: [WorkoutSessionRoutineLink] = try links(forSessionID: sessionID, in: context)

        if let conflict: WorkoutSessionRoutineLink = existing.first(where: { (link: WorkoutSessionRoutineLink) -> Bool in
            return link.routineID != routineID
        }) {
            throw WorkoutSessionRoutineLinkError.conflictingLink(
                sessionID: sessionID,
                existingRoutineID: conflict.routineID,
                requestedRoutineID: routineID
            )
        }

        guard existing.isEmpty else { return }

        context.insert(WorkoutSessionRoutineLink(sessionID: sessionID, routineID: routineID))
    }

    // MARK: Limpieza

    /// Lector de las relaciones de una sesión. Se inyecta en las pruebas para
    /// reproducir un fallo de consulta sin manipular SwiftData; en producción
    /// es siempre la consulta real.
    public typealias SessionLinkReader = (ModelContext, UUID) throws -> [WorkoutSessionRoutineLink]
    /// Lector de todas las relaciones, con el mismo criterio.
    public typealias LinkReader = (ModelContext) throws -> [WorkoutSessionRoutineLink]

    /// Elimina las relaciones de una sesión que se va a borrar.
    ///
    /// Contrato (ROUTINE PREVIEW 01.2):
    /// - Consulta las relaciones de la sesión y **propaga** el error de lectura.
    /// - No guarda: el llamante incluye el borrado en su propia operación
    ///   atómica, de modo que la sesión y sus relaciones se persisten juntas.
    /// - Una sesión sin relaciones termina sin error: no hay nada que borrar.
    ///
    /// Un fallo de lectura ya **no** se trata como «no hay relaciones»: quien
    /// llama tiene que detener el borrado de la sesión, porque hacerlo dejaría
    /// una asociación huérfana que no se ha podido leer.
    ///
    /// - Throws: `WorkoutSessionRoutineLinkError.readFailed` si la consulta
    ///   falla.
    public static func deleteLinks(
        forSessionID sessionID: UUID,
        in context: ModelContext,
        read: SessionLinkReader = { (context: ModelContext, sessionID: UUID) throws -> [WorkoutSessionRoutineLink] in
            return try WorkoutSessionRoutineLinkStore.links(forSessionID: sessionID, in: context)
        }
    ) throws {
        let existing: [WorkoutSessionRoutineLink] = try read(context, sessionID)
        for link in existing {
            context.delete(link)
        }
    }

    /// Elimina todas las relaciones. Se usa al sustituir el historial completo
    /// (restauración de una copia) para no dejar filas apuntando a sesiones que
    /// ya no existen.
    ///
    /// Contrato: propaga cualquier error de lectura y no guarda. La restauración
    /// no puede continuar borrando sesiones cuando esta limpieza no ha podido
    /// leer la tabla: el llamante deshace la operación completa.
    ///
    /// - Throws: `WorkoutSessionRoutineLinkError.readFailed` si la consulta
    ///   falla.
    public static func deleteAllLinks(
        in context: ModelContext,
        read: LinkReader = { (context: ModelContext) throws -> [WorkoutSessionRoutineLink] in
            return try WorkoutSessionRoutineLinkStore.links(in: context)
        }
    ) throws {
        let existing: [WorkoutSessionRoutineLink] = try read(context)
        for link in existing {
            context.delete(link)
        }
    }
}
