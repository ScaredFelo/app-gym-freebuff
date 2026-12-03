import Foundation
import CoreGraphics
import SwiftData

// MARK: - Secciones de Progreso

/// Secciones navegables horizontalmente dentro de la pestaña Progreso.
///
/// `performance` conserva la pantalla de rendimiento existente y `physical` es
/// la sección nueva. No se crea una pestaña principal: ambas viven dentro de
/// `AnalyticsView`.
enum ProgressSection: String, CaseIterable, Identifiable, Hashable {
    case performance
    case physical

    var id: String { rawValue }

    var code: String {
        switch self {
        case .performance:
            return "PR.00"
        case .physical:
            return "BIO.00"
        }
    }

    var title: String {
        switch self {
        case .performance:
            return "RENDIMIENTO"
        case .physical:
            return "EVOLUCIÓN FÍSICA"
        }
    }

    var next: ProgressSection {
        switch self {
        case .performance:
            return .physical
        case .physical:
            return .performance
        }
    }

    var previous: ProgressSection {
        return next
    }
}

/// Estado de navegación de la pantalla de Progreso.
///
/// La sección visible y el mes de Rendimiento son estados independientes: los
/// controles del calendario no cambian de sección y cambiar de sección no
/// reinicia el mes consultado.
struct ProgressNavigationState: Equatable {
    var selectedSection: ProgressSection = .performance
    var monthlyCalendarOffset: Int = 0
}

// MARK: - Estado de una operación del editor

/// Operación en curso dentro del editor o del detalle de un registro.
///
/// El estado es un tipo de valor puro para poder probar el bloqueo de dobles
/// pulsaciones sin depender de un reloj ni de un sistema de archivos lento.
enum PhysicalProgressOperation: Equatable {
    case idle
    case saving
    case addingPhoto
    case removingPhoto(UUID)
    case replacingPhoto(UUID)
    case deletingEntry

    var isBusy: Bool {
        return self != .idle
    }

    var isChangingPhoto: Bool {
        switch self {
        case .addingPhoto, .removingPhoto, .replacingPhoto:
            return true
        case .idle, .saving, .deletingEntry:
            return false
        }
    }
}

/// Puerta de una sola operación simultánea.
///
/// Las escrituras de fotografía y los guardados comparten este estado: una
/// operación antigua no puede publicar su resultado después de que otra haya
/// empezado, y dos pulsaciones no lanzan dos escrituras sobre el mismo registro.
struct PhysicalProgressOperationState: Equatable {
    private(set) var current: PhysicalProgressOperation = .idle

    init() {}

    var isBusy: Bool {
        return current.isBusy
    }

    var isChangingPhoto: Bool {
        return current.isChangingPhoto
    }

    /// Intenta empezar una operación. Devuelve `false` si ya hay otra en curso.
    mutating func begin(_ operation: PhysicalProgressOperation) -> Bool {
        guard !isBusy, operation != .idle else { return false }
        current = operation
        return true
    }

    /// Termina solo la operación que sigue siendo la actual. Así, una
    /// finalización antigua no desbloquea una operación más reciente.
    mutating func finish(_ operation: PhysicalProgressOperation) {
        guard current == operation else { return }
        current = .idle
    }
}

// MARK: - Mes del calendario

/// Mes visible del calendario de Evolución Física.
///
/// Es un tipo de valor puro: no consulta SwiftData ni crea entidades. Los días
/// se construyen con `PhysicalProgressDay`, así que la identidad sigue siendo
/// la clave `AAAAMMDD` y no se comparan horas absolutas.
struct PhysicalProgressMonth: Equatable, Hashable {
    let year: Int
    let month: Int

    init(year: Int, month: Int) {
        self.year = year
        self.month = month
    }

    init(containing day: PhysicalProgressDay) {
        self.year = day.year
        self.month = day.month
    }

    /// Primer día real del mes, o `nil` si el mes no es válido.
    var firstDay: PhysicalProgressDay? {
        return PhysicalProgressDay(year: year, month: month, day: 1)
    }

