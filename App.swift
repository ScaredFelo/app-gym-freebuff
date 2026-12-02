import SwiftUI
import SwiftData

// MARK: - Esquema versionado

/// Versión 1 del esquema de datos.
///
/// Es el ancla para futuras migraciones: cualquier cambio de modelo debe
/// añadir la siguiente `AppSchemaVN` y su `MigrationStage` aquí, en lugar de
/// dejar que SwiftData intente una migración implícita y bloquee el arranque.
enum AppSchemaV1: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }

    static var models: [any PersistentModel.Type] {
        [
            Exercise.self,
            Routine.self,
            RoutineExercise.self,
            WorkoutSession.self,
            WorkoutSetLog.self
        ]
    }
}

/// Versión 2: añade `Routine.isArchived` para archivar las rutinas que dejan de
/// estar activas sin borrarlas ni tocar el historial de sesiones.
enum AppSchemaV2: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(2, 0, 0) }

    static var models: [any PersistentModel.Type] {
        [
            Exercise.self,
            Routine.self,
            RoutineExercise.self,
            WorkoutSession.self,
            WorkoutSetLog.self
        ]
    }
}

/// Versión 3: conserva el texto muscular original del catálogo en cada
/// ejercicio generado, para no perder tokens sin equivalencia exacta.
enum AppSchemaV3: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(3, 0, 0) }

    static var models: [any PersistentModel.Type] {
        [
            Exercise.self,
            Routine.self,
            RoutineExercise.self,
            WorkoutSession.self,
            WorkoutSetLog.self
        ]
    }
}

/// Versión 4: añade la procedencia de la rutina (`automatic` / `manual`) para
/// archivar solo las rutinas automáticas al aplicar un plan nuevo. El campo es
/// opcional, así que las filas antiguas quedan con `nil` y se interpretan como
/// manuales.
enum AppSchemaV4: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(4, 0, 0) }

    static var models: [any PersistentModel.Type] {
        [
            Exercise.self,
            Routine.self,
            RoutineExercise.self,
            WorkoutSession.self,
            WorkoutSetLog.self
        ]
    }
}

/// Versión 5: añade la semana del constructor asistido. Se guarda como un
/// registro con los siete días serializados para no crear relaciones que
/// puedan afectar a las rutinas personales.
enum AppSchemaV5: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(5, 0, 0) }

    static var models: [any PersistentModel.Type] {
        [
            Exercise.self,
            Routine.self,
            RoutineExercise.self,
            WorkoutSession.self,
            WorkoutSetLog.self,
            AssistedWeekPlan.self
        ]
    }
}

/// Versión 6: añade las carpetas de rutinas.
///
/// La pertenencia se guarda dentro de la carpeta (`routineIDsData`, una lista
/// de UUID serializada), no como relación ni como columna nueva en `Routine`.
/// Así este paso solo **añade una entidad**: la tabla de rutinas de una
/// instalación existente no cambia y ninguna regla `deleteRule` puede arrastrar
/// rutinas o historial.
///
/// Al no existir pertenencia previa, todas las rutinas existentes aparecen
/// inicialmente en la lista principal, sin carpeta, conservando su UUID.
enum AppSchemaV6: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(6, 0, 0) }

    static var models: [any PersistentModel.Type] {
        [
            Exercise.self,
            Routine.self,
            RoutineExercise.self,
            WorkoutSession.self,
            WorkoutSetLog.self,
            AssistedWeekPlan.self,
            RoutineFolder.self
        ]
    }
}

