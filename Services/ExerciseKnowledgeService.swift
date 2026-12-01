import Foundation
import SwiftData

// MARK: - Resultado resuelto

/// Información biomecánica final de un ejercicio, ya sea la guardada en el
/// modelo o la inferida automáticamente a partir de su nombre y equipamiento.
public struct ResolvedExerciseInfo: Equatable {
    public var primaryMuscles: [MuscleGroup]
    public var secondaryMuscles: [MuscleGroup]
    public var isCompound: Bool
    public var requiresStraps: Bool
    public var targetRepsText: String
    public var whyGoodExercise: String
    public var whyBadExercise: String
    public var whenRecommended: String
    public var whenNotRecommended: String

    public init(
        primaryMuscles: [MuscleGroup],
        secondaryMuscles: [MuscleGroup],
        isCompound: Bool,
        requiresStraps: Bool,
        targetRepsText: String,
        whyGoodExercise: String,
        whyBadExercise: String,
        whenRecommended: String,
        whenNotRecommended: String
    ) {
        self.primaryMuscles = primaryMuscles
        self.secondaryMuscles = secondaryMuscles
        self.isCompound = isCompound
        self.requiresStraps = requiresStraps
        self.targetRepsText = targetRepsText
        self.whyGoodExercise = whyGoodExercise
        self.whyBadExercise = whyBadExercise
        self.whenRecommended = whenRecommended
        self.whenNotRecommended = whenNotRecommended
    }
}

// MARK: - Perfil interno

private struct ExerciseKnowledgeProfile {
    let keywords: [String]
    let primaryMuscles: [MuscleGroup]
    let secondaryMuscles: [MuscleGroup]
    let isCompound: Bool
    let requiresStraps: Bool
    let whyGoodExercise: String
    let whyBadExercise: String
    let whenRecommended: String
    let whenNotRecommended: String
}

// MARK: - Servicio

/// Base de conocimiento biomecánica local. Si el nombre del ejercicio coincide
/// con un patrón conocido se devuelve su perfil realista; si no, se construye
/// un perfil genérico a partir del equipamiento y del grupo muscular objetivo.
public enum ExerciseKnowledgeService {

    /// Bandera de la migración del catálogo a los nuevos grupos musculares y
    /// a los rangos de repeticiones 6-8 / 8-10.
    public static let migrationFlagKey: String = "didMigrateExercisesToNewMusclesAndReps_v1"

    /// Lector de las marcas de procedencia de un contexto.
    ///
    /// Las migraciones lo reciben inyectado para poder probar un fallo de
    /// lectura sin manipular SwiftData. El lector real devuelve todas las
    /// marcas en una sola consulta y propaga cualquier error.
    public typealias MuscleProvenanceBatchReader = (ModelContext) throws -> [UUID: MuscleClassificationProvenance]

    /// Lector real: una consulta para todo el catálogo.
    ///
    /// Nunca sustituye un error de consulta por un diccionario vacío: si no se
    /// puede leer la procedencia, la migración que lo use tiene que detenerse.
    public static let batchProvenanceReader: MuscleProvenanceBatchReader = { (context: ModelContext) throws -> [UUID: MuscleClassificationProvenance] in
        return try MuscleProvenanceStore.flagsByExerciseID(in: context)
    }

    // MARK: API pública

    public static func resolvedInfo(for exercise: Exercise) -> ResolvedExerciseInfo {
        return resolvedInfo(for: exercise, provenance: .none)
    }

    /// Igual que `resolvedInfo(for:)` pero respetando la procedencia: una lista
    /// vacía elegida a mano no se sustituye por la inferida al mostrarla, para
    /// que la ficha no la vuelva a rellenar al guardar.
    public static func resolvedInfo(
        for exercise: Exercise,
        provenance: MuscleClassificationProvenance
    ) -> ResolvedExerciseInfo {
        let inferred: ResolvedExerciseInfo = inferredInfo(for: exercise)

        let storedPrimary: [MuscleGroup] = exercise.primaryMuscles
        let storedSecondary: [MuscleGroup] = exercise.secondaryMuscles
        let hasStoredMuscles: Bool = !storedPrimary.isEmpty || !storedSecondary.isEmpty
        let hasStoredTexts: Bool = !exercise.whyGoodExercise.isEmpty
            || !exercise.whyBadExercise.isEmpty
            || !exercise.whenRecommended.isEmpty
            || !exercise.whenNotRecommended.isEmpty
        let hasStoredKnowledge: Bool = hasStoredMuscles || hasStoredTexts

        // La normalización vive en `MuscleGroup`: una sola porción del
        // deltoides como principal y el hombro como identidad secundaria. Una
        // lista personalizada se muestra tal cual, aunque esté vacía.
        let usesInferredPrimary: Bool = storedPrimary.isEmpty && !provenance.hasCustomPrimary
        let primary: [MuscleGroup] = MuscleGroup.normalizedPrimaryList(
            usesInferredPrimary ? inferred.primaryMuscles : storedPrimary
        )
        let usesInferredSecondary: Bool = storedSecondary.isEmpty && !provenance.hasCustomSecondary
        let secondarySource: [MuscleGroup] = usesInferredSecondary ? inferred.secondaryMuscles : storedSecondary
        let secondary: [MuscleGroup] = MuscleGroup.normalizedSecondaryList(
            secondarySource,
            excluding: primary
        )
        let isCompound: Bool = hasStoredKnowledge ? exercise.isCompound : inferred.isCompound
        // El perfil manda por defecto; una elección manual del usuario manda siempre.
        let requiresStraps: Bool = exercise.hasCustomRequiresStraps ? exercise.requiresStraps : inferred.requiresStraps

        return ResolvedExerciseInfo(
            primaryMuscles: primary,
            secondaryMuscles: secondary,
            isCompound: isCompound,
            requiresStraps: requiresStraps,
            targetRepsText: exercise.targetRepsText,
            whyGoodExercise: firstNonEmpty(exercise.whyGoodExercise, fallback: inferred.whyGoodExercise),
            whyBadExercise: firstNonEmpty(exercise.whyBadExercise, fallback: inferred.whyBadExercise),
            whenRecommended: firstNonEmpty(exercise.whenRecommended, fallback: inferred.whenRecommended),
            whenNotRecommended: firstNonEmpty(exercise.whenNotRecommended, fallback: inferred.whenNotRecommended)
        )
    }

    /// Migración idempotente del catálogo ya guardado en SwiftData.
    ///
    /// Reclasifica grupo objetivo, tipo de movimiento y rango de repeticiones
    /// (6-8 complejos, 8-10 aislamiento) conservando notas, equipamiento e
    /// historial de sesiones.
    ///
    /// Las clasificaciones musculares no se escriben directamente: pasan por
    /// la misma reconciliación contra la procedencia del catálogo que usa la
    /// migración de las subdivisiones del deltoides. Así esta pasada no puede
    /// sobrescribir una elección manual antes de que la otra migración tenga
    /// ocasión de protegerla.
    ///
    /// - Parameters:
    ///   - container: contenedor del que se crea un contexto exclusivo de la
    ///     migración. Nunca se usa el contexto de la interfaz.
    ///   - defaults: dominio de preferencias; las pruebas usan uno propio para
    ///     que el estado de las banderas sea determinista.
    ///   - readProvenance: lectura de las marcas de procedencia. Se inyecta en
    ///     las pruebas para simular un fallo de consulta; sin una lectura
    ///     correcta la migración se detiene y no marca su bandera.
    ///   - save: persistencia de la migración. Se inyecta en las pruebas para
    ///     simular un fallo de guardado; en la app es `save()` del contexto de
    ///     migración.
    /// - Returns: `true` si la migración ha quedado persistida (o ya lo
    ///   estaba). `false` si debe reintentarse en el próximo arranque.
    @MainActor
    public static func migrateExistingExercisesIfNeeded(
        container: ModelContainer,
        defaults: UserDefaults = .standard,
        readProvenance: MuscleProvenanceBatchReader = ExerciseKnowledgeService.batchProvenanceReader,
        save: (ModelContext) throws -> Void = { (context: ModelContext) in try context.save() }
    ) -> Bool {
        guard !defaults.bool(forKey: migrationFlagKey) else { return true }

        // Contexto exclusivo de la migración: sus escrituras no se mezclan con
        // los cambios pendientes de la interfaz y `rollback()` solo puede
        // descartar lo que ha escrito esta pasada.
        let context: ModelContext = makeMigrationContext(container)

        let descriptor: FetchDescriptor<Exercise> = FetchDescriptor<Exercise>()
        let exercises: [Exercise]
        do {
            exercises = try context.fetch(descriptor)
        } catch {
            print("Error leyendo los ejercicios para la migración del catálogo: \(error)")
            return false
        }

        let provenance: [UUID: MuscleClassificationProvenance]
        do {
            provenance = try readProvenance(context)
        } catch {
            // Sin procedencia no se puede distinguir una lista vacía elegida a
            // mano de una lista sin clasificar: continuar supondría tratarla
            // como `.none` y reescribir la elección del usuario.
            context.rollback()
            print("Error leyendo la procedencia muscular para la migración del catálogo: \(error)")
            return false
        }

        for exercise in exercises {
            let inferred: ResolvedExerciseInfo = inferredInfo(for: exercise)
            apply(
                inferred,
                to: exercise,
                overwriteTexts: false,
                provenance: provenance[exercise.id] ?? .none
            )
        }

        do {
            try save(context)
        } catch {
            // La bandera solo se marca con la persistencia ya completada: si
            // falla, la migración se reintenta entera en el siguiente arranque.
            // El contexto es exclusivo, así que deshacerlo no toca nada ajeno.
            context.rollback()
            print("Error migrando el catálogo de ejercicios: \(error)")
            return false
        }

        defaults.set(true, forKey: migrationFlagKey)
        return true
    }

    /// Contexto propio de una migración, creado a partir del contenedor real.
    ///
    /// El autoguardado se desactiva para que el único guardado sea el explícito
    /// de la migración: si el contexto guardara por su cuenta, una tentativa a
    /// medias podría persistirse antes de que la bandera esté marcada.
    @MainActor
    private static func makeMigrationContext(_ container: ModelContainer) -> ModelContext {
        let context: ModelContext = ModelContext(container)
        context.autosaveEnabled = false
        return context
    }

