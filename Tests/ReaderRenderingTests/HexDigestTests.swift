import CryptoKit
import ReaderRendering
import XCTest

final class HexDigestTests: XCTestCase {
    func testStoredKeysKeepTheirLowercaseTwoDigitForm() {
        XCTAssertEqual([UInt8]().hex, "")
        XCTAssertEqual([UInt8]([0x00, 0x0f, 0xa0, 0xff]).hex, "000fa0ff")
        XCTAssertEqual(
            SHA256.hash(data: Data("abc".utf8)).hex,
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let bytes = (0...255).map(UInt8.init)
        XCTAssertEqual(bytes.hex, bytes.map { String(format: "%02x", $0) }.joined())
    }
}
