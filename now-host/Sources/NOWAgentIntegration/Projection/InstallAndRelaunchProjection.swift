import Foundation

public struct AgentIntegrationInstallReceipt: Codable, Equatable, Sendable {
    public static let waitSeconds: TimeInterval = 240
    public let build: String
    public let sessionID: String

    public init(build: String, sessionID: String) {
        self.build = build
        self.sessionID = sessionID
    }
}

public typealias AgentIntegrationInstallAndRelaunchResult =
    AgentIntegrationProjectedResult<AgentIntegrationInstallReceipt>

public enum InstallAndRelaunchProjection: HostProjection {
    public static let capability = HostCapabilityID("now_install_and_relaunch")
    public static let requires = [AgentIntegrationCapabilityNames.updateCommand]
    public static let exposes = requires
    public static let acceptedArguments: Set<String> = []
    public static let faces: [HostCapabilityFace: HostFaceReach] = [
        .appUI: .reached(file: "ConnectionsModuleView.swift",
                         symbol: "installConfirmed(relaunch: true)"),
        .mcp: .reachedByRegistry,
        .appIntents: .appIntentsFaceNotBuiltYet,
    ]
    public static let availabilityNote =
        "Requires Full Access, automatic relaunch and a different validated guest app."

    public static var operationDescriptor: NOWOperationDescriptor {
        let receipt: [String: Any] = [
            "type": "object", "properties": [
                "build": ["type": "string"], "sessionID": ["type": "string"],
            ], "required": ["build", "sessionID"], "additionalProperties": false,
        ]
        let refusal: [String: Any] = [
            "type": "object", "properties": [
                "code": ["type": "string"], "message": ["type": "string"],
                "reach": ["type": "string"],
            ], "required": ["code", "message"], "additionalProperties": false,
        ]
        let variant = HostProjectionSchema.resultVariant
        return [
            "title": "Install and Relaunch the New Old World Guest",
            "description": """
                Only on explicit user request. Replaces the driven Mac's NOW application                 with the host's validated catalog build (possibly unsigned), keeps the old                 copy in Trash and quits NOW, losing unsaved drafts. Requires Full Access.                 Success verifies a new session on that Mac running the exact offered build.                 If interrupted, check now_list_machines before retrying.
                """,
            "inputSchema": HostProjectionSchema.emptyInput,
            "outputSchema": ["oneOf": [
                variant("completed", "completed", receipt),
                variant("refused", "refused", refusal),
                HostProjectionSchema.unavailableVariant,
            ]],
            "annotations": ["readOnlyHint": false, "destructiveHint": true,
                            "idempotentHint": false, "openWorldHint": false],
        ]
    }

    public static func invoke(_ arguments: HostProjectionArguments,
                              through client: AgentIntegrationClient) async -> HostProjectionOutcome {
        if let error = arguments.refusalIfAnyPresent(tool: capability) {
            return .invalidArguments(error)
        }
        return .value(.init(await client.installAndRelaunch()))
    }
}
