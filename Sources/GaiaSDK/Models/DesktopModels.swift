import Foundation

public struct DesktopViewBinding: Codable, Sendable {
    public let viewId: String
    public let generation: Int
    public let parentRunId: String

    public init(viewId: String, generation: Int, parentRunId: String) {
        self.viewId = viewId
        self.generation = generation
        self.parentRunId = parentRunId
    }

    public var fields: [String: JSONValue] {
        ["viewId": .string(viewId), "generation": .number(Double(generation)), "parentRunId": .string(parentRunId)]
    }

    var query: [URLQueryItem] {
        [.init(name: "viewId", value: viewId), .init(name: "generation", value: String(generation)),
         .init(name: "parentRunId", value: parentRunId)]
    }
}

public struct DesktopAuthority: Decodable, Sendable {
    public struct Control: Decodable, Sendable {
        public struct Controller: Decodable, Sendable {
            public let kind: String
            public let currentView: Bool?

            public init(kind: String, currentView: Bool?) {
                self.kind = kind
                self.currentView = currentView
            }
        }
        public let revision: Int
        public let epoch: Int
        public let controller: Controller
        public let pendingInput: [String: JSONValue]?
        public init(revision: Int, epoch: Int, controller: Controller, pendingInput: [String: JSONValue]?) {
            self.revision = revision
            self.epoch = epoch
            self.controller = controller
            self.pendingInput = pendingInput
        }

        public var owned: Bool { controller.kind == "human" && controller.currentView == true }
    }
    public let workspaceId: String
    public let parentRunId: String
    public let generation: Int
    public let control: Control?

    public init(workspaceId: String, parentRunId: String, generation: Int, control: Control?) {
        self.workspaceId = workspaceId
        self.parentRunId = parentRunId
        self.generation = generation
        self.control = control
    }
}

public struct DesktopPerformance: Decodable, Sendable {
    public struct Usage: Decodable, Sendable {
        public let cpuMillis: Double
        public let memoryBytes: Double
    }
    public let supports60: Bool
    public let orderedPointer: Bool?
    public let interactiveDrag: Bool?
    public let hoverGesture: Bool?
    public let usage: Usage?
}

public struct DesktopReceipt: Decodable, Sendable {
    public let commandId: String
    public let action: String
    public let success: Bool
    public let controlRevision: Int?

    public init(commandId: String, action: String, success: Bool, controlRevision: Int?) {
        self.commandId = commandId
        self.action = action
        self.success = success
        self.controlRevision = controlRevision
    }
}

public struct DesktopScreenshot: Decodable, Sendable {
    public let image: String
    public let mimeType: String
}
