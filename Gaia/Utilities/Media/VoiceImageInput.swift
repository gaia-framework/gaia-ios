import GaiaSDK
import UIKit

/// Converts platform image selections into a bounded GAIA HTTP upload, separate from audio frames.
func voiceImageDataUrl(_ image: UIImage) throws -> String {
    guard let data = image.jpegData(compressionQuality: 0.85), data.count <= 8 * 1024 * 1024 else {
        throw VoiceProtocolError.invalidImage
    }
    return "data:image/jpeg;base64,\(data.base64EncodedString())"
}
