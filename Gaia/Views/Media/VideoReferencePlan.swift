import Foundation
import GaiaSDK

/// A model change only changes the rules. The user's ordered choices, including
/// roles that the new operation cannot use, remain editable until removed.
struct VideoReferencePlan {
    enum Role: String {
        case reference, firstFrame, lastFrame

        var title: String {
            switch self {
            case .reference: "Reference"
            case .firstFrame: "Start frame"
            case .lastFrame: "End frame"
            }
        }
    }

    struct Selection: Identifiable {
        let id = UUID()
        let item: MediaItem
        var role: Role

        var request: MediaGenerationRequest.Reference {
            .init(mediaId: item.id, role: role.rawValue)
        }
    }

    let model: GenerationModel?
    let operation: String
    let selections: [Selection]

    private var caps: GenerationCapabilities? { model?.capabilities }
    private var frames: Bool { operation == "frames" }
    private var videosOnly: Bool { operation == "extend" && caps?.extensionVideoOnly == true }
    private var requiresVideo: Bool { operation == "edit" || operation == "extend" }
    private var hasFrames: Bool { caps?.firstLastFrames == true || caps?.singleFrame == true }
    private var limits: GenerationCapabilities.ReferenceLimits? { caps?.referenceLimits }

    static func isSupportedImage(_ item: MediaItem) -> Bool {
        guard item.type == .image, !item.isGIF, !item.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if let mime = item.mimeType?.lowercased(), !mime.isEmpty {
            return ["image/png", "image/jpeg", "image/webp"].contains(mime)
        }
        return ["png", "jpeg", "jpg", "webp"].contains(item.format?.lowercased() ?? "")
    }

    static func canUseInVideo(_ item: MediaItem, models: [GenerationModel]) -> Bool {
        initialSelection(item, models: models) != nil
    }

    static func initialSelection(_ item: MediaItem, models: [GenerationModel])
        -> (model: GenerationModel, operation: String, selection: Selection)? {
        guard isSupportedImage(item) else { return nil }
        // Prefer a guide. A frame-only model can also animate a saved image.
        for operation in ["", "frames"] {
            for model in models {
                let plan = Self(model: model, operation: operation, selections: [])
                if let selection = plan.addition(for: item),
                   Self(model: model, operation: operation, selections: [selection]).problem == nil {
                    return (model, operation, selection)
                }
            }
        }
        return nil
    }

    private var supportsOperation: Bool {
        switch operation {
        case "frames": hasFrames
        case "edit": caps?.videoEditing == true
        case "extend": caps?.videoExtension == true
        default: operation.isEmpty
        }
    }

    private var maximum: Int {
        guard supportsOperation else { return 0 }
        let slots = max(0, caps?.maxReferences ?? 0)
        if frames { return min(slots, caps?.singleFrame == true ? 1 : 2) }
        return caps?.referenceImages == true || requiresVideo ? slots : 0
    }

    private func maximum(_ type: MediaType) -> Int {
        let total = maximum
        switch type {
        case .image: return videosOnly ? 0 : min(total, limits?.maxImages ?? total)
        case .video: return frames ? 0 : min(total, limits?.maxVideos ?? 0)
        case .audio: return frames || videosOnly ? 0 : min(total, limits?.maxAudio ?? 0)
        default: return 0
        }
    }

    var types: [MediaType] { [.image, .video, .audio].filter { maximum($0) > 0 } }
    var imageRoles: [Role] {
        if !frames { return [.reference] }
        return caps?.singleFrame == true ? [.firstFrame] : [.firstFrame, .lastFrame]
    }

    func accepts(_ item: MediaItem) -> Bool {
        maximum(item.type) > 0 && (item.type != .image || Self.isSupportedImage(item))
    }

    func remaining(_ type: MediaType) -> Int {
        let limit = maximum(type)
        guard limit > 0 else { return 0 }
        let used = selections.filter { $0.item.type == type }.count
        return max(0, min(maximum - selections.count, limit - used))
    }

    func availableRole(for item: MediaItem) -> Role? {
        guard accepts(item), remaining(item.type) > 0 else { return nil }
        if frames {
            return imageRoles.first { candidate in !selections.contains { $0.role == candidate } }
        }
        return selections.contains { $0.item.id == item.id } ? nil : .reference
    }

    func addition(for item: MediaItem) -> Selection? {
        availableRole(for: item).map { Selection(item: item, role: $0) }
    }

    private func allowance(_ type: MediaType) -> String {
        let count = maximum(type)
        let name = type == .audio ? "audio clip" : type.rawValue
        return "\(count) \(name)\(count == 1 ? "" : "s")"
    }