/// Versión 7: añade la procedencia de cada lista muscular.
///
/// Se guarda en una **entidad nueva** (`ExerciseMuscleProvenance`) y no como
/// dos columnas de `Exercise`: las versiones de esquema de este proyecto
/// comparten las clases vivas, así que añadir campos a `Exercise` cambiaría a
/// la vez el checksum de `AppSchemaV1`, `V5` y `V6` y el contenedor no podría
/// distinguir la versión nueva (mismo problema que documenta el plan más
/// abajo). Como `AssistedWeekPlan` (V5) y `RoutineFolder` (V6), este paso solo
/// añade una tabla: la de ejercicios de una instalación existente no cambia y
/// ninguna regla `deleteRule` puede arrastrar rutinas ni historial.
///
/// La fila se identifica por `Exercise.id`, que ya es estable y sobrevive a
/// las migraciones del catálogo y a las copias de seguridad.
enum AppSchemaV7: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(7, 0, 0) }

    static var models: [any PersistentModel.Type] {
        AppSchemaV6.models + [ExerciseMuscleProvenance.self]
    }
}

/// Versión 8: añade la relación persistente entre una sesión y la rutina con la
/// que se inició.
///
/// Se guarda en una **entidad nueva** (`WorkoutSessionRoutineLink`, con
/// `sessionID` y `routineID` como UUID) y no como una propiedad de
/// `WorkoutSession`: las versiones de esquema de este proyecto comparten las
/// clases vivas, así que una propiedad nueva en `WorkoutSession` cambiaría el
/// checksum de `AppSchemaV1`…`V7` a la vez y el contenedor no podría distinguir
/// la versión nueva de las anteriores. Como `AssistedWeekPlan` (V5),
/// `RoutineFolder` (V6) y `ExerciseMuscleProvenance` (V7), este paso solo añade
/// una tabla: la de sesiones de una instalación existente no cambia y ninguna
/// regla `deleteRule` puede arrastrar historial.
///
/// Las sesiones anteriores a esta versión no reciben ninguna fila: su
/// atribución sigue siendo la estructural (`WorkoutSetLog.routineExerciseID →
/// RoutineExercise.id`), nunca el nombre.
enum AppSchemaV8: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(8, 0, 0) }

    static var models: [any PersistentModel.Type] {
        AppSchemaV7.models + [WorkoutSessionRoutineLink.self]
    }
}

/// Versión 9: añade las entidades de Evolución Física.
///
/// Se guardan en **dos entidades nuevas** y no como propiedades de modelos
/// existentes: las versiones de esquema de este proyecto comparten las clases
/// vivas, así que añadir un campo a `Exercise`, `Routine` o `WorkoutSession`
/// cambiaría a la vez el checksum de `AppSchemaV1`…`V8` y el contenedor no
/// podría distinguir la versión nueva de las anteriores.
///
/// - `PhysicalProgressEntry`: un registro como máximo por día natural. Las
///   medidas corporales y la nota viven en esta fila (todas las medidas son
///   opcionales); el día se identifica con una clave `AAAAMMDD` estable frente
///   a cambios de zona horaria.
/// - `PhysicalProgressPhoto`: metadatos de cada fotografía con el **nombre** del
///   archivo almacenado en el directorio privado de la app. La imagen nunca se
///   guarda como blob en SwiftData.
///
/// Como `AssistedWeekPlan` (V5), `RoutineFolder` (V6),
/// `ExerciseMuscleProvenance` (V7) y `WorkoutSessionRoutineLink` (V8), este
/// paso solo añade tablas: las de rutinas, sesiones, historial, carpetas y
/// procedencia de una instalación existente no cambian y ninguna regla
/// `deleteRule` puede arrastrar datos ajenos a Evolución Física.
///
/// La migración `V8 -> V9` es ligera (dos tablas vacías). No hay datos que
/// conservar de Evolución Física porque la funcionalidad es nueva; el historial
/// de entrenamientos de una instalación existente se conserva intacto.
enum AppSchemaV9: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(9, 0, 0) }

    static var models: [any PersistentModel.Type] {
        AppSchemaV8.models + [PhysicalProgressEntry.self, PhysicalProgressPhoto.self]
    }
}

