import SwiftUI
import PhotosUI
import UIKit
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Carga eficiente de imágenes

/// Lectura y decodificación de miniaturas fuera del hilo principal.
///
/// La galería no carga los originales completos: pide una miniatura con un
/// tamaño máximo y la decodifica con ImageIO. El archivo se lee a través de
/// `PhysicalProgressPhotoStorageService`, nunca con una ruta construida en la
/// vista.
enum PhysicalProgressImageLoader {
    static let cache: NSCache<NSString, UIImage> = NSCache<NSString, UIImage>()

    /// Proporciones ya conocidas, por nombre de archivo. Permiten que una
    /// celda masonry nazca con la altura correcta al volver a la galería sin
    /// leer otra vez la cabecera de la imagen.
    private static let aspectRatioCache: NSCache<NSString, NSNumber> = NSCache<NSString, NSNumber>()

    static func cachedAspectRatio(fileName: String) -> CGFloat? {
        guard let stored: NSNumber = aspectRatioCache.object(forKey: fileName as NSString) else {
            return nil
        }
        let ratio: CGFloat = CGFloat(stored.doubleValue)
        guard ratio.isFinite, ratio > 0.0 else { return nil }
        return ratio
    }

    static func storeAspectRatio(_ ratio: CGFloat, fileName: String) {
        guard ratio.isFinite, ratio > 0.0 else { return }
        aspectRatioCache.setObject(NSNumber(value: Double(ratio)), forKey: fileName as NSString)
    }

    /// Caja de transporte para una `UIImage` recién decodificada.
    ///
    /// La imagen se construye dentro de la tarea de fondo, no se muta después y
    /// solo se entrega al `MainActor` para mostrarla. Así la decodificación no
    /// se hace en el hilo principal y no se comparte una imagen mutable entre
    /// tareas.
    private struct SendableImage: @unchecked Sendable {
        let image: UIImage
    }

    @MainActor
    static func image(
        rootDirectory: URL,
        fileName: String,
        maxPixelSize: CGFloat
    ) async throws -> UIImage? {
        let boxed: SendableImage? = try await Task.detached(priority: .userInitiated) {
            let service: PhysicalProgressPhotoStorageService = PhysicalProgressPhotoStorageService(
                rootDirectory: rootDirectory
            )
            let data: Data = try service.loadData(fileName: fileName)
            return PhysicalProgressImageLoader.boxedThumbnail(
                from: data,
                maxPixelSize: maxPixelSize
            )
        }.value
        return boxed?.image
    }

    private static func boxedThumbnail(
        from data: Data,
        maxPixelSize: CGFloat
    ) -> SendableImage? {
        guard let decoded: UIImage = thumbnail(from: data, maxPixelSize: maxPixelSize) else {
            return nil
        }
        return SendableImage(image: decoded)
    }

    static func thumbnail(from data: Data, maxPixelSize: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(80.0, maxPixelSize)
        ]

        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: image)
    }

    static func cacheKey(fileName: String, maxPixelSize: CGFloat) -> NSString {
        return "\(fileName)-\(Int(maxPixelSize))" as NSString
    }
}

/// Imagen de una fotografía almacenada, con marcador de carga y de error.
struct PhysicalProgressPhotoImage: View {
    let fileName: String
    let storage: PhysicalProgressPhotoStorageService?
    let maxPixelSize: CGFloat
    let contentMode: ContentMode
    /// Comunicación opcional del tamaño ya decodificado. La galería masonry la
    /// usa para fijar la altura de la celda sin cargar el original.
    var onImageSize: ((CGSize) -> Void)? = nil

    @State private var image: UIImage?
    @State private var didFail: Bool = false
    @State private var loadedKey: String?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else if didFail {
                VStack(spacing: 5.0) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.system(size: 22.0, weight: .semibold))
                        .foregroundStyle(EndfieldPalette.accentRed)