    /// Número de días del mes. `0` si el mes no es válido.
    var dayCount: Int {
        guard let start: Date = monthStartDate else { return 0 }
        let calendar: Calendar = PhysicalProgressDay.calendar
        return calendar.range(of: .day, in: .month, for: start)?.count ?? 0
    }

    /// Último día real del mes, o `nil` si el mes no es válido.
    var lastDay: PhysicalProgressDay? {
        let count: Int = dayCount
        guard count > 0 else { return nil }
        return PhysicalProgressDay(year: year, month: month, day: count)
    }

    /// Celdas vacías antes del día 1. La semana de AppGym empieza en lunes.
    var leadingEmptyCells: Int {
        guard let start: Date = monthStartDate else { return 0 }
        let calendar: Calendar = PhysicalProgressDay.calendar
        let weekday: Int = calendar.component(.weekday, from: start)
        return (weekday - calendar.firstWeekday + 7) % 7
    }

    /// Seis filas de siete celdas. Las posiciones sin día son `nil`.
    var cells: [PhysicalProgressDay?] {
        var result: [PhysicalProgressDay?] = Array(repeating: nil, count: 42)
        let count: Int = dayCount
        guard count > 0 else { return result }

        let offset: Int = leadingEmptyCells
        var index: Int = 1
        while index <= count {
            let position: Int = offset + index - 1
            guard position >= 0 && position < result.count else { break }
            result[position] = PhysicalProgressDay(year: year, month: month, day: index)
            index += 1
        }
        return result
    }

    /// Días reales del mes, en orden.
    var days: [PhysicalProgressDay] {
        return cells.compactMap { (day: PhysicalProgressDay?) -> PhysicalProgressDay? in
            return day
        }
    }

    /// Título en español, en mayúsculas.
    var title: String {
        guard let start: Date = monthStartDate else {
            return String(format: "%02d // %04d", month, year)
        }
        let formatter: DateFormatter = DateFormatter()
        formatter.calendar = PhysicalProgressDay.calendar
        formatter.locale = Locale(identifier: "es_ES")
        formatter.dateFormat = "LLLL yyyy"
        return formatter.string(from: start).uppercased()
    }

    /// Mes desplazado. `nil` si el calendario no puede resolverlo.
    func adding(months: Int) -> PhysicalProgressMonth? {
        guard let start: Date = monthStartDate,
              let shifted: Date = PhysicalProgressDay.calendar.date(
                byAdding: .month,
                value: months,
                to: start
              ) else {
            return nil
        }

        let components: DateComponents = PhysicalProgressDay.calendar.dateComponents(
            [.year, .month],
            from: shifted
        )
        guard let shiftedYear = components.year, let shiftedMonth = components.month else {
            return nil
        }
        return PhysicalProgressMonth(year: shiftedYear, month: shiftedMonth)
    }

    func contains(_ day: PhysicalProgressDay) -> Bool {
        return day.year == year && day.month == month
    }

    private var monthStartDate: Date? {
        return PhysicalProgressDay.calendar.date(
            from: DateComponents(year: year, month: month, day: 1)
        )
    }
}

// MARK: - Indicadores diarios

/// Información que el calendario muestra para un día.
///
/// Amarillo = fotografías; cian = medidas. La nota se conserva aparte para
/// distinguir un registro que solo tiene texto (no se pinta como cero ni como
/// un día vacío).
struct PhysicalProgressDayIndicator: Equatable {
    let hasPhotos: Bool
    let hasMeasurements: Bool
    let hasNote: Bool

    static let empty = PhysicalProgressDayIndicator(
        hasPhotos: false,
        hasMeasurements: false,
        hasNote: false
    )

    var hasContent: Bool {
        return hasPhotos || hasMeasurements || hasNote
    }

    func merging(_ other: PhysicalProgressDayIndicator) -> PhysicalProgressDayIndicator {
        return PhysicalProgressDayIndicator(
            hasPhotos: hasPhotos || other.hasPhotos,
            hasMeasurements: hasMeasurements || other.hasMeasurements,
            hasNote: hasNote || other.hasNote
        )
    }
}