/// Plan de migración de SwiftData.
///
/// Solo se registran las etapas que cambian de verdad la forma del esquema:
///
/// - `AppSchemaV1 -> AppSchemaV5`: añade la entidad `AssistedWeekPlan`.
/// - `AppSchemaV5 -> AppSchemaV6`: añade la entidad `RoutineFolder`.
/// - `AppSchemaV6 -> AppSchemaV7`: añade la entidad
///   `ExerciseMuscleProvenance` (procedencia de las listas musculares).
/// - `AppSchemaV7 -> AppSchemaV8`: añade la entidad
///   `WorkoutSessionRoutineLink` (rutina de cada sesión). Es ligera porque solo
///   crea una tabla vacía: no se altera ninguna tabla existente y las sesiones
///   antiguas quedan sin relación explícita.
/// - `AppSchemaV8 -> AppSchemaV9`: añade las entidades
///   `PhysicalProgressEntry` y `PhysicalProgressPhoto` (Evolución Física).
///   También es ligera: solo crea tablas vacías y deja intactas las tablas de
///   rutinas, sesiones e historial.
///
/// `AppSchemaV2`, `AppSchemaV3` y `AppSchemaV4` siguen definidas (las usan los
/// tests y documentan qué revisión introdujo cada campo), pero **no** llevan
/// etapa ni se listan en `schemas`: sus tres enums devuelven la misma lista de
/// modelos vivos que `AppSchemaV1`, así que SwiftData les asigna el mismo
/// checksum de versión. Tres etapas encadenadas entre esquemas idénticos hacen
/// abortar el contenedor con `NSInvalidArgumentException: Duplicate version
/// checksums across stages detected` (el fallo de arranque del run #72).
///
/// Un store con la forma de V1-V4 se resuelve como `AppSchemaV1` por checksum y
/// migra `V1 -> V5 -> V6`, que es exactamente lo que hacía `V4 -> V5 -> V6`: no
/// hay datos históricos que dependieran de migrar entre esas revisiones.
///
/// Al añadir una versión futura: si cambia la forma del esquema, añádela a
/// `schemas` con su etapa; si no la cambia, no añadas etapa, porque un checksum
/// repetido impide abrir el contenedor.
enum AppMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] {
        [
            AppSchemaV1.self,
            AppSchemaV5.self,
            AppSchemaV6.self,
            AppSchemaV7.self,
            AppSchemaV8.self,
            AppSchemaV9.self
        ]
    }
    static var stages: [MigrationStage] {
        [
            .lightweight(fromVersion: AppSchemaV1.self, toVersion: AppSchemaV5.self),
            .lightweight(fromVersion: AppSchemaV5.self, toVersion: AppSchemaV6.self),
            .lightweight(fromVersion: AppSchemaV6.self, toVersion: AppSchemaV7.self),
            .lightweight(fromVersion: AppSchemaV7.self, toVersion: AppSchemaV8.self),
            .lightweight(fromVersion: AppSchemaV8.self, toVersion: AppSchemaV9.self)
        ]
    }
}

// MARK: - Entorno de pruebas

