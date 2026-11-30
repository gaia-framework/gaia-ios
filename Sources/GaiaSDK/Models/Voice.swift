import Foundation

public struct VoicePlatform: Decodable, Sendable {
    public let name: String
    public let voices: [Voice]

    public init(name: String, voices: [Voice]) {
        self.name = name
        self.voices = voices
    }
}

public struct Voice: Identifiable, Decodable, Hashable, Sendable {
    public var id: UUID?
    public let name: String
    public let gender: String?
    public let language: String?
    public var provider: String

    enum CodingKeys: String, CodingKey {
        case name
        case gender
        case language
        case provider  // This is not from the API, we add it manually later
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try container.decode(String.self, forKey: .name)
        self.gender = try container.decodeIfPresent(String.self, forKey: .gender)
        self.language = try container.decodeIfPresent(String.self, forKey: .language)
        self.provider = ""  // Placeholder, will be set after decoding
        self.id = UUID()  // Generate a new UUID
    }

    public init(name: String, gender: String?, language: String?, provider: String) {
        self.name = name
        self.gender = gender
        self.language = language
        self.provider = provider
        self.id = UUID()  // Generate a new UUID
    }
}
