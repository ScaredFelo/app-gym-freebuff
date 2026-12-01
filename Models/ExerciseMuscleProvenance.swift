import Foundation
import SwiftData

// MARK: - Procedencia de las listas de músculos

/// Procedencia de las dos listas de músculos de un ejercicio.
///
/// Cada lista se marca por separado porque el usuario puede personalizar los
/// músculos principales y mantener los secundarios del catálogo, o al
/// contrario. Sin esa separación una lista vacía elegida a mano sería
/// indistinguible de una lista sin clasificar y la migración volvería a
/// rellenarla con los músculos del catálogo.
public struct MuscleClassificationProvenance: Equatable, Sendable {
    /// `true` si el usuario eligió (o vació) la lista principal a mano.
    public var hasCustomPrimary: Bool
    /// `true` si el usuario eligió (o vació) la lista secundaria a mano.
    public var hasCustomSecondary: Bool

    public init(hasCustomPrimary: Bool = false, hasCustomSecondary: Bool = false) {
        self.hasCustomPrimary = hasCustomPrimary
        self.hasCustomSecondary = hasCustomSecondary
    }

    /// Sin fila persistida: ninguna de las dos listas está personalizada.
    public static let none = MuscleClassificationProvenance()

    public var isCustomized: Bool {
        return hasCustomPrimary || hasCustomSecondary
    }
}

/// Marca persistida de que el usuario personalizó una lista muscular.
///
/// Se guarda como entidad propia y no como dos columnas de `Exercise` a
/// propósito: en este proyecto las versiones de esquema comparten las clases
/// vivas, así que añadir campos a `Exercise` cambiaría el checksum de
/// `AppSchemaV1`, `V5` y `V6` a la vez y el contenedor no podría distinguir la
/// versión nueva de las anteriores (`Duplicate version checksums across
/// stages`). Una entidad añadida es exactamente el patrón con el que se
/// introdujeron `AssistedWeekPlan` (V5) y `RoutineFolder` (V6): la tabla de
/// ejercicios de una instalación existente no cambia.
///
/// La fila se identifica por `Exercise.id` y no por una relación: una relación
/// inversa sí modificaría la forma de `Exercise`. Como el identificador es
/// estable, la marca sobrevive a las migraciones del catálogo, a las copias de
/// seguridad y a los reinicios.
@Model
public final class ExerciseMuscleProvenance {
    /// `Exercise.id` del ejercicio al que pertenece la marca.
    public var exerciseID: UUID
    /// El usuario eligió la lista principal (incluida una lista vacía).
    public var hasCustomPrimaryMuscles: Bool
    /// El usuario eligió la lista secundaria (incluida una lista vacía).
    public var hasCustomSecondaryMuscles: Bool

    public init(
        exerciseID: UUID,
        hasCustomPrimaryMuscles: Bool = false,
        hasCustomSecondaryMuscles: Bool = false
    ) {
        self.exerciseID = exerciseID
        self.hasCustomPrimaryMuscles = hasCustomPrimaryMuscles
        self.hasCustomSecondaryMuscles = hasCustomSecondaryMuscles
    }
}

// MARK: - Errores de acceso

/// Error de acceso a las marcas de procedencia.
///
/// Existe para que un fallo de SwiftData no pueda leerse nunca como «este
/// ejercicio no tiene personalizaciones»: la lectura propaga el error y quien
/// llama tiene que detener la operación en lugar de decidir con `.none` o con
/// un diccionario vacío.
public struct MuscleProvenanceError: Error, CustomStringConvertible {
    /// Operación que ha fallado (`leer`, `guardar`…).
    public let operation: String
    /// Ejercicio implicado, cuando la operación era de uno solo.
    public let exerciseID: UUID?
    /// Error original de SwiftData.
    public let underlying: Error

    public init(operation: String, exerciseID: UUID? = nil, underlying: Error) {
        self.operation = operation
        self.exerciseID = exerciseID
        self.underlying = underlying
    }

    public var description: String {
        let target: String = exerciseID.map { (id: UUID) -> String in
            return " del ejercicio \(id.uuidString)"
        } ?? ""
        return "No se pudo \(operation) la procedencia muscular\(target): \(underlying)"
    }
}

// MARK: - Consulta desde la interfaz

/// Estado de una consulta en lote de las marcas de procedencia para las vistas.
///
/// `@Query` no expone el error de su lectura: si SwiftData no puede consultar,
/// la vista recibe una lista vacía indistinguible de «no hay marcas guardadas».
/// Por eso las pantallas que deciden con la clasificación efectiva cargan las
/// marcas con `ModelContext.fetch` (que sí lanza) y guardan este estado: una
/// consulta correcta sin filas sigue siendo `.loaded([:])` y una ausencia real
/// de fila se lee como `.none`, mientras que un fallo es `.failed`.
public enum MuscleProvenanceSnapshot: Equatable {
    /// Todavía no se ha consultado.
    case loading
    /// Consulta correcta: el diccionario puede estar vacío (no hay marcas).
    case loaded([UUID: MuscleClassificationProvenance])
    /// La consulta falló: no se sabe si hay personalizaciones.
    case failed(String)

