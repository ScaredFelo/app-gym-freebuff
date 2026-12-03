import Foundation
import SwiftData

// MARK: - Día natural

/// Identidad de un día natural dentro de Evolución Física.
///
/// El registro diario no se identifica por un `Date` absoluto: dos instantes
/// del mismo día producen la misma clave y esa clave **no cambia** al cambiar
/// la zona horaria del dispositivo. Es la misma convención temporal que
/// `WorkoutDayCalendar` (gregoriano, `es_ES`, semana que empieza en lunes),
/// pero la identidad se guarda como año, mes y día en lugar de como
/// `startOfDay`: una medianoche en Madrid deja de ser medianoche en otra zona
/// y el registro podría «moverse» de día al viajar.
///
/// La clave persistida (`key`, `AAAAMMDD`) es la única identidad del día. La
/// fecha para mostrar se reconstruye con el calendario actual, así que el día
/// elegido por el usuario se conserva siempre.
public struct PhysicalProgressDay: Hashable, Comparable, Codable, Sendable {
    public let year: Int
    public let month: Int
    public let day: Int

    /// Clave estable `AAAAMMDD`.
    public var key: Int {
        return year * 10_000 + month * 100 + day
    }

    /// `nil` si la combinación no es una fecha real del calendario gregoriano
    /// (por ejemplo, el 30 de febrero). La validación se hace en UTC porque la
    /// existencia de una fecha no depende de la zona horaria de quien la crea.
    public init?(year: Int, month: Int, day: Int) {
        guard (1...9_999).contains(year), (1...12).contains(month), (1...31).contains(day) else {
            return nil
        }

        var validation: Calendar = Calendar(identifier: .gregorian)
        validation.timeZone = TimeZone(secondsFromGMT: 0) ?? TimeZone.current

        guard let resolved: Date = validation.date(
            from: DateComponents(year: year, month: month, day: day)
        ) else {
            return nil
        }
        let roundTrip: DateComponents = validation.dateComponents([.year, .month, .day], from: resolved)
        guard roundTrip.year == year, roundTrip.month == month, roundTrip.day == day else {
            return nil
        }

        self.year = year
        self.month = month
        self.day = day
    }

    /// Día al que pertenece un instante en el calendario indicado.
    public init?(date: Date, calendar: Calendar = PhysicalProgressDay.calendar) {
        let components: DateComponents = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = components.year, let month = components.month, let day = components.day else {
            return nil
        }
        self.init(year: year, month: month, day: day)
    }

    /// Día a partir de la clave persistida. `nil` si la clave no representa una
    /// fecha real: un valor manipulado no se aproxima a otro día.
    public init?(key: Int) {
        guard key > 0 else { return nil }
        self.init(
            year: key / 10_000,
            month: (key / 100) % 100,
            day: key % 100
        )
    }

    /// Calendario de la app para este dominio.
    ///
    /// Se construye en cada acceso (no es un `static let`) para que un cambio de
    /// zona horaria o de configuración regional se refleje sin reiniciar, igual
    /// que `WorkoutDayCalendar.calendar`.
    public static var calendar: Calendar {
        var calendar: Calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "es_ES")
        calendar.firstWeekday = 2
        calendar.timeZone = .current
        return calendar
    }

    /// Inicio del día en el calendario indicado. `nil` solo si el calendario no
    /// puede representar la fecha.
    public func date(in calendar: Calendar = PhysicalProgressDay.calendar) -> Date? {
        guard let resolved: Date = calendar.date(
            from: DateComponents(year: year, month: month, day: day)
        ) else {
            return nil
        }
        return calendar.startOfDay(for: resolved)
    }

    /// `AAAAMMDD`, para mensajes y claves de depuración.
    public var keyText: String {
        return String(format: "%04d%02d%02d", year, month, day)
    }

    public static func < (lhs: PhysicalProgressDay, rhs: PhysicalProgressDay) -> Bool {
        return lhs.key < rhs.key
    }
}

// MARK: - Medidas corporales

/// Medidas corporales de un registro diario.
///
/// Todos los campos son opcionales y un campo vacío es `nil`, nunca `0`: así
/// una toma parcial (solo el peso, solo la cintura) no inventa medidas que el
/// usuario no ha registrado. Los valores pueden ser decimales.
///
/// Es un tipo de valor, no una entidad SwiftData: las diez columnas opcionales
/// viven en el propio registro diario (`PhysicalProgressEntry`) y este struct
/// es la API de lectura y escritura. Una tabla aparte para una relación 1:1
/// duplicaría la información del registro y añadiría filas huérfanas que
/// habría que mantener.
public struct PhysicalProgressMeasurements: Equatable, Sendable {
    /// Peso corporal en kilogramos.
    public var weightKg: Double?
    /// Perímetro del pecho en centímetros.
    public var chestCm: Double?
    /// Perímetro de la cintura en centímetros.
    public var waistCm: Double?
    /// Perímetro de la cadera en centímetros.
    public var hipsCm: Double?
    /// Perímetro del brazo izquierdo en centímetros.
    public var leftArmCm: Double?
    /// Perímetro del brazo derecho en centímetros.
    public var rightArmCm: Double?
    /// Perímetro del muslo izquierdo en centímetros.
    public var leftThighCm: Double?
    /// Perímetro del muslo derecho en centímetros.
    public var rightThighCm: Double?
    /// Perímetro del gemelo izquierdo en centímetros.
    public var leftCalfCm: Double?
    /// Perímetro del gemelo derecho en centímetros.
    public var rightCalfCm: Double?

