import ToyBoxKit
import SwiftUI

package enum ChannelOverviewSummary {
    case team(Int), tasks(ChannelTask.Progress), artifacts(Int), routines(Int)

    package var title: String {
        switch self {
        case .team: "Team Members"
        case .tasks: "Tasks"
        case .artifacts: "Artifacts"
        case .routines: "Routines"
        }
    }

    package var count: String {
        switch self {
        case .tasks(let progress): progress.total == 0 ? "0" : "\(progress.done)/\(progress.total)"
        case .team(let count), .artifacts(let count), .routines(let count): String(count)
        }
    }

    package var spoken: String {
        let detail = switch self {
        case .tasks(let progress):
            progress.total == 0 ? "no tasks"
                : "\(progress.done) of \(progress.total) top-level \(progress.total == 1 ? "task" : "tasks") complete"
        case .team(let count): "\(count) \(count == 1 ? "agent" : "agents")"
        case .artifacts(let count): "\(count) shared \(count == 1 ? "artifact" : "artifacts")"
        case .routines(let count): "\(count) \(count == 1 ? "routine" : "routines")"
        }
        return "\(title), \(detail)"
    }
}