    /// Bandera de la migración del deltoides a la estructura
    /// Hombro → Deltoides → anterior / lateral / posterior.
    public static let deltoidSubdivisionMigrationFlagKey: String =
        "didMigrateExercisesToDeltoidSubdivisions_v2"

    /// Referencia de clasificación original del catálogo.
    ///
    /// `catalogPrimaryMusclesText` y `catalogSecondaryMusclesText` se guardan al
    /// crear el ejercicio desde el catálogo y la edición manual no los reescribe:
    /// son el metadato de procedencia que distingue una fila oficial sin
    /// personalizar de un ejercicio propio que casualmente comparta nombre.
    public struct CatalogClassificationReference {
        public let primary: [MuscleGroup]?
        public let secondary: [MuscleGroup]?

        /// `true` si el ejercicio conserva el texto con el que lo creó el
        /// catálogo. Sin ese metadato la procedencia es ambigua.
        public var exists: Bool { primary != nil || secondary != nil }
    }

    /// Reconstruye la clasificación que el catálogo guardó con el ejercicio a
    /// partir de su texto original, aplicando las mismas normalizaciones que la
    /// app usa hoy.
    public static func catalogClassificationReference(for exercise: Exercise) -> CatalogClassificationReference {
        let primaryText: String = exercise.catalogPrimaryMusclesText
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let secondaryText: String = exercise.catalogSecondaryMusclesText
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let primary: [MuscleGroup]? = primaryText.isEmpty
            ? nil
            : MuscleGroup.normalizedPrimaryList(ExerciseRules.muscleList(from: primaryText))
        let secondary: [MuscleGroup]? = secondaryText.isEmpty
            ? nil
            : MuscleGroup.normalizedSecondaryList(
                ExerciseRules.muscleList(from: secondaryText),
                excluding: primary ?? []
            )

        return CatalogClassificationReference(primary: primary, secondary: secondary)
    }

    /// Clasificación final de una lista muscular sin perder elecciones manuales.
    ///
    /// Es el único punto de decisión que comparten todas las rutas que escriben
    /// músculos (migración v1, migración v2, refresco de conocimiento y
    /// unificación de duplicados). Reglas, en orden:
    /// 1. Sin clasificación inferida no hay nada que aplicar: se conserva lo
    ///    guardado.
    /// 2. Si la lista está marcada como personalizada, manda el usuario aunque
    ///    esté vacía: una lista vacía puede ser una decisión explícita y la
    ///    migración no la vuelve a rellenar.
    /// 3. Sin datos guardados (y sin personalización declarada) se aplica la
    ///    inferida: no hay nada que perder.
    /// 4. Sin texto original del catálogo la procedencia es ambigua: se
    ///    conserva lo guardado. El nombre del ejercicio, por sí solo, nunca
    ///    autoriza a reclasificar.
    /// 5. Si lo guardado usa la codificación antigua del hombro
    ///    («Deltoides anterior / lateral»), solo se migra cuando su firma
    ///    heredada coincide con la de la clasificación inferida. En caso
    ///    contrario la lista contiene una elección del usuario y se conserva.
    /// 6. Si lo guardado coincide con la clasificación original del catálogo,
    ///    el ejercicio nunca se personalizó: se aplica la nueva.
    /// 7. Cualquier otra combinación es una elección manual: se conserva.
    ///
    /// La idempotencia no necesita un caso propio: una lista ya reconciliada
    /// o es la inferida (reglas 5 y 6) o ha dejado de coincidir con el
    /// catálogo (regla 7), así que la segunda pasada devuelve el mismo valor.
    static func reconciledMuscleList(
        stored: [MuscleGroup],
        storedRaw: String,
        inferred: [MuscleGroup],
        catalog: [MuscleGroup]?,
        isCustom: Bool
    ) -> [MuscleGroup] {
        guard !inferred.isEmpty else { return stored }
        guard !isCustom else { return stored }
        guard !stored.isEmpty else { return inferred }

        // Una codificación antigua del hombro también podía ser una elección
        // deliberada de la interfaz anterior: solo es seguro migrarla cuando
        // el ejercicio declara su procedencia de catálogo.
        guard let catalog else { return stored }

        if MuscleGroup.usesLegacyShoulderEncoding(storedRaw) {
            let matchesLegacyForm: Bool = MuscleGroup.legacySignature(stored)
                == MuscleGroup.legacySignature(inferred)
            return matchesLegacyForm ? inferred : stored
        }

        if catalog == stored { return inferred }

        return stored
    }

    /// Clasificación reconciliada de un ejercicio completo.
    struct ReconciledClassification {
        let primary: [MuscleGroup]
        let secondary: [MuscleGroup]
    }

    /// Reconcilia principal y secundario **por separado** contra la
    /// procedencia del catálogo. Una personalización del principal no implica
    /// que el secundario también esté personalizado, ni al contrario.
    static func reconciledClassification(
        for exercise: Exercise,
        inferred: ResolvedExerciseInfo,
        provenance: MuscleClassificationProvenance
    ) -> ReconciledClassification {
        let reference: CatalogClassificationReference = catalogClassificationReference(for: exercise)

        let primary: [MuscleGroup] = reconciledMuscleList(
            stored: exercise.primaryMuscles,
            storedRaw: exercise.primaryMusclesRaw,
            inferred: inferred.primaryMuscles,
            catalog: reference.primary,
            isCustom: provenance.hasCustomPrimary
        )
        let secondaryCandidates: [MuscleGroup] = reconciledMuscleList(
            stored: exercise.secondaryMuscles,
            storedRaw: exercise.secondaryMusclesRaw,
            inferred: inferred.secondaryMuscles,
            catalog: reference.secondary,
            isCustom: provenance.hasCustomSecondary
        )

        return ReconciledClassification(
            primary: primary,
            // El hombro secundario se agrupa bajo su identidad general y se
            // descarta lo que ya sea principal: nunca se duplica.
            secondary: MuscleGroup.normalizedSecondaryList(secondaryCandidates, excluding: primary)
        )
    }

    /// Escribe la clasificación reconciliada de un ejercicio.
    ///
    /// Solo guarda la lista que cambia de verdad, para no marcar como
    /// personalizada una fila que la migración no ha modificado.
    static func applyReconciledMuscles(
        for exercise: Exercise,
        inferred: ResolvedExerciseInfo,
        provenance: MuscleClassificationProvenance
    ) {
        let reconciled: ReconciledClassification = reconciledClassification(
            for: exercise,
            inferred: inferred,
            provenance: provenance
        )
        let currentPrimary: [MuscleGroup] = exercise.primaryMuscles
        let currentSecondary: [MuscleGroup] = exercise.secondaryMuscles

        if reconciled.primary != currentPrimary {
            // El setter mantiene el grupo objetivo alineado con el principal.
            exercise.primaryMuscles = reconciled.primary
        }
        if reconciled.secondary != currentSecondary {
            exercise.secondaryMuscles = reconciled.secondary
        }
    }