/// Construye los indicadores de un periodo visible de una sola pasada.
///
/// La vista no consulta SwiftData por cada celda: recibe los registros una vez
/// y este constructor los resume en un diccionario por clave de día.
enum PhysicalProgressCalendarBuilder {
    static func indicators(
        for month: PhysicalProgressMonth,
        entries: [PhysicalProgressEntry]
    ) -> [Int: PhysicalProgressDayIndicator] {
        guard let first = month.firstDay?.key, let last = month.lastDay?.key else {
            return [:]
        }

        var result: [Int: PhysicalProgressDayIndicator] = [:]
        for entry in entries where entry.dayKey >= first && entry.dayKey <= last {
            let hasPhotos: Bool = !entry.photos.isEmpty
            let hasMeasurements: Bool = !entry.measurements.isEmpty
            let hasNote: Bool = !entry.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            guard hasPhotos || hasMeasurements || hasNote else { continue }

            let indicator: PhysicalProgressDayIndicator = PhysicalProgressDayIndicator(
                hasPhotos: hasPhotos,
                hasMeasurements: hasMeasurements,
                hasNote: hasNote
            )
            if let previous = result[entry.dayKey] {
                result[entry.dayKey] = previous.merging(indicator)
            } else {
                result[entry.dayKey] = indicator
            }
        }
        return result
    }
}

// MARK: - Navegación mensual de Rendimiento

/// Límites y desplazamiento del calendario mensual de Rendimiento.
///
/// La navegación mensual se hace con los controles del calendario. El gesto
/// horizontal queda reservado al selector exterior de Progreso para que dos
/// paginadores anidados no compitan por el mismo arrastre.
enum MonthlyCalendarNavigation {
    static let offsetRange: ClosedRange<Int> = -120...120

    /// Nuevo desplazamiento, o `nil` si se sale del rango soportado. Un `delta`
    /// de cero no produce un cambio.
    static func shiftedOffset(_ current: Int, by delta: Int) -> Int? {
        guard delta != 0 else { return nil }
        let next: Int = current + delta
        guard offsetRange.contains(next) else { return nil }
        return next
    }
}

// MARK: - Galería

/// Fotografía preparada para la galería, junto con su registro y su día.
///
/// La galería no mantiene una segunda colección persistente: esta lista se
/// reconstruye a partir de los registros y de los metadatos reales cada vez que
/// se recarga la pantalla.
///
/// `entry` es la relación real de la fotografía y la única fuente para abrir el
/// detalle diario. No se busca el registro comparando fechas ni nombres.
struct PhysicalProgressGalleryItem: Identifiable {
    let id: UUID
    let photo: PhysicalProgressPhoto
    let entry: PhysicalProgressEntry
    let day: PhysicalProgressDay
    let category: PhysicalProgressPhotoCategory?

    var fileName: String { photo.fileName }
    var addedAt: Date { photo.addedAt }
}

