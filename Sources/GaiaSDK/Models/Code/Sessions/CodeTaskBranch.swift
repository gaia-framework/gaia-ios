import Foundation

/// The host still checks grant-specific rules and existing refs when it creates the task.
public enum CodeTaskBranch {
    public static func accepts(_ name: String, base: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 128, name.lowercased() != base.lowercased(),
              name.uppercased() != "HEAD", !name.lowercased().hasPrefix("refs/"),
              !name.contains("..") else { return false }
        if [40, 64].contains(name.utf8.count), name.allSatisfy(\.isHexDigit) { return false }
        return name.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { part in
            guard let first = part.first, first.isLetter || first.isNumber,
                  !part.hasSuffix("."), !part.lowercased().hasSuffix(".lock"),
                  !reservedDeviceName(part) else { return false }
            return part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
        }
    }

    private static func reservedDeviceName(_ part: Substring) -> Bool {
        let stem = part.prefix { $0 != "." }.lowercased()
        if ["aux", "prn", "con", "nul"].contains(stem) { return true }
        return stem.count == 4 && (stem.hasPrefix("lpt") || stem.hasPrefix("com")) && stem.last?.isNumber == true
    }
}
