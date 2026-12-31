import Foundation

public struct ComputerResources: Decodable, Sendable {
    public let workspaceCpuMillis: Int
    public let workspaceMemoryBytes: Int64
    public let workspaceStorageGiB: Int?
    public let vmSize: String?
    public struct Disk: Decodable, Sendable {
        public let sizeGiB: Int
        public let sku: String
        public init(sizeGiB: Int, sku: String) {
            self.sizeGiB = sizeGiB
            self.sku = sku
        }
    }
    public struct Hardware: Decodable, Sendable {
        public let vcpus: Int
        public let memoryGiB: Double
        public init(vcpus: Int, memoryGiB: Double) {
            self.vcpus = vcpus
            self.memoryGiB = memoryGiB
        }
    }
    public let dataDisk: Disk?
    public let hardware: Hardware?

    public init(
        workspaceCpuMillis: Int,
        workspaceMemoryBytes: Int64,
        workspaceStorageGiB: Int?,
        vmSize: String?,
        dataDisk: Disk?,
        hardware: Hardware?
    ) {
        self.workspaceCpuMillis = workspaceCpuMillis
        self.workspaceMemoryBytes = workspaceMemoryBytes
        self.workspaceStorageGiB = workspaceStorageGiB
        self.vmSize = vmSize
        self.dataDisk = dataDisk
        self.hardware = hardware
    }
}

public struct ExecutionComputer: Decodable, Identifiable, Sendable {
    public struct Placement: Decodable, Sendable {
        public let profileId: String
        public let provider: String
        public let profileRevision: String?
        public init(profileId: String, provider: String, profileRevision: String?) {
            self.profileId = profileId
            self.provider = provider
            self.profileRevision = profileRevision
        }
    }
    public struct Hosted: Decodable, Sendable {
        public let provider: String
        public let location: String
        public init(provider: String, location: String) {
            self.provider = provider
            self.location = location
        }
    }
    public let id: String
    public let userId: String
    public let name: String
    public let status: String
    public let revision: Int?
    public let assignmentGeneration: Int?
    public let createdAt: String?
    public let updatedAt: String?
    public let placement: Placement
    public let resources: ComputerResources?
    public let hosted: Hosted?
    public let defaultProfileId: String?
    public let executionAvailability: String?
    public let executionUnavailableReason: String?
    public let hostedCapacityLimit: String?

    public enum ExecutionIssue: Sendable {
        case revoked, offline, recoveryRequired
    }

    public var executionIssue: ExecutionIssue? {
        if executionUnavailableReason == "revoked" { return .revoked }
        if status == "ready", executionUnavailableReason == "offline" { return .offline }
        if status == "recovery_required" || (status == "ready" && executionAvailability == "recovery_required") {
            return .recoveryRequired
        }
        return nil
    }

    public var selectable: Bool {
        guard executionIssue == nil else { return false }
        return status == "ready"
            || (hosted?.provider == "azure-vm" && ["starting", "stopped"].contains(status))
    }

    public var canCancelStart: Bool {
        hosted?.provider == "azure-vm" && status == "starting" && hostedCapacityLimit == "provisioned_computers"
    }

    public var actions: [String] {
        if canCancelStart { return ["stop"] }
        guard ["ready", "stopped", "draining", "recovery_required"].contains(status) else { return [] }
        var actions = [String]()
        if status != "ready" { actions.append("start") }
        if status == "ready" { actions.append("drain") }
        if status != "stopped" { actions.append("stop") }
        if hosted == nil { actions.append("delete") }
        return actions
    }

    public init(
        id: String,
        userId: String,
        name: String,
        status: String,
        revision: Int?,
        assignmentGeneration: Int?,
        updatedAt: String?,
        placement: Placement,
        resources: ComputerResources?,
        hosted: Hosted?,
        defaultProfileId: String?,
        executionAvailability: String?,
        hostedCapacityLimit: String?,
        createdAt: String? = nil,
        executionUnavailableReason: String? = nil
    ) {
        self.id = id
        self.userId = userId
        self.name = name
        self.status = status
        self.revision = revision
        self.assignmentGeneration = assignmentGeneration
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.placement = placement
        self.resources = resources
        self.hosted = hosted
        self.defaultProfileId = defaultProfileId
        self.executionAvailability = executionAvailability
        self.executionUnavailableReason = executionUnavailableReason
        self.hostedCapacityLimit = hostedCapacityLimit
    }
}