enum PhysicalProgressGalleryBuilder {
    /// Todas las fotografías, las más recientes primero. En caso de empate se
    /// ordena por identidad para que la cuadrícula sea determinista.
    static func items(from entries: [PhysicalProgressEntry]) -> [PhysicalProgressGalleryItem] {
        var result: [PhysicalProgressGalleryItem] = []

        for entry in entries {
            guard let day: PhysicalProgressDay = entry.day else { continue }
            for photo in entry.photos {
                result.append(
                    PhysicalProgressGalleryItem(
                        id: photo.id,
                        photo: photo,
                        entry: entry,
                        day: day,
                        category: photo.category
                    )
                )
            }
        }

        return result.sorted { (lhs: PhysicalProgressGalleryItem, rhs: PhysicalProgressGalleryItem) -> Bool in
            if lhs.addedAt != rhs.addedAt {
                return lhs.addedAt > rhs.addedAt
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }
}

// MARK: - Disposición masonry

/// Métricas de una celda masonry.
///
/// La altura se deriva del ancho de la columna y de la proporción real de la
/// imagen (`ancho / alto`). No se recorta el archivo ni se deforma: si una
/// imagen es extrema, la proporción de la celda se limita y la imagen se ajusta
/// dentro con `scaledToFit`, dejando un margen del color de fondo. El archivo
/// original nunca se modifica.
enum PhysicalProgressMasonryMetrics {
    /// Dos columnas en iPhone, como pide la fase 02.3.
    static let columnCount: Int = 2

    /// Separación uniforme entre celdas y entre columnas.
    static let spacing: CGFloat = 6.0

    /// Proporción de reserva mientras no se conoce la imagen. Es la de una
    /// fotografía vertical habitual (3:4).
    static let defaultAspectRatio: CGFloat = 0.75

    /// Límites para no generar celdas desproporcionadas. No recortan la imagen:
    /// solo limitan el contenedor en el que se ajusta.
    static let minimumAspectRatio: CGFloat = 0.55
    static let maximumAspectRatio: CGFloat = 1.60

    /// Normaliza una proporción conocida y la limita al rango visual.
    static func clampedAspectRatio(_ ratio: CGFloat) -> CGFloat {
        guard ratio.isFinite, ratio > 0.0 else {
            return defaultAspectRatio
        }
        return min(max(ratio, minimumAspectRatio), maximumAspectRatio)
    }

    /// Proporción `ancho / alto` a partir de las dimensiones de una imagen.
    /// Un tamaño inválido o no finito no produce una celda de altura cero.
    static func normalizedAspectRatio(width: CGFloat, height: CGFloat) -> CGFloat {
        guard width.isFinite, height.isFinite, width > 0.0, height > 0.0 else {
            return defaultAspectRatio
        }
        return clampedAspectRatio(width / height)
    }

    /// Altura de la celda para un ancho de columna y una proporción dados.
    /// Un ancho inválido devuelve cero; una proporción inválida usa la de
    /// reserva.
    static func cellHeight(width: CGFloat, aspectRatio: CGFloat) -> CGFloat {
        guard width.isFinite, width > 0.0 else {
            return 0.0
        }
        return width / clampedAspectRatio(aspectRatio)
    }
}

/// Reparte las fotografías visibles en dos columnas independientes.
///
/// El reparto es alterno y estable: una celda nunca cambia de columna cuando
/// termina de cargar su miniatura. Cada columna conserva el orden cronológico
/// recibido (más recientes primero) y las alturas reales las fija cada imagen.
/// La carga por páginas de la vista limita cuántas celdas se construyen a la vez.
enum PhysicalProgressMasonryPlanner {
    /// Columnas visibles. Las fotografías con una asignación previa conservan
    /// su columna; las nuevas van a la columna con menos celdas. Sin
    /// asignaciones, el reparto empieza alternando.
    static func columns(
        for items: [PhysicalProgressGalleryItem],
        assignments: [UUID: Int] = [:]
    ) -> [[PhysicalProgressGalleryItem]] {
        var result: [[PhysicalProgressGalleryItem]] = Array(
            repeating: [],
            count: PhysicalProgressMasonryMetrics.columnCount
        )
        var counts: [Int] = Array(repeating: 0, count: PhysicalProgressMasonryMetrics.columnCount)

        for item in items {
            let column: Int
            if let assigned = assignments[item.id],
               assigned >= 0,
               assigned < PhysicalProgressMasonryMetrics.columnCount {
                column = assigned
            } else {
                column = shortestColumn(counts)
            }
            result[column].append(item)
            counts[column] += 1
        }
        return result
    }

    /// Calcula la asignación completa conservando las columnas ya conocidas.
    /// Eliminar una fotografía no mueve a las demás; añadir una nueva la coloca
    /// en la columna más corta. Es la operación que usa la vista tras una
    /// recarga, una sustitución o una baja.
    static func assignments(
        for items: [PhysicalProgressGalleryItem],
        keeping existing: [UUID: Int]
    ) -> [UUID: Int] {
        var updated: [UUID: Int] = [:]
        var counts: [Int] = Array(repeating: 0, count: PhysicalProgressMasonryMetrics.columnCount)

        for item in items {
            guard let column = existing[item.id],
                  column >= 0,
                  column < PhysicalProgressMasonryMetrics.columnCount else {
                continue
            }
            updated[item.id] = column
            counts[column] += 1
        }

        for item in items where updated[item.id] == nil {
            let column: Int = shortestColumn(counts)
            updated[item.id] = column
            counts[column] += 1
        }
        return updated
    }

    /// Primera columna con el menor número de celdas. El desempate es estable
    /// (siempre la de índice menor), así el reparto es determinista.
    private static func shortestColumn(_ counts: [Int]) -> Int {
        var selected: Int = 0
        for index in counts.indices where counts[index] < counts[selected] {
            selected = index
        }
        return selected
    }
}

/// Reglas de navegación de la galería al registro diario.
///
/// La fotografía ya contiene su registro mediante la relación SwiftData. Solo
/// se comprueba que ese registro siga vivo antes de abrirlo; nunca se busca
/// otro registro por fecha ni se crea uno nuevo.
enum PhysicalProgressGalleryNavigation {
    static func isEntryAvailable(for item: PhysicalProgressGalleryItem) -> Bool {
        return !item.entry.isDeleted
    }
}

/// Política compartida por el detalle, el editor y el visor de la galería.
///
/// Eliminar una fotografía **nunca se bloquea**, ni siquiera si es la última.
/// Si esa baja deja el registro sin fotografías, sin nota y sin medidas, el
/// servicio elimina también el registro diario vacío en el mismo guardado
/// (`PhysicalProgressService.removePhoto…`). Las tres pantallas consultan esta
/// regla solo para avisar en la confirmación de lo que se va a borrar; nunca
/// para impedir la operación.
///
/// La regla usa el contenido persistido, así que una nota o medida todavía sin
/// guardar no conserva un registro que en realidad quedaría vacío.
enum PhysicalProgressPhotoRemovalPolicy {
    static func removingAPhotoDeletesEntry(_ entry: PhysicalProgressEntry) -> Bool {
        return entry.content.removingOnePhoto().isEmpty
    }
}

// MARK: - Campos de medidas

/// Los diez campos opcionales de medidas corporales.
///
/// El orden es el que se muestra en el formulario. Cada campo conoce su unidad y
/// la propiedad real de `PhysicalProgressMeasurements` que escribe; no existe un
/// modelo alternativo de medidas.
enum PhysicalProgressMeasurementField: String, CaseIterable, Identifiable, Hashable {
    case weight
    case chest
    case waist
    case hips
    case leftArm
    case rightArm
    case leftThigh
    case rightThigh
    case leftCalf
    case rightCalf

    var id: String { rawValue }

    var title: String {
        switch self {
        case .weight:
            return "PESO"
        case .chest:
            return "PECHO"
        case .waist:
            return "CINTURA"
        case .hips:
            return "CADERA"
        case .leftArm:
            return "BRAZO IZQ."
        case .rightArm:
            return "BRAZO DCH."
        case .leftThigh:
            return "MUSLO IZQ."
        case .rightThigh:
            return "MUSLO DCH."
        case .leftCalf:
            return "GEMELO IZQ."
        case .rightCalf:
            return "GEMELO DCH."
        }
    }

    var unit: String {
        switch self {
        case .weight:
            return "KG"
        default:
            return "CM"
        }
    }

    var keyPath: WritableKeyPath<PhysicalProgressMeasurements, Double?> {
        switch self {
        case .weight:
            return \PhysicalProgressMeasurements.weightKg
        case .chest:
            return \PhysicalProgressMeasurements.chestCm
        case .waist:
            return \PhysicalProgressMeasurements.waistCm
        case .hips:
            return \PhysicalProgressMeasurements.hipsCm
        case .leftArm:
            return \PhysicalProgressMeasurements.leftArmCm
        case .rightArm:
            return \PhysicalProgressMeasurements.rightArmCm
        case .leftThigh:
            return \PhysicalProgressMeasurements.leftThighCm
        case .rightThigh:
            return \PhysicalProgressMeasurements.rightThighCm
        case .leftCalf:
            return \PhysicalProgressMeasurements.leftCalfCm
        case .rightCalf:
            return \PhysicalProgressMeasurements.rightCalfCm
        }
    }
}

// MARK: - Borrador de medidas

enum PhysicalProgressMeasurementsDraftError: Error, Equatable, LocalizedError {
    case invalidValue(field: PhysicalProgressMeasurementField)

    var errorDescription: String? {
        switch self {
        case .invalidValue(let field):
            return "El campo \(field.title) debe ser un número finito igual o mayor que cero. Déjalo vacío si no lo has medido."
        }
    }
}

/// Estado editable de los diez campos de medidas.
///
/// Los campos se guardan como texto para respetar la edición del usuario; al
/// convertir a `PhysicalProgressMeasurements`, una cadena vacía se traduce a
/// `nil` (nunca a cero) y una entrada inválida se rechaza con el campo afectado.
struct PhysicalProgressMeasurementsDraft: Equatable {
    private var values: [PhysicalProgressMeasurementField: String]

    init(measurements: PhysicalProgressMeasurements = .empty) {
        var values: [PhysicalProgressMeasurementField: String] = [:]
        for field in PhysicalProgressMeasurementField.allCases {
            values[field] = Self.formatted(measurements[keyPath: field.keyPath])
        }
        self.values = values
    }

    func value(for field: PhysicalProgressMeasurementField) -> String {
        return values[field] ?? ""
    }

    mutating func setValue(_ value: String, for field: PhysicalProgressMeasurementField) {
        values[field] = value
    }

    var isEmpty: Bool {
        for field in PhysicalProgressMeasurementField.allCases {
            if !value(for: field).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return false
            }
        }
        return true
    }

    /// Convierte el borrador en el tipo real. Un campo vacío es `nil`; un
    /// número negativo, no finito o no numérico se rechaza sin aproximarse.
    func measurements() throws -> PhysicalProgressMeasurements {
        var result: PhysicalProgressMeasurements = .empty

        for field in PhysicalProgressMeasurementField.allCases {
            let raw: String = value(for: field)
            let parsed: ParsedValue = Self.parse(raw)
            guard parsed.isValid else {
                throw PhysicalProgressMeasurementsDraftError.invalidValue(field: field)
            }
            result[keyPath: field.keyPath] = parsed.value
        }

        return result
    }

    // MARK: Interno

    private struct ParsedValue {
        let isValid: Bool
        let value: Double?
    }

    private static func parse(_ raw: String) -> ParsedValue {
        let trimmed: String = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ParsedValue(isValid: true, value: nil)
        }

        // El teclado decimal español usa coma; también se acepta el punto para
        // no rechazar una entrada copiada o escrita con otro teclado.
        let normalized: String = trimmed.replacingOccurrences(of: ",", with: ".")
        guard let value = Double(normalized), value.isFinite, value >= 0 else {
            return ParsedValue(isValid: false, value: nil)
        }
        return ParsedValue(isValid: true, value: value)
    }