/// Indica si este proceso es el anfitrión de una ejecución de XCTest.
///
/// `AppGymTests` es un `bundle.unit-test` que depende de `AppGym`, así que Xcode
/// lanza la app y **inyecta** el bundle de pruebas en su proceso. La sesión
/// `Session-AppGymTests-2026-11-23_191947` (Xcode 16.4) lo confirma en el
/// entorno con el que se abre `com.jordiferres.appgym`:
///
/// ```
/// DYLD_INSERT_LIBRARIES = ".../AppGym.app/Frameworks/libXCTestBundleInject.dylib:..."
/// XCTestBundlePath = "PlugIns/AppGymTests.xctest"
/// XCTestConfigurationFilePath = ""
/// XCTestSessionIdentifier = "A11AADF5-3216-45F1-B305-15DD5045EB46"
/// ```
///
/// Señales, de más a menos fuerte:
///
/// 1. `NSClassFromString("XCTestCase") != nil`: la clase solo existe si
///    `XCTest.framework` está cargado, y Xcode lo carga en el host para poder
///    inyectar el bundle. La app de producción no enlaza ni carga XCTest, así
///    que esta señal no puede dar un falso positivo, ni siquiera en Release.
/// 2. Variables de entorno de la sesión. Se comprueba que **existan** (`!= nil`)
///    y nunca su contenido: en el run del 23/11/2026
///    `XCTestConfigurationFilePath` llegaba como cadena vacía, así que exigir un
///    valor no vacío habría descartado justo la variable que proponía la
///    auditoría. Se aceptan además `XCTestBundlePath` y
///    `XCTestSessionIdentifier` para no depender de una sola clave entre
///    versiones de Xcode.
///
/// No se usan `arguments` ni una marca en `UserDefaults`: los argumentos cambian
/// entre versiones de Xcode y una marca persistida sobreviviría a la sesión de
/// pruebas y desactivaría el mantenimiento en la siguiente apertura normal.
enum TestEnvironment {
    /// Consulta al runtime y al entorno del proceso. Es barata y su resultado
    /// no puede cambiar mientras la app está viva.
    static var isRunningUnderXCTest: Bool {
        return isXCTestLinked || hasXCTestSessionEnvironment
    }

    private static var isXCTestLinked: Bool {
        return NSClassFromString("XCTestCase") != nil
    }

    private static var hasXCTestSessionEnvironment: Bool {
        let environment: [String: String] = ProcessInfo.processInfo.environment
        return environment["XCTestConfigurationFilePath"] != nil
            || environment["XCTestBundlePath"] != nil
            || environment["XCTestSessionIdentifier"] != nil
    }

    /// `true` solo en el anfitrión de XCTest de un build **Debug**.
    ///
    /// El esquema compila las pruebas con `test: config: Debug` y `DEBUG` está
    /// definido en la configuración Debug del proyecto. La condición de
    /// compilación es la última barrera: un binario Release no incluye esta
    /// rama, así que ninguna combinación de entorno puede hacer que la app
    /// distribuida abra un store temporal o se salte el mantenimiento.
    static var isTestHost: Bool {
        #if DEBUG
        return isRunningUnderXCTest
        #else
        return false
        #endif
    }
}

// MARK: - Contenedor tolerante a fallos

/// Abre el contenedor sin apartar, borrar ni sustituir nunca el store original.
///
/// Si SwiftData no puede abrirlo o migrarlo, la app queda en un estado de
/// recuperación bloqueante: no se crea una base vacía, no se abre en memoria y
/// no se ejecutan las tareas de arranque. Los archivos originales permanecen en
/// su sitio para que el usuario pueda reintentar o recuperarlos explícitamente.
enum StoreBootstrap {
    struct Failure: Equatable {
        let message: String
        let technicalDetails: String
        let storeWasPresent: Bool
    }

    struct Outcome {
        let container: ModelContainer?
        let failure: Failure?

        var isReady: Bool {
            return container != nil
        }
    }

    static let lastErrorKey: String = "AppGym.StoreBootstrap.lastOpenError"