    /// Reclasifica una sola vez los ejercicios ya guardados en SwiftData para
    /// que el deltoides lateral exista también en las bases existentes.
    ///
    /// - Solo reclasifica filas oficiales sin personalizar: el nombre por sí
    ///   solo no basta, hace falta el texto original del catálogo y que la
    ///   clasificación guardada coincida con la que ese texto produce.
    /// - Las elecciones manuales de músculos principales o secundarios se
    ///   conservan tal cual, incluidas las listas vacías.
    /// - Actualiza únicamente los músculos principal y secundario; conserva
    ///   nombre, notas, equipamiento, descansos, textos y todo el historial.
    /// - Traduce los valores antiguos del deltoides a la estructura nueva sin
    ///   cambiar ningún identificador (`Exercise.id` se mantiene, así que
    ///   rutinas y series históricas siguen apuntando al mismo ejercicio). Un
    ///   valor ambiguo sin procedencia demostrable conserva su `raw` original.
    /// - Es idempotente: la bandera impide que vuelva a ejecutarse.
    /// - Parameters:
    ///   - container: contenedor del que se crea un contexto exclusivo de la
    ///     migración. Nunca se usa el contexto de la interfaz.
    ///   - defaults: dominio de preferencias; las pruebas usan uno propio para
    ///     que el estado de las banderas sea determinista.
    ///   - readProvenance: lectura de las marcas de procedencia. Se inyecta en
    ///     las pruebas para simular un fallo de consulta; sin una lectura
    ///     correcta la migración se detiene y no marca su bandera.
    ///   - save: persistencia de la migración. Se inyecta en las pruebas para
    ///     simular un fallo de guardado; en la app es `save()` del contexto de
    ///     migración.
    /// - Returns: `true` si la migración ha quedado persistida (o ya lo
    ///   estaba). `false` si debe reintentarse en el próximo arranque.
    @MainActor
    public static func migrateDeltoidSubdivisionsIfNeeded(
        container: ModelContainer,
        defaults: UserDefaults = .standard,
        readProvenance: MuscleProvenanceBatchReader = ExerciseKnowledgeService.batchProvenanceReader,
        save: (ModelContext) throws -> Void = { (context: ModelContext) in try context.save() }
    ) -> Bool {
        guard !defaults.bool(forKey: deltoidSubdivisionMigrationFlagKey) else { return true }

        // Mismo aislamiento que la v1: contexto propio y sin autoguardado.
        let context: ModelContext = makeMigrationContext(container)

        let descriptor: FetchDescriptor<Exercise> = FetchDescriptor<Exercise>()
        let exercises: [Exercise]
        do {
            exercises = try context.fetch(descriptor)
        } catch {
            print("Error leyendo los ejercicios para la migración del deltoides: \(error)")
            return false
        }

        let provenance: [UUID: MuscleClassificationProvenance]
        do {
            provenance = try readProvenance(context)
        } catch {
            // Misma regla que en la v1: una lectura fallida no es una lista
            // sin personalizar.
            context.rollback()
            print("Error leyendo la procedencia muscular para la migración del deltoides: \(error)")
            return false
        }
        let officialNames: Set<String> = MockDataGenerator.officialExerciseNames

        for exercise in exercises {
            let currentPrimary: [MuscleGroup] = exercise.primaryMuscles
            let currentSecondary: [MuscleGroup] = exercise.secondaryMuscles
            let inferred: ResolvedExerciseInfo = inferredInfo(for: exercise)

            // Solo se tocan los ejercicios en los que el hombro participa. El
            // resto de músculos no cambia de clasificación.
            let touchesShoulder: Bool = (currentPrimary + currentSecondary
                + inferred.primaryMuscles + inferred.secondaryMuscles)
                .contains { (muscle: MuscleGroup) -> Bool in
                    return muscle.isShoulder
                }
            guard touchesShoulder else { continue }

            // Un ejercicio propio puede llamarse igual que uno del catálogo.
            // Solo las filas que guardaron el texto original del catálogo son
            // candidatas; sin ese metadato el caso es ambiguo y se prioriza el
            // dato del usuario.
            let reference: CatalogClassificationReference = catalogClassificationReference(for: exercise)
            let isOfficialName: Bool = officialNames.contains(ExerciseRules.normalizedName(exercise.name))
            let isOfficialRow: Bool = reference.exists && isOfficialName

            if isOfficialName && !isOfficialRow {
                // Caso ambiguo: el nombre coincide con el catálogo pero no hay
                // metadato de procedencia. Se conserva tal cual y se deja
                // constancia para revisión manual (§SHOULDER 01.1, caso D).
                print("[Migración] Clasificación ambigua conservada en «\(exercise.name)»: falta el texto original del catálogo.")
            }

            let newPrimary: [MuscleGroup]
            let newSecondary: [MuscleGroup]

            if isOfficialRow {
                // Misma reconciliación que usa la migración v1: una sola
                // política de procedencia para todas las rutas. Devuelve el
                // secundario ya normalizado y sin duplicar el principal, así
                // que aquí no se vuelve a normalizar.
                let reconciled: ReconciledClassification = reconciledClassification(
                    for: exercise,
                    inferred: inferred,
                    provenance: provenance[exercise.id] ?? .none
                )
                newPrimary = reconciled.primary
                newSecondary = reconciled.secondary
            } else {
                newPrimary = currentPrimary
                newSecondary = currentSecondary
            }

            // Sin condiciones `hasLegacy…`: una codificación antigua del hombro
            // solo se reescribe si la reconciliación devuelve una clasificación
            // distinta con procedencia demostrable. Un valor ambiguo sin
            // evidencia suficiente se queda exactamente como estaba en su
            // `raw`; los getters siguen interpretándolo.
            if newPrimary != currentPrimary, let first: MuscleGroup = newPrimary.first {
                exercise.primaryMusclesRaw = MuscleGroup.encodeList(newPrimary)
                // El grupo objetivo sigue a la porción cuando el hombro es el
                // músculo del ejercicio; el resto de grupos no se toca.
                if exercise.muscleGroup.isShoulder {
                    exercise.muscleGroupRaw = first.rawValue
                }
            }

            if newSecondary != currentSecondary {
                exercise.secondaryMusclesRaw = MuscleGroup.encodeList(newSecondary)
            }
        }

        do {
            try save(context)
        } catch {
            // Sin persistencia correcta no se marca la bandera: la migración
            // se reintenta entera en el siguiente arranque. El contexto es
            // exclusivo, así que deshacerlo no toca nada ajeno.
            context.rollback()
            print("Error migrando el deltoides a sus tres porciones: \(error)")
            return false
        }

        defaults.set(true, forKey: deltoidSubdivisionMigrationFlagKey)
        return true
    }

    /// Bandera del cálculo de la procedencia de las listas musculares.
    public static let muscleProvenanceFlagKey: String = "didBackfillMuscleProvenance_v1"

    /// Calcula una sola vez la procedencia de las dos listas de músculos de los
    /// ejercicios que ya existían antes de SHOULDER 01.3.
    ///
    /// Debe ejecutarse **antes** de la v1 y la v2: compara el estado guardado
    /// con el texto original del catálogo, y las migraciones reescriben ese
    /// estado. Si se calculara después, una fila migrada legítimamente
    /// parecería una elección manual.
    ///
    /// Criterios, aplicados por separado a cada lista:
    /// 1. Con referencia de catálogo, la lista está personalizada cuando no
    ///    coincide con ella (una lista vacía frente a una referencia no vacía
    ///    es una supresión manual).
    /// 2. Una codificación antigua del hombro cuya firma histórica coincide
    ///    con la del catálogo **viene del catálogo**: no es personalización.
    /// 3. Sin referencia de catálogo no se puede demostrar que una lista vacía
    ///    sea «sin clasificar»: se marca para proteger la supresión manual. Las
    ///    listas no vacías no se marcan porque ya están protegidas por
    ///    `reconciledMuscleList` (sin procedencia no se reescribe nada) y
    ///    marcarlas congelaría la inferencia de todo el catálogo sembrado, que
    ///    nunca guardó el texto original.
    @MainActor
    public static func backfillMuscleProvenanceIfNeeded(
        container: ModelContainer,
        defaults: UserDefaults = .standard,
        readProvenance: MuscleProvenanceBatchReader = ExerciseKnowledgeService.batchProvenanceReader,
        save: (ModelContext) throws -> Void = { (context: ModelContext) in try context.save() }
    ) -> Bool {
        guard !defaults.bool(forKey: muscleProvenanceFlagKey) else { return true }

        let context: ModelContext = makeMigrationContext(container)

        let descriptor: FetchDescriptor<Exercise> = FetchDescriptor<Exercise>()
        let exercises: [Exercise]
        do {
            exercises = try context.fetch(descriptor)
        } catch {
            print("Error leyendo los ejercicios para calcular su procedencia muscular: \(error)")
            return false
        }

        let existing: [UUID: MuscleClassificationProvenance]
        do {
            existing = try readProvenance(context)
        } catch {
            // El backfill decide qué listas son manuales comparando lo guardado
            // con el catálogo: sin esa lectura no puede escribir nada seguro.
            context.rollback()
            print("Error leyendo la procedencia muscular existente: \(error)")
            return false
        }

        do {
            for exercise in exercises {
                // Una marca ya escrita (por ejemplo, por la interfaz) manda.
                guard existing[exercise.id] == nil else { continue }

                let inferred: ResolvedExerciseInfo = inferredInfo(for: exercise)
                let reference: CatalogClassificationReference = catalogClassificationReference(for: exercise)

                let flags: MuscleClassificationProvenance = MuscleClassificationProvenance(
                    hasCustomPrimary: isCustomizedList(
                        stored: exercise.primaryMuscles,
                        storedRaw: exercise.primaryMusclesRaw,
                        inferred: inferred.primaryMuscles,
                        catalog: reference.primary
                    ),
                    hasCustomSecondary: isCustomizedList(
                        stored: exercise.secondaryMuscles,
                        storedRaw: exercise.secondaryMusclesRaw,
                        inferred: inferred.secondaryMuscles,
                        catalog: reference.secondary
                    )
                )

                guard flags.isCustomized else { continue }
                try MuscleProvenanceStore.setFlags(flags, for: exercise.id, in: context)
            }
        } catch {
            // Una pasada incompleta no se persiste ni marca la bandera.
            context.rollback()
            print("Error guardando la procedencia de las listas musculares: \(error)")
            return false
        }

        do {
            try save(context)
        } catch {
            context.rollback()
            print("Error persistiendo la procedencia de las listas musculares: \(error)")
            return false
        }

        defaults.set(true, forKey: muscleProvenanceFlagKey)
        return true
    }

    /// `true` si una lista guardada no puede demostrarse como la clasificación
    /// original del catálogo.
    static func isCustomizedList(
        stored: [MuscleGroup],
        storedRaw: String,
        inferred: [MuscleGroup],
        catalog: [MuscleGroup]?
    ) -> Bool {
        guard let catalog else {
            return stored.isEmpty && !inferred.isEmpty
        }

        if stored == catalog { return false }

        if MuscleGroup.usesLegacyShoulderEncoding(storedRaw) {
            return MuscleGroup.legacySignature(stored) != MuscleGroup.legacySignature(catalog)
        }

        return true
    }

    /// Secuencia de arranque de las migraciones del catálogo.
    ///
    /// 1. Procedencia, sobre los datos anteriores a cualquier migración.
    /// 2. v1.
    /// 3. v2 **solo** si la v1 ha quedado persistida.
    ///
    /// Una migración que falla no marca su bandera, deja intactas las demás y
    /// se reintenta en el siguiente arranque; la que sí terminó no se repite.
    @MainActor
    public static func runCatalogMigrationsIfNeeded(
        container: ModelContainer,
        defaults: UserDefaults = .standard,
        readProvenance: MuscleProvenanceBatchReader = ExerciseKnowledgeService.batchProvenanceReader,
        save: (ModelContext) throws -> Void = { (context: ModelContext) in try context.save() }
    ) {
        guard backfillMuscleProvenanceIfNeeded(
            container: container,
            defaults: defaults,
            readProvenance: readProvenance,
            save: save
        ) else { return }
        guard migrateExistingExercisesIfNeeded(
            container: container,
            defaults: defaults,
            readProvenance: readProvenance,
            save: save
        ) else { return }
        _ = migrateDeltoidSubdivisionsIfNeeded(
            container: container,
            defaults: defaults,
            readProvenance: readProvenance,
            save: save
        )
    }

    /// Procedencia resultante de una edición manual, calculada por lista.
    ///
    /// - Una lista que no cambia conserva su marca: pulsar LISTO sin tocar nada
    ///   no personaliza nada.
    /// - Una lista que cambia queda personalizada, incluida la lista vacía.
    /// - Si la lista final coincide con la clasificación original del catálogo
    ///   (y esa referencia existe), la marca se retira: es la forma de
    ///   restablecer la clasificación original sin añadir interfaz nueva.
    public static func provenanceAfterEdit(
        previousPrimary: [MuscleGroup],
        finalPrimary: [MuscleGroup],
        previousSecondary: [MuscleGroup],
        finalSecondary: [MuscleGroup],
        current: MuscleClassificationProvenance,
        reference: CatalogClassificationReference
    ) -> MuscleClassificationProvenance {
        var updated: MuscleClassificationProvenance = current

        if finalPrimary != previousPrimary {
            updated.hasCustomPrimary = reference.primary.map { (catalog: [MuscleGroup]) -> Bool in
                return catalog != finalPrimary
            } ?? true
        }

        if finalSecondary != previousSecondary {
            updated.hasCustomSecondary = reference.secondary.map { (catalog: [MuscleGroup]) -> Bool in
                return catalog != finalSecondary
            } ?? true
        }

        return updated
    }

