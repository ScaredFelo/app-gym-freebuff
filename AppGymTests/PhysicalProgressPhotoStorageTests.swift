import XCTest
import Foundation

@testable import AppGym

// MARK: - EVOLUCIÓN FÍSICA 01 · Almacenamiento de fotografías

/// Contrato de `PhysicalProgressPhotoStorageService`: guardar, recuperar,
/// comprobar, eliminar y no salir nunca del directorio privado.
///
/// Validación estática: este archivo se ha revisado, pero en el entorno de
/// trabajo (Windows sin Xcode) no se ha compilado ni ejecutado.
final class PhysicalProgressPhotoStorageTests: XCTestCase {

    private var storageDirectory: URL!
    private var storage: PhysicalProgressPhotoStorageService!

    override func setUpWithError() throws {
        try super.setUpWithError()
        storageDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhysicalProgressStorage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        storage = PhysicalProgressPhotoStorageService(rootDirectory: storageDirectory)
    }

    override func tearDownWithError() throws {
        if let storageDirectory {
            try? FileManager.default.removeItem(at: storageDirectory)
        }
        storage = nil
        storageDirectory = nil
        try super.tearDownWithError()
    }

    // MARK: - Guardar y leer

    func testSavingAnImageCreatesAPrivateFile() throws {
        let data: Data = Data([0x01, 0x02, 0x03])

        let fileName: String = try storage.save(data: data)

        XCTAssertTrue(storage.fileExists(fileName: fileName))
        XCTAssertEqual(try storage.loadData(fileName: fileName), data)

        let url: URL = try storage.fileURL(for: fileName)
        XCTAssertEqual(url.lastPathComponent, fileName)
        XCTAssertEqual(
            url.deletingLastPathComponent().resolvingSymlinksInPath().path,
            storageDirectory.resolvingSymlinksInPath().path
        )
        XCTAssertEqual(try storage.storedFileNames(), [fileName])
    }

    func testASavedImageIsReadBackByteForByte() throws {
        let data: Data = Data((0..<256).map { (value: Int) -> UInt8 in
            return UInt8(value % 256)
        })

        let fileName: String = try storage.save(data: data, fileExtension: "png")

        XCTAssertEqual(try storage.loadData(fileName: fileName), data)
    }

    func testFileExistsReportsPresentAndMissingFiles() throws {
        let fileName: String = try storage.save(data: Data([0x10]))

        XCTAssertTrue(storage.fileExists(fileName: fileName))
        XCTAssertFalse(storage.fileExists(fileName: "no-existe.jpg"))
        XCTAssertFalse(storage.fileExists(fileName: "../fuera.jpg"))
        XCTAssertFalse(storage.fileExists(fileName: ""))
    }

    func testLoadingAMissingFileIsReported() throws {
        XCTAssertThrowsError(try storage.loadData(fileName: "no-existe.jpg")) { (error: Error) in
            XCTAssertEqual(
                error as? PhysicalProgressPhotoStorageError,
                .fileNotFound("no-existe.jpg")
            )
        }
    }

    // MARK: - Eliminar

    func testRemovingAnImageDeletesOnlyThatFile() throws {
        let first: String = try storage.save(data: Data([0x01]))
        let second: String = try storage.save(data: Data([0x02]))

        try storage.remove(fileName: first)

        XCTAssertFalse(storage.fileExists(fileName: first))
        XCTAssertTrue(storage.fileExists(fileName: second))
        XCTAssertEqual(try storage.storedFileNames(), [second])
        XCTAssertEqual(try storage.loadData(fileName: second), Data([0x02]))
    }

    func testRemovingAMissingFileIsReported() throws {
        XCTAssertThrowsError(try storage.remove(fileName: "no-existe.jpg")) { (error: Error) in
            XCTAssertEqual(
                error as? PhysicalProgressPhotoStorageError,
                .fileNotFound("no-existe.jpg")
            )
        }

        // La operación de compensación no considera un error que ya no esté.
        XCTAssertFalse(try storage.removeIfPresent(fileName: "no-existe.jpg"))
    }

    func testRemoveIfPresentReportsWhetherTheFileExisted() throws {
        let fileName: String = try storage.save(data: Data([0x05]))

        XCTAssertTrue(try storage.removeIfPresent(fileName: fileName))
        XCTAssertFalse(try storage.removeIfPresent(fileName: fileName))
        XCTAssertFalse(storage.fileExists(fileName: fileName))
    }

    // MARK: - Nombres y colisiones

    func testManySavesProduceUniqueNames() throws {
        var names: Set<String> = []

        for index in 0..<64 {
            let fileName: String = try storage.save(
                data: Data([UInt8(index % 256)]),
                fileExtension: "jpg"
            )
            XCTAssertTrue(names.insert(fileName).inserted, "Nombre repetido: \(fileName)")
        }

        XCTAssertEqual(names.count, 64)
        XCTAssertEqual(try storage.storedFileNames().count, 64)
    }

    func testTheSameDataSavedTwiceProducesIndependentFiles() throws {
        let data: Data = Data([0x07, 0x07, 0x07])

        let first: String = try storage.save(data: data)
        let second: String = try storage.save(data: data)

        XCTAssertNotEqual(first, second)
        try storage.remove(fileName: first)
        XCTAssertEqual(try storage.loadData(fileName: second), data)
        XCTAssertEqual(try storage.storedFileNames(), [second])
    }

