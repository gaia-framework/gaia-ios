import Foundation

public struct Model: Decodable, Sendable {
    public let id: String
    public let name: String
    public let provider: String
    public let supportsTools: Bool?
    public let supportsConversationalImageEditing: Bool?
    public let inputModalities: [String]?
    public let outputModalities: [String]?
    public let type: String?
    public let capabilities: NativeImageModelCapabilities?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case displayName
        case provider
        case supportsTools, supportsConversationalImageEditing, inputModalities, outputModalities, type, capabilities
    }

    public init(
        id: String, name: String, provider: String, supportsTools: Bool? = nil,
        supportsConversationalImageEditing: Bool? = nil, inputModalities: [String]? = nil,
        outputModalities: [String]? = nil, type: String? = nil, capabilities: NativeImageModelCapabilities? = nil
    ) {
        self.id = id
        self.name = name
        self.provider = provider
        self.supportsTools = supportsTools
        self.supportsConversationalImageEditing = supportsConversationalImageEditing
        self.inputModalities = inputModalities
        self.outputModalities = outputModalities
        self.type = type
        self.capabilities = capabilities
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(String.self, forKey: .id)
        let provider = try container.decode(String.self, forKey: .provider)
        let name =
            try container.decodeIfPresent(String.self, forKey: .displayName)
            ?? container.decodeIfPresent(String.self, forKey: .name)
            ?? id

        self.init(
            id: id, name: name, provider: provider,
            supportsTools: try container.decodeIfPresent(Bool.self, forKey: .supportsTools),
            supportsConversationalImageEditing: try container.decodeIfPresent(
                Bool.self, forKey: .supportsConversationalImageEditing),
            inputModalities: try container.decodeIfPresent([String].self, forKey: .inputModalities),
            outputModalities: try container.decodeIfPresent([String].self, forKey: .outputModalities),
            type: try container.decodeIfPresent(String.self, forKey: .type),
            capabilities: try container.decodeIfPresent(NativeImageModelCapabilities.self, forKey: .capabilities))
    }
}

public struct NativeImageModelCapabilities: Decodable, Sendable {
    public let sizes: [String]?
    public let maxOutputImages: Int?
    public let qualities: [String]?
    public let backgrounds: [String]?
    public let outputFormats: [String]?
    public let outputCompression: Bool?
    public let customSize: CustomSize?
    public struct CustomSize: Decodable, Sendable {
        public let multiple: Int?
        public let maxEdge: Int?
        public let minPixels: Int?
        public let maxPixels: Int?
        public let maxAspectRatio: Double?

        public init(multiple: Int?, maxEdge: Int?, minPixels: Int?, maxPixels: Int?, maxAspectRatio: Double?) {
            self.multiple = multiple
            self.maxEdge = maxEdge
            self.minPixels = minPixels
            self.maxPixels = maxPixels
            self.maxAspectRatio = maxAspectRatio
        }
    }

    public init(
        sizes: [String]?,
        maxOutputImages: Int?,
        qualities: [String]?,
        backgrounds: [String]?,
        outputFormats: [String]?,
        outputCompression: Bool?,
        customSize: CustomSize?
    ) {
        self.sizes = sizes
        self.maxOutputImages = maxOutputImages
        self.qualities = qualities
        self.backgrounds = backgrounds
        self.outputFormats = outputFormats
        self.outputCompression = outputCompression
        self.customSize = customSize
    }
}