    /// Bandera de la alineación del aviso de straps con la base de conocimiento.
    public static let strapsAlignmentFlagKey: String = "didAlignExerciseStraps_v1"

    /// Alinea `requiresStraps` con el perfil para los ejercicios que el usuario
    /// nunca configuró a mano. Las elecciones manuales no se tocan.
    @MainActor
    public static func alignStrapsWithKnowledgeIfNeeded(context: ModelContext) {
        let defaults: UserDefaults = UserDefaults.standard
        guard !defaults.bool(forKey: strapsAlignmentFlagKey) else { return }

        let descriptor: FetchDescriptor<Exercise> = FetchDescriptor<Exercise>()
        guard let exercises: [Exercise] = try? context.fetch(descriptor) else { return }

        for exercise in exercises where !exercise.hasCustomRequiresStraps {
            let inferred: ResolvedExerciseInfo = inferredInfo(for: exercise)
            exercise.requiresStraps = inferred.requiresStraps
        }

        do {
            try context.save()
            defaults.set(true, forKey: strapsAlignmentFlagKey)
        } catch {
            print("Error alineando los straps: \(error)")
        }
    }

    /// Reaplica el perfil por nombre, incluidos los textos biomecánicos.
    ///
    /// La clasificación muscular también pasa por la reconciliación contra la
    /// procedencia del catálogo: un renombrado del catálogo no sobrescribe una
    /// elección manual de músculos.
    @MainActor
    public static func refreshKnowledge(
        for exercise: Exercise,
        provenance: MuscleClassificationProvenance
    ) {
        let inferred: ResolvedExerciseInfo = inferredInfo(for: exercise)
        apply(inferred, to: exercise, overwriteTexts: true, provenance: provenance)
    }

    /// Rellena los textos biomecánicos vacíos y realinea músculos y rango con el
    /// perfil, sin sobrescribir los textos que el usuario ya tenga escritos ni
    /// sus clasificaciones manuales. Lo usa la unificación de ejercicios al
    /// renombrar un duplicado.
    @MainActor
    public static func fillMissingKnowledge(
        for exercise: Exercise,
        provenance: MuscleClassificationProvenance
    ) {
        let inferred: ResolvedExerciseInfo = inferredInfo(for: exercise)
        apply(inferred, to: exercise, overwriteTexts: false, provenance: provenance)
    }

    private static func apply(
        _ info: ResolvedExerciseInfo,
        to exercise: Exercise,
        overwriteTexts: Bool,
        provenance: MuscleClassificationProvenance
    ) {
        // Los músculos nunca se escriben en crudo: toda ruta que actualice el
        // conocimiento pasa por la reconciliación de procedencia.
        applyReconciledMuscles(for: exercise, inferred: info, provenance: provenance)
        exercise.isCompound = info.isCompound

        if !exercise.hasCustomRequiresStraps {
            exercise.requiresStraps = info.requiresStraps
        }

        // Los ejercicios medidos en tiempo (isométricos y cardio) conservan el
        // rango del catálogo: el objetivo global 6-8 / 8-10 solo aplica a reps.
        if exercise.trackingMode == .reps {
            let range: (min: Int, max: Int) = Exercise.defaultTargetReps(for: info.isCompound)
            exercise.targetRepsMin = range.min
            exercise.targetRepsMax = range.max
        }

        if overwriteTexts || exercise.whyGoodExercise.isEmpty {
            exercise.whyGoodExercise = info.whyGoodExercise
        }
        if overwriteTexts || exercise.whyBadExercise.isEmpty {
            exercise.whyBadExercise = info.whyBadExercise
        }
        if overwriteTexts || exercise.whenRecommended.isEmpty {
            exercise.whenRecommended = info.whenRecommended
        }
        if overwriteTexts || exercise.whenNotRecommended.isEmpty {
            exercise.whenNotRecommended = info.whenNotRecommended
        }
    }

    // MARK: Inferencia

    /// Resuelve el perfil por nombre sin necesitar una instancia de `Exercise`
    /// (lo usa el catálogo inicial).
    public static func inferredInfo(
        named name: String,
        fallbackGroup: MuscleGroup,
        equipmentType: EquipmentType
    ) -> ResolvedExerciseInfo {
        let normalizedName: String = normalize(name)

        if !normalizedName.isEmpty {
            for profile in allProfiles {
                for keyword in profile.keywords {
                    if normalizedName.contains(keyword) {
                        return info(from: profile)
                    }
                }
            }
        }

        return fallbackInfo(primary: fallbackGroup, equipmentType: equipmentType)
    }

    private static func inferredInfo(for exercise: Exercise) -> ResolvedExerciseInfo {
        return inferredInfo(
            named: exercise.name,
            fallbackGroup: exercise.muscleGroup,
            equipmentType: exercise.equipmentType
        )
    }

    private static func info(from profile: ExerciseKnowledgeProfile) -> ResolvedExerciseInfo {
        let range: (min: Int, max: Int) = Exercise.defaultTargetReps(for: profile.isCompound)
        return ResolvedExerciseInfo(
            primaryMuscles: profile.primaryMuscles,
            secondaryMuscles: profile.secondaryMuscles,
            isCompound: profile.isCompound,
            requiresStraps: profile.requiresStraps,
            targetRepsText: "\(range.min)-\(range.max)",
            whyGoodExercise: profile.whyGoodExercise,
            whyBadExercise: profile.whyBadExercise,
            whenRecommended: profile.whenRecommended,
            whenNotRecommended: profile.whenNotRecommended
        )
    }

    private static func fallbackInfo(primary: MuscleGroup, equipmentType: EquipmentType) -> ResolvedExerciseInfo {
        let secondary: [MuscleGroup] = defaultSecondaryMuscles(for: primary)
        let compound: Bool = compoundGroups.contains(primary)
        let range: (min: Int, max: Int) = Exercise.defaultTargetReps(for: compound)

        return ResolvedExerciseInfo(
            primaryMuscles: [primary],
            secondaryMuscles: secondary,
            isCompound: compound,
            requiresStraps: equipmentType == .olympicBar && compound,
            targetRepsText: "\(range.min)-\(range.max)",
            whyGoodExercise: fallbackGoodText(equipment: equipmentType, compound: compound),
            whyBadExercise: fallbackBadText(equipment: equipmentType, compound: compound),
            whenRecommended: fallbackWhenText(compound: compound),
            whenNotRecommended: fallbackWhenNotText(equipment: equipmentType, compound: compound)
        )
    }

    private static func defaultSecondaryMuscles(for primary: MuscleGroup) -> [MuscleGroup] {
        switch primary {
        case .chest:
            // El hombro participa como secundario con su identidad general: no
            // se asigna una porción artificial.
            return [.shoulder, .triceps]
        case .upperBack:
            return [.shoulder, .biceps]
        case .lats:
            return [.biceps, .upperBack]
        case .lowerBack:
            return [.glutes, .hamstrings]
        case .deltoidAnterior, .shoulder:
            return [.triceps, .upperBack]
        case .deltoidLateral:
            return [.upperBack]
        case .deltoidPosterior:
            return [.upperBack, .forearms]
        case .biceps:
            return [.forearms]
        case .triceps:
            return [.forearms]
        case .forearms:
            return [.biceps]
        case .abs:
            return [.lowerBack]
        case .quads:
            return [.glutes, .hamstrings]
        case .hamstrings:
            return [.glutes, .lowerBack]
        case .glutes:
            return [.hamstrings, .lowerBack]
        case .adductors:
            return [.quads, .glutes]
        case .calves:
            return []
        case .cardio:
            return []
        }
    }

    private static var compoundGroups: Set<MuscleGroup> {
        return [.chest, .upperBack, .lats, .lowerBack, .deltoidAnterior, .quads, .hamstrings, .glutes]
    }

    // MARK: Textos del fallback por equipamiento

    private static func fallbackGoodText(equipment: EquipmentType, compound: Bool) -> String {
        switch equipment {
        case .cable:
            return "La polea mantiene tensión constante durante todo el recorrido, lo que permite acumular volumen con una curva de resistencia estable y poco riesgo en el fallo."
        case .dumbbell:
            return "El rango de movimiento libre y el trabajo unilateral permiten corregir desequilibrios entre lados y exigen estabilización activa del hombro y del core."
        case .fixedBar:
            return "El recorrido fijo y la carga corporal o prefijada hacen que el ejercicio sea muy repetible, ideal para medir progreso con criterios claros."
        case .plateLoadedMachine, .smithMachine:
            return "La trayectoria guiada reduce la demanda técnica y de estabilidad, así que puedes acercarte al fallo con seguridad y acumular volumen de calidad."
        case .selectorizedMachine:
            return "La pila integrada y la trayectoria guiada permiten ajustar la carga con precisión y acercarte al fallo con muy poca demanda técnica o de estabilización."
        case .bodyweight:
            return "Solo necesitas tu peso corporal y una posición estable: puedes trabajar el control del tronco en cualquier sitio, sin cargar las articulaciones y sin interferir con el resto de la sesión."
        case .cardioMachine:
            return "El trabajo continuo en máquina de cardio permite fijar la intensidad minuto a minuto, sostener un pulso objetivo y sumar volumen aerobio con muy poco impacto articular."
        case .pendingClassification:
            return "El nombre del catálogo no confirma el tipo de equipamiento. La ficha se completará cuando se clasifique la máquina o el implemento."
        case .standardBar, .olympicBar, .ezBar:
            if compound {
                return "Permite mover cargas altas con progresión sencilla y un estímulo sistémico fuerte, lo que se traduce en ganancias de fuerza y masa muscular medibles."
            }
            return "La barra fija el recorrido de las manos y facilita cargar más que con mancuernas, manteniendo una tensión continua sobre el músculo objetivo."
        }
    }

