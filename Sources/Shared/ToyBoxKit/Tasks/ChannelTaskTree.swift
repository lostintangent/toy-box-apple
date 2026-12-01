import Foundation

extension Array where Element == ChannelTask {
    public var diff: DiffStats? {
        var total: DiffStats?
        for task in self {
            for stats in [task.diff, (task.children ?? []).diff].compactMap({ $0 }) {
                total = .init(added: (total?.added ?? 0) + stats.added,
                              removed: (total?.removed ?? 0) + stats.removed)
            }
        }
        return total
    }

    /// The tasks at one level that hold work in progress, each whole, so its counts, diff and timing
    /// still describe every child. Callers apply this to each level of the tree.
    public var holdingWorkInProgress: [ChannelTask] {
        filter(\.holdsWorkInProgress)
    }

    public func unassigning(agentId: String) -> [ChannelTask] {
        map { task in
            var next = task
            if next.owner == .agent(agentId) { next.owner = nil }
            if let children = next.children { next.children = children.unassigning(agentId: agentId) }
            return next
        }
    }

    public func unlinking(artifactId: String) -> [ChannelTask] {
        map { task in
            var next = task
            if next.artifactId == artifactId { next.artifactId = nil }
            if let children = next.children { next.children = children.unlinking(artifactId: artifactId) }
            return next
        }
    }
}

extension ChannelTask {
    /// Whether this task or any descendant is in progress.
    public var holdsWorkInProgress: Bool {
        status == "in_progress" || (children ?? []).contains { $0.holdsWorkInProgress }
    }

    /// Parents start collapsed unless work is in progress under them, so the list leads with what's
    /// moving. The web pane collapses only done parents.
    public var isExpandedByDefault: Bool { holdsWorkInProgress }

    /// Which parents show their children, for one visit to a channel. A parent follows its default until
    /// someone toggles it, and the toggle holds until the default changes.
    public struct Disclosure: Equatable, Sendable {
        private struct Toggle: Equatable, Sendable {
            let expandedByDefault: Bool
            let expanded: Bool
        }

        /// Toggles under the key each app names its tasks with.
        private var toggles: [String: Toggle] = [:]

        public init() {}

        public func isExpanded(_ task: ChannelTask, key: String) -> Bool {
            guard let toggle = toggles[key], toggle.expandedByDefault == task.isExpandedByDefault else {
                return task.isExpandedByDefault
            }
            return toggle.expanded
        }

        public mutating func set(_ expanded: Bool, _ task: ChannelTask, key: String) {
            toggles[key] = Toggle(expandedByDefault: task.isExpandedByDefault, expanded: expanded)
        }

        /// Drops the toggles of tasks the tree no longer holds, and of tasks whose default changed while
        /// their row was hidden, so an old toggle never comes back. Walks the whole tree, so a hidden
        /// parent still follows its work. `childKey` names a child under its parent's key.
        public mutating func reconcile(_ roots: [(key: String, task: ChannelTask)],
                                       childKey: (_ parent: String, _ child: ChannelTask) -> String) {
            var kept: [String: Toggle] = [:]
            func visit(_ key: String, _ task: ChannelTask) {
                if let toggle = toggles[key], toggle.expandedByDefault == task.isExpandedByDefault {
                    kept[key] = toggle
                }
                for child in task.children ?? [] { visit(childKey(key, child), child) }
            }
            for root in roots { visit(root.key, root.task) }
            toggles = kept
        }
    }

    public var showsChildProgress: Bool { children?.isEmpty == false }

    /// The diff a task row shows, its own and every descendant's, once the task has started.
    public var visibleDiff: DiffStats? { status == "pending" ? nil : [self].diff }

    /// The children a row shows. Its progress and diff still count every child.
    public func visibleChildren(onlyInProgress: Bool) -> [ChannelTask] {
        onlyInProgress ? (children ?? []).holdingWorkInProgress : children ?? []
    }

    /// A task row's spoken label: "Build the workshop, in progress, 1 of 2 subtasks done, 5 minutes
    /// elapsed, 1,522 additions, 114 deletions, owner Pixel".
    public func spoken(timing: Timing?, agents: [ChannelAgent]) -> String {
        var parts = [title, statusDescription]
        if showsChildProgress {
            let progress = (children ?? []).progress
            parts.append("\(progress.done) of \(progress.total) subtasks done")
        }
        if let timing { parts.append(timing.spoken) }
        if let visibleDiff { parts.append(visibleDiff.spoken) }
        if let owner = owner(in: agents) { parts.append("owner \(owner.name)") }
        return parts.joined(separator: ", ")
    }

    public var statusDescription: String {
        switch status {
        case "in_progress": "in progress"
        case "done": "done"
        case "blocked": "blocked"
        default: "pending"
        }
    }
}

