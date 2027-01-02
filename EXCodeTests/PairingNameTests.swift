import IDevice
import XCTest
@testable import EXCode

final class PairingNameTests: XCTestCase {
    func testEveryTryPairsAsANewComputer() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "pairing-name-tests"))
        defaults.removePersistentDomain(forName: "pairing-name-tests")
        defer { defaults.removePersistentDomain(forName: "pairing-name-tests") }
        let names = (1...3).map { _ in DevicePairing.nextName(defaults) }
        XCTAssertEqual(names, ["EXCode", "EXCode 2", "EXCode 3"])
        XCTAssertEqual(Set(names.map(identifier)).count, 3)
        // Why the name has to change: the same one gives the same ID.
        XCTAssertEqual(identifier("EXCode"), identifier("EXCode"))
    }

    private func identifier(_ name: String) -> String {
        var host: OpaquePointer?
        var serviceID: UnsafeMutablePointer<CChar>?
        var txt: UnsafeMutablePointer<UInt8>?
        var length: UInt = 0
        var key = [UInt8](repeating: 0, count: 16)
        XCTAssertNil(pairable_host_prepare(name, "Mac17,7", false, &host, &serviceID, &txt, &length, &key))
        defer {
            pairable_host_free(host)
            if let serviceID { idevice_string_free(serviceID) }
            if let txt { idevice_data_free(txt, length) }
        }
        return serviceID.map { String(cString: $0) } ?? ""
    }
}
