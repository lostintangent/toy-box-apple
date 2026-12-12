import AppKit
import ToyBoxClient
import ToyBoxKit
import Observation
import UserNotifications

@MainActor @Observable
final class ChannelNotifications: NSObject, UNUserNotificationCenterDelegate {
    struct Activation: Equatable {
        var channel: ChannelNotification.Activation
        var serverURL: String
    }

    private(set) var authorization: UNAuthorizationStatus = .notDetermined
    private(set) var error: String?
    @ObservationIgnored var onActivate: ((Activation) -> Void)?
    /// Finds the waiting channel whose newest request is at a sequence, in its server's channel list.
    @ObservationIgnored var resolveRequest: ((Channel, Int, String) -> ChannelWaitingRequest?)?
    /// Saves a reply to the outbox, which delivers it to its server now or once that's current again.
    /// A choice that no longer sends opens its channel with the choice in the draft instead.
    @ObservationIgnored var send: ((NotificationReply) async -> Void)?
    /// Each server's state, by its address as the app saved it.
    @ObservationIgnored private var servers: [String: Server] = [:]
    @ObservationIgnored private let center = UNUserNotificationCenter.current()
    @ObservationIgnored private let replyCategories = ReplyCategoryPublisher(base: ChannelNotifications.baseCategories())

    private struct Server {
        var policy = ChannelNotification.Policy()
        var current: Current?
        var withdrawn: Current?
    }

    /// What a server's catalog last said, which decides what's delivered and what's withdrawn.
    private struct Current {
        var channels: [Channel]
        var activeChannelID: String?

        /// Only these change what withdrawal removes, so a poll that changes nothing else doesn't
        /// ask Notification Center for its delivered notifications again.
        func withdrawsLike(_ other: Current?) -> Bool {
            guard let other, activeChannelID == other.activeChannelID,
                  channels.count == other.channels.count else { return false }
            return zip(channels, other.channels).allSatisfy {
                $0.id == $1.id && $0.requestSequence == $1.requestSequence && $0.seenThrough == $1.seenThrough
            }
        }
    }

    override init() {
        super.init()
        center.delegate = self
        Task { await replyCategories.publish() }
    }

    /// The shared reply categories plus the morning digest, which only the Mac posts.
    static func baseCategories() -> Set<UNNotificationCategory> {
        ReplyCategories.baseCategories().union([
            UNNotificationCategory(identifier: MorningDigest.category, actions: [], intentIdentifiers: []),
        ])
    }

    func refreshAuthorization() async {
        authorization = await center.notificationSettings().authorizationStatus
    }

