import Foundation

/// The guest’s CSS viewport is independent of capture resolution and client zoom.
public struct CodeBrowserViewport: Equatable, Sendable {
    public static let legacy = Self(width: 1280, height: 720)
    public let width: Int
    public let height: Int

    /// A host-owned display can fall outside the resizable browser's bounds.
    /// Keep its exact input coordinates when projecting the captured image.
    init(renderedWidth: Int, renderedHeight: Int) {
        self.width = max(1, min(16384, renderedWidth))
        self.height = max(1, min(16384, renderedHeight))
    }

    public init(width: Int, height: Int) {
        let width = min(4096, max(160, width))
        let height = min(4096, max(160, height))
        let scale = min(1, (8_388_608.0 / Double(width * height)).squareRoot())
        self.width = Int(Double(width) * scale)
        self.height = Int(Double(height) * scale)
    }

    func contains(x: Int, y: Int) -> Bool {
        (0..<width).contains(x) && (0..<height).contains(y)
    }
}

public enum CodeBrowserInput: Equatable, Sendable {
    case text(String)
    case key(String)
    case scroll(x: Int, y: Int, deltaX: Int, deltaY: Int)
    case back, forward, reload
    case resize(CodeBrowserViewport)

    private static let keys: Set<String> = [
        "Enter", "Tab", "Shift+Tab", "Escape", "Space", "Backspace", "Delete",
        "ArrowUp", "ArrowDown", "ArrowLeft", "ArrowRight", "Home", "End", "PageUp", "PageDown"
    ]
    private static let textLimit = 1024

    static func acceptsKey(_ key: String) -> Bool { keys.contains(key) }

    private static func validText(_ text: String) -> Bool {
        // Check Unicode controls without rejecting joiners in emoji clusters.
        !text.isEmpty && text.unicodeScalars.allSatisfy {
            $0.properties.generalCategory != .control && !CharacterSet.newlines.contains($0)
        }
    }

    /// Validate the entire paste before sending any part. A single oversized
    /// grapheme cannot be sent without splitting a user-perceived character.
    public static func textChunks(_ text: String) -> [String]? {
        guard validText(text) else { return nil }
        var chunks: [String] = []
        var start = text.startIndex
        var units = 0
        for index in text.indices {
            let count = text[index..<text.index(after: index)].utf16.count
            guard count <= textLimit else { return nil }
            if units + count > textLimit {
                chunks.append(String(text[start..<index]))
                start = index
                units = 0
            }
            units += count
        }
        chunks.append(String(text[start...]))
        return chunks
    }

    func allowed(in shell: CodeShell) -> Bool {
        guard let debug = shell.debug, debug.state == .running, shell.supportsBrowserInput else { return false }
        switch self {
        case .text(let text):
            return text.utf16.count <= Self.textLimit && Self.validText(text)
        case .key(let key):
            return Self.acceptsKey(key)
        case .scroll(let x, let y, let deltaX, let deltaY):
            return debug.viewport?.contains(x: x, y: y) == true
                && (-1200...1200).contains(deltaX) && (-1200...1200).contains(deltaY)
                && (deltaX != 0 || deltaY != 0)
        case .back, .forward, .reload:
            return true
        case .resize:
            return shell.supportsBrowserViewport && debug.viewportWidth != nil && debug.viewport != nil
        }
    }
}
