import ToyBoxClient
import ToyBoxKit
import Foundation

/// When the menu bar extra appears. See the spec's Menu bar extra.
enum MenuBarVisibility: String, CaseIterable, Identifiable {
    case always, whenActive, never

    static let key = "showInMenuBar"
    /// How long the item stays after the last activity ends, so short gaps between agent turns
    /// don't shift the menu bar.
    static let linger: Duration = .seconds(10)

    var id: Self { self }

    var title: String {
        switch self {
        case .always: "Always"
        case .whenActive: "When Active"
        case .never: "Never"
        }
    }
}

/// What the menu bar extra says: one image for the whole team, and the channels behind it.
/// Waiting and working come from the same functions as the sidebar, so the two never disagree.
struct MenuBarStatus: Equatable {
    enum State: Equatable { case waiting, working, idle, disconnected }

    struct Section: Equatable {
        var items: [Input]
        var overflow: Int
    }

    /// One channel as the sidebar sees it.
    struct Input: Equatable, Identifiable {
        var target: ChannelTarget
        var channel: Channel
        /// Lead first, as the sidebar row's avatar stack orders them.
        var working: [ChannelAgent]

        var id: ChannelTarget { target }

        /// Who's working, by name.
        var subtitle: String {
            let names = working.map(\.name)
            switch names.count {
            case 0: return ""
            case 1: return "\(names[0]) is working"
            case 2: return "\(names[0]) and \(names[1]) are working"
            case 3: return "\(names[0]), \(names[1]) and \(names[2]) are working"
            default: return "\(names[0]), \(names[1]) and \(names.count - 2) others are working"
            }
        }
    }

    static let workingLimit = 3

    var waiting: [ChannelWaitingRequest] = []
    var working: [Input] = []
    var workingAgents = 0
    /// The servers that can't be reached, by name.
    var unreachableHost: String?

    var state: State {
        if !waiting.isEmpty { return .waiting }
        if workingAgents > 0 { return .working }
        return unreachableHost == nil ? .idle : .disconnected
    }

    /// Whether When Active shows the item.
    var isActive: Bool { state == .waiting || state == .working }

    var icon: MenuBarIcon {
        switch state {
        case .waiting: .waiting
        case .working: .working
        case .idle, .disconnected: .face
        }
    }

    var accessibilityValue: String {
        let agents = Self.count(workingAgents, "agent") + " working"
        switch state {
        case .waiting:
            let channels = Self.count(waiting.count, "channel") + " waiting for you"
            return workingAgents > 0 ? "\(channels), \(agents)" : channels
        case .working: return agents
        case .idle: return "No agents working"
        case .disconnected: return "Not connected"
        }
    }

    var workingSection: Section {
        Section(items: Array(working.prefix(Self.workingLimit)), overflow: max(working.count - Self.workingLimit, 0))
    }

    private static func count(_ value: Int, _ noun: String) -> String {
        "\(value) \(noun)\(value == 1 ? "" : "s")"
    }
}

extension MenuBarStatus {
    /// Waiting requests in their shared order, then channels with working agents and no request,
    /// most recently updated first.
    init(requests: [ChannelWaitingRequest] = [], _ inputs: [Input], unreachableHost: String?) {
        self.unreachableHost = unreachableHost
        workingAgents = inputs.reduce(0) { $0 + $1.working.count }
        waiting = requests
        let waitingTargets = Set(requests.map(\.target))
        working = inputs.filter { !waitingTargets.contains($0.target) && !$0.working.isEmpty }
            .map { input in (input, (try? Date(input.channel.updatedAt, strategy: .iso8601)) ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
    }
}
