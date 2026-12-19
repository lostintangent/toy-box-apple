import SwiftUI
import Testing
import ToyBoxKit
import ToyBoxWidgetViews

@MainActor
struct ChannelWidgetContrastTests {
    @Test(arguments: [ColorScheme.dark, .light])
    func everyTintsTitleReadsOnTheWidgetAndDarkKeepsItsOwnColors(in scheme: ColorScheme) {
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        for tint in ChannelWidget.Tint.allCases.map(\.color) + [.accentColor] {
            let title = tint.widgetTitle(in: environment).resolve(in: environment)
            for surface in ChannelWidgetSurface.all(in: scheme) {
                #expect(title.contrast(with: surface) >= 4.5, "\(tint) in \(scheme)")
            }
            if scheme == .dark { #expect(title == tint.resolve(in: environment), "\(tint) moved in Dark") }
        }
    }

    @Test(arguments: [ColorScheme.dark, .light])
    func everyTintsButtonLabelReadsOnItsFillAndMovesOnlyAsFarAsItMust(in scheme: ColorScheme) {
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

    @Test(arguments: [ColorScheme.dark, .light])
    func theAppsAccentLabelReadsOnEveryCardAndPopoverInTheApp(in scheme: ColorScheme) {
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        environment.channelWidgetGrows = true
        let ink = ChannelWidgetCapsule.ink(.accentColor, in: environment).resolve(in: environment)
        let fill = ChannelWidgetCapsule.fill(.accentColor).resolve(in: environment)
        for surface in ChannelWidgetSurface.all(in: scheme, inApp: true) {
            #expect(ink.contrast(with: fill.over(surface)) >= 4.5, "\(surface) in \(scheme)")
        }
    }
}