    private static func formatted(_ value: Double?) -> String {
        guard let value else { return "" }
        let formatter: NumberFormatter = NumberFormatter()
        formatter.locale = Locale(identifier: "es_ES")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.minimumFractionDigits = 0
        // El borrador de edición no debe redondear una medida ya guardada al
        // abrir el formulario. La presentación de solo lectura sí puede usar
        // dos decimales; aquí se conserva margen suficiente para no perder el
        // valor original si el usuario solo cambia la nota.
        formatter.maximumFractionDigits = 6
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }
}

// MARK: - Formato de presentación

enum PhysicalProgressDisplay {
    static func dayTitle(_ day: PhysicalProgressDay) -> String {
        guard let date: Date = day.date(in: PhysicalProgressDay.calendar) else {
            return day.keyText
        }
        let formatter: DateFormatter = DateFormatter()
        formatter.calendar = PhysicalProgressDay.calendar
        formatter.locale = Locale(identifier: "es_ES")
        formatter.dateFormat = "EEEE d 'de' MMMM 'de' yyyy"
        return formatter.string(from: date).uppercased()
    }

    static func shortDate(_ day: PhysicalProgressDay) -> String {
        return String(format: "%02d.%02d.%04d", day.day, day.month, day.year)
    }

    static func measurement(_ value: Double) -> String {
        let formatter: NumberFormatter = NumberFormatter()
        formatter.locale = Locale(identifier: "es_ES")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 2
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }
}