    func enable() async -> Bool {
        error = nil
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            await refreshAuthorization()
            return granted
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    /// Forgets a server that's removed or moved, and withdraws what it delivered.
    func forget(_ serverURL: String) {
        servers[serverURL] = nil
        Task {
            let delivered = await center.deliveredNotifications().compactMap {
                Self.delivered(identifier: $0.request.identifier, userInfo: $0.request.content.userInfo)
            }
            let identifiers = delivered.filter { $0.scope == serverURL }.map(\.identifier)
            if !identifiers.isEmpty { center.removeDeliveredNotifications(withIdentifiers: identifiers) }
        }
    }

    func update(channels: [Channel], activeChannelID: String?, serverURL: String) {
        var server = servers[serverURL] ?? Server()
        server.current = Current(channels: channels, activeChannelID: activeChannelID)
        let milestones = server.policy.milestones(
            channels: channels, activeChannelID: activeChannelID,
            enabled: UserDefaults.standard.bool(forKey: "notificationsEnabled"),
            requests: UserDefaults.standard.object(forKey: "requestNotifications") as? Bool != false,
            completions: UserDefaults.standard.bool(forKey: "completionNotifications")
        )
        servers[serverURL] = server
        for milestone in milestones {
            deliver(milestone, serverURL: serverURL)
        }
        withdrawStale(serverURL)
    }

    private func deliver(_ event: ChannelNotification.Milestone, serverURL: String) {
        let waiting = event.kind == .request ? resolveRequest?(event.channel, event.sequence, serverURL) : nil
        let content = Self.content(for: event, serverURL: serverURL, waiting: waiting)
        Task {
            if let labels = content.userInfo["replies"] as? [String] {
                await replyCategories.publish(adding: ReplyCategories.category(labels: labels))
            }
            await add(UNNotificationRequest(
                identifier: "\(serverURL):\(event.channel.id):\(event.kind.rawValue):\(event.sequence)",
                content: content, trigger: nil))
            // A request answered while it was being added is withdrawn as soon as it lands.
            withdrawStale(serverURL, force: true)
        }
    }

    /// A request offers its choices only while it's the one open, since a choice sends at once and a
    /// reply answers every open request. A newer one withdraws this notification, so it never keeps
    /// choices that have stopped sending.
    static func content(for event: ChannelNotification.Milestone, serverURL: String,
                        waiting: ChannelWaitingRequest?) -> UNNotificationContent {
        let request = waiting?.request
        let content = UNMutableNotificationContent()
        content.title = event.channel.name
        content.sound = .default
        content.categoryIdentifier = event.kind.rawValue
        content.threadIdentifier = "\(serverURL):\(event.channel.id)"
        var info: [String: Any] = ["channelID": event.channel.id, "channelName": event.channel.name,
                                   "sequence": event.sequence, "kind": event.kind.rawValue, "serverURL": serverURL]
        switch event.kind {
        case .request:
            if let request {
                content.body = ChannelNotification.Content(request: request).body
                if let requester = request.requester {
                    info["handle"] = requester.handle
                }
                let labels = request.message.suggestedReplies
                if !labels.isEmpty, waiting?.choiceSends == true {
                    content.categoryIdentifier = ReplyCategories.identifier(labels: labels)
                    info["replies"] = labels
                }
            } else {
                content.body = ChannelNotification.Content.waitingBody
            }
        case .completion:
            content.body = ChannelNotification.Content.completionBody
        }
        content.userInfo = info
        return content
    }

    private func add(_ request: UNNotificationRequest) async {
        do { try await center.add(request) }
        catch { self.error = error.localizedDescription }
    }

    func deliverMorningDigest(_ digest: MorningDigest.Content, identifier: String) async throws {
        guard let content = Self.morningDigestContent(digest) else { return }
        try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
    }

    /// Opens the busiest channel, on its own server.
    static func morningDigestContent(_ digest: MorningDigest.Content) -> UNNotificationContent? {
        guard let busiest = digest.busiest else { return nil }
        let content = UNMutableNotificationContent()
        content.title = "Morning digest"
        content.body = digest.body
        content.categoryIdentifier = MorningDigest.category
        content.threadIdentifier = MorningDigest.category
        content.userInfo = ["channelID": busiest.channelID, "channelName": busiest.name,
                            "kind": MorningDigest.category, "serverURL": busiest.serverURL]
        return content
    }

    private func withdrawStale(_ serverURL: String, force: Bool = false) {
        guard let current = servers[serverURL]?.current,
              force || !current.withdrawsLike(servers[serverURL]?.withdrawn) else { return }
        servers[serverURL]?.withdrawn = current
        Task {
            let delivered = await center.deliveredNotifications().compactMap {
                Self.delivered(identifier: $0.request.identifier, userInfo: $0.request.content.userInfo)
            }
            guard let current = self.servers[serverURL]?.current else { return }
            let stale = ChannelNotification.Delivered.stale(delivered, channels: current.channels,
                                                  scope: serverURL,
                                                  activeChannelID: current.activeChannelID)
            if !stale.isEmpty { center.removeDeliveredNotifications(withIdentifiers: stale) }
        }
    }

    /// Digests are never withdrawn, so they never reach the stale check.
    nonisolated static func delivered(identifier: String, userInfo: [AnyHashable: Any]) -> ChannelNotification.Delivered? {
        guard let server = userInfo["serverURL"] as? String, let channelID = userInfo["channelID"] as? String,
              let kind = userInfo["kind"] as? String, kind != MorningDigest.category else { return nil }
        return .init(identifier: identifier, scope: server, channelID: channelID,
                     kind: ChannelPushPayload.Kind(rawValue: kind), sequence: userInfo["sequence"] as? Int ?? 0)
    }

    /// Saves a reply or choice without bringing the app forward, then clears its notification, since
    /// the outbox or the channel's draft owns it from there.
    private func save(_ reply: NotificationReply, from identifier: String) async {
        guard let send else { return }
        await send(reply)
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    private func presentation(kind: String?, channelID: String?, serverURL: String?) -> UNNotificationPresentationOptions {
        let active = serverURL.flatMap { servers[$0]?.current?.activeChannelID }
        let isActive = active != nil && active == channelID
        return NotificationPresentation.options(kind: kind, isActiveChannel: isActive)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let info = notification.request.content.userInfo
        let kind = info["kind"] as? String
        let channelID = info["channelID"] as? String
        let server = info["serverURL"] as? String
        return await presentation(kind: kind, channelID: channelID, serverURL: server)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let id = info["channelID"] as? String, let server = info["serverURL"] as? String else { return }
        let kind = info["kind"] as? String
        let sequence = info["sequence"] as? Int
        if let reply = NotificationReply(action: response.actionIdentifier,
                                         text: (response as? UNTextInputNotificationResponse)?.userText, info: info) {
            await save(reply, from: response.notification.request.identifier)
        } else if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            let activation = Activation(
                channel: .init(channelID: id, kind: kind.flatMap(ChannelPushPayload.Kind.init(rawValue:)),
                               sequence: sequence),
                serverURL: server)
            await MainActor.run { onActivate?(activation) }
        }
    }
}
