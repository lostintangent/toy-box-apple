import AppIntents
import SwiftUI
import ToyBoxMobileIntegrations
import WidgetKit

@main
struct ToyBoxMobileWidgets: WidgetBundle {
    var body: some Widget {
        MobileNeedsYouWidget()
        MobileChannelWidget()
        ChannelActivityWidget()
    }
}

struct WidgetIntents: AppIntentsPackage {
    static var includedPackages: [any AppIntentsPackage.Type] { [ToyBoxMobileIntegrationsPackage.self] }
}
