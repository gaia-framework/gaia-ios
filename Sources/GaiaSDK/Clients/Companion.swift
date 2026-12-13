import Foundation

/// A bounded presentation cue. Unknown labels never reach the character renderer.
public struct CompanionDirection: Codable, Equatable, Sendable {
    public enum Gesture: String, Codable, CaseIterable, Sendable {
        case rest, nod, comfort, consider, wonder, wave
        case jump, laugh, shrug, bow, dance, look
        case shake, stretch, typing, workflow, reassure, welcome
        case listen, present, cheer, breathe, salute, thanks
        case offer, point, ponder, shy, chuckle, flinch
        case steady, groove, peek, farewell, count, compare
        case recall, devices, time, tiny, wide, pause
        case approve, invite, highFive, trace, leanIn, acknowledge
        case lookUp, glance, shift, shoulderLift, bounce, gather
        case straighten, softShake, release, underline, realization, reconsider
        case apologeticDip, hesitantReach, quietCelebration, doubleTake, listeningAdjustment, thoughtfulPacing
        case friendlyBob, returnAttention, suppressedLaugh, encouragingPush
    }
    public enum Face: String, Codable, CaseIterable, Sendable {
        case neutral = "Neutral", happy = "Happy", curious = "Curious", surprised = "Surprised", excited = "Excited", thinking = "Thinking"
        case focused = "Focused", soft = "Soft", grateful = "Grateful", pensive = "Pensive", skeptical = "Skeptical", sleep = "Sleep"
        case wink = "Wink", concerned = "Concerned", sad = "Sad", determined = "Determined", amazed = "Amazed", adoring = "Adoring"
        case puzzled = "Puzzled", deadpan = "Deadpan", delighted = "Delighted", bashful = "Bashful", relieved = "Relieved", playful = "Playful"
        case startled = "Startled", scanning = "Scanning", attentive = "Attentive", hopeful = "Hopeful", serious = "Serious", assured = "Assured"
        case drowsy = "Drowsy", spark = "Spark", proud = "Proud", fascinated = "Fascinated", amused = "Amused", sheepish = "Sheepish"
        case reassured = "Reassured", sympathetic = "Sympathetic", pleasantSurprise = "PleasantSurprise", anticipating = "Anticipating", engaged = "Engaged", uncertain = "Uncertain"
        case realization = "Realization", apologetic = "Apologetic", suppressedAmusement = "SuppressedAmusement", disappointed = "Disappointed", intrigued = "Intrigued", hesitant = "Hesitant"
        case knowingSmile = "KnowingSmile", admiration = "Admiration", compassionateConcern = "CompassionateConcern"
    }
    public enum Mood: String, Codable, CaseIterable, Sendable {
        case steady, warm, bright, tender, curious, focused
        case playful, reflective, serene, proud, earnest, cautious
        case patient, inspired, solemn, confident, relieved, fascinated
        case amused, compassionate, anticipatory, engaged, optimistic, protective
        case reassuring, nostalgic, motivated, contemplative, affectionate, encouraging
        case content
    }
    public enum Style: String, Codable, CaseIterable, Sendable {
        case calm, balanced, lively
    }
    public enum Delivery: String, Codable, CaseIterable, Sendable {
        case still, light, natural, emphatic
    }
    public enum Activity: String, Codable, CaseIterable, Sendable {
        case working, researching, tool, approval, completed, failed
        case cancelled
    }

    public struct Step: Codable, Equatable, Sendable {
        public enum Phase: String, Codable, Sendable { case lead, bridge, settle }
        public let phase: Phase
        public let gesture: Gesture
        public let face: Face
        public let mood: Mood
        public let style: Style
        public let delivery: Delivery
    }

    public let gesture: Gesture
    public let face: Face
    public let mood: Mood
    public let style: Style
    public let delivery: Delivery
    public var sequence: [Step]?

    public init(gesture: Gesture, face: Face, mood: Mood, style: Style, delivery: Delivery) {
        self.gesture = gesture
        self.face = face
        self.mood = mood
        self.style = style
        self.delivery = delivery
    }
}

public struct CompanionLine: Encodable, Sendable {
    public enum Speaker: String, Encodable, Sendable { case user, assistant }
    public let speaker: Speaker
    public let text: String

    public init(speaker: Speaker, text: String) {
        self.speaker = speaker
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var units = trimmed.utf16.prefix(480)
        if let last = units.last, (0xD800...0xDBFF).contains(last) { units = units.dropLast() }
        self.text = String(decoding: units, as: UTF16.self)
    }
}

public enum CompanionEvent: Sendable {
    case voice(session: String, captions: [CompanionLine], personalize: Bool)
    case voiceActivity(session: String, activity: CompanionDirection.Activity)
    case message(run: String, personalize: Bool)
    case runActivity(run: String, activity: CompanionDirection.Activity)
}

struct CompanionPayload: Encodable {
    struct Pose: Encodable {
        let gesture: CompanionDirection.Gesture
        let face: CompanionDirection.Face
    }

    let style: CompanionDirection.Style
    var previous: CompanionDirection?
    let recent: [Pose]?
    var lines: [CompanionLine]?
    var dialogue: Bool?
    var personalize: Bool?
    var activity: CompanionDirection.Activity?

    init(event: CompanionEvent, style: CompanionDirection.Style, history: [CompanionDirection]) throws {
        self.style = style
        previous = history.last
        previous?.sequence = nil
        recent = history.isEmpty ? nil : history.suffix(4).map { Pose(gesture: $0.gesture, face: $0.face) }
        switch event {
        case let .voice(_, captions, allowed):
            let context = Array(captions.filter { !$0.text.isEmpty }.suffix(4))
            guard context.contains(where: { $0.speaker == .user }) else { throw VoiceProtocolError.incompatible }
            lines = context
            personalize = allowed
        case let .voiceActivity(_, phase):
            lines = []
            activity = phase
        case let .message(_, allowed):
            dialogue = true
            personalize = allowed
        case let .runActivity(_, phase):
            activity = phase
        }
    }
}

extension GaiaClient {
    /// Uses the caller's current session. The server resolves text for owned runs.
    public func decideCompanion(_ event: CompanionEvent, style: CompanionDirection.Style,
                                history: [CompanionDirection] = []) async throws -> CompanionDirection {
        let path: String
        switch event {
        case let .voice(id, _, _), let .voiceActivity(id, _):
            path = "/voice/sessions/\(try voice.pathIdentity(id))/companion-direction"
        case let .message(id, _), let .runActivity(id, _):
            path = "/runs/\(try voice.pathIdentity(id))/companion/decisions"
        }
        let body = try CompanionPayload(event: event, style: style, history: history)
        let response: CompanionDirection = try await requestJSON(path, method: .POST, payload: body)
        let sequence = response.sequence ?? []
        let order: [CompanionDirection.Step.Phase] = [.lead, .bridge, .settle]
        guard order.filter({ phase in sequence.contains { $0.phase == phase } }) == sequence.map(\.phase)
        else { throw VoiceProtocolError.incompatible }
        return response
    }
}