    public init(
        weightKg: Double? = nil,
        chestCm: Double? = nil,
        waistCm: Double? = nil,
        hipsCm: Double? = nil,
        leftArmCm: Double? = nil,
        rightArmCm: Double? = nil,
        leftThighCm: Double? = nil,
        rightThighCm: Double? = nil,
        leftCalfCm: Double? = nil,
        rightCalfCm: Double? = nil
    ) {
        self.weightKg = weightKg
        self.chestCm = chestCm
        self.waistCm = waistCm
        self.hipsCm = hipsCm
        self.leftArmCm = leftArmCm
        self.rightArmCm = rightArmCm
        self.leftThighCm = leftThighCm
        self.rightThighCm = rightThighCm
        self.leftCalfCm = leftCalfCm
        self.rightCalfCm = rightCalfCm
    }

    /// Ninguna medida registrada.
    public static let empty = PhysicalProgressMeasurements()

    /// `true` si todos los campos están vacíos.
    public var isEmpty: Bool {
        return weightKg == nil
            && chestCm == nil
            && waistCm == nil
            && hipsCm == nil
            && leftArmCm == nil
            && rightArmCm == nil
            && leftThighCm == nil
            && rightThighCm == nil
            && leftCalfCm == nil
            && rightCalfCm == nil
    }
}

// MARK: - Contenido del registro

/// Contenido visible de un registro diario: nota, medidas y número de
/// fotografías.
///
/// Es un tipo de valor para que la regla de «registro vacío» sea una sola y no
/// dependa de la pantalla que la consulte. Un registro está vacío cuando no le
/// queda ninguna fotografía, ninguna medida y ninguna nota; una medida ausente
/// es `nil` y no cuenta como contenido.
public struct PhysicalProgressEntryContent: Equatable, Sendable {
    /// Nota tal como está guardada (puede ser solo espacios).
    public let notes: String
    /// Medidas guardadas; los campos ausentes son `nil`.
    public let measurements: PhysicalProgressMeasurements
    /// Número de fotografías del registro.
    public let photoCount: Int

    public init(
        notes: String = "",
        measurements: PhysicalProgressMeasurements = .empty,
        photoCount: Int = 0
    ) {
        self.notes = notes
        self.measurements = measurements
        self.photoCount = photoCount
    }

    /// `true` si la nota tiene algún carácter que no sea espacio.
    public var hasNote: Bool {
        return !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// `true` si no queda ninguna fotografía, ninguna medida ni ninguna nota.
    public var isEmpty: Bool {
        return !hasNote && measurements.isEmpty && photoCount == 0
    }

    /// Contenido que resultaría de eliminar una de las fotografías. Nunca
    /// cuenta menos de cero, así que una fotografía huérfana no inventa un
    /// registro «negativo».
    public func removingOnePhoto() -> PhysicalProgressEntryContent {
        return PhysicalProgressEntryContent(
            notes: notes,
            measurements: measurements,
            photoCount: max(0, photoCount - 1)
        )
    }
}

// MARK: - Registro diario

/// Registro diario de Evolución Física: como máximo uno por día natural.
///
/// Reúne las fotografías (entidad propia, con su archivo en el almacenamiento
/// privado), un conjunto opcional de medidas corporales y una nota personal.
/// No se crea automáticamente al abrir un día: solo existe cuando el usuario
/// guarda algo (`PhysicalProgressService.createEntry`).
///
/// ## Persistencia
///
/// Se incorpora en `AppSchemaV9` como entidad nueva. Las versiones de esquema
/// de AppGym comparten las clases vivas, así que añadir campos a
/// `WorkoutSession` o `Exercise` cambiaría el checksum de V1…V8 a la vez; este
/// paso solo añade dos tablas y deja intactas las de rutinas, sesiones,
/// historial y procedencia.
///
/// La unicidad del día **no** se declara con `@Attribute(.unique)`: el índice
/// único de SwiftData inserta o actualiza al guardar y puede convertir un
/// duplicado en una sobrescritura silenciosa. La valida
/// `PhysicalProgressService.createEntry`, que rechaza un segundo registro para
/// el mismo día sin elegir qué información conservar.
@Model
public final class PhysicalProgressEntry {
    /// Identidad estable del registro. Las fotografías guardan su relación con
    /// el registro, no con el día: renombrar o reinterpretar fechas no las
    /// separa.
    public var id: UUID

