import Foundation

// MARK: - Coordinación de operaciones de Evolución Física

/// Error controlado cuando otra operación incompatible conserva el acceso.
///
/// No se espera de forma bloqueante en el hilo principal: las operaciones
/// síncronas fallan de inmediato y las asíncronas esperan de forma eficiente
/// hasta que el lease esté disponible o la tarea se cancele.
enum PhysicalProgressOperationError: Error, Equatable, LocalizedError, CustomStringConvertible {
    /// Otra operación fotográfica, una copia o una restauración está en curso.
    case operationInProgress

    var errorDescription: String? {
        return description
    }

    var description: String {
        switch self {
        case .operationInProgress:
            return "Otra operación de Evolución Física o una copia de seguridad está en curso. Espera a que termine y vuelve a intentarlo."
        }
    }
}

/// Coordinador global, dentro del proceso, de las operaciones que pueden
/// modificar o leer de forma conjunta el estado físico.
///
/// ## Qué protege
///
/// El acceso cubre **la operación completa**, no solo el guardado de SwiftData:
///
/// - alta, sustitución y borrado de fotografías;
/// - borrado de un registro diario y cambios de nota o medidas;
/// - creación de registros con o sin fotografías;
/// - copia automática previa a una restauración;
/// - exportación de una copia con Evolución Física;
/// - restauración completa, incluida la preparación y la limpieza de archivos.
///
/// ## Estrategia
///
/// Hay un único propietario en todo el proceso, representado por un `Lease`
/// opaco. No es un `isBusy` por pantalla ni por ViewModel: dos instancias
/// distintas comparten `shared` y no pueden adquirir dos leases a la vez.
///
/// - Las operaciones **síncronas** usan `tryAcquire` y fallan de inmediato con
///   `PhysicalProgressOperationError.operationInProgress` si ya hay acceso o
///   solicitudes esperando. No bloquean el hilo principal.
/// - Las operaciones **asíncronas** usan `acquire`. Si el acceso está libre y
///   no hay nadie esperando, lo obtienen directamente. Si está ocupado, se
///   encolan en una cola FIFO y suspenden la tarea con una `CheckedContinuation`
///   hasta que el propietario libere el lease o la tarea se cancele. No hay
///   sondeo ni `Task.yield` en la espera.
/// - `defer` libera siempre el lease, tanto si la operación termina como si
///   lanza un error o se cancela.
///
/// ## Orden y cancelación
///
/// La cola es FIFO. La cancelación de una solicitud pendiente la retira de la
/// cola y reanuda su continuación con `CancellationError` una sola vez. La
/// concesión y la cancelación compiten bajo el mismo lock: la primera decisión
/// gana. Si la concesión gana, la continuación recibe el lease y la comprobación
/// posterior de `acquire` lo libera si la tarea ya está cancelada. Si la
/// cancelación gana, la solicitud no puede recibir el lease después.
///
/// Ninguna continuación se reanuda con el lock tomado. La cola y las
/// continuaciones se modifican únicamente dentro del lock; la reanudación se
/// hace fuera para que el código que despierta pueda volver a entrar en el
/// coordinador sin interbloqueo.
///
/// ## Restricciones para futuras operaciones
///
/// 1. No se debe anidar una adquisición dentro de otra: el coordinador no es
///    reentrante. Las funciones internas que ya trabajan bajo un lease usan
///    las variantes `...Uncoordinated` de almacenamiento o los métodos privados
///    de backup.
/// 2. No se transfieren `ModelContext` ni entidades SwiftData entre actores.
///    El lease protege una sección crítica; la ejecución sigue en el actor que
///    corresponda.
/// 3. Toda ruta nueva que escriba, elimine o sustituya archivos de fotos debe
///    pasar por este coordinador, directa o indirectamente a través de
///    `PhysicalProgressService` o `PhysicalProgressPhotoStorageService`.
/// 4. Las pruebas de concurrencia deben esperar señales internas de encolado o
///    concesión, no `sleep` ni `Task.yield`.
final class PhysicalProgressOperationCoordinator: @unchecked Sendable {

    /// Identificador opaco del propietario. Se compara por valor; no se
    /// reutiliza después de liberar.
    struct Lease: Hashable, Sendable {
        fileprivate let identifier: UUID
    }

    private enum WaiterState {
        /// La tarea todavía no ha instalado su continuación.
        case waiting
        /// La tarea está en la cola con una continuación suspendida.
        case pending
        /// La tarea ha recibido el lease; su continuación ya no se puede cancelar.
        case granted
        /// La tarea se canceló antes de recibir el lease.
        case cancelled
    }

