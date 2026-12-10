/// Notifications delivered to this device, and the rules for withdrawing the ones that no longer say something true.
public enum ChannelNotification {
    /// A notification delivered to this device.
    public struct Delivered: Equatable, Sendable {
        public var identifier: String
        /// The server a desktop notification came from, or the registration a phone push targets.
        public var scope: String
        public var channelID: String
        /// Nil for local notices, such as a reply that failed to send.
        public var kind: ChannelPushPayload.Kind?
        public var sequence: Int

        public init(identifier: String, scope: String, channelID: String,
                    kind: ChannelPushPayload.Kind?, sequence: Int) {
            self.identifier = identifier
            self.scope = scope
            self.channelID = channelID
            self.kind = kind
            self.sequence = sequence
        }

        public init(identifier: String, payload: ChannelPushPayload) {
            self.init(identifier: identifier, scope: payload.registrationID, channelID: payload.channelID,
                      kind: payload.kind, sequence: payload.sequence)
        }

        /// A request goes once its `requestSequence` changes or clears, a completion once it's been
        /// seen, and everything once its channel is active in a key window. Another scope's
        /// notifications stay until that scope is current again.
        public static func stale(_ delivered: [Delivered], channels: [Channel], scope: String,
                                 activeChannelID: String?) -> [String] {
            let byID = Dictionary(channels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return delivered.filter { item in
                guard item.scope == scope else { return false }
                if item.channelID == activeChannelID { return true }
                guard let channel = byID[item.channelID] else { return item.kind == .request }
                switch item.kind {
                case .request: return channel.requestSequence != item.sequence
                case .completion: return channel.seenThrough >= item.sequence
                case nil: return false
                }
            }.map(\.identifier)
        }
    }

    /// Where a tap leads. Only a request opens on its message, so other kinds carry no sequence.
    public struct Activation: Equatable, Sendable {
        public var channelID: String
        public var sequence: Int?

        public init(channelID: String, kind: ChannelPushPayload.Kind?, sequence: Int?) {
            self.channelID = channelID
            self.sequence = kind == .request ? sequence : nil
        }
    }

    /// A channel's new request or completion, which this device notifies about.
    public struct Milestone: Equatable, Sendable {
        public let channel: Channel
        public let sequence: Int
        public let kind: ChannelPushPayload.Kind

        public init(channel: Channel, sequence: Int, kind: ChannelPushPayload.Kind) {
            self.channel = channel
            self.sequence = sequence
            self.kind = kind
        }
    }

    /// Which of a server's catalog updates notify: each request or unseen completion once, never the
    /// ones already there at the first update, and none for the active channel, an archived one or
    /// while turned off, which also don't come back once they're turned on or it's unarchived.
    public struct Policy: Sendable {
        private var last: [String: (request: Int?, completion: Int?)] = [:]
        private var hasBaseline = false

        public init() {}

        public mutating func milestones(channels: [Channel], activeChannelID: String?, enabled: Bool,
                                        requests: Bool = true, completions: Bool = false) -> [Milestone] {
            let shouldNotify = hasBaseline
            hasBaseline = true
            var result: [Milestone] = []
            for channel in channels {
                let old = last[channel.id]
                last[channel.id] = (channel.requestSequence, channel.completedSequence)
                guard shouldNotify, enabled, channel.id != activeChannelID, channel.group != .archived else { continue }
                if let sequence = channel.requestSequence, old?.request != sequence, requests {
                    result.append(Milestone(channel: channel, sequence: sequence, kind: .request))
                } else if let sequence = channel.completedSequence, sequence > channel.seenThrough,
                          old?.completion != sequence, completions {
                    result.append(Milestone(channel: channel, sequence: sequence, kind: .completion))
                }
            }
            return result
        }
    }
}