    private static func fallbackBadText(equipment: EquipmentType, compound: Bool) -> String {
        switch equipment {
        case .cable:
            return "La tensión del cable y la inercia al final del recorrido pueden alterar la técnica, y la carga no es comparable con la de un ejercicio libre."
        case .dumbbell:
            return "Estabilizar dos implementos independientes limita la carga absoluta y alarga la curva de aprendizaje antes de poder progresar."
        case .fixedBar:
            return "El recorrido es tan guiado que el trabajo de estabilizadores es mínimo y la transferencia a patrones libres puede quedarse corta."
        case .plateLoadedMachine, .smithMachine:
            return "La trayectoria fija puede no encajar con tu antropometría y reduce el trabajo de estabilizadores, así que no sustituye a un patrón libre."
        case .selectorizedMachine:
            return "El recorrido fijo y la pila limitan el trabajo de estabilizadores; además, los incrementos de carga vienen impuestos por la máquina."
        case .bodyweight:
            return "La carga es tu propio peso y la progresión depende del tiempo o de la palanca, así que el estímulo de fuerza se estanca antes que con una carga externa."
        case .cardioMachine:
            return "No aporta estímulo mecánico para hipertrofia y compite por la recuperación: un exceso de cardio resta calidad a las series de fuerza."
        case .pendingClassification:
            return "Sin equipamiento confirmado no se puede valorar la curva de resistencia, la estabilidad ni la transferencia real del ejercicio."
        case .standardBar, .olympicBar, .ezBar:
            if compound {
                return "La demanda de estabilidad y la fatiga general son altas: cuando la técnica se degrada, la columna y las articulaciones absorben el esfuerzo."
            }
            return "La posición fija de las manos puede forzar la muñeca y el codo; además es fácil compensar con balanceo del torso."
        }
    }

    private static func fallbackWhenText(compound: Bool) -> String {
        if compound {
            return "Al inicio de la sesión, con el sistema nervioso fresco, en 6-8 repeticiones y descansos largos."
        }
        return "A mitad o al final de la sesión, cuando el objetivo es acumular volumen y tensión mecánica en 8-10 repeticiones."
    }

    private static func fallbackWhenNotText(equipment: EquipmentType, compound: Bool) -> String {
        if compound {
            return "Con fatiga lumbar o técnica inestable, con molestias articulares específicas del patrón o si aún no dominas la ejecución sin carga."
        }
        switch equipment {
        case .cable, .plateLoadedMachine, .selectorizedMachine, .smithMachine:
            return "Si buscas el máximo estímulo de fuerza o necesitas mover cargas absolutas altas; en ese caso prioriza un patrón libre."
        default:
            return "Con dolor articular activo o cuando la fatiga ya impide controlar la fase excéntrica del movimiento."
        }
    }

    // MARK: Utilidades

    private static func firstNonEmpty(_ value: String, fallback: String) -> String {
        let trimmed: String = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : value
    }

    private static func normalize(_ text: String) -> String {
        return ExerciseRules.comparisonKey(text)
    }

    private static func make(
        keywords: [String],
        primary: [MuscleGroup],
        secondary: [MuscleGroup],
        compound: Bool,
        straps: Bool,
        good: String,
        bad: String,
        when: String,
        whenNot: String
    ) -> ExerciseKnowledgeProfile {
        return ExerciseKnowledgeProfile(
            keywords: keywords,
            primaryMuscles: primary,
            secondaryMuscles: secondary,
            isCompound: compound,
            requiresStraps: straps,
            whyGoodExercise: good,
            whyBadExercise: bad,
            whenRecommended: when,
            whenNotRecommended: whenNot
        )
    }

    // MARK: Base de conocimiento

    /// Perfiles muy específicos que deben resolverse antes que los patrones
    /// genéricos (por ejemplo, "press banca cerrado" antes que "press banca").
    private static let specificProfiles: [ExerciseKnowledgeProfile] = [
        make(
            keywords: ["press cerrado", "press banca cerrado", "close grip", "jm press"],
            primary: [.triceps],
            secondary: [.chest, .shoulder],
            compound: true,
            straps: false,
            good: "Es el ejercicio de tríceps con mayor capacidad de carga: permite mover peso como un patrón multiarticular y progresar en fuerza de extensión de codo.",
            bad: "Exige una posición de hombro y muñeca muy concreta; si el agarre es demasiado estrecho el codo se resiente y el pectoral se lleva el trabajo.",
            when: "Al inicio del bloque de tríceps o como segundo empuje del día, en 6-8 repeticiones con descansos de 2 minutos.",
            whenNot: "Con molestia en el codo o el hombro en la fase baja, o si aún no controlas la trayectoria del press."
        ),
        // "Aperturas inversas" debe resolverse antes que "aperturas" de pecho.
        make(
            keywords: ["reverse fly", "pajaros", "aperturas inversas", "deltoide posterior", "rear delt", "posterior fly"],
            primary: [.deltoidPosterior],
            secondary: [.upperBack],
            compound: false,
            straps: false,
            good: "Aísla el deltoides posterior con tensión constante desde el cruce, clave para equilibrar el hombro y mejorar la postura tras mucho press.",
            bad: "Las cargas son muy ligeras y es fácil compensar con trapecio; si se eleva el codo de más, el rango útil se acorta.",
            when: "Al final del entreno de tirón o de hombro, 3 series de 8-10 repeticiones con pausa en la apertura.",
            whenNot: "Con dolor en la inserción posterior del hombro o cuando la prioridad es el deltoides medio."
        ),
        // La versión en máquina se resuelve antes que el patrón genérico de
        // "elevaciones laterales".
        make(
            keywords: [
                "elevaciones laterales en maquina", "elevaciones laterales maquina",
                "elevacion lateral en maquina", "machine lateral raise", "lateral raise en maquina"
            ],
            primary: [.deltoidLateral],
            secondary: [.upperBack],
            compound: false,
            straps: false,
            good: "La máquina fija la trayectoria y apoya el torso, así que el deltoides medio trabaja sin balanceo y puedes acercarte al fallo con la carga justa en cada serie.",
            bad: "El recorrido viene impuesto por la máquina y puede no encajar con tu anatomía; al no estabilizar, la carga no se transfiere igual a los ejercicios libres.",
            when: "Al final del entreno de hombro o de empuje, 2-3 series de 8-10 repeticiones con pausa de un segundo arriba.",
            whenNot: "Con pinzamiento subacromial activo o si el eje de la máquina te obliga a subir el codo por encima del hombro."
        ),
        // La extensión por encima de la cabeza va antes que cualquier
        // "extension de triceps": el estímulo se concentra en la porción larga.
        make(
            keywords: [
                "extension de triceps sobre la cabeza", "extension de triceps por encima de la cabeza",
                "extension por encima de la cabeza", "extension tras nuca", "overhead triceps",
                "triceps sobre la cabeza"
            ],
            primary: [.triceps],
            secondary: [.shoulder],
            compound: false,
            straps: false,
            good: "Al llevar el brazo por encima de la cabeza la porción larga del tríceps trabaja en su máxima longitud, un estímulo que el pushdown no alcanza.",
            bad: "El hombro queda en flexión alta y el codo soporta mucha palanca; con cargas altas o poca movilidad la lumbar arquea para completar el recorrido.",
            when: "Después del empuje principal o al inicio del bloque de tríceps, en 8-10 repeticiones con el codo apuntando arriba.",
            whenNot: "Con movilidad torácica limitada, molestia de hombro en flexión alta o dolor de codo en extensión forzada."
        ),
        // La sentadilla en máquina y la hack se resuelven antes que el patrón
        // genérico de sentadilla con barra.
        make(
            keywords: [
                "sentadilla en maquina", "sentadilla maquina", "sentadilla hack",
                "hack squat", "sentadilla guiada"
            ],
            primary: [.quads],
            secondary: [.glutes, .adductors],
            compound: true,
            straps: false,
            good: "La máquina guía la trayectoria y estabiliza la espalda contra el respaldo, así que puedes cargar el cuádriceps cerca del fallo con la rodilla alineada.",
            bad: "El soporte reduce el trabajo de estabilizadores y la flexión profunda bajo carga fija puede molestar la rótula; no sustituye a la sentadilla libre.",
            when: "Como primer o segundo ejercicio de pierna, en 6-8 repeticiones con 3 minutos de descanso.",
            whenNot: "Con dolor patelofemoral activo o si la máquina te obliga a una profundidad que no controlas."
        )
    ]