    /// Marcas de un ejercicio, o `nil` si **no se pudo consultar**. Un `nil`
    /// nunca significa `.none`: significa «no se sabe» y quien llama no puede
    /// decidir como si no hubiera personalización.
    public func flags(for exerciseID: UUID) -> MuscleClassificationProvenance? {
        guard case .loaded(let byExercise) = self else { return nil }
        return byExercise[exerciseID] ?? .none
    }

    /// Mapa completo de marcas, o `nil` mientras no haya una consulta correcta.
    public var map: [UUID: MuscleClassificationProvenance]? {
        guard case .loaded(let byExercise) = self else { return nil }
        return byExercise
    }

    public var isUnavailable: Bool {
        if case .failed = self { return true }
        return false
    }
}

// MARK: - Acceso a la procedencia

/// Lectura y escritura de las marcas de procedencia.
///
/// Ninguna lectura oculta errores: un fallo de consulta lanza
/// `MuscleProvenanceError` y solo una consulta correcta sin filas devuelve
/// `.none`. Esa distinción es la que impide que una migración o una copia de
/// seguridad tomen una personalización por una lista sin clasificar.
///
/// `setFlags` no guarda: la migración guarda una sola vez al final y la
/// interfaz usa `PersistenceService`, de modo que un fallo de guardado se
/// detecta en un único punto y nunca se marca una bandera sin persistencia.
public enum MuscleProvenanceStore {

    // MARK: Lectura

    /// Procedencia de un ejercicio.
    ///
    /// - Returns: las marcas guardadas; `.none` **solo** cuando la consulta ha
    ///   ido bien y no existe ninguna fila.
    /// - Throws: `MuscleProvenanceError` si SwiftData no puede leer la fila.
    public static func flags(
        for exerciseID: UUID,
        in context: ModelContext
    ) throws -> MuscleClassificationProvenance {
        return provenance(consolidating: try rows(for: exerciseID, in: context))
    }

    /// Procedencia de un conjunto de ejercicios en una sola lectura. Descarta
    /// del resultado los ejercicios que no tienen fila (equivale a `.none`
    /// para ellos, pero con una consulta correcta ya comprobada).
    public static func flags(
        for exerciseIDs: [UUID],
        in context: ModelContext
    ) throws -> [UUID: MuscleClassificationProvenance] {
        guard !exerciseIDs.isEmpty else { return [:] }
        let wanted: Set<UUID> = Set(exerciseIDs)
        let everyExercise: [UUID: MuscleClassificationProvenance] = try flagsByExerciseID(in: context)
        return everyExercise.filter { (entry: Dictionary<UUID, MuscleClassificationProvenance>.Element) -> Bool in
            return wanted.contains(entry.key)
        }
    }

    /// Procedencia de todos los ejercicios en una sola lectura: las migraciones
    /// recorren el catálogo entero y no deben hacer una consulta por ejercicio.
    ///
    /// - Throws: `MuscleProvenanceError` si la consulta falla. Nunca devuelve
    ///   un diccionario vacío para representar un error.
    public static func flagsByExerciseID(
        in context: ModelContext
    ) throws -> [UUID: MuscleClassificationProvenance] {
        let descriptor: FetchDescriptor<ExerciseMuscleProvenance> = FetchDescriptor<ExerciseMuscleProvenance>()
        do {
            return provenanceMap(from: try context.fetch(descriptor))
        } catch {
            throw MuscleProvenanceError(operation: "leer", underlying: error)
        }
    }

    /// Consulta en lote de todas las marcas para una vista.
    ///
    /// Una sola lectura para toda la pantalla y el error expuesto en el
    /// resultado: nunca se sustituye un fallo por `.none` ni por `[:]`.
    public static func snapshot(in context: ModelContext) -> MuscleProvenanceSnapshot {
        do {
            return .loaded(try flagsByExerciseID(in: context))
        } catch {
            print("[Procedencia] No se pudieron leer las marcas musculares: \(error)")
            return .failed(String(describing: error))
        }
    }

    /// Agrupa filas por ejercicio combinando sus marcas.
    ///
    /// Se usa tanto en la lectura desde SwiftData como en las vistas que
    /// obtienen las filas con `@Query`: así la pantalla no repite una consulta
    /// por ejercicio y varias filas del mismo ejercicio se leen como una sola.
    public static func provenanceMap(
        from rows: [ExerciseMuscleProvenance]
    ) -> [UUID: MuscleClassificationProvenance] {
        var result: [UUID: MuscleClassificationProvenance] = [:]
        for row in rows {
            var flags: MuscleClassificationProvenance = result[row.exerciseID] ?? .none
            flags.hasCustomPrimary = flags.hasCustomPrimary || row.hasCustomPrimaryMuscles
            flags.hasCustomSecondary = flags.hasCustomSecondary || row.hasCustomSecondaryMuscles
            result[row.exerciseID] = flags
        }
        return result
    }