    /// Solicitud de espera. Todo su estado mutable se consulta y modifica bajo
    /// `lock`; la clase es una referencia para poder cancelarla desde el
    /// `withTaskCancellationHandler` mientras la operación está suspendida.
    private final class Waiter: @unchecked Sendable {
        let identifier: UUID = UUID()
        var state: WaiterState = .waiting
        var continuation: CheckedContinuation<Lease, Error>?
    }

    /// Concesión ya decidida. La continuación se reanuda fuera del lock.
    private struct Grant {
        let continuation: CheckedContinuation<Lease, Error>
        let lease: Lease
    }

    /// Instancia única del proceso.
    static let shared: PhysicalProgressOperationCoordinator = PhysicalProgressOperationCoordinator()

    private let lock: NSLock = NSLock()
    private var owner: UUID?
    private var pending: [Waiter] = []

    // MARK: Instrumentación interna para pruebas deterministas

    private let testingObserverLock: NSLock = NSLock()
    private var enqueuedObserver: (@Sendable () -> Void)?
    private var grantedObserver: (@Sendable () -> Void)?

    /// Se invoca fuera del lock cuando una solicitud acaba de entrar en la
    /// cola. Es instrumentación interna de pruebas, no una API de producción.
    var testingWaiterEnqueuedObserver: (@Sendable () -> Void)? {
        get {
            testingObserverLock.lock()
            defer { testingObserverLock.unlock() }
            return enqueuedObserver
        }
        set {
            testingObserverLock.lock()
            enqueuedObserver = newValue
            testingObserverLock.unlock()
        }
    }

    /// Se invoca fuera del lock después de conceder el lease y antes de
    /// reanudar la continuación. Permite probar de forma determinista la
    /// carrera entre concesión y cancelación. Es instrumentación interna.
    var testingWaiterGrantedObserver: (@Sendable () -> Void)? {
        get {
            testingObserverLock.lock()
            defer { testingObserverLock.unlock() }
            return grantedObserver
        }
        set {
            testingObserverLock.lock()
            grantedObserver = newValue
            testingObserverLock.unlock()
        }
    }

