import SwiftUI

/// Show Archived Channels, which brings each server's Archived row into the list. It's off at
/// first, and each device keeps its own.
public struct ShowArchivedChannels: View {
    /// The list and its navigation read the setting under this key.
    public static let key = "showsArchivedChannels"
    @AppStorage(key) private var isOn = false

    public init() {}

    public var body: some View {
        Toggle("Show Archived Channels", systemImage: "archivebox", isOn: $isOn)
    }
}