    /// `storeURL` existe para las pruebas con un store temporal. En producción
    /// se usa la configuración por defecto de SwiftData.
    ///
    /// En el anfitrión de XCTest y sin `storeURL` el store se abre **en
    /// memoria**: ese contenedor solo existe para que la app host tenga un
    /// `ModelContainer` con el que construir su vista. Ninguna prueba lo lee ni
    /// escribe (cada test crea el suyo con `makeContainer(storeURL:)`, con
    /// `isStoredInMemoryOnly: true` o en un directorio temporal), así que abrir
    /// el store del simulador durante los tests solo añadiría aperturas,
    /// migraciones y sembrado ajenos a lo que se está probando. Las pruebas de
    /// persistencia y migración siguen pasando su propio `storeURL` y, por
    /// tanto, siguen usando disco exactamente igual que antes.
    static func makeContainer(storeURL: URL? = nil) -> Outcome {
        let schema = Schema(versionedSchema: AppSchemaV9.self)
        let opensTemporaryStoreForTestHost: Bool = storeURL == nil && TestEnvironment.isTestHost

        do {
            let configuration: ModelConfiguration
            if let storeURL {
                configuration = ModelConfiguration(url: storeURL)
            } else if opensTemporaryStoreForTestHost {
                configuration = ModelConfiguration(isStoredInMemoryOnly: true)
            } else {
                configuration = ModelConfiguration(isStoredInMemoryOnly: false)
            }

            let container = try ModelContainer(
                for: schema,
                migrationPlan: AppMigrationPlan.self,
                configurations: [configuration]
            )
            return Outcome(container: container, failure: nil)
        } catch {
            let technicalDetails: String = String(describing: error)
            let existed: Bool = storeExists(at: storeURL)
            let message: String = existed
                ? "No se ha podido abrir la base de datos. Tus datos no se han borrado ni se ha creado una base vacía en su lugar."
                : "No se ha podido crear la base de datos. No se ha abierto una base temporal vacía."
            let failure: Failure = Failure(
                message: message,
                technicalDetails: technicalDetails,
                storeWasPresent: existed
            )

            let logLine: String = "\(ISO8601DateFormatter().string(from: Date())) \(technicalDetails)"
            UserDefaults.standard.set(logLine, forKey: lastErrorKey)
            print("[Store] \(message) \(technicalDetails)")

            return Outcome(container: nil, failure: failure)
        }
    }

    static var lastError: String? {
        return UserDefaults.standard.string(forKey: lastErrorKey)
    }

    static func defaultStoreURL() -> URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return support.appendingPathComponent("default.store")
    }

    static func storeExists(at customURL: URL? = nil) -> Bool {
        guard let url: URL = customURL ?? defaultStoreURL() else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    /// Store principal y auxiliares. Solo se consultan para diagnóstico y para
    /// mostrar que siguen en disco; nunca se mueven ni se eliminan.
    static func existingStoreFiles(at customURL: URL? = nil) -> [URL] {
        guard let url: URL = customURL ?? defaultStoreURL() else { return [] }
        let fileManager = FileManager.default
        let candidates: [URL] = [
            url,
            URL(fileURLWithPath: url.path + "-shm"),
            URL(fileURLWithPath: url.path + "-wal")
        ]
        return candidates.filter { fileManager.fileExists(atPath: $0.path) }
    }
}

// MARK: - App

@main
struct AppGymApp: App {
    @State private var storeOutcome: StoreBootstrap.Outcome

    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var bpmManager = BPMManager.shared
    /// Recibe los archivos `.appgymroutine` abiertos desde otras apps.
    @StateObject private var importCoordinator = RoutineImportCoordinator.shared
    @State private var didRunLaunchTasks = false
    /// Aviso de la unificación de duplicados: conflictos de clasificación
    /// muscular o fallo técnico. `nil` cuando no hay nada que contar.
    @State private var mergeNotice: ExerciseDuplicateService.DuplicateMergeNotice? = nil
    /// Se lee al arrancar; el flujo de onboarding lo pone a `true` solo cuando
    /// el guardado final ha terminado correctamente.
    @State private var isOnboardingCompleted: Bool = UserSettingsManager.isOnboardingCompleted

    init() {
        _storeOutcome = State(initialValue: StoreBootstrap.makeContainer())
    }

    var body: some Scene {
        WindowGroup {
            if let container = storeOutcome.container {
                appContent(container: container)
                    .modelContainer(container)
            } else {
                StoreRecoveryView(failure: storeOutcome.failure) {
                    didRunLaunchTasks = false
                    storeOutcome = StoreBootstrap.makeContainer()
                }
            }
        }
    }