    private static let pressProfiles: [ExerciseKnowledgeProfile] = [
        make(
            keywords: ["press banca inclinado", "press inclinado", "incline press", "incline bench"],
            primary: [.chest],
            secondary: [.shoulder, .triceps],
            compound: true,
            straps: false,
            good: "Prioriza la porción clavicular del pectoral con un perfil de resistencia estable y cargas progresables, sobre todo en Multipower donde la trayectoria es fija.",
            bad: "Si la inclinación pasa de 45 grados el trabajo se traslada al deltoides anterior y el hombro pierde margen de seguridad en la fase baja.",
            when: "Como primer ejercicio de pecho para la porción superior, en 6-8 repeticiones con descansos de 2 minutos.",
            whenNot: "Con molestia en el hombro anterior en abducción y rotación externa, o si el banco supera los 45 grados."
        ),
        make(
            keywords: ["press banca", "bench press", "press plano", "press de banca"],
            primary: [.chest],
            secondary: [.shoulder, .triceps],
            compound: true,
            straps: false,
            good: "Es el mayor estímulo mecánico para el pectoral con cargas progresables: el perfil de resistencia del press plano es muy estable y permite medir la sobrecarga semana a semana.",
            bad: "Exige estabilidad escapular y control del arco torácico; con fatiga alta el hombro pierde posición y el estrés se concentra en la articulación.",
            when: "Como primer ejercicio de empuje, en 6-8 repeticiones con descansos largos.",
            whenNot: "Con fatiga de empuje acumulada, molestia de hombro anterior o sin control escapular para fijar la escápula."
        ),
        make(
            keywords: ["press declinado", "press banca declinado", "decline press"],
            primary: [.chest],
            secondary: [.triceps, .shoulder],
            compound: true,
            straps: false,
            good: "El banco declinado alarga el recorrido útil del pectoral y concentra la tensión en la porción esternocostal con una posición de hombro más protegida.",
            bad: "La salida y entrada de la barra requieren ayuda, y la posición declinada puede aumentar la presión en la cabeza y en el cuello.",
            when: "Como ejercicio principal de pecho en 6-8 repeticiones cuando quieres priorizar la porción inferior del pectoral.",
            whenNot: "Con problemas cervicales o de presión arterial, o si no tienes ayuda para colocar la barra."
        ),
        make(
            keywords: ["fondos", "paralelas", "dips", "fondos en paralelas"],
            primary: [.chest],
            secondary: [.triceps, .shoulder],
            compound: true,
            straps: false,
            good: "Trabaja el pectoral con el peso corporal en un patrón de empuje descendente que también exige mucho al tríceps y a la estabilidad escapular.",
            bad: "La posición de hombro en rotación interna con descenso profundo es exigente; sin control de la excéntrica el tendón del pectoral recibe mucha carga.",
            when: "Como segundo empuje del día o sustituto del press cuando no hay material, en 6-8 repeticiones controladas.",
            whenNot: "Con molestia en el hombro anterior o el pectoral, o si no puedes bajar de forma controlada."
        ),
        make(
            keywords: ["cable fly", "aperturas", "pec deck", "pec-deck", "cruces de polea", "contractor", "seated fly", "aperturas con mancuerna", "aperturas en polea"],
            primary: [.chest],
            secondary: [.shoulder],
            compound: false,
            straps: false,
            good: "Aísla el pectoral con tensión constante en el punto de máxima contracción y permite un estiramiento controlado sin perder carga en el recorrido.",
            bad: "El torso apoyado reduce el trabajo de estabilizadores y la lectura de progresión con cable engaña: la tensión inicial ya es alta.",
            when: "A mitad o final de la sesión de pecho para acumular volumen, con 2-3 series de 8-10 repeticiones y pausa en la contracción.",
            whenNot: "Si es el único estímulo de pecho de la sesión o cuando el hombro anterior está irritado."
        ),
        make(
            keywords: ["press militar", "shoulder press", "press hombro", "press de hombro", "press arnold", "arnold press", "press hombros", "push press"],
            primary: [.deltoidAnterior],
            secondary: [.triceps, .upperBack, .abs],
            compound: true,
            straps: false,
            good: "Patrón de empuje vertical con gran transferencia y alta demanda de estabilidad del core; permite una progresión clara en fuerza de hombro.",
            bad: "La demanda escapular y lumbar es alta: sin movilidad torácica suficiente la carga se escapa a la zona lumbar y el deltoides anterior se lleva el trabajo.",
            when: "Al inicio de la sesión de hombro, en 6-8 repeticiones con descansos de 2 minutos.",
            whenNot: "Con movilidad torácica limitada, hombro doloroso en flexión alta o fatiga lumbar acumulada."
        ),
        make(
            keywords: ["elevaciones laterales", "elevacion lateral", "lateral raise", "vuelo lateral", "vuelos laterales"],
            primary: [.deltoidLateral],
            secondary: [.upperBack],
            compound: false,
            straps: false,
            good: "Aísla el deltoides medio, el principal responsable de la amplitud del hombro, con el pico de tensión cerca de la horizontal.",
            bad: "Se convierte en un balanceo con cargas altas y el supraespinoso recibe estrés si se sube por encima del hombro; además el trapecio compensa con facilidad.",
            when: "A mitad o final de la sesión, con 3-4 series de 8-10 repeticiones buscando congestión y control del tempo.",
            whenNot: "Con pinzamiento subacromial activo o si el torso acaba impulsando las repeticiones."
        ),
        make(
            keywords: ["elevaciones frontales", "elevacion frontal", "front raise"],
            primary: [.deltoidAnterior],
            secondary: [.upperBack],
            compound: false,
            straps: false,
            good: "Concentra la tensión en la porción anterior del deltoides con un brazo casi extendido, útil para completar el trabajo de hombro sin mucha carga",
            bad: "Es fácil compensar con impulso de cadera y trapecio, y el deltoides anterior ya recibe mucho trabajo en todos los press.",
            when: "Al final del entreno de hombro, 2-3 series de 8-10 repeticiones con tempo lento.",
            whenNot: "Si acumulas mucho press en la semana o hay molestia en la inserción anterior del hombro."
        ),
        make(
            keywords: ["face pull", "jalon a la cara", "tiron a la cara"],
            primary: [.deltoidPosterior],
            secondary: [.upperBack, .forearms],
            compound: false,
            straps: false,
            good: "Combina rotación externa y retracción escapular, un patrón que equilibra el trabajo de press y protege la articulación del hombro.",
            bad: "La carga es muy ligera y se puede ejecutar con el trapecio alto en vez del deltoides posterior, acumulando tensión cervical.",
            when: "Al final de empuje o tirón, 2-3 series de 8-10 repeticiones como trabajo de salud articular.",
            whenNot: "Si necesitas fuerza o hipertrofia como objetivo principal: es un ejercicio complementario."
        )
    ]

    private static let pullProfiles: [ExerciseKnowledgeProfile] = [
        make(
            keywords: ["remo al menton", "upright row"],
            primary: [.upperBack],
            secondary: [.shoulder, .biceps],
            compound: false,
            straps: false,
            good: "Estímulo directo del trapecio y del deltoides lateral en un recorrido corto que permite acumular tensión en la espalda alta.",
            bad: "Con agarre estrecho y tirón hasta la barbilla la rotación interna del hombro puede generar pinzamiento subacromial.",
            when: "Al final de la sesión de hombro o espalda, 2-3 series de 8-10 repeticiones con agarre amplio.",
            whenNot: "Con pinzamiento de hombro o si el rango sube por encima de la clavícula."
        ),
        make(
            keywords: ["remo pendlay", "pendlay", "remo con pecho apoyado", "remo en maquina", "remo maquina", "remo apoyado", "seated row", "remo sentado"],
            primary: [.upperBack],
            secondary: [.lats, .biceps, .shoulder],
            compound: true,
            straps: true,
            good: "La espalda media trabaja con el torso estabilizado, lo que permite tirar cerca del fallo con un recorrido estable y una gran conexión con el dorsal.",
            bad: "El soporte reduce la demanda de estabilizadores y la trayectoria fija puede no coincidir con tu anatomía, limitando el rango útil.",
            when: "Como segundo ejercicio de espalda o al inicio si priorizas espalda alta, en 6-8 repeticiones con descansos de 2 minutos.",
            whenNot: "Si buscas transferencia a patrones libres o hay molestia en el hombro posterior con la máquina."
        ),
        make(
            keywords: ["dominadas", "pull up", "pull-up", "tracciones en barra"],
            primary: [.lats],
            secondary: [.biceps, .upperBack, .shoulder],
            compound: true,
            straps: true,
            good: "Ejercicio de tracción con peso corporal que combina dorsal, espalda media y agarre con una gran transferencia a la fuerza relativa.",
            bad: "El agarre falla antes que la espalda y la técnica se degrada al final de la serie; sin control escapular el hombro se lleva el esfuerzo.",
            when: "Al inicio de la sesión de espalda, en 6-8 repeticiones o con lastre en bloques de fuerza.",
            whenNot: "Si aún no puedes dominar el rango completo sin balanceo o con molestias de codo y hombro."
        ),
        make(
            keywords: ["jalon", "pulldown", "pull down", "pull-down", "traccion vertical"],
            primary: [.lats],
            secondary: [.biceps, .upperBack, .shoulder],
            compound: true,
            straps: true,
            good: "Trabaja el dorsal en aducción desde un estiramiento largo y con tensión mantenida: excelente para acumular volumen de espalda sin cargar la lumbar.",
            bad: "Si se convierte en un remo hacia atrás con balanceo, el dorsal pierde tensión; además el bíceps limita antes que la espalda.",
            when: "Como primer ejercicio de tirón vertical, en 6-8 repeticiones buscando carga progresiva.",
            whenNot: "Con molestia de hombro en abducción alta o sin control escapular para iniciar el tirón."
        ),
        make(
            keywords: ["pullover"],
            primary: [.lats],
            secondary: [.chest, .triceps],
            compound: false,
            straps: false,
            good: "Lleva el dorsal a un estiramiento máximo con el brazo casi extendido, un perfil de tensión que ningún remo o jalón alcanza.",
            bad: "El recorrido sobre la cabeza exige movilidad de hombro y es fácil convertirlo en un pullover de tríceps si el codo se flexiona.",
            when: "Al final de la sesión de espalda, 2-3 series de 8-10 repeticiones con control del estiramiento.",
            whenNot: "Con movilidad de hombro limitada o molestia en la cápsula anterior."
        ),
        make(
            keywords: ["remo", "row"],
            primary: [.lats],
            secondary: [.upperBack, .biceps, .shoulder, .lowerBack],
            compound: true,
            straps: true,
            good: "Carga alta en el plano horizontal con gran estímulo para dorsal y espalda media, y buena transferencia a la fuerza general y a la postura.",
            bad: "La demanda lumbar es alta: cuando la técnica falla, la columna absorbe el esfuerzo. Además el bíceps y el agarre suelen limitar antes que la espalda.",
            when: "Al inicio de la sesión de espalda, en 6-8 repeticiones con el torso estable y descansos de 2 minutos.",
            whenNot: "Con fatiga lumbar acumulada, dolor discal o si no puedes mantener la bisagra de cadera sin redondear la espalda."
        ),
        make(
            keywords: ["encogimiento", "shrug", "trapecio superior"],
            primary: [.upperBack],
            secondary: [.forearms],
            compound: false,
            straps: true,
            good: "Estímulo directo del trapecio superior con un recorrido corto que admite mucha carga y progresión sencilla.",
            bad: "El rango es corto y se compensa fácilmente con rotación de hombro; el exceso de trapecio superior sin trabajo escapular puede empeorar la postura.",
            when: "Al final de la sesión de espalda u hombro, 2-3 series de 8-10 repeticiones con pausa arriba.",
            whenNot: "Con cervicobraquialgia o tensión cervical alta, donde el trabajo de trapecio superior añade síntomas."
        ),
        make(
            keywords: ["peso muerto rumano", "rumano", "rdl", "romanian deadlift", "stiff leg", "piernas rigidas"],
            primary: [.hamstrings],
            secondary: [.glutes, .lowerBack, .upperBack],
            compound: true,
            straps: true,
            good: "Excelente bisagra de cadera para isquios y glúteo en estiramiento con cargas altas y una transferencia directa a la fuerza posterior.",
            bad: "Si la barra se aleja del cuerpo o la lumbar se redondea, la carga se traslada a la columna; el agarre suele fallar antes que los isquios, de ahí el uso de straps.",
            when: "Como primer ejercicio de femoral, en 6-8 repeticiones con descansos de 2-3 minutos.",
            whenNot: "Con fatiga lumbar acumulada, isquios acortados con molestia o sin control de la bisagra de cadera."
        ),
        make(
            keywords: ["peso muerto", "deadlift"],
            primary: [.lowerBack],
            secondary: [.glutes, .hamstrings, .upperBack, .forearms],
            compound: true,
            straps: true,
            good: "El ejercicio con mayor producción de fuerza total: recluta erectores, glúteo e isquios en un patrón que transfiere a casi todo lo demás.",
            bad: "La fatiga sistémica y el estrés lumbar son máximos; un fallo técnico o un exceso de volumen comprometen la recuperación de toda la semana.",
            when: "Al inicio de la sesión, en bloques de fuerza de 6-8 repeticiones y con descansos de 3 minutos o más.",
            whenNot: "Con molestias lumbares, técnica inestable o si acumulas mucho volumen de bisagra en la misma semana."
        ),
        make(
            keywords: ["hiperextension", "banco romano", "extension lumbar", "back extension", "good morning", "extension de espalda"],
            primary: [.lowerBack],
            secondary: [.glutes, .hamstrings],
            compound: false,
            straps: false,
            good: "Refuerza erectores y glúteo con un patrón de extensión de cadera que protege la lumbar en el resto de la sesión.",
            bad: "Si se hiperextiende la columna al final del recorrido, el estrés se concentra en la lumbar sin ganancia extra y aumenta el riesgo de molestia.",
            when: "Como calentamiento específico o al final de piernas y espalda, con 2-3 series de 8-10 repeticiones controladas.",
            whenNot: "Con dolor lumbar agudo o inmediatamente después de un peso muerto pesado."
        )
    ]

