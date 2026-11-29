import ToyBoxKit

/// Mock streams send events the way the server writes them. Only tests encode one.
extension ChannelSubscriptionEvent: Encodable {
    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .snapshot(let state):
            try values.encode("snapshot", forKey: .type)
            try values.encode(state, forKey: .state)
        case .resumed:
            try values.encode("resumed", forKey: .type)
        case .deleted(let channelId):
            try values.encode("deleted", forKey: .type)
            try values.encode(channelId, forKey: .channelId)
        case .unknown(let type):
            try values.encode(type, forKey: .type)
        case .change(let event, let revision):
            try values.encode(revision, forKey: .revision)
            switch event {
            case .message(let message):
                try values.encode("message", forKey: .type)
                try values.encode(message, forKey: .message)
            case .reaction(let sequence, let agentId, let reaction):
                try values.encode("reaction", forKey: .type)
                try values.encode(sequence, forKey: .sequence)
                try values.encode(agentId, forKey: .agentId)
                try values.encode(reaction, forKey: .reaction)
            case .tasks(let tasks):
                try values.encode("tasks", forKey: .type)
                try values.encode(tasks, forKey: .tasks)
            case .model(let model, let updatedAt):
                try values.encode("model", forKey: .type)
                try values.encode(model, forKey: .model)
                try values.encode(updatedAt, forKey: .updatedAt)
            case .read(let seenThrough):
                try values.encode("read", forKey: .type)
                try values.encode(seenThrough, forKey: .seenThrough)
            case .bookmarks(let bookmarks):
                try values.encode("bookmarks", forKey: .type)
                try values.encode(bookmarks, forKey: .bookmarks)
            case .member(let member):
                try values.encode("member", forKey: .type)
                try values.encode(member, forKey: .member)
            case .status(let agentId, let status):
                try values.encode("status", forKey: .type)
                try values.encode(agentId, forKey: .agentId)
                try values.encodeIfPresent(status, forKey: .status)
            }
        }
    }
}