public struct ComputerOffer: Decodable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let location: String
    public let costEstimate: String?
    public let primary: Bool?
    public let resources: ComputerResources?

    public init(
        id: String,
        name: String,
        location: String,
        costEstimate: String?,
        resources: ComputerResources?,
        primary: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.location = location
        self.primary = primary
        self.costEstimate = costEstimate
        self.resources = resources
    }
}

public struct ComputerInventory: Decodable, Sendable {
    public var computers: [ExecutionComputer]
    public let defaultComputerId: String?
    public let conversationComputerId: String?
    public internal(set) var nextCursor: String?
    public struct Pool: Decodable, Identifiable, Sendable {
        public let id: String
        public let resources: ComputerResources
        public init(id: String, resources: ComputerResources) {
            self.id = id
            self.resources = resources
        }
    }
    public let workspacePools: [Pool]?
    public let executionProfiles: [String]?
    public var availableProfiles: [String] { executionProfiles ?? workspacePools?.map(\.id) ?? [] }
    public let personalProfiles: [ComputerOffer]?
    public struct LegacyOffer: Decodable, Sendable {
        public let id: String
        public let location: String
        public init(id: String, location: String) {
            self.id = id
            self.location = location
        }
    }
    public let personalProfile: LegacyOffer?
    public var offers: [ComputerOffer] {
        personalProfiles ?? personalProfile.map {
            [ComputerOffer(id: $0.id, name: "My Computer", location: $0.location, costEstimate: nil, resources: nil)]
        } ?? []
    }

    public init(
        computers: [ExecutionComputer],
        defaultComputerId: String?,
        conversationComputerId: String?,
        nextCursor: String?,
        workspacePools: [Pool]?,
        executionProfiles: [String]?,
        personalProfiles: [ComputerOffer]?,
        personalProfile: LegacyOffer?
    ) {
        self.computers = computers
        self.defaultComputerId = defaultComputerId
        self.conversationComputerId = conversationComputerId
        self.nextCursor = nextCursor
        self.workspacePools = workspacePools
        self.executionProfiles = executionProfiles
        self.personalProfiles = personalProfiles
        self.personalProfile = personalProfile
    }
}

public struct ComputerWorkspace: Decodable, Identifiable, Sendable {
    public let id: String
    public let status: String
    public let computerId: String?
    public let conversationId: String?
    public let parentRunId: String?
    public let durable: Bool?
    public let gui: Bool?
    public let storageProvisioned: Bool?
    public let waitingForCapacitySince: String?
    public let recoveryReason: String?
    public let createdAt: String?
    public let startedAt: String?
    public let finishedAt: String?
    public let placement: ExecutionComputer.Placement?
    public let generation: Int?
    public var canWatch: Bool { status == "running" && durable == true && gui != false }

    public init(
        id: String,
        status: String,
        computerId: String?,
        conversationId: String?,
        parentRunId: String?,
        durable: Bool?,
        gui: Bool?,
        storageProvisioned: Bool?,
        waitingForCapacitySince: String?,
        recoveryReason: String?,
        createdAt: String?,
        generation: Int?,
        startedAt: String? = nil,
        finishedAt: String? = nil,
        placement: ExecutionComputer.Placement? = nil
    ) {
        self.id = id
        self.status = status
        self.computerId = computerId
        self.conversationId = conversationId
        self.parentRunId = parentRunId
        self.durable = durable
        self.gui = gui
        self.storageProvisioned = storageProvisioned
        self.waitingForCapacitySince = waitingForCapacitySince
        self.recoveryReason = recoveryReason
        self.createdAt = createdAt
        self.generation = generation
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.placement = placement
    }
}