    private static let legProfiles: [ExerciseKnowledgeProfile] = [
        make(
            keywords: ["curl femoral", "flexion de pierna", "leg curl", "femoral tumbado", "femoral sentado"],
            primary: [.hamstrings],
            secondary: [.calves],
            compound: false,
            straps: false,
            good: "Es el único patrón que flexiona la rodilla contra resistencia y trabaja los isquios en acortamiento, complementando el estímulo del peso muerto rumano.",
            bad: "El pico de tensión llega en la flexión y el estiramiento queda poco cargado; con el pie en flexión plantar el gemelo se lleva parte del trabajo.",
            when: "Después del trabajo de bisagra, 3 series de 8-10 repeticiones con control excéntrico de 2-3 segundos.",
            whenNot: "Con molestia en la parte posterior de la rodilla o tendinopatía de isquios en fase aguda."
        ),
        make(
            keywords: ["extension de cuadriceps", "extension de quadriceps", "leg extension", "extension de piernas"],
            primary: [.quads],
            secondary: [],
            compound: false,
            straps: false,
            good: "Aísla el cuádriceps con tensión constante en la extensión y permite acumular volumen cuando la sentadilla ya no es de calidad.",
            bad: "Genera fuerzas de cizallamiento sobre la rótula y poca transferencia a patrones multiarticulares; el rango final suele completarse por inercia.",
            when: "Al final de la sesión de pierna, 3 series de 8-10 repeticiones con pausa de un segundo en la extensión.",
            whenNot: "Con dolor patelofemoral o tras un gran volumen de sentadillas y prensa con la rodilla irritada."
        ),
        make(
            keywords: ["sentadilla", "squat", "prensa", "leg press", "hack", "bulgaras", "bulgara", "zancada", "lunge", "subida al cajon", "step up"],
            primary: [.quads],
            secondary: [.glutes, .hamstrings, .adductors, .lowerBack],
            compound: true,
            straps: false,
            good: "El patrón de sentadilla con carga desarrolla cuádriceps y glúteo con el mayor estímulo sistémico y la mejor transferencia global de pierna.",
            bad: "Es muy demandante: la técnica se degrada con la fatiga y la lumbar o la rodilla absorben el fallo antes que el músculo objetivo.",
            when: "Al inicio de la sesión de pierna, en 6-8 repeticiones con descansos largos y la rodilla bien alineada.",
            whenNot: "Con fatiga acumulada, dolor lumbar o de rodilla, o como último ejercicio de una sesión ya larga."
        ),
        make(
            keywords: ["hip thrust", "empuje de cadera", "puente de gluteo", "glute bridge"],
            primary: [.glutes],
            secondary: [.hamstrings, .lowerBack],
            compound: true,
            straps: false,
            good: "Maximiza la tensión del glúteo en su rango de máxima contracción (extensión de cadera) con una demanda lumbar muy controlada.",
            bad: "El rango útil es corto y es fácil compensar con la lumbar o con los isquios si se empuja con los pies demasiado lejos.",
            when: "Como primer ejercicio de glúteo, en 6-8 repeticiones con pausa de un segundo arriba.",
            whenNot: "Con molestia en la cadera anterior o si no puedes mantener la pelvis neutra en la extensión."
        ),
        make(
            keywords: ["patada de gluteo", "patada gluteo", "glute kickback", "kickback de gluteo", "abduccion", "abductor"],
            primary: [.glutes],
            secondary: [.hamstrings],
            compound: false,
            straps: false,
            good: "Aísla la extensión o la abducción de cadera con poca fatiga general, útil para acumular volumen de glúteo al final de la sesión.",
            bad: "El recorrido es corto y la tensión se pierde al final; sin control lumbar es fácil arquear la espalda o compensar con el tensor de la fascia lata.",
            when: "Al final de la sesión de pierna o glúteo, 2-3 series de 8-10 repeticiones por lado.",
            whenNot: "Si la prioridad es fuerza o hipertrofia con carga alta: aquí el estímulo es limitado."
        ),
        make(
            keywords: ["talones", "gemelos", "calf", "soleo"],
            primary: [.calves],
            secondary: [],
            compound: false,
            straps: false,
            good: "Trabaja el tríceps sural con un rango completo y alta tolerancia al volumen; con la rodilla flexionada se prioriza el sóleo, con la rodilla extendida el gastrocnemio.",
            bad: "El recorrido es corto y muy fácil de rebotar: sin pausa arriba y sin bajar el talón el estímulo se pierde casi por completo.",
            when: "Al final de la sesión de pierna, 3-4 series de 8-10 repeticiones con pausa de un segundo en la contracción.",
            whenNot: "Con tendinopatía aquílea en fase irritada o justo antes de un ejercicio que necesite el tobillo estable."
        ),
        make(
            keywords: ["aductor", "aductores", "aduccion", "copenhagen"],
            primary: [.adductors],
            secondary: [.quads, .glutes],
            compound: false,
            straps: false,
            good: "Trabaja el aductor con control, clave para la estabilidad de cadera y para tolerar mejor la sentadilla y los cambios de dirección.",
            bad: "El rango se acorta si no se controla y es fácil cargar en exceso un músculo poco acostumbrado a la tensión directa.",
            when: "Como accesorio de pierna, 2-3 series de 8-10 repeticiones con progresión lenta semana a semana.",
            whenNot: "Con molestia inguinal aguda o sin haber calentado la cadera."
        )
    ]

    private static let armProfiles: [ExerciseKnowledgeProfile] = [
        make(
            keywords: ["curl en mancuerna", "curl con mancuerna", "curl mancuerna", "dumbbell curl"],
            primary: [.biceps],
            secondary: [.forearms],
            compound: false,
            straps: false,
            good: "El curl con mancuerna deja el brazo en el plano escapular y permite supinar de forma progresiva mientras trabaja cada lado por separado, corrigiendo desequilibrios.",
            bad: "Es fácil impulsar la mancuerna con el torso y, al no fijar la posición del codo, parte de la tensión se reparte con el deltoides anterior.",
            when: "Como primero o segundo ejercicio de bíceps, en 3-4 series de 8-10 repeticiones con tempo controlado.",
            whenNot: "Con dolor de codo en supinación forzada o si necesitas mover la máxima carga: la barra aporta más estabilidad."
        ),
        make(
            keywords: ["spider curl", "curl arana"],
            primary: [.biceps],
            secondary: [.forearms],
            compound: false,
            straps: false,
            good: "Fija el húmero en posición vertical y concentra el pico de tensión en la flexión máxima, donde el bíceps está más acortado.",
            bad: "El rango de estiramiento es mínimo, así que aporta menos estímulo en longitud larga y limita la ganancia global si es el único curl.",
            when: "Al final del trabajo de bíceps para acumular tensión mecánica con cargas moderadas.",
            whenNot: "Como único ejercicio de bíceps o con molestia en el tendón distal del codo."
        ),
        make(
            keywords: ["curl predicador", "preacher curl", "curl scott"],
            primary: [.biceps],
            secondary: [.forearms],
            compound: false,
            straps: false,
            good: "El banco predicador elimina el balanceo y aísla el bíceps con una gran tensión en la porción corta durante la flexión.",
            bad: "La fase de estiramiento queda muy cargada y es la posición de mayor riesgo para el tendón distal si se baja sin control.",
            when: "A mitad del trabajo de bíceps, en 8-10 repeticiones con excéntrica lenta.",
            whenNot: "Con antecedentes de molestia en el codo o tendinitis distal del bíceps."
        ),
        make(
            keywords: ["curl martillo", "hammer curl", "curl alterno", "curl neutro"],
            primary: [.biceps],
            secondary: [.forearms],
            compound: false,
            straps: false,
            good: "El agarre neutro reparte el trabajo entre bíceps y braquial, añadiendo grosor al brazo con menos estrés en la muñeca que el curl supinado.",
            bad: "Al mantener el agarre neutro se pierde parte del estímulo específico de la porción corta del bíceps y se carga menos el pico de contracción.",
            when: "Después del curl supinado, en 3 series de 8-10 repeticiones como trabajo complementario.",
            whenNot: "Si el objetivo es maximizar el bíceps en supinación o hay molestia en el codo."
        ),
        make(
            keywords: ["curl de muneca", "curl muneca", "curl invertido", "antebrazo", "forearm", "wrist curl", "farmer"],
            primary: [.forearms],
            secondary: [.biceps],
            compound: false,
            straps: false,
            good: "Refuerza flexores y extensores del antebrazo y mejora el agarre, lo que se traduce en mejor rendimiento en remos, dominadas y peso muerto.",
            bad: "El recorrido es corto y aporta poco a la hipertrofia visible del antebrazo si solo se trabaja una de las dos funciones de la muñeca.",
            when: "Al final de la sesión, 2 series de 8-10 repeticiones con pausa breve.",
            whenNot: "Con epicondilitis, molestia de muñeca o después de un trabajo de agarre ya muy exigente."
        ),
        make(
            keywords: ["curl"],
            primary: [.biceps],
            secondary: [.forearms],
            compound: false,
            straps: false,
            good: "Es el estímulo directo más eficiente para el bíceps: la flexión con el brazo en el plano escapular permite cargar tanto la porción corta como la larga.",
            bad: "Con barra recta se fuerza la supinación y puede molestar la muñeca; además es fácil compensar con balanceo del torso y perder tensión.",
            when: "Al inicio del trabajo de bíceps, 3-4 series de 8-10 repeticiones con tempo controlado.",
            whenNot: "Con dolor de muñeca o codo, o al final del entreno cuando el agarre ya está fatigado."
        ),
        make(
            keywords: ["pushdown", "extension de triceps", "extension triceps", "triceps", "press frances", "skull", "tras nuca", "patada de triceps", "kickback"],
            primary: [.triceps],
            secondary: [.forearms],
            compound: false,
            straps: false,
            good: "Aísla el tríceps con tensión constante y permite trabajar alto volumen cerca del fallo sin apenas fatiga sistémica.",
            bad: "El cable favorece el pico de tensión en la extensión y relaja el estiramiento; con cargas excesivas se compensa con hombro y torso.",
            when: "Al final del entreno de empuje para completar el volumen de tríceps con 2-3 series de 8-10 repeticiones.",
            whenNot: "Con dolor de codo en extensión forzada o si buscas el estímulo del tríceps largo estirado, que pide trabajo por encima de la cabeza."
        )
    ]