    // MARK: Escritura

    /// Guarda la procedencia de un ejercicio.
    ///
    /// Solo existe fila cuando alguna lista está personalizada: la ausencia de
    /// fila es el estado normal de un ejercicio sin modificar, así que una
    /// lista vuelta a la clasificación del catálogo no deja basura.
    ///
    /// - Throws: `MuscleProvenanceError` si no se pueden leer las filas que hay
    ///   que modificar. En ese caso no se inserta ni se borra nada: un fallo de
    ///   lectura no puede convertirse en una fila nueva.
    public static func setFlags(
        _ flags: MuscleClassificationProvenance,
        for exerciseID: UUID,
        in context: ModelContext
    ) throws {
        let existing: [ExerciseMuscleProvenance] = try rows(for: exerciseID, in: context)

        guard flags.isCustomized else {
            for row in existing {
                context.delete(row)
            }
            return
        }

        guard let keeper: ExerciseMuscleProvenance = existing.first else {
            context.insert(
                ExerciseMuscleProvenance(
                    exerciseID: exerciseID,
                    hasCustomPrimaryMuscles: flags.hasCustomPrimary,
                    hasCustomSecondaryMuscles: flags.hasCustomSecondary
                )
            )
            return
        }

        // Filas duplicadas del mismo ejercicio solo pueden venir de datos
        // manipulados a mano. Al consolidarlas ninguna marca se pierde: una
        // `primary` o `secondary` que solo estuviera en un duplicado se suma a
        // la fila que se conserva. La fila viva mantiene el valor pedido, así
        // que retirar una personalización sigue siendo posible.
        var consolidated: MuscleClassificationProvenance = flags
        for duplicate in existing.dropFirst() {
            consolidated.hasCustomPrimary = consolidated.hasCustomPrimary || duplicate.hasCustomPrimaryMuscles
            consolidated.hasCustomSecondary = consolidated.hasCustomSecondary || duplicate.hasCustomSecondaryMuscles
            context.delete(duplicate)
        }

        keeper.hasCustomPrimaryMuscles = consolidated.hasCustomPrimary
        keeper.hasCustomSecondaryMuscles = consolidated.hasCustomSecondary
    }

    /// Traslada la procedencia de un ejercicio unificado al que se conserva y
    /// elimina la fila del duplicado. Sin esto, una personalización del
    /// ejercicio absorbido se perdería al borrarlo.
    ///
    /// - Throws: `MuscleProvenanceError` si falla alguna de las lecturas o
    ///   escrituras necesarias.
    public static func mergeFlags(
        from duplicateID: UUID,
        into keeperID: UUID,
        in context: ModelContext
    ) throws {
        let duplicateFlags: MuscleClassificationProvenance = try flags(for: duplicateID, in: context)
        var keeperFlags: MuscleClassificationProvenance = try flags(for: keeperID, in: context)
        keeperFlags.hasCustomPrimary = keeperFlags.hasCustomPrimary || duplicateFlags.hasCustomPrimary
        keeperFlags.hasCustomSecondary = keeperFlags.hasCustomSecondary || duplicateFlags.hasCustomSecondary

        try setFlags(keeperFlags, for: keeperID, in: context)
        if duplicateID != keeperID {
            try setFlags(.none, for: duplicateID, in: context)
        }
    }

    // MARK: Interno

    /// Filas de un ejercicio, en el orden en que las devuelve SwiftData.
    ///
    /// Se expone (interno del módulo) porque la ficha del ejercicio necesita
    /// distinguir una ausencia legítima de fila de un conflicto entre filas
    /// contradictorias, y esa decisión no puede tomarse con el resultado ya
    /// consolidado de `flags(for:in:)`.
    ///
    /// - Throws: `MuscleProvenanceError` si SwiftData no puede leer.
    public static func rows(
        for exerciseID: UUID,
        in context: ModelContext
    ) throws -> [ExerciseMuscleProvenance] {
        let descriptor: FetchDescriptor<ExerciseMuscleProvenance> = FetchDescriptor<ExerciseMuscleProvenance>(
            predicate: #Predicate<ExerciseMuscleProvenance> { row in
                row.exerciseID == exerciseID
            }
        )

        do {
            return try context.fetch(descriptor)
        } catch {
            throw MuscleProvenanceError(operation: "leer", exerciseID: exerciseID, underlying: error)
        }
    }

    /// Marca combinada de todas las filas de un ejercicio.
    ///
    /// Varias filas para el mismo ejercicio solo pueden venir de datos
    /// manipulados a mano: manda cualquiera que declare personalización.
    private static func provenance(
        consolidating rows: [ExerciseMuscleProvenance]
    ) -> MuscleClassificationProvenance {
        var flags: MuscleClassificationProvenance = .none
        for row in rows {
            flags.hasCustomPrimary = flags.hasCustomPrimary || row.hasCustomPrimaryMuscles
            flags.hasCustomSecondary = flags.hasCustomSecondary || row.hasCustomSecondaryMuscles
        }
        return flags
    }
}
