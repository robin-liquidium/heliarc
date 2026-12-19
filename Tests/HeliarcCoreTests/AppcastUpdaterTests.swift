import CryptoKit
import Foundation
import XCTest
@testable import HeliarcCore

final class AppcastUpdaterTests: XCTestCase {
    func testVerifiesSignedSparkleFeedAndRejectsTampering() throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let publicKeyBase64 = privateKey.publicKey.rawRepresentation.base64EncodedString()
        let xml = """
        <?xml version="1.0" standalone="yes"?>
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">
            <channel>
                <title>Heliarc</title>
                <item>
                    <title>1.3.0</title>
                    <sparkle:version>1300</sparkle:version>
                    <sparkle:shortVersionString>1.3.0</sparkle:shortVersionString>
                    <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
                    <description><![CDATA[- 10x faster tab switching.]]></description>
                    <enclosure url="https://github.com/robin-liquidium/heliarc/releases/download/v1.3.0/Heliarc-1.3.0.dmg" length="12345" type="application/octet-stream" sparkle:edSignature="AAAA"/>
                </item>
            </channel>
        </rss>
        """
        let prefix = Data(xml.utf8)
        let signature = try privateKey.signature(for: prefix).base64EncodedString()
        let signedFeed = Data((xml + "<!-- sparkle-signatures:\nedSignature: \(signature)\nlength: \(prefix.count)\n-->\n").utf8)

        let verifiedBytes = try XCTUnwrap(AppcastVerifier.verifiedFeedBytes(signedFeed, publicKeyBase64: publicKeyBase64))
        XCTAssertEqual(verifiedBytes, prefix)

        var tampered = signedFeed
        tampered[0] ^= 0x01
        XCTAssertNil(AppcastVerifier.verifiedFeedBytes(tampered, publicKeyBase64: publicKeyBase64))

        // Trailing non-whitespace after signature block must be rejected.
        let appended = signedFeed + Data("<evil/>".utf8)
        XCTAssertNil(AppcastVerifier.verifiedFeedBytes(appended, publicKeyBase64: publicKeyBase64))

        let items = try AppcastParser.parse(verifiedBytes)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].build, 1300)
        XCTAssertEqual(items[0].shortVersion, "1.3.0")
        XCTAssertEqual(items[0].releaseNotes, "- 10x faster tab switching.")
        XCTAssertEqual(items[0].contentLength, 12345)

        let macOS14 = OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0)
        XCTAssertEqual(AppcastParser.latestEligibleItem(in: items, currentBuild: 1202, osVersion: macOS14)?.build, 1300)
        XCTAssertNil(AppcastParser.latestEligibleItem(in: items, currentBuild: 1300, osVersion: macOS14))
    }

    func testMalformedXMLThrowsParseError() {
        XCTAssertThrowsError(try AppcastParser.parse(Data("<rss><broken>".utf8))) { error in
            XCTAssertEqual(error as? AppcastParseError, .malformedXML)
        }
    }

    func testVerifiesArchiveDataSignature() throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let publicKeyBase64 = privateKey.publicKey.rawRepresentation.base64EncodedString()
        let payload = Data("heliarc-dmg-bytes".utf8)
        let signature = try privateKey.signature(for: payload).base64EncodedString()

        XCTAssertTrue(AppcastVerifier.verifyArchiveData(payload, signatureBase64: signature, publicKeyBase64: publicKeyBase64))
        XCTAssertFalse(AppcastVerifier.verifyArchiveData(Data("tampered".utf8), signatureBase64: signature, publicKeyBase64: publicKeyBase64))
    }

    func testMinimumSystemVersionComparison() {
        let macOS14_2 = OperatingSystemVersion(majorVersion: 14, minorVersion: 2, patchVersion: 0)
        XCTAssertTrue(AppcastParser.isSystemVersionSupported("14.0", current: macOS14_2))
        XCTAssertTrue(AppcastParser.isSystemVersionSupported("14.2.0", current: macOS14_2))
        XCTAssertFalse(AppcastParser.isSystemVersionSupported("14.3", current: macOS14_2))
        XCTAssertFalse(AppcastParser.isSystemVersionSupported("15.0", current: macOS14_2))
    }
}