    private static let cardioAndIsometricProfiles: [ExerciseKnowledgeProfile] = [
        make(
            keywords: ["bicicleta", "bici estatica", "spinning", "bike"],
            primary: [.cardio],
            secondary: [.quads, .glutes, .calves],
            compound: false,
            straps: false,
            good: "Trabajo aerobio de bajo impacto con la cadera apoyada: permite mantener un pulso estable durante muchos minutos y sumar capacidad cardiovascular sin castigar rodillas ni lumbares.",
            bad: "El asiento fijo y la postura mantenida pueden cargar la lumbar y el cuádriceps si la altura y la distancia al manillar no están bien ajustadas.",
            when: "Al final de la sesión o en un día aparte, 20-40 minutos a un pulso constante que te deje hablar con esfuerzo.",
            whenNot: "Si el objetivo inmediato es la fuerza de pierna: hazlo después de las series pesadas o en otro momento del día."
        ),
        make(
            keywords: ["cinta de correr", "cinta", "treadmill", "correr en cinta"],
            primary: [.cardio],
            secondary: [.quads, .hamstrings, .calves],
            compound: false,
            straps: false,
            good: "Permite correr o caminar con inclinación controlada y ritmo fijo, la forma más simple de acumular volumen aerobio y gasto energético medible.",
            bad: "El impacto repetido sobre el asfalto de la cinta castiga rodilla y tobillo, y correr agarrado a los pasamanos desvirtúa la lectura del esfuerzo.",
            when: "Como bloque de cardio al final del entreno, 20-30 minutos en zona 2 o con inclinación y caminata rápida para proteger las articulaciones.",
            whenNot: "Con molestias activas de rodilla, tibia o planta del pie, o justo antes de una sesión de pierna pesada."
        ),
        make(
            keywords: ["escaleras", "escalador", "stair", "stepmill", "subir escaleras"],
            primary: [.cardio],
            secondary: [.quads, .glutes, .calves],
            compound: false,
            straps: false,
            good: "Combina demanda cardiovascular y trabajo concéntrico de glúteo y cuádriceps con un impacto mínimo, así que rinde mucho en poco tiempo.",
            bad: "Es exigente: el pulso sube rápido y con mala postura el peso cae en la lumbar o en el tendón de Aquiles en lugar de en la cadera.",
            when: "En bloques cortos de 10-20 minutos al final del entreno, con el torso alto y sin apoyarte en los pasamanos.",
            whenNot: "Con el pulso ya muy alto por la sesión de fuerza, molestia aquílea o si no puedes mantener el torso erguido."
        ),
        make(
            keywords: ["maquina de remar", "remo ergometro", "remo indoor", "ergometro", "rowing machine", "rower"],
            primary: [.cardio],
            secondary: [.upperBack, .lats, .quads, .biceps],
            compound: false,
            straps: false,
            good: "El remo ergómetro reparte el esfuerzo entre piernas, tronco y espalda con un patrón completo y bajo impacto, ideal para cardio sin castigar las rodillas.",
            bad: "La técnica manda: si tiras con los brazos antes de empujar con las piernas, la lumbar absorbe la carga y el rendimiento cae en picado.",
            when: "En bloques de 10-20 minutos al final de la sesión o como intervalo suave en días de descanso activo.",
            whenNot: "Con fatiga lumbar acumulada o sin controlar la secuencia piernas-tronco-brazos."
        ),
        make(
            keywords: ["plancha lateral", "side plank"],
            primary: [.abs],
            secondary: [.glutes, .upperBack],
            compound: false,
            straps: false,
            good: "Trabaja la anti-flexión lateral del tronco y el cuadrado lumbar con el glúteo medio estabilizando la cadera, un patrón que la plancha frontal no cubre.",
            bad: "Si la cadera cae o el hombro se hunde, la posición deja de ser isométrica y el estímulo se reparte mal entre lumbar y cuello.",
            when: "Al final de la sesión de core, 2-3 series de 20-45 segundos por lado con la cadera alta.",
            whenNot: "Con molestia de hombro en apoyo o de cadera en la posición lateral."
        ),
        make(
            keywords: ["plancha frontal", "plancha abdominal", "plancha isometrica", "front plank", "plancha"],
            primary: [.abs],
            secondary: [.shoulder, .glutes, .lowerBack],
            compound: false,
            straps: false,
            good: "Isométrico de anti-extensión que enseña al core a mantener la pelvis neutra bajo tensión, justo lo que necesita la lumbar en sentadilla y peso muerto.",
            bad: "Se convierte en un concurso de aguante: si la cadera sube o se hunde, el abdomen deja de trabajar y la carga pasa a la lumbar y al hombro.",
            when: "Al final del entreno o como calentamiento, 2-4 series de 30-60 segundos con el glúteo apretado y la respiración controlada.",
            whenNot: "Con dolor lumbar en extensión o de hombro en apoyo prolongado; en ese caso usa una variante con rodillas apoyadas."
        ),
        make(
            keywords: ["hollow", "hollow hold", "hollow body"],
            primary: [.abs],
            secondary: [.lowerBack],
            compound: false,
            straps: false,
            good: "Mantiene el recto abdominal en acortamiento con la pelvis retrovertida, un isométrico que transfiere muy bien a dominadas, fondos y ejercicios gimnásticos.",
            bad: "Exige mucha conciencia de la pelvis: si la lumbar se arquea, el abdomen deja de trabajar y la carga se concentra en la columna.",
            when: "Al final del core, 3 series de 20-40 segundos con la lumbar pegada al suelo.",
            whenNot: "Con dolor lumbar al apoyar la espalda o si aún no puedes mantener la pelvis neutra con las piernas extendidas."
        ),
        make(
            keywords: ["dead bug", "deadbug"],
            primary: [.abs],
            secondary: [.lowerBack, .glutes],
            compound: false,
            straps: false,
            good: "Anti-extensión con movimiento de brazos y piernas: entrena al core para estabilizar la pelvis mientras las extremidades se mueven, algo que la plancha estática no cubre.",
            bad: "Si la lumbar se despega o el ritmo es rápido, el ejercicio pierde sentido y se convierte en un movimiento de cadera sin control abdominal.",
            when: "Como calentamiento del core o al final de la sesión, 2-3 series de 8-12 repeticiones por lado con tempo lento.",
            whenNot: "Con dolor lumbar agudo o si no puedes mantener la zona lumbar en contacto con el suelo."
        ),
        make(
            keywords: ["bird dog", "birddog"],
            primary: [.abs],
            secondary: [.lowerBack, .glutes, .upperBack],
            compound: false,
            straps: false,
            good: "Coordina extensión de cadera y de hombro contralaterales contra la rotación del tronco, un patrón de estabilidad muy útil para proteger la lumbar.",
            bad: "Es fácil arquear la lumbar al levantar la pierna o perder la pelvis neutra, y entonces el ejercicio se queda en un movimiento de falso equilibrio.",
            when: "Como calentamiento o cierre de sesión, 2-3 series de 8-12 repeticiones por lado con pausa de un segundo arriba.",
            whenNot: "Con dolor lumbar irradiado o si no puedes mantener la pelvis estable al extender la pierna."
        )
    ]

    private static let coreProfiles: [ExerciseKnowledgeProfile] = [
        make(
            keywords: ["crunch", "abdominales", "plancha", "elevacion de piernas", "rueda abdominal", "ab wheel", "core"],
            primary: [.abs],
            secondary: [.lowerBack],
            compound: false,
            straps: false,
            good: "Trabaja la flexión y la anti-extensión del tronco con un coste sistémico bajo, útil para reforzar el core sin interferir con el resto de la sesión.",
            bad: "El rango es corto y es fácil tirar del cuello o usar inercia; sin control del tempo el estímulo real es muy bajo.",
            when: "Al final de cualquier sesión, 2-3 series de 8-10 repeticiones o isométricos de 30-45 segundos.",
            whenNot: "Con dolor cervical o lumbar agudo, o justo antes de levantamientos pesados que necesitan el core fresco."
        )
    ]

    private static let allProfiles: [ExerciseKnowledgeProfile] =
        specificProfiles + cardioAndIsometricProfiles + pressProfiles + pullProfiles + legProfiles + armProfiles + coreProfiles
}
