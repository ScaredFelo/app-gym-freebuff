import Foundation

/// Grupos musculares y músculos usados por la base de conocimiento
/// biomecánica, el mapa anatómico y la gráfica de volumen.
///
/// El deltoides es **un único músculo** con tres porciones anatómicas:
/// anterior (clavicular), lateral (acromial) y posterior (espinal). Las tres
/// comparten la identidad de grupo `.shoulder`, que es también la categoría con
/// la que se registra el hombro cuando participa como músculo secundario.
///
/// Los `rawValue` se guardan en SwiftData, por lo que los valores antiguos se
/// resuelven con `mappedValue(for:)`.
public enum MuscleGroup: String, Codable, CaseIterable, Sendable, Identifiable {
    case chest = "Pecho"
    case upperBack = "Espalda alta / Trapecio"
    case lats = "Dorsal ancho"
    case lowerBack = "Lumbar"

    /// Hombro completo: el deltoides entendido como un único músculo. Es la
    /// identidad que agrupa las tres porciones y la categoría de las series
    /// secundarias del hombro.
    case shoulder = "Hombro"
    /// Porción clavicular del deltoides.
    case deltoidAnterior = "Deltoides anterior"
    /// Porción acromial del deltoides.
    case deltoidLateral = "Deltoides lateral"
    /// Porción espinal del deltoides.
    case deltoidPosterior = "Deltoides posterior"

    case biceps = "Bíceps"
    case triceps = "Tríceps"
    case forearms = "Antebrazos"
    case abs = "Abdominales / Core"
    case quads = "Cuádriceps"
    case hamstrings = "Isquiotibiales"
    case glutes = "Glúteos"
    case adductors = "Aductores"
    case calves = "Gemelos"
    case cardio = "Cardio"

    public var id: String { rawValue }

    /// Nombre compacto para chips, filtros y leyendas.
    public var shortName: String {
        switch self {
        case .chest:
            return "Pecho"
        case .upperBack:
            return "Trapecio"
        case .lats:
            return "Dorsal"
        case .lowerBack:
            return "Lumbar"
        case .shoulder:
            return "Hombro"
        case .deltoidAnterior:
            return "Delt. anterior"
        case .deltoidLateral:
            return "Delt. lateral"
        case .deltoidPosterior:
            return "Delt. posterior"
        case .biceps:
            return "Bíceps"
        case .triceps:
            return "Tríceps"
        case .forearms:
            return "Antebrazo"
        case .abs:
            return "Core"
        case .quads:
            return "Cuádriceps"
        case .hamstrings:
            return "Isquios"
        case .glutes:
            return "Glúteos"
        case .adductors:
            return "Aductores"
        case .calves:
            return "Gemelos"
        case .cardio:
            return "Cardio"
        }
    }

    // MARK: - Jerarquía del deltoides

    /// `true` para las tres porciones del deltoides.
    public var isDeltoidSubdivision: Bool {
        switch self {
        case .deltoidAnterior, .deltoidLateral, .deltoidPosterior:
            return true
        default:
            return false
        }
    }

    /// Grupo muscular anatómico al que pertenece el valor. Las tres porciones
    /// del deltoides devuelven `.shoulder`: son un solo músculo. El resto de
    /// grupos es su propio grupo, así que su comportamiento no cambia.
    public var anatomicalGroup: MuscleGroup {
        return isDeltoidSubdivision ? .shoulder : self
    }

    /// `true` si el valor pertenece al hombro, ya sea la identidad general o
    /// una de sus porciones.
    public var isShoulder: Bool {
        return anatomicalGroup == .shoulder
    }

    /// Las tres porciones del deltoides, en orden anatómico.
    public static let deltoidSubdivisions: [MuscleGroup] = [
        .deltoidAnterior,
        .deltoidLateral,
        .deltoidPosterior
    ]

    /// Categorías que forman la fila única de hombro en la gráfica de Progreso:
    /// las tres porciones y el trabajo general del hombro.
    public static let shoulderRowCategories: [MuscleGroup] = deltoidSubdivisions + [.shoulder]

    /// Filas de la gráfica de volumen. El hombro ocupa una sola fila: las
    /// porciones se representan dentro de ella y nunca como filas propias.
    public static let progressRows: [MuscleGroup] = allCases.filter { (group: MuscleGroup) -> Bool in
        return !group.isDeltoidSubdivision
    }

    /// Valores que pueden elegirse como músculo principal. El hombro se elige
    /// siempre por porción: la identidad general solo describe participación
    /// secundaria o el análisis del músculo completo.
    public static let primarySelectionCases: [MuscleGroup] = allCases.filter { (group: MuscleGroup) -> Bool in
        return group != .shoulder
    }

    /// Valores que pueden elegirse como músculo secundario. El hombro no se
    /// subdivide cuando es secundario.
    public static let secondarySelectionCases: [MuscleGroup] = allCases.filter { (group: MuscleGroup) -> Bool in
        return !group.isDeltoidSubdivision
    }

    // MARK: - Normalización

    /// Normaliza una lista de músculos principales: como máximo una porción del
    /// deltoides por ejercicio y nunca una porción junto a la identidad general.
    /// La primera entrada del hombro decide; el resto se descarta para que una
    /// serie no pueda contabilizarse dos veces.
    public static func normalizedPrimaryList(_ groups: [MuscleGroup]) -> [MuscleGroup] {
        var result: [MuscleGroup] = []
        var hasShoulderEntry: Bool = false

        for group in groups {
            if group.isShoulder {
                guard !hasShoulderEntry else { continue }
                hasShoulderEntry = true
            }
            guard !result.contains(group) else { continue }
            result.append(group)
        }

        return result
    }

