import XCTest
@testable import ChatXStorage

final class CompanionAvatarStoreTests: XCTestCase {

    func test_save_avatar_data_writes_file_and_returns_local_source() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = CompanionAvatarStore(directoryURL: directory)
        let data = Data([0x01, 0x02, 0x03])

        let source = try store.saveAvatarData(data, id: "custom-mira")

        XCTAssertEqual(source, .localImage(fileName: "custom-mira.jpg"))
        let url = store.fileURL(for: "custom-mira.jpg")
        XCTAssertEqual(try Data(contentsOf: url), data)
    }
}