    @ViewBuilder
    private func appContent(container: ModelContainer) -> some View {
        ZStack(alignment: .top) {
            Group {
                if isOnboardingCompleted {
                    MainTabView()
                } else {
                    OnboardingFlowView(context: .initialSetup) {
                        isOnboardingCompleted = true
                    }
                }
            }
            .environmentObject(bpmManager)
            // El aviso de unificación no bloquea la app: se puede cerrar y
            // deja los ejercicios en conflicto intactos para revisarlos.
            .alert(
                mergeNotice?.title ?? "",
                isPresented: Binding(
                    get: { mergeNotice != nil },
                    set: { (isPresented: Bool) in
                        if !isPresented { mergeNotice = nil }
                    }
                ),
                presenting: mergeNotice
            ) { (notice: ExerciseDuplicateService.DuplicateMergeNotice) in
                if notice.hasConflicts {
                    Button("COMPROBAR DE NUEVO") {
                        mergeNotice = nil
                        // Las correcciones manuales de la ficha ya están
                        // persistidas: no se guarda aquí el contexto compartido
                        // para no confirmar ediciones ajenas en curso.
                        unifyDuplicateExercises(container: container, persistingPendingChanges: false)
                    }
                }
                Button("ENTENDIDO", role: .cancel) {
                    mergeNotice = nil
                }
            } message: { (notice: ExerciseDuplicateService.DuplicateMergeNotice) in
                Text(notice.message)
            }
        }
        .onAppear {
            runLaunchTasksOnce(container: container)
        }
        .onChange(of: scenePhase) { (_, newPhase: ScenePhase) in
            // Bajo XCTest el contenedor es de pruebas y el snapshot que lee el
            // widget debe seguir siendo el de la app real: no se publica nada.
            guard !TestEnvironment.isTestHost else { return }
            // Al volver a la app la racha se calculó con las sesiones de la
            // última vez. El arranque también pasa por `.active`, y ahí ya
            // ha recalculado `runLaunchTasksOnce`: si el snapshot es de
            // hace un instante, no se pide otra recarga.
            guard newPhase == .active,
                  Date().timeIntervalSince(WidgetStreakStore.load().lastUpdated) > 30.0 else { return }
            WidgetStreakStore.refresh(modelContext: container.mainContext)
        }
        .onOpenURL { (url: URL) in
            importCoordinator.receive(url)
        }
        .sheet(
            item: $importCoordinator.pendingRequest,
            onDismiss: {
                // Deslizar la hoja equivale a «No»: no se modifica nada.
                importCoordinator.routineSheetDismissed()
            }
        ) { (request: RoutineImportRequest) in
            RoutineImportConfirmationView(
                request: request,
                onCancel: { importCoordinator.cancel() },
                onConfirm: { importCoordinator.confirm(in: container.mainContext) }
            )
        }
        .sheet(
            item: $importCoordinator.pendingSplit,
            onDismiss: {
                importCoordinator.splitSheetDismissed()
            }
        ) { (request: SplitImportRequest) in
            SplitImportFlowView(
                request: request,
                onCancel: { importCoordinator.cancelSplit() },
                onImportAsNewFolder: { (name: String) in
                    importCoordinator.importSplit(asNewFolderNamed: name, in: container.mainContext)
                },
                onReplaceOrganization: {
                    importCoordinator.replaceOrganizationWithSplit(in: container.mainContext)
                }
            )
        }
        .alert(
            importCoordinator.notice?.title ?? "",
            isPresented: Binding(
                get: { importCoordinator.notice != nil },
                set: { (isPresented: Bool) in
                    if !isPresented { importCoordinator.dismissNotice() }
                }
            ),
            presenting: importCoordinator.notice
        ) { (_: RoutineImportNotice) in
            Button("Entendido", role: .cancel) {
                importCoordinator.dismissNotice()
            }
        } message: { (notice: RoutineImportNotice) in
            Text(notice.message)
        }
    }

