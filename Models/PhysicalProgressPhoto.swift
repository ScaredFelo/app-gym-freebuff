import Foundation
import SwiftData

// MARK: - Categorías de fotografía

/// Categoría de una fotografía de Evolución Física.
///
/// Los valores persistidos son estables e independientes del idioma; el rótulo
/// de la interfaz (`title`) es el que se muestra en mayúsculas, como el resto
/// de códigos técnicos de AppGym.
public enum PhysicalProgressPhotoCategory: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Cuerpo completo, de frente.
    case frontal = "frontal"
    /// Cuerpo completo, de perfil.
    case lateral = "lateral"
    /// Cuerpo completo, de espalda.
    case back = "back"
    /// Fotografía libre (detalle, postura, comparativa...).
    case free = "free"

    public var id: String { rawValue }

    /// Rótulo de la interfaz.
    public var title: String {
        switch self {
        case .frontal:
            return "FRONTAL"
        case .lateral:
            return "LATERAL"
        case .back:
            return "ESPALDA"
        case .free:
            return "LIBRE"
        }
    }
}

// MARK: - Fotografía

/// Fotografía de un registro diario de Evolución Física.
///
/// La imagen **no** se guarda dentro de SwiftData: el modelo solo conserva el
/// nombre del archivo almacenado en el directorio privado de la app, y
/// `PhysicalProgressPhotoStorageService` es el único responsable de escribir,
/// leer y borrar ese archivo. Así una base de datos con muchas fotografías no
/// crece con blobs y una copia de seguridad de SwiftData no arrastra imágenes.
///
/// El nombre es **relativo**: nunca una ruta absoluta ni temporal. SwiftData
/// guarda un `UUID` por fotografía y el archivo se nombra con otro `UUID`, así
/// que dos fotografías no pueden compartir archivo por accidente y eliminar
/// una nunca borra el archivo de otra.
///
/// Se incorpora en `AppSchemaV9` como entidad nueva, junto con
/// `PhysicalProgressEntry`. No modifica la forma de ningún modelo existente.
@Model
public final class PhysicalProgressPhoto {
    /// Identidad estable e independiente de la fotografía dentro del día.
    /// Varias fotografías del mismo día y de la misma categoría tienen cada una
    /// su propio UUID.
    public var id: UUID

    /// Categoría serializada (`PhysicalProgressPhotoCategory.rawValue`).
    ///
    /// Se guarda como texto para no perder un valor desconocido al leer una
    /// base manipulada o de una versión futura. La lectura tipada está en
    /// `category`, que devuelve `nil` en ese caso en lugar de inventar una
    /// categoría.
    public var categoryRaw: String

    /// Nombre del archivo dentro del almacenamiento privado de AppGym. Nunca es
    /// una ruta absoluta ni una URL temporal.
    public var fileName: String

    /// Cuándo se incorporó la fotografía al registro. Sirve para ordenar la
    /// galería sin depender del orden interno de la relación.
    public var addedAt: Date

    /// Registro diario al que pertenece. La cascada vive en el otro lado
    /// (`PhysicalProgressEntry.photos`): borrar el registro elimina sus
    /// metadatos, pero borrar una fotografía no toca el registro ni las demás.
    public var entry: PhysicalProgressEntry?

    public init(
        id: UUID = UUID(),
        entry: PhysicalProgressEntry? = nil,
        category: PhysicalProgressPhotoCategory,
        fileName: String,
        addedAt: Date = Date()
    ) {
        self.id = id
        self.entry = entry
        self.categoryRaw = category.rawValue
        self.fileName = fileName
        self.addedAt = addedAt
    }

    /// Categoría tipada, o `nil` si el valor guardado no es una categoría
    /// conocida. No se aproxima a `.free`: una categoría desconocida no debe
    /// pasar por libre sin que nadie lo haya decidido.
    @Transient
    public var category: PhysicalProgressPhotoCategory? {
        return PhysicalProgressPhotoCategory(rawValue: categoryRaw)
    }
}