    /// Normaliza una lista de músculos secundarios: el hombro se agrupa siempre
    /// bajo su identidad general y se descarta cualquier músculo que ya sea
    /// principal, comparando por identidad anatómica (no por nombre).
    public static func normalizedSecondaryList(
        _ groups: [MuscleGroup],
        excluding primary: [MuscleGroup]
    ) -> [MuscleGroup] {
        let primaryIdentities: Set<MuscleGroup> = Set(primary.map { (group: MuscleGroup) -> MuscleGroup in
            return group.anatomicalGroup
        })

        var result: [MuscleGroup] = []
        for group in groups {
            let normalized: MuscleGroup = group.isShoulder ? .shoulder : group
            guard !primaryIdentities.contains(normalized.anatomicalGroup) else { continue }
            guard !result.contains(normalized) else { continue }
            result.append(normalized)
        }

        return result
    }

    /// Identidad con la que los análisis de recuperación y fatiga agrupan el
    /// trabajo muscular: las tres porciones del deltoides cuentan como hombro.
    /// Los valores desconocidos se conservan tal cual para no perder datos.
    public static func analysisIdentityRawValue(for storedRawValue: String) -> String {
        guard let group: MuscleGroup = mappedValue(for: storedRawValue) else { return storedRawValue }
        return group.anatomicalGroup.rawValue
    }

    // MARK: - Compatibilidad con valores guardados

    /// Devuelve el grupo equivalente al valor guardado o `nil` si no existe.
    /// Acepta los nombres actuales, los antiguos (`"Espalda"`, `"Hombros"`,
    /// `"Biceps"`, etc.) y los dos deltoides del modelo anterior.
    public static func mappedValue(for storedRawValue: String) -> MuscleGroup? {
        if let direct: MuscleGroup = MuscleGroup(rawValue: storedRawValue) {
            return direct
        }

        switch storedRawValue {
        case "Pecho":
            return .chest
        case "Espalda":
            return .upperBack
        // Valores anteriores a las tres porciones del deltoides.
        case "Hombros":
            return .shoulder
        case "Deltoides anterior / lateral":
            return .deltoidAnterior
        // Tokens del catálogo de ejercicios, por si llegan guardados como
        // clasificación de un ejercicio o de una rutina compartida.
        case "Hombro anterior", "Deltoides frontal":
            return .deltoidAnterior
        case "Hombro lateral", "Deltoides medio":
            return .deltoidLateral
        case "Hombro posterior", "Deltoides espinal":
            return .deltoidPosterior
        case "Biceps":
            return .biceps
        case "Triceps":
            return .triceps
        case "Cuadriceps":
            return .quads
        case "Isquios":
            return .hamstrings
        case "Gemelos":
            return .calves
        case "Abdominales":
            return .abs
        case "Gluteos":
            return .glutes
        default:
            return nil
        }
    }

    /// Compatibilidad con los valores guardados por versiones anteriores.
    public static func fromStoredRawValue(_ storedRawValue: String) -> MuscleGroup {
        return mappedValue(for: storedRawValue) ?? .chest
    }

    // MARK: - Procedencia de la clasificación

    /// `rawValue` con el que se guardaba el músculo antes de que el deltoides
    /// tuviera tres porciones. La interfaz antigua solo podía escribir
    /// «Deltoides anterior / lateral», así que ese texto no permite saber qué
    /// porción eligió el usuario: es ambiguo por naturaleza.
    public var legacyRawValue: String {
        switch self {
        case .shoulder, .deltoidAnterior, .deltoidLateral:
            return "Deltoides anterior / lateral"
        case .deltoidPosterior:
            return "Deltoides posterior"
        default:
            return rawValue
        }
    }

    /// Valores que solo podían escribirse antes de la reestructuración del
    /// hombro. Si una lista guardada los contiene, viene de la versión anterior
    /// y no puede ser una elección hecha con la interfaz actual.
    public static let legacyOnlyShoulderRawValues: Set<String> = [
        "Deltoides anterior / lateral",
        "Hombros"
    ]

    /// Firma heredada de una lista: colapsa las tres porciones en los dos
    /// valores antiguos para poder compararla con lo que la app guardaba antes
    /// de existir el deltoides lateral.
    public static func legacySignature(_ groups: [MuscleGroup]) -> Set<String> {
        return Set(groups.map { (group: MuscleGroup) -> String in
            return group.legacyRawValue
        })
    }

    /// `true` si el texto serializado contiene un valor que solo existía antes
    /// de la reestructuración del hombro.
    public static func usesLegacyShoulderEncoding(_ storedRawValue: String) -> Bool {
        guard !storedRawValue.isEmpty else { return false }

        return storedRawValue
            .components(separatedBy: "|")
            .contains { (token: String) -> Bool in
                return legacyOnlyShoulderRawValues.contains(
                    token.trimmingCharacters(in: .whitespaces)
                )
            }
    }

    // MARK: - Listas serializadas

    /// Decodifica una lista guardada en un único `String` separado por `|`.
    public static func decodeList(_ storedRawValue: String) -> [MuscleGroup] {
        guard !storedRawValue.isEmpty else { return [] }

        var result: [MuscleGroup] = []
        for token in storedRawValue.components(separatedBy: "|") {
            let trimmed: String = token.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            guard let group: MuscleGroup = mappedValue(for: trimmed) else { continue }
            guard !result.contains(group) else { continue }
            result.append(group)
        }
        return result
    }

    /// Serializa una lista de grupos musculares para guardarla en SwiftData.
    public static func encodeList(_ groups: [MuscleGroup]) -> String {
        let values: [String] = groups.map { (group: MuscleGroup) -> String in
            return group.rawValue
        }
        return values.joined(separator: "|")
    }
}
