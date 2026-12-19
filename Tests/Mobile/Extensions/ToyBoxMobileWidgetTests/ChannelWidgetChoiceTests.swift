import Foundation
import Testing
import ToyBoxClient
@testable import ToyBoxMobileWidget

struct ChannelWidgetChoiceTests {
    private func file(_ title: String) -> ChannelWidgetFile {
        ChannelWidgetFile(server: URL(string: "http://127.0.0.1:3210")!, channelID: "studio-demo",
                          channelName: "Studio demo", artifactID: "machine:/demo/\(title).widget", title: title,
                          url: URL(string: "http://127.0.0.1:3210/api/serve/machine/demo/\(title).widget")!)
    }

    @Test func aChosenWidgetShowsUntilItsRemovedAndNoneChosenShowsTheNewest() {
        let newest = file("Holiday")
        let older = file("Shipping")
        var choice = ChannelWidgetChoice()
        #expect(choice.file(in: [newest, older]) == newest)

        choice.widget = ChannelWidgetEntity(older)
        #expect(choice.file(in: [newest, older]) == older)
        #expect(choice.file(in: [newest]) == nil)
    }
}