                    Text("NO DISPONIBLE")
                        .font(EndfieldFont.label(7.0))
                        .tracking(0.8)
                        .foregroundStyle(EndfieldPalette.textSecondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(EndfieldPalette.bgElevated)
            } else {
                ProgressView()
                    .tint(EndfieldPalette.accentCyan)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(EndfieldPalette.bgElevated)
            }
        }
        .task(id: loadKey) {
            await load()
        }
        .accessibilityLabel(didFail ? "Fotografía no disponible" : "Fotografía")
    }

    /// La clave incluye el nombre del archivo para que una sustitución vuelva a
    /// cargar la miniatura aunque el identificador de la fotografía no cambie.
    private var loadKey: String {
        return "\(fileName)-\(Int(maxPixelSize))"
    }

    private func load() async {
        // Al sustituir una fotografía, el UUID se conserva y el nombre del
        // archivo cambia. Sin este reinicio, `image` seguiría siendo la imagen
        // anterior y la galería mostraría el contenido antiguo.
        if loadedKey != loadKey {
            loadedKey = loadKey
            image = nil
            didFail = false
        }

        guard image == nil, !didFail else { return }
        guard let rootDirectory: URL = storage?.rootDirectory else {
            didFail = true
            return
        }

        let key: NSString = PhysicalProgressImageLoader.cacheKey(
            fileName: fileName,
            maxPixelSize: maxPixelSize
        )
        if let cached: UIImage = PhysicalProgressImageLoader.cache.object(forKey: key) {
            image = cached
            report(cached)
            return
        }

        do {
            let decoded: UIImage? = try await PhysicalProgressImageLoader.image(
                rootDirectory: rootDirectory,
                fileName: fileName,
                maxPixelSize: maxPixelSize
            )
            guard let decoded else {
                didFail = true
                return
            }
            PhysicalProgressImageLoader.cache.setObject(decoded, forKey: key)
            image = decoded
            report(decoded)
        } catch {
            didFail = true
        }
    }

    /// Guarda la proporción para futuras celdas y avisa a la galería. La talla
    /// se lee de la miniatura ya orientada, no del archivo original.
    private func report(_ image: UIImage) {
        let size: CGSize = image.size
        guard size.width > 0.0, size.height > 0.0 else { return }
        PhysicalProgressImageLoader.storeAspectRatio(size.width / size.height, fileName: fileName)
        onImageSize?(size)
    }
}

// MARK: - Selector de categoría

struct PhysicalProgressCategoryPicker: View {
    @Binding var selection: PhysicalProgressPhotoCategory

    private let columns: [GridItem] = Array(
        repeating: GridItem(.flexible(), spacing: 4.0),
        count: 4
    )

    var body: some View {
        LazyVGrid(columns: columns, spacing: 4.0) {
            ForEach(PhysicalProgressPhotoCategory.allCases) { (category: PhysicalProgressPhotoCategory) in
                Button {
                    selection = category
                } label: {
                    Text(category.title)
                        .font(EndfieldFont.label(7.5, weight: .bold))
                        .tracking(0.5)
                        .foregroundStyle(
                            selection == category
                                ? EndfieldPalette.bgPrimary
                                : EndfieldPalette.textSecondary
                        )
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7.0)
                        .background(
                            ChamferedRectangle(cut: EndfieldMetrics.cellCut)
                                .fill(
                                    selection == category
                                        ? EndfieldPalette.accentYellow
                                        : EndfieldPalette.bgElevated
                                )
                        )
                        .overlay {
                            ChamferedRectangle(cut: EndfieldMetrics.cellCut)
                                .stroke(
                                    selection == category
                                        ? EndfieldPalette.accentYellow
                                        : EndfieldPalette.borderSubtle,
                                    lineWidth: 1.0
                                )
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == category ? .isSelected : [])
            }
        }
    }
}

// MARK: - Alertas de la incorporación de fotografías

struct PhysicalProgressPhotoAlert: Identifiable {
    let id: UUID = UUID()
    let title: String
    let message: String
    let offersSettings: Bool

    init(title: String, message: String, offersSettings: Bool = false) {
        self.title = title
        self.message = message
        self.offersSettings = offersSettings
    }
}

// MARK: - Autorización de cámara

