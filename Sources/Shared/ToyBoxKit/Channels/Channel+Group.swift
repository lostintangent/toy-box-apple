extension [Channel] {
    /// A server's channels as its list shows them: the pinned ones, then the rest, each keeping
    /// this order, which is newest first. Archived channels wait in `archived`.
    public var listOrder: [Channel] { filter { $0.group == .pinned } + filter { $0.group == nil } }

    /// The archived channels, in this order, which the Archived row holds while it's shown.
    public var archived: [Channel] { filter { $0.group == .archived } }

    /// Every channel the list can show, in its order, with the archived ones last while they're shown.
    public func listOrder(showingArchived: Bool) -> [Channel] { showingArchived ? listOrder + archived : listOrder }
}