    /// Tareas de arranque. Se ejecutan una sola vez por proceso: `.onAppear`
    /// puede dispararse varias veces al volver de una pantalla completa.
    private func runLaunchTasksOnce(container: ModelContainer) {
        guard !didRunLaunchTasks else { return }
        didRunLaunchTasks = true

        // El anfitrión de XCTest abre la app solo para que el bundle de pruebas
        // tenga un proceso donde ejecutarse; ninguna prueba usa este
        // contenedor. Cada test crea su propio `ModelContext` en memoria o en
        // un store temporal y llama de forma explícita al sembrado que necesita
        // (por ejemplo `MockDataGenerator.seedIfNeeded(context:)`). Ejecutar
        // aquí las nueve pasadas escribiría en el store del simulador y en el
        // dominio de `UserDefaults` de la app antes del primer test, sin que
        // nada lo compruebe.
        guard !TestEnvironment.isTestHost else { return }

        let context = container.mainContext
        MockDataGenerator.seedIfNeeded(context: context)

        // Las migraciones abren su propio contexto y solo ven lo que ya está
        // persistido: el sembrado tiene que estar guardado para que lo
        // encuentren. `seedIfNeeded` guarda por su cuenta; si ese guardado
        // falló se reintenta aquí y, mientras no se pueda persistir, no se
        // migra nada (las banderas quedan sin marcar y se reintenta en el
        // próximo arranque).
        let seedPersisted: Bool = !context.hasChanges
            || PersistenceService.save(context, operation: "completar el sembrado del catálogo")
        if seedPersisted {
            // Procedencia → v1 → v2 (v2 solo si la v1 ha quedado guardada). El
            // deltoides lateral debe llegar también a los ejercicios ya
            // guardados antes de alinear straps y catálogo.
            ExerciseKnowledgeService.runCatalogMigrationsIfNeeded(container: container)
        }
        ExerciseKnowledgeService.alignStrapsWithKnowledgeIfNeeded(context: context)
        MockDataGenerator.seedMissingCatalogExercisesIfNeeded(context: context)
        MockDataGenerator.seedCardioAndIsometricExercisesIfNeeded(context: context)
        unifyDuplicateExercises(container: container)
        MockDataGenerator.applyRoutineTableUpdateIfNeeded(context: context)
        MockDataGenerator.classifyLegacyRoutineSourcesIfNeeded(context: context)
        // Va después de la tabla base para que sus definiciones antiguas no
        // vuelvan a pisar la clasificación nueva.
        MockDataGenerator.alignCatalogEquipmentIfNeeded(context: context)

        // Sesiones que quedaron abiertas tras un cierre inesperado. La que se
        // va a reanudar se conserva intacta. Una sesión sin series solo se
        // elimina si sus relaciones se han limpiado; si la limpieza no se
        // completa (lectura fallida o guardado fallido) queda constancia en el
        // log y la sesión se conserva.
        let cleanup: WorkoutSessionCleanup.Outcome = WorkoutSessionCleanup.closeStaleSessions(
            context: context,
            keeping: ActiveWorkoutStateStore.load()?.activeWorkoutID
        )
        if cleanup.hasIssues {
            print("[Arranque] La limpieza de sesiones sin finalizar no se ha completado: \(cleanup)")
        }
        if cleanup.pendingChangesUnpersisted {
            print("[Arranque] No se pudieron persistir los cambios pendientes del arranque: no se ha iniciado la limpieza de sesiones.")
        }
        if cleanup.saveFailed {
            print("[Arranque] La limpieza de sesiones no se ha guardado: se ha deshecho y no se anuncia ninguna sesión eliminada ni cerrada.")
        }

        WidgetStreakStore.refresh(modelContext: context)
    }