    /// Día natural al que pertenece el registro (`AAAAMMDD`).
    ///
    /// Es la identidad del día y sobrevive a cambios de zona horaria. Para
    /// obtener el día tipado se usa `day`.
    public var dayKey: Int

    /// Cuándo se creó el registro. Ordena los registros del mismo día si alguna
    /// vez existieran duplicados manipulados a mano.
    public var createdAt: Date

    /// Última modificación de la nota, las medidas o las fotografías.
    public var updatedAt: Date

    /// Nota personal opcional. Cadena vacía = sin nota (no hay un estado
    /// «nulo» distinto para un texto que el usuario puede borrar).
    public var notes: String = ""

    // MARK: Medidas corporales (opcionales, en kg y cm)

    public var weightKg: Double? = nil
    public var chestCm: Double? = nil
    public var waistCm: Double? = nil
    public var hipsCm: Double? = nil
    public var leftArmCm: Double? = nil
    public var rightArmCm: Double? = nil
    public var leftThighCm: Double? = nil
    public var rightThighCm: Double? = nil
    public var leftCalfCm: Double? = nil
    public var rightCalfCm: Double? = nil

    /// Fotografías del día. La cascada solo va del registro a sus fotografías:
    /// borrar una fotografía no toca el registro ni a sus hermanas.
    @Relationship(deleteRule: .cascade, inverse: \PhysicalProgressPhoto.entry)
    public var photos: [PhysicalProgressPhoto] = []

    /// Contenido del registro como tipo de valor. Lo usan el servicio y las
    /// tres pantallas de Evolución Física para decidir si una baja deja el
    /// registro vacío; no se persiste.
    @Transient
    public var content: PhysicalProgressEntryContent {
        return PhysicalProgressEntryContent(
            notes: notes,
            measurements: measurements,
            photoCount: photos.count
        )
    }

    public init(
        id: UUID = UUID(),
        day: PhysicalProgressDay,
        createdAt: Date = Date(),
        updatedAt: Date? = nil,
        notes: String = "",
        measurements: PhysicalProgressMeasurements = .empty,
        photos: [PhysicalProgressPhoto] = []
    ) {
        self.id = id
        self.dayKey = day.key
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.notes = notes
        self.weightKg = measurements.weightKg
        self.chestCm = measurements.chestCm
        self.waistCm = measurements.waistCm
        self.hipsCm = measurements.hipsCm
        self.leftArmCm = measurements.leftArmCm
        self.rightArmCm = measurements.rightArmCm
        self.leftThighCm = measurements.leftThighCm
        self.rightThighCm = measurements.rightThighCm
        self.leftCalfCm = measurements.leftCalfCm
        self.rightCalfCm = measurements.rightCalfCm
        self.photos = photos
    }

    /// Día tipado del registro, o `nil` si la clave guardada no es una fecha
    /// real (solo posible con datos manipulados).
    @Transient
    public var day: PhysicalProgressDay? {
        return PhysicalProgressDay(key: dayKey)
    }

    /// Medidas del registro como tipo de valor. Escribir `nil` en un campo lo
    /// deja vacío; nunca se convierte en cero.
    @Transient
    public var measurements: PhysicalProgressMeasurements {
        get {
            return PhysicalProgressMeasurements(
                weightKg: weightKg,
                chestCm: chestCm,
                waistCm: waistCm,
                hipsCm: hipsCm,
                leftArmCm: leftArmCm,
                rightArmCm: rightArmCm,
                leftThighCm: leftThighCm,
                rightThighCm: rightThighCm,
                leftCalfCm: leftCalfCm,
                rightCalfCm: rightCalfCm
            )
        }
        set {
            weightKg = newValue.weightKg
            chestCm = newValue.chestCm
            waistCm = newValue.waistCm
            hipsCm = newValue.hipsCm
            leftArmCm = newValue.leftArmCm
            rightArmCm = newValue.rightArmCm
            leftThighCm = newValue.leftThighCm
            rightThighCm = newValue.rightThighCm
            leftCalfCm = newValue.leftCalfCm
            rightCalfCm = newValue.rightCalfCm
        }
    }

    /// Fotografías ordenadas por fecha de incorporación y, en caso de empate,
    /// por identidad. El orden no depende del orden interno de la relación.
    @Transient
    public var sortedPhotos: [PhysicalProgressPhoto] {
        return photos.sorted { (lhs: PhysicalProgressPhoto, rhs: PhysicalProgressPhoto) -> Bool in
            if lhs.addedAt != rhs.addedAt {
                return lhs.addedAt < rhs.addedAt
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    /// Fotografías de una categoría concreta, en el orden de `sortedPhotos`.
    /// Un día puede tener varias de la misma categoría.
    public func photosOfCategory(_ category: PhysicalProgressPhotoCategory) -> [PhysicalProgressPhoto] {
        return sortedPhotos.filter { (photo: PhysicalProgressPhoto) -> Bool in
            return photo.categoryRaw == category.rawValue
        }
    }
}