enum PhysicalProgressCameraAuthorization {
    static func request() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                AVCaptureDevice.requestAccess(for: .video) { granted in
                    continuation.resume(returning: granted)
                }
            }
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }
}

// MARK: - Cámara nativa

/// Cámara de fotografía del sistema. Se presenta solo después de comprobar que
/// el dispositivo tiene cámara y que el usuario ha autorizado el acceso.
struct PhysicalProgressCameraPicker: UIViewControllerRepresentable {
    let onImage: (UIImage) -> Void

    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator {
        return Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker: UIImagePickerController = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        private let parent: PhysicalProgressCameraPicker

        init(parent: PhysicalProgressCameraPicker) {
            self.parent = parent
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image: UIImage = info[.originalImage] as? UIImage {
                parent.onImage(image)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}

// MARK: - Incorporar una fotografía

/// Hoja común para elegir categoría y origen de una fotografía.
///
/// `PhotosPicker` no requiere la clave `NSPhotoLibraryUsageDescription` porque
/// el usuario elige la imagen en un selector del sistema. La cámara sí necesita
/// `NSCameraUsageDescription`, declarada en `Info.plist`.
struct PhysicalProgressAddPhotoSheet: View {
    let onPhoto: (Data, String, PhysicalProgressPhotoCategory) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var category: PhysicalProgressPhotoCategory = .frontal
    @State private var pickerItem: PhotosPickerItem?
    @State private var showCamera: Bool = false
    @State private var isLoadingLibrary: Bool = false
    @State private var alert: PhysicalProgressPhotoAlert?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14.0) {
                HazardStripeBar(height: 5.0)

                HStack(alignment: .top, spacing: 8.0) {
                    VStack(alignment: .leading, spacing: 3.0) {
                        Text("BIO.04 // NUEVA FOTOGRAFÍA")
                            .font(EndfieldFont.label(9.0))
                            .tracking(1.0)
                            .foregroundStyle(EndfieldPalette.accentYellow)

                        Text("ELIGE CATEGORÍA Y ORIGEN")
                            .font(EndfieldFont.mono(10.0, weight: .semibold))
                            .foregroundStyle(EndfieldPalette.textSecondary)
                    }

                    Spacer(minLength: 6.0)

                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12.0, weight: .bold))
                    }
                    .buttonStyle(EndfieldSquareButtonStyle(size: 30.0))
                    .accessibilityLabel("Cerrar")
                }

                VStack(alignment: .leading, spacing: 6.0) {
                    Text("CATEGORÍA")
                        .font(EndfieldFont.label(8.0))
                        .tracking(1.0)
                        .foregroundStyle(EndfieldPalette.textSecondary)

                    PhysicalProgressCategoryPicker(selection: $category)
                }

                VStack(spacing: 8.0) {
                    Button {
                        requestCamera()
                    } label: {
                        sourceLabel(
                            symbol: "camera",
                            title: "CÁMARA",
                            subtitle: "Hacer una fotografía ahora"
                        )
                    }
                    .buttonStyle(EndfieldSecondaryButtonStyle(fullWidth: true, tint: EndfieldPalette.accentYellow))
                    .disabled(isLoadingLibrary)

                    PhotosPicker(
                        selection: $pickerItem,
                        matching: .images,
                        photoLibrary: .shared()
                    ) {
                        sourceLabel(
                            symbol: "photo.on.rectangle",
                            title: "BIBLIOTECA",
                            subtitle: "Elegir una imagen de Fotos"
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(isLoadingLibrary)
                }

                if isLoadingLibrary {
                    HStack(spacing: 6.0) {
                        ProgressView()
                            .tint(EndfieldPalette.accentCyan)
                        Text("LEYENDO LA IMAGEN...")
                            .font(EndfieldFont.label(8.0))
                            .tracking(0.8)
                            .foregroundStyle(EndfieldPalette.textSecondary)
                    }
                }

                Text("La imagen se guarda en el almacenamiento privado de AppGym. No se envía a ningún servicio externo.")
                    .font(EndfieldFont.mono(8.0))
                    .foregroundStyle(EndfieldPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16.0)
        }
        .background(EndfieldPalette.bgPrimary)
        .preferredColorScheme(.dark)
        .onChange(of: pickerItem) { (_, item: PhotosPickerItem?) in
            loadLibraryItem(item)
        }
        .fullScreenCover(isPresented: $showCamera) {
            PhysicalProgressCameraPicker { (image: UIImage) in
                guard let data: Data = image.jpegData(compressionQuality: 0.9), !data.isEmpty else {
                    alert = PhysicalProgressPhotoAlert(
                        title: "IMAGEN NO VÁLIDA",
                        message: "No se ha podido preparar la fotografía de la cámara."
                    )
                    return
                }
                onPhoto(data, "jpg", category)
                dismiss()
            }
            .ignoresSafeArea()
        }
        .alert(item: $alert) { (alert: PhysicalProgressPhotoAlert) in
            if alert.offersSettings {
                return Alert(
                    title: Text(alert.title),
                    message: Text(alert.message),
                    primaryButton: .default(Text("Abrir Ajustes")) {
                        openSettings()
                    },
                    secondaryButton: .cancel(Text("Cancelar"))
                )
            }
            return Alert(
                title: Text(alert.title),
                message: Text(alert.message),
                dismissButton: .default(Text("Entendido"))
            )
        }
    }