    func testFileNamesCannotEscapeTheStorageDirectory() throws {
        let invalidNames: [String] = [
            "",
            " ",
            "../fuera.jpg",
            "sub/carpeta.jpg",
            "sub\\carpeta.jpg",
            ".oculto.jpg",
            "..",
            "archivo.jpg/../fuera.jpg"
        ]

        for name in invalidNames {
            XCTAssertThrowsError(try storage.fileURL(for: name)) { (error: Error) in
                XCTAssertEqual(
                    error as? PhysicalProgressPhotoStorageError,
                    .invalidFileName(name)
                )
            }
            XCTAssertThrowsError(try storage.remove(fileName: name)) { (error: Error) in
                XCTAssertEqual(
                    error as? PhysicalProgressPhotoStorageError,
                    .invalidFileName(name)
                )
            }
            XCTAssertFalse(storage.fileExists(fileName: name))
        }
    }

    func testTheFileURLStaysInsideTheStorageDirectory() throws {
        let fileName: String = try storage.save(data: Data([0x01]))

        let url: URL = try storage.fileURL(for: fileName)

        XCTAssertEqual(url.lastPathComponent, fileName)
        XCTAssertEqual(
            url.deletingLastPathComponent().resolvingSymlinksInPath().path,
            storageDirectory.resolvingSymlinksInPath().path
        )
        XCTAssertFalse(fileName.contains("/"))
        XCTAssertFalse(fileName.contains(".."))
        XCTAssertEqual(fileName.split(separator: ".").count, 2)
    }

    // MARK: - Extensiones y datos vacíos

    func testUnsupportedExtensionsAreRejectedWithoutWritingAFile() throws {
        for fileExtension in ["gif", "exe", ""] {
            XCTAssertThrowsError(
                try storage.save(data: Data([0x01]), fileExtension: fileExtension)
            ) { (error: Error) in
                XCTAssertEqual(
                    error as? PhysicalProgressPhotoStorageError,
                    .unsupportedFileExtension(fileExtension)
                )
            }
        }

        XCTAssertTrue(try storage.storedFileNames().isEmpty)
    }

    func testSavingAnEmptyImageIsRejected() throws {
        XCTAssertThrowsError(try storage.save(data: Data())) { (error: Error) in
            XCTAssertEqual(error as? PhysicalProgressPhotoStorageError, .emptyData)
        }

        XCTAssertTrue(try storage.storedFileNames().isEmpty)
    }

    func testTheExtensionIsNormalised() throws {
        let jpeg: String = try storage.save(data: Data([0x01]), fileExtension: ".JPEG")
        XCTAssertTrue(jpeg.hasSuffix(".jpg"))
        XCTAssertFalse(jpeg.hasSuffix(".jpeg"))

        let png: String = try storage.save(data: Data([0x02]), fileExtension: "PNG")
        XCTAssertTrue(png.hasSuffix(".png"))
    }

    // MARK: - Directorio

    func testStoredFileNamesListsOnlyRegularFiles() throws {
        let fileName: String = try storage.save(data: Data([0x01]))

        // Una subcarpeta no es una fotografía guardada.
        try FileManager.default.createDirectory(
            at: storageDirectory.appendingPathComponent("subcarpeta", isDirectory: true),
            withIntermediateDirectories: true
        )

        XCTAssertEqual(try storage.storedFileNames(), [fileName])
    }

    func testTheStorageDirectoryIsRecreatedWhenItDisappears() throws {
        _ = try storage.save(data: Data([0x01]))
        try FileManager.default.removeItem(at: storageDirectory)

        XCTAssertEqual(try storage.storedFileNames(), [])

        let fileName: String = try storage.save(data: Data([0x02]))
        XCTAssertTrue(storage.fileExists(fileName: fileName))
        XCTAssertEqual(try storage.storedFileNames(), [fileName])
    }

    func testAPathThatIsAFileIsReported() throws {
        let path: URL = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhysicalProgressStorageFile-\(UUID().uuidString)", isDirectory: false)
        try Data([0x01]).write(to: path)
        defer { try? FileManager.default.removeItem(at: path) }

        let broken: PhysicalProgressPhotoStorageService = PhysicalProgressPhotoStorageService(
            rootDirectory: path
        )

        XCTAssertThrowsError(try broken.save(data: Data([0x02]))) { (error: Error) in
            guard let storageError = error as? PhysicalProgressPhotoStorageError,
                  case .directoryCreationFailed = storageError else {
                return XCTFail("Se esperaba un fallo al preparar el directorio, no \(error).")
            }
        }
        XCTAssertThrowsError(try broken.storedFileNames()) { (error: Error) in
            guard let storageError = error as? PhysicalProgressPhotoStorageError,
                  case .directoryReadFailed = storageError else {
                return XCTFail("Se esperaba un fallo al leer el directorio, no \(error).")
            }
        }
    }

    // MARK: - Operaciones asíncronas

    func testAsyncSaveLoadAndRemoveRoundTrip() async throws {
        let data: Data = Data((0..<128).map { (value: Int) -> UInt8 in
            return UInt8(value % 256)
        })

        let fileName: String = try await storage.saveAsync(data: data, fileExtension: "png")
        XCTAssertTrue(storage.fileExists(fileName: fileName))
        let loaded: Data = try await storage.loadDataAsync(fileName: fileName)
        XCTAssertEqual(loaded, data)

        let firstRemoval: Bool = try await storage.removeIfPresentAsync(fileName: fileName)
        XCTAssertTrue(firstRemoval)
        XCTAssertFalse(storage.fileExists(fileName: fileName))
        let secondRemoval: Bool = try await storage.removeIfPresentAsync(fileName: fileName)
        XCTAssertFalse(secondRemoval)
    }
}
