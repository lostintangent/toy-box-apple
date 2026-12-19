import SwiftUI
import Testing
import ToyBoxKit
import ToyBoxWidgetViews

@MainActor
struct ChannelWidgetCapsuleTests {
    @Test(arguments: [ColorScheme.dark, .light])
    func everyTintsLabelReadsOnItsFillAndMovesOnlyAsFarAsItMust(in scheme: ColorScheme) {
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        for tint in ChannelWidget.Tint.allCases.map(\.color) + [.accentColor] {
            let ink = ChannelWidgetCapsule.ink(tint, in: environment).resolve(in: environment)
            let fill = ChannelWidgetCapsule.fill(tint).resolve(in: environment)
            for surface in ChannelWidgetSurface.all(in: scheme) {
                #expect(ink.contrast(with: fill.over(surface)) >= 4.5, "\(tint) in \(scheme)")
            }
        }
        // Dark's orange already reads on its fill, so it keeps its own color.
        if scheme == .dark {
            #expect(ChannelWidgetCapsule.ink(.orange, in: environment).resolve(in: environment)
                    == Color.orange.resolve(in: environment))
        }
    }
}