    private func sourceLabel(symbol: String, title: String, subtitle: String) -> some View {
        HStack(spacing: 9.0) {
            Image(systemName: symbol)
                .font(.system(size: 16.0, weight: .semibold))
                .frame(width: 24.0)

            VStack(alignment: .leading, spacing: 2.0) {
                Text(title)
                    .font(EndfieldFont.label(9.0))
                    .tracking(0.8)

                Text(subtitle)
                    .font(EndfieldFont.mono(8.0))
                    .foregroundStyle(EndfieldPalette.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }

            Spacer(minLength: 0.0)
        }
        .contentShape(Rectangle())
    }

    private func requestCamera() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            alert = PhysicalProgressPhotoAlert(
                title: "CÁMARA NO DISPONIBLE",
                message: "Este dispositivo no tiene una cámara disponible. Puedes elegir una imagen de la biblioteca."
            )
            return
        }

        Task { @MainActor in
            let granted: Bool = await PhysicalProgressCameraAuthorization.request()
            if granted {
                showCamera = true
            } else {
                alert = PhysicalProgressPhotoAlert(
                    title: "ACCESO A CÁMARA DENEGADO",
                    message: "AppGym no puede usar la cámara. Puedes activar el permiso en Ajustes o elegir una imagen de la biblioteca.",
                    offersSettings: true
                )
            }
        }
    }

    private func loadLibraryItem(_ item: PhotosPickerItem?) {
        guard let item else { return }
        isLoadingLibrary = true

        Task { @MainActor in
            do {
                guard let data: Data = try await item.loadTransferable(type: Data.self),
                      !data.isEmpty else {
                    isLoadingLibrary = false
                    alert = PhysicalProgressPhotoAlert(
                        title: "IMAGEN NO VÁLIDA",
                        message: "No se ha podido leer la imagen seleccionada."
                    )
                    pickerItem = nil
                    return
                }

                let fileExtension: String = item.supportedContentTypes
                    .first?
                    .preferredFilenameExtension ?? "jpg"
                isLoadingLibrary = false
                onPhoto(data, fileExtension, category)
                dismiss()
            } catch {
                isLoadingLibrary = false
                pickerItem = nil
                alert = PhysicalProgressPhotoAlert(
                    title: "NO SE PUDO LEER LA IMAGEN",
                    message: "La imagen de Fotos no se ha podido cargar. Inténtalo de nuevo o elige otra."
                )
            }
        }
    }

    private func openSettings() {
        guard let url: URL = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

// MARK: - Sustituir una fotografía existente

/// Hoja para reemplazar el contenido de una fotografía ya guardada.
///
/// No ofrece cambiar la categoría: la categoría, la identidad, la fecha y el
/// registro diario pertenecen a la fotografía existente y se conservan. Solo se
/// elige el origen de la imagen nueva y se confirma con una previsualización.
struct PhysicalProgressReplacePhotoSheet: View {
    let category: PhysicalProgressPhotoCategory?
    let onConfirm: (Data, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selected: ReplacementPhoto?
    @State private var pickerItem: PhotosPickerItem?
    @State private var showCamera: Bool = false
    @State private var isLoadingLibrary: Bool = false
    @State private var alert: PhysicalProgressPhotoAlert?

    private struct ReplacementPhoto: Identifiable {
        let id: UUID = UUID()
        let data: Data
        let fileExtension: String
        let image: UIImage?
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14.0) {
                HazardStripeBar(height: 5.0)
                header
                categoryNotice

                if let selected {
                    preview(selected)
                } else {
                    sourceButtons
                }

                if isLoadingLibrary {
                    HStack(spacing: 6.0) {
                        ProgressView()
                            .tint(EndfieldPalette.accentCyan)
                        Text("LEYENDO LA IMAGEN...")
                            .font(EndfieldFont.label(8.0))
                            .tracking(0.8)
                            .foregroundStyle(EndfieldPalette.textSecondary)
                    }
                }

                Text("La imagen anterior se conserva hasta que la nueva esté guardada. La categoría, la fecha y el registro diario no cambian.")
                    .font(EndfieldFont.mono(8.0))
                    .foregroundStyle(EndfieldPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16.0)
        }
        .background(EndfieldPalette.bgPrimary)
        .preferredColorScheme(.dark)
        .onChange(of: pickerItem) { (_, item: PhotosPickerItem?) in
            loadLibraryItem(item)
        }
        .fullScreenCover(isPresented: $showCamera) {
            PhysicalProgressCameraPicker { (image: UIImage) in
                guard let data: Data = image.jpegData(compressionQuality: 0.9), !data.isEmpty else {
                    alert = PhysicalProgressPhotoAlert(
                        title: "IMAGEN NO VÁLIDA",
                        message: "No se ha podido preparar la fotografía de la cámara."
                    )
                    return
                }
                selected = ReplacementPhoto(data: data, fileExtension: "jpg", image: image)
            }
            .ignoresSafeArea()
        }
        .alert(item: $alert) { (alert: PhysicalProgressPhotoAlert) in
            if alert.offersSettings {
                return Alert(
                    title: Text(alert.title),
                    message: Text(alert.message),
                    primaryButton: .default(Text("Abrir Ajustes")) {
                        openSettings()
                    },
                    secondaryButton: .cancel(Text("Cancelar"))
                )
            }
            return Alert(
                title: Text(alert.title),
                message: Text(alert.message),
                dismissButton: .default(Text("Entendido"))
            )
        }
    }

    // MARK: Cabecera

    private var header: some View {
        HStack(alignment: .top, spacing: 8.0) {
            VStack(alignment: .leading, spacing: 3.0) {
                Text("BIO.04 // SUSTITUIR FOTOGRAFÍA")
                    .font(EndfieldFont.label(9.0))
                    .tracking(1.0)
                    .foregroundStyle(EndfieldPalette.accentYellow)

                Text(selected == nil ? "ELIGE EL ORIGEN DE LA NUEVA IMAGEN" : "CONFIRMA LA NUEVA IMAGEN")
                    .font(EndfieldFont.mono(10.0, weight: .semibold))
                    .foregroundStyle(EndfieldPalette.textSecondary)
            }

            Spacer(minLength: 6.0)

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12.0, weight: .bold))
            }
            .buttonStyle(EndfieldSquareButtonStyle(size: 30.0))
            .accessibilityLabel("Cerrar")
        }
    }

    private var categoryNotice: some View {
        VStack(alignment: .leading, spacing: 4.0) {
            Text("CATEGORÍA QUE SE CONSERVA")
                .font(EndfieldFont.label(7.5))
                .tracking(0.7)
                .foregroundStyle(EndfieldPalette.textSecondary)

            Text(category?.title ?? "SIN CATEGORÍA")
                .font(EndfieldFont.mono(11.0, weight: .bold))
                .tracking(0.6)
                .foregroundStyle(EndfieldPalette.accentYellow)

            Text("La identidad UUID, la fecha de incorporación y el registro diario no se modifican.")
                .font(EndfieldFont.mono(7.5))
                .foregroundStyle(EndfieldPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10.0)
        .background(EndfieldPalette.bgPanel)
        .clipShape(ChamferedRectangle(cut: EndfieldMetrics.cellCut))
        .overlay {
            ChamferedRectangle(cut: EndfieldMetrics.cellCut)
                .stroke(EndfieldPalette.borderSubtle, lineWidth: 1.0)
        }
    }

    // MARK: Origen

    private var sourceButtons: some View {
        VStack(spacing: 8.0) {
            Button {
                requestCamera()
            } label: {
                sourceLabel(
                    symbol: "camera",
                    title: "HACER OTRA FOTOGRAFÍA",
                    subtitle: "Abrir la cámara del dispositivo"
                )
            }
            .buttonStyle(EndfieldSecondaryButtonStyle(fullWidth: true, tint: EndfieldPalette.accentYellow))
            .disabled(isLoadingLibrary)

            PhotosPicker(
                selection: $pickerItem,
                matching: .images,
                photoLibrary: .shared()
            ) {
                sourceLabel(
                    symbol: "photo.on.rectangle",
                    title: "ELEGIR DE FOTOS",
                    subtitle: "Seleccionar una imagen de la biblioteca"
                )
            }
            .buttonStyle(.plain)
            .disabled(isLoadingLibrary)
        }
    }

    private func sourceLabel(symbol: String, title: String, subtitle: String) -> some View {
        HStack(spacing: 9.0) {
            Image(systemName: symbol)
                .font(.system(size: 16.0, weight: .semibold))
                .frame(width: 24.0)

            VStack(alignment: .leading, spacing: 2.0) {
                Text(title)
                    .font(EndfieldFont.label(9.0))
                    .tracking(0.8)

                Text(subtitle)
                    .font(EndfieldFont.mono(8.0))
                    .foregroundStyle(EndfieldPalette.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }

            Spacer(minLength: 0.0)
        }
        .contentShape(Rectangle())
    }

    // MARK: Previsualización y confirmación

    private func preview(_ photo: ReplacementPhoto) -> some View {
        VStack(alignment: .leading, spacing: 9.0) {
            Group {
                if let image = photo.image {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    VStack(spacing: 5.0) {
                        Image(systemName: "photo")
                            .font(.system(size: 22.0, weight: .semibold))
                            .foregroundStyle(EndfieldPalette.textSecondary)
                        Text("SIN VISTA PREVIA")
                            .font(EndfieldFont.label(7.0))
                            .foregroundStyle(EndfieldPalette.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 220.0)
                    .background(EndfieldPalette.bgElevated)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(maxHeight: 320.0)
            .background(EndfieldPalette.bgElevated)
            .clipShape(ChamferedRectangle(cut: EndfieldMetrics.cellCut))
            .overlay {
                ChamferedRectangle(cut: EndfieldMetrics.cellCut)
                    .stroke(EndfieldPalette.accentYellow.opacity(0.45), lineWidth: 1.0)
            }

            Button {
                onConfirm(photo.data, photo.fileExtension)
                dismiss()
            } label: {
                Text("SUSTITUIR FOTOGRAFÍA")
            }
            .buttonStyle(EndfieldPrimaryButtonStyle())

            Button {
                selected = nil
                pickerItem = nil
            } label: {
                Text("ELEGIR OTRA IMAGEN")
            }
            .buttonStyle(EndfieldSecondaryButtonStyle(fullWidth: true, compact: true, tint: EndfieldPalette.accentCyan))
        }
    }

    // MARK: Acciones del sistema

    private func requestCamera() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            alert = PhysicalProgressPhotoAlert(
                title: "CÁMARA NO DISPONIBLE",
                message: "Este dispositivo no tiene una cámara disponible. Puedes elegir una imagen de la biblioteca."
            )
            return
        }

        Task { @MainActor in
            let granted: Bool = await PhysicalProgressCameraAuthorization.request()
            if granted {
                showCamera = true
            } else {
                alert = PhysicalProgressPhotoAlert(
                    title: "ACCESO A CÁMARA DENEGADO",
                    message: "AppGym no puede usar la cámara. Puedes activar el permiso en Ajustes o elegir una imagen de la biblioteca.",
                    offersSettings: true
                )
            }
        }
    }

    private func loadLibraryItem(_ item: PhotosPickerItem?) {
        guard let item else { return }
        isLoadingLibrary = true

        Task { @MainActor in
            do {
                guard let data: Data = try await item.loadTransferable(type: Data.self),
                      !data.isEmpty else {
                    isLoadingLibrary = false
                    pickerItem = nil
                    alert = PhysicalProgressPhotoAlert(
                        title: "IMAGEN NO VÁLIDA",
                        message: "No se ha podido leer la imagen seleccionada."
                    )
                    return
                }

                let fileExtension: String = item.supportedContentTypes
                    .first?
                    .preferredFilenameExtension ?? "jpg"
                isLoadingLibrary = false
                selected = ReplacementPhoto(
                    data: data,
                    fileExtension: fileExtension,
                    image: UIImage(data: data)
                )
            } catch {
                isLoadingLibrary = false
                pickerItem = nil
                alert = PhysicalProgressPhotoAlert(
                    title: "NO SE PUDO LEER LA IMAGEN",
                    message: "La imagen de Fotos no se ha podido cargar. Inténtalo de nuevo o elige otra."
                )
            }
        }
    }

    private func openSettings() {
        guard let url: URL = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

// MARK: - Visor ampliado

struct PhysicalProgressPhotoViewer: View {
    let fileName: String
    let storage: PhysicalProgressPhotoStorageService?
    let title: String
    let subtitle: String
    var onOpenEntry: (() -> Void)? = nil
    var onReplace: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0.0) {
                HStack(spacing: 8.0) {
                    VStack(alignment: .leading, spacing: 3.0) {
                        Text(title)
                            .font(EndfieldFont.label(9.0))
                            .tracking(0.8)
                            .foregroundStyle(EndfieldPalette.accentYellow)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)

                        Text(subtitle)
                            .font(EndfieldFont.mono(8.0))
                            .foregroundStyle(EndfieldPalette.textSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }

                    Spacer(minLength: 6.0)

                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13.0, weight: .bold))
                    }
                    .buttonStyle(EndfieldSquareButtonStyle(size: 32.0))
                    .accessibilityLabel("Cerrar")
                }
                .padding(.horizontal, 16.0)
                .padding(.top, 8.0)
                .padding(.bottom, 10.0)

                PhysicalProgressPhotoImage(
                    fileName: fileName,
                    storage: storage,
                    maxPixelSize: 2_400.0,
                    contentMode: .fit
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if let onReplace {
                    Button {
                        onReplace()
                    } label: {
                        Text("SUSTITUIR FOTOGRAFÍA")
                    }
                    .buttonStyle(EndfieldSecondaryButtonStyle(fullWidth: true, compact: true, tint: EndfieldPalette.accentYellow))
                    .padding(.horizontal, 16.0)
                    .padding(.top, 10.0)
                }

                if let onDelete {
                    Button {
                        onDelete()
                    } label: {
                        Text("ELIMINAR FOTOGRAFÍA")
                    }
                    .buttonStyle(
                        EndfieldSecondaryButtonStyle(
                            fullWidth: true,
                            compact: true,
                            tint: EndfieldPalette.accentRed
                        )
                    )
                    .padding(.horizontal, 16.0)
                    .padding(.top, 6.0)
                }

                if let onOpenEntry {
                    Button {
                        onOpenEntry()
                    } label: {
                        Text("VER REGISTRO DEL DÍA")
                    }
                    .buttonStyle(EndfieldPrimaryButtonStyle())
                    .padding(.horizontal, 16.0)
                    .padding(.vertical, 12.0)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