    /// Número de solicitudes realmente encoladas. Solo para pruebas internas.
    var testingPendingWaiterCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return pending.count
    }

    private init() {}

    // MARK: Adquisición y liberación

    /// Intenta adquirir el acceso sin esperar. Devuelve `nil` si ya hay otra
    /// operación en curso o si hay solicitudes asíncronas esperando (para no
    /// saltarse la cola FIFO). Es la entrada de las rutas síncronas.
    func tryAcquire() -> Lease? {
        lock.lock()
        defer { lock.unlock() }
        guard owner == nil, pending.isEmpty else { return nil }
        let identifier: UUID = UUID()
        owner = identifier
        return Lease(identifier: identifier)
    }

    /// Libera el acceso solo si el lease es el propietario actual. Una segunda
    /// liberación o un lease ajeno no alteran el estado. Si hay una solicitud
    /// pendiente, le entrega el acceso como máximo a una.
    func release(_ lease: Lease) {
        var grant: Grant?
        lock.lock()
        guard owner == lease.identifier else {
            lock.unlock()
            return
        }
        owner = nil
        grant = takeNextGrantLocked()
        lock.unlock()
        resume(grant)
    }

    /// Adquiere el acceso. Si está libre, lo devuelve sin suspender la tarea.
    /// Si está ocupado, espera en la cola FIFO hasta que se libere o la tarea
    /// se cancele.
    func acquire() async throws -> Lease {
        try Task.checkCancellation()

        if let lease = tryAcquire() {
            if Task.isCancelled {
                release(lease)
                throw CancellationError()
            }
            return lease
        }

        let waiter: Waiter = Waiter()
        let lease: Lease = try await withTaskCancellationHandler(
            operation: {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Lease, Error>) in
                    enqueue(waiter, continuation)
                }
            },
            onCancel: {
                self.cancel(waiter)
            }
        )

        // La cancelación puede ganar la carrera justo después de la concesión.
        // En ese caso la continuación ya se ha reanudado con el lease y hay que
        // devolverlo antes de propagar la cancelación.
        if Task.isCancelled {
            release(lease)
            throw CancellationError()
        }
        return lease
    }

    // MARK: Ejecución protegida

    /// Ejecuta un bloque síncrono bajo el acceso exclusivo. Si el bloque lanza,
    /// el `defer` libera el lease.
    @discardableResult
    func withExclusiveAccess<T>(_ body: () throws -> T) throws -> T {
        guard let lease = tryAcquire() else {
            throw PhysicalProgressOperationError.operationInProgress
        }
        defer { release(lease) }
        return try body()
    }

    /// Ejecuta un bloque asíncrono bajo el acceso exclusivo. El lease cubre
    /// también los `await` del bloque, de modo que una copia no puede leer
    /// metadatos mientras una operación fotográfica está entre la escritura del
    /// archivo y la persistencia de su fila.
    @discardableResult
    func withExclusiveAccess<T>(_ body: () async throws -> T) async throws -> T {
        let lease: Lease = try await acquire()
        defer { release(lease) }
        return try await body()
    }

    // MARK: Máquina de estados de la cola

    /// Instala la continuación y encola la solicitud. Debe llamarse desde el
    /// cuerpo de `withCheckedThrowingContinuation`.
    private func enqueue(_ waiter: Waiter, _ continuation: CheckedContinuation<Lease, Error>) {
        var grant: Grant?
        lock.lock()

        if waiter.state == .cancelled {
            // La cancelación puede haber llegado antes de que se instalase la
            // continuación. En ese caso no se encola y se reanuda una sola vez.
            lock.unlock()
            continuation.resume(throwing: CancellationError())
            return
        }

        waiter.continuation = continuation
        waiter.state = .pending
        pending.append(waiter)

        // Si el propietario ya liberó mientras esta tarea se estaba encolando,
        // hay que arrancar la entrega desde aquí. Lo habitual es que el
        // propietario esté ocupado y que sea su `release` quien haga la entrega.
        if owner == nil {
            grant = takeNextGrantLocked()
        }
        lock.unlock()

        notifyEnqueued()
        resume(grant)
    }

    /// Cancela una solicitud. Si estaba pendiente se retira de la cola y se
    /// reanuda con `CancellationError` fuera del lock. Si ya había sido
    /// concedida, no se toca: la comprobación posterior de `acquire` o el
    /// `defer` de `withExclusiveAccess` se encargan de liberar el lease.
    private func cancel(_ waiter: Waiter) {
        var cancelledContinuation: CheckedContinuation<Lease, Error>?
        var grant: Grant?

        lock.lock()
        switch waiter.state {
        case .waiting:
            waiter.state = .cancelled
        case .pending:
            waiter.state = .cancelled
            pending.removeAll { (candidate: Waiter) -> Bool in
                return candidate === waiter
            }
            cancelledContinuation = waiter.continuation
            waiter.continuation = nil
            // Si no había propietario, la cola estaba esperando una entrega.
            // Al retirar la primera solicitud hay que conceder el acceso a la
            // siguiente sin esperar a un `release` que nunca llegará.
            if owner == nil {
                grant = takeNextGrantLocked()
            }
        case .granted, .cancelled:
            break
        }
        lock.unlock()

        cancelledContinuation?.resume(throwing: CancellationError())
        resume(grant)
    }

    /// Extrae la primera solicitud válida de la cola y la marca como
    /// propietaria. Debe llamarse con el lock tomado.
    private func takeNextGrantLocked() -> Grant? {
        while !pending.isEmpty {
            let waiter: Waiter = pending.removeFirst()
            guard waiter.state == .pending,
                  let continuation = waiter.continuation else {
                // Invariante defensiva: una solicitud encolada debe tener su
                // continuación. Si no la tiene, se retira para no bloquear la
                // cola indefinidamente.
                waiter.state = .cancelled
                waiter.continuation = nil
                continue
            }

            waiter.state = .granted
            waiter.continuation = nil
            owner = waiter.identifier
            return Grant(
                continuation: continuation,
                lease: Lease(identifier: waiter.identifier)
            )
        }
        return nil
    }

    /// Reanuda una concesión fuera del lock. La instrumentación de pruebas se
    /// ejecuta antes de la reanudación para permitir cancelar justo en la
    /// carrera de entrega.
    private func resume(_ grant: Grant?) {
        guard let grant else { return }
        let observer: (@Sendable () -> Void)? = testingWaiterGrantedObserver
        observer?()
        grant.continuation.resume(returning: grant.lease)
    }

    private func notifyEnqueued() {
        let observer: (@Sendable () -> Void)? = testingWaiterEnqueuedObserver
        observer?()
    }
}