    /// Ejecuta la unificación de duplicados y deja su informe en la interfaz.
    ///
    /// La fusión usa un contexto propio, así que primero se persiste lo que el
    /// arranque tenga pendiente en el contexto compartido: de lo contrario no
    /// vería los ejercicios recién sembrados y podría marcar la bandera sin
    /// haberlos considerado. El contexto compartido no se descarta nunca: si el
    /// guardado previo falla, la unificación no se ejecuta y se informa.
    private func unifyDuplicateExercises(
        container: ModelContainer,
        persistingPendingChanges: Bool = true
    ) {
        if persistingPendingChanges {
            let context: ModelContext = container.mainContext
            let pendingPersisted: Bool = !context.hasChanges
                || PersistenceService.save(context, operation: "preparar la unificación de ejercicios")

            guard pendingPersisted else {
                var report: ExerciseDuplicateService.DuplicateMergeReport = ExerciseDuplicateService.DuplicateMergeReport()
                report.failure = "No se pudieron guardar los cambios pendientes del catálogo de ejercicios."
                mergeNotice = report.notice
                return
            }
        }

        mergeNotice = ExerciseDuplicateService.mergeIfNeeded(container: container).notice
    }
}

// MARK: - Recuperación bloqueante

/// Pantalla sin acceso a SwiftData. No permite crear datos nuevos: solo explica
/// el problema y reintenta abrir el mismo store. Así un fallo de migración no
/// puede confundirse con una instalación nueva.
private struct StoreRecoveryView: View {
    let failure: StoreBootstrap.Failure?
    let onRetry: () -> Void

    @State private var showsTechnicalDetails = false

    private var preservedFiles: [URL] {
        return StoreBootstrap.existingStoreFiles()
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 16.0) {
                    Image(systemName: "externaldrive.badge.exclamationmark")
                        .font(.system(size: 30.0, weight: .semibold))
                        .foregroundStyle(EndfieldPalette.accentYellow)

                    Text("BASE DE DATOS NO DISPONIBLE")
                        .font(EndfieldFont.mono(17.0, weight: .heavy))
                        .tracking(1.2)
                        .foregroundStyle(EndfieldPalette.textPrimary)

                    Text(failure?.message ?? "No se ha podido abrir la base de datos. No se ha abierto una base vacía.")
                        .font(EndfieldFont.mono(11.0))
                        .foregroundStyle(EndfieldPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("Los archivos originales se conservan en el dispositivo. No se han movido, borrado ni sustituido. No sigas usando una base nueva: reintenta la apertura o recupera una copia de seguridad cuando el almacenamiento vuelva a estar disponible.")
                        .font(EndfieldFont.mono(11.0))
                        .foregroundStyle(EndfieldPalette.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("\(preservedFiles.count) archivo(s) de almacenamiento conservados")
                        .font(EndfieldFont.mono(9.0, weight: .bold))
                        .foregroundStyle(EndfieldPalette.accentCyan)

                    if let details = failure?.technicalDetails, !details.isEmpty {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showsTechnicalDetails.toggle()
                            }
                        } label: {
                            HStack(spacing: 6.0) {
                                Image(systemName: showsTechnicalDetails ? "chevron.down" : "chevron.right")
                                Text("DETALLE TÉCNICO")
                            }
                            .font(EndfieldFont.mono(10.0, weight: .bold))
                            .foregroundStyle(EndfieldPalette.textSecondary)
                        }
                        .buttonStyle(.plain)

                        if showsTechnicalDetails {
                            Text(details)
                                .font(.system(size: 9.0, weight: .regular, design: .monospaced))
                                .foregroundStyle(EndfieldPalette.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(10.0)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(EndfieldPalette.bgPanel)
                                .clipShape(RoundedRectangle(cornerRadius: 8.0, style: .continuous))
                        }
                    }

                    Button(action: onRetry) {
                        Text("REINTENTAR APERTURA")
                            .font(EndfieldFont.mono(11.0, weight: .heavy))
                            .tracking(1.0)
                            .foregroundStyle(EndfieldPalette.bgPrimary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12.0)
                            .background(EndfieldPalette.accentYellow)
                            .clipShape(RoundedRectangle(cornerRadius: 6.0, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Text("No desinstales la app ni borres sus datos antes de recuperar una copia. La recuperación debe ser explícita y reversible.")
                        .font(EndfieldFont.mono(9.0))
                        .foregroundStyle(EndfieldPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(24.0)
            }
        }
    }
}
