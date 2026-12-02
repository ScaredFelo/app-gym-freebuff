import Foundation
import SwiftData
import Combine

// MARK: - Estado de la sección Evolución Física

/// Carga y resume los datos reales de Evolución Física para la interfaz.
///
/// La pantalla hace **una sola lectura** de los registros y construye con ella
/// el calendario y la galería. Cambiar de mes solo vuelve a filtrar en memoria:
/// no se hace una consulta por celda ni una consulta por cada navegación
/// mensual. Un fallo de lectura se publica como `.failed`; nunca se presenta
/// como «no hay registros».
@MainActor
final class PhysicalProgressViewModel: ObservableObject {

    enum LoadState: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    /// Lectura inyectable para probar el estado de error sin manipular SwiftData.
    typealias EntriesLoader = (ModelContext) throws -> [PhysicalProgressEntry]

    @Published private(set) var loadState: LoadState = .idle
    @Published private(set) var month: PhysicalProgressMonth
    @Published private(set) var indicators: [Int: PhysicalProgressDayIndicator] = [:]
    @Published private(set) var galleryItems: [PhysicalProgressGalleryItem] = []
    @Published private(set) var entries: [PhysicalProgressEntry] = []
    @Published private(set) var storage: PhysicalProgressPhotoStorageService?
    @Published private(set) var storageErrorMessage: String?

    /// Día actual según la misma convención que el servicio. Es un valor
    /// publicado porque la app puede seguir abierta cuando cambia la fecha.
    /// Si no se puede resolver, la interfaz no permite seleccionar ningún día
    /// (fail-closed).
    @Published private(set) var today: PhysicalProgressDay?

    private let entriesLoader: EntriesLoader
    private var context: ModelContext?
    private var entriesByDay: [Int: [PhysicalProgressEntry]] = [:]
    private var didConfigure: Bool = false

    init(
        now: Date = Date(),
        entriesLoader: @escaping EntriesLoader = { (context: ModelContext) throws -> [PhysicalProgressEntry] in
            return try PhysicalProgressService.entries(in: context)
        }
    ) {
        let today: PhysicalProgressDay? = PhysicalProgressDay(date: now)
        self.today = today
        self.month = today.map { (day: PhysicalProgressDay) -> PhysicalProgressMonth in
            return PhysicalProgressMonth(containing: day)
        } ?? PhysicalProgressMonth(year: 2000, month: 1)
        self.entriesLoader = entriesLoader
    }

    // MARK: Configuración y lectura

    /// Conecta el contexto de SwiftData y, si no se inyecta uno, prepara el
    /// almacenamiento privado de fotografías de producción.
    func configure(
        context: ModelContext,
        storage providedStorage: PhysicalProgressPhotoStorageService? = nil
    ) {
        if didConfigure && self.context === context {
            return
        }

        self.context = context

        if let providedStorage {
            storage = providedStorage
            storageErrorMessage = nil
        } else if storage == nil {
            do {
                storage = try PhysicalProgressPhotoStorageService()
            } catch {
                storageErrorMessage = Self.message(for: error)
            }
        }

        didConfigure = true
        reload()
    }

    /// Actualiza el día actual sin consultar SwiftData y sin forzar un cambio
    /// de mes. Se llama al volver a primer plano, al aparecer la sección y
    /// cuando el sistema notifica un cambio de día o de zona horaria.
    ///
    /// Devuelve `true` si el día cambió. El mes visible se conserva: si el
    /// usuario estaba consultando el mes anterior, no se le desplaza a otro
    /// mes; si estaba en el mes actual, sigue en él y las restricciones se
    /// recalculan con la nueva fecha.
    @discardableResult
    func refreshToday(now: Date = Date()) -> Bool {
        let refreshed: PhysicalProgressDay? = PhysicalProgressDay(date: now)
        guard refreshed != today else { return false }

        today = refreshed
        // Los indicadores no dependen de la fecha, pero se recalculan desde los
        // datos ya cargados para que una vista que dependa del estado actual
        // no conserve una lectura anterior.
        applyIndicators()
        return true
    }

    /// Relee todos los registros. Se llama después de cualquier alta, baja o
    /// modificación para que calendario y galería reflejen el cambio sin
    /// reiniciar la app.
    func reload() {
        guard let context else { return }

        loadState = .loading
        do {
            let loaded: [PhysicalProgressEntry] = try entriesLoader(context)
            entries = loaded
            rebuildIndex(loaded)
            applyIndicators()
            galleryItems = PhysicalProgressGalleryBuilder.items(from: loaded)
            loadState = .loaded
        } catch {
            // El error se presenta como error. Vaciar las colecciones evita
            // enseñar datos viejos como si fueran la lectura actual, pero el
            // estado `failed` impide que la vista los interprete como vacío.
            entries = []
            entriesByDay = [:]
            indicators = [:]
            galleryItems = []
            loadState = .failed(Self.message(for: error))
        }
    }

    // MARK: Navegación mensual

    /// Cambia de mes sin volver a consultar SwiftData: los registros ya están
    /// cargados y solo se recalculan los 42 indicadores visibles.
    func shiftMonth(by months: Int) {
        guard let next: PhysicalProgressMonth = month.adding(months: months),
              next != month else {
            return
        }
        month = next
        applyIndicators()
    }

    func showCurrentMonth() {
        guard let today else { return }
        let current: PhysicalProgressMonth = PhysicalProgressMonth(containing: today)
        guard current != month else { return }
        month = current
        applyIndicators()
    }

    // MARK: Consultas de presentación

    func indicator(for day: PhysicalProgressDay) -> PhysicalProgressDayIndicator {
        return indicators[day.key] ?? .empty
    }

    func isFuture(_ day: PhysicalProgressDay) -> Bool {
        guard let today else { return true }
        return day.key > today.key
    }

    func isToday(_ day: PhysicalProgressDay) -> Bool {
        return today?.key == day.key
    }

    /// Registro único del día. Devuelve `nil` si no existe **o** si hay un
    /// conflicto de varias filas; en el segundo caso la vista debe consultar
    /// `conflictingEntryCount(for:)` y mostrar el error, no abrir una fila
    /// elegida arbitrariamente.
    func entry(for day: PhysicalProgressDay) -> PhysicalProgressEntry? {
        guard let matches = entriesByDay[day.key], matches.count == 1 else {
            return nil
        }
        return matches.first
    }

    func conflictingEntryCount(for day: PhysicalProgressDay) -> Int {
        let count: Int = entriesByDay[day.key]?.count ?? 0
        return count > 1 ? count : 0
    }

    func hasRecords() -> Bool {
        return !entries.isEmpty
    }

    func hasPhotos() -> Bool {
        return entries.contains { (entry: PhysicalProgressEntry) -> Bool in
            return !entry.photos.isEmpty
        }
    }

    // MARK: Errores

    static func message(for error: Error) -> String {
        if let localized = (error as? LocalizedError)?.errorDescription,
           !localized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return localized
        }
        return error.localizedDescription
    }

    // MARK: Interno

    private func rebuildIndex(_ entries: [PhysicalProgressEntry]) {
        var index: [Int: [PhysicalProgressEntry]] = [:]
        for entry in entries {
            index[entry.dayKey, default: []].append(entry)
        }
        entriesByDay = index
    }

    private func applyIndicators() {
        indicators = PhysicalProgressCalendarBuilder.indicators(for: month, entries: entries)
    }
}
