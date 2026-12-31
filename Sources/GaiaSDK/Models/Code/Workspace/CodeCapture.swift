import Foundation

enum CodeCapture {
    // The three-byte JPEG signature encodes to one complete Base64 quartet.
    private static let signature = Data([0xff, 0xd8, 0xff]).base64EncodedString()

    static func decodeJPEG(_ value: String?, maximumEncodedBytes: Int) -> Data? {
        guard let value, value.hasPrefix(signature), value.utf8.count <= maximumEncodedBytes else { return nil }
        return Data(base64Encoded: value)
    }
}