    var guidance: String? {
        guard !types.isEmpty else { return nil }
        if frames {
            if maximum == 1 { return "Choose one start frame." }
            return limits?.standaloneLastFrame == true
                ? "Choose a start frame, an end frame or both."
                : "Choose a start frame and an optional end frame."
        }
        if types.count == 1 { return "Up to \(allowance(types[0]))." }
        if limits?.clipLimitPerReference == true, let seconds = limits?.maxClipSeconds {
            return "Up to \(maximum) references. Only the first \(seconds.formatted()) seconds of each clip are used."
        }
        let counts = types.map(allowance).joined(separator: ", ")
        guard let seconds = limits?.maxClipSeconds else { return "Up to \(maximum) references (\(counts))." }
        return "Up to \(counts). Video and audio each allow \(seconds.formatted()) seconds combined."
    }

    private var usesImageDuration: Bool { frames || !selections.isEmpty }
    var availableDurations: [Int] { caps?.durations(hasReferences: usesImageDuration) ?? [] }

    func selectedDuration(_ explicit: Int?) -> Int? {
        guard caps?.durationControl == true else { return nil }
        if operation == "edit", caps?.editPreservesDuration == true { return -1 }
        if let explicit { return explicit }
        let choices = availableDurations
        if choices.contains(-1) { return -1 }
        let preferred = caps?.durationSeconds?[usesImageDuration ? "imageToVideo" : "textToVideo"]?.preferred
        return preferred.flatMap { choices.contains($0) ? $0 : nil } ?? choices.first
    }

    func durationUnavailable(_ explicit: Int?) -> Bool {
        guard let explicit, caps?.durationControl == true else { return false }
        if operation == "edit", caps?.editPreservesDuration == true { return false }
        return !availableDurations.contains(explicit)
    }

    var problem: String? {
        guard supportsOperation else { return "Choose another operation or switch back to a compatible model." }
        if selections.isEmpty {
            if frames { return "Choose a frame." }
            if requiresVideo { return "Choose a saved video." }
            return caps?.textToVideo == false ? "This model requires a saved reference." : nil
        }
        if let issue = capacityProblem ?? sizeProblem ?? durationProblem { return issue }
        if frames { return frameProblem }
        if selections.contains(where: { $0.role != .reference }) {
            return "Change frame roles to Reference or choose a frame operation."
        }
        if Set(selections.map(\.item.id)).count != selections.count { return "Remove duplicate references." }
        if requiresVideo && !selections.contains(where: { $0.item.type == .video }) { return "Choose a saved video." }
        return nil
    }

    private var capacityProblem: String? {
        guard maximum > 0 else {
            return hasFrames ? "Choose a frame operation to use images, or remove the references."
                             : "This model does not support references. Remove them or switch models."
        }
        guard selections.allSatisfy({ accepts($0.item) }) else {
            if videosOnly { return "Only videos can be used for this extension. Remove other media or change operations." }
            if frames { return "Frames require images. Remove any clips or change operations." }
            return "Remove unsupported media or switch models."
        }
        if selections.count > maximum {
            return "Remove \(selections.count - maximum) to meet the limit of \(maximum) or switch models."
        }
        for type in types where selections.filter({ $0.item.type == type }).count > maximum(type) {
            return "This model allows up to \(allowance(type)). Remove extras or switch models."
        }
        return nil
    }

    private var frameProblem: String? {
        let roles = selections.map(\.role)
        if !roles.allSatisfy(imageRoles.contains) {
            return caps?.singleFrame == true ? "Set the image’s role to Start frame." : "Assign each image a frame role."
        }
        if Set(roles).count != roles.count { return "Choose one image per frame role." }
        if limits?.standaloneLastFrame != true && !roles.contains(.firstFrame) { return "Choose a start frame." }
        return nil
    }

    // Validate known metadata locally. The server checks original bytes and
    // inspects clips again, including media that lacks library metadata.
    private var sizeProblem: String? {
        let flux = model?.id == "blackforestlabs/flux-3.1-video"
        var budget = (flux ? 64 : 20) * 1024 * 1024
        for entry in selections where flux || entry.item.type == .image {
            let item = entry.item
            let bytes = max(item.fileSize ?? 0, 0)
            if flux && bytes > (item.type == .video ? 50 : 20) * 1_000_000 {
                return "Choose images and audio up to 20 MB each and videos up to 50 MB each."
            }
            guard bytes <= budget else {
                return flux ? "Keep references within 64 MiB total." : "Keep reference images within 20 MiB total."
            }
            budget -= bytes
        }
        return nil
    }

    private var durationProblem: String? {
        guard limits?.clipLimitPerReference != true, let limit = limits?.maxClipSeconds else { return nil }
        var seconds: [MediaType: Double] = [:]
        for entry in selections where entry.item.type != .image {
            seconds[entry.item.type, default: 0] += max(0, entry.item.duration ?? 0)
        }
        if seconds.values.contains(where: { $0 > limit }) {
            return "Keep video and audio within \(limit.formatted()) seconds each in total."
        }
        return nil
    }
}
