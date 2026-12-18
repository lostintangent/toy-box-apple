import Foundation
import Testing
@testable import ToyBoxKit

struct ArtifactTests {
    @Test func contentKindsKeepSVGBeforeTheGeneralImageFallback() {
        #expect(ArtifactContentKind(artifact("notes.MD")) == .markdown)
        #expect(ArtifactContentKind(artifact("page.htm")) == .html)
        #expect(ArtifactContentKind(artifact("drawing.svg")) == .svg)
        #expect(ArtifactContentKind(artifact("photo.png")) == .image)
        #expect(ArtifactContentKind(artifact("Holiday.widget")) == .widget)
        #expect(ArtifactContentKind(artifact("report.pdf")) == .file)
    }

    @Test func pagingUsesTheChannelsNewestFirstOrderingWithoutWrapping() {
        let old = artifact("old.md", shared: "2026-10-24T20:00:00Z")
        let latest = artifact("latest.html", shared: "2026-10-24T22:00:00Z")
        let middle = artifact("middle.svg", shared: "2026-10-24T21:00:00Z")
        var pages = ArtifactPageList(artifacts: [old, latest, middle], opening: middle)
        #expect(pages.artifacts.map(\.id) == [latest.id, middle.id, old.id])
        #expect(pages.index == 1)
        let showedLatest = pages.select(latest.id)
        #expect(showedLatest)
        #expect(pages.selected == latest)
        #expect(!pages.canShowPrevious)
        let showedOldest = pages.select(old.id)
        #expect(showedOldest)
        #expect(pages.selected == old)
        #expect(!pages.canShowNext)
        let selectedMissing = pages.select("not-an-artifact")
        #expect(!selectedMissing)
        #expect(pages.selected == old)
        pages.update([latest, middle])
        #expect(pages.selected == nil)
    }

    @Test func aTaskArtifactCanOpenBeforeItAppearsInTheSharedList() {
        let task = artifact("task.md")
        let shared = artifact("shared.svg")
        let pages = ArtifactPageList(artifacts: [shared], opening: task)
        #expect(pages.artifacts == [task, shared])
        #expect(pages.selected == task)
    }

    @Test func artifactsAreNewestFirstWithStableTiesAndUndatedItemsLast() {
        let timestamps: [String?] = [
            nil, "invalid", "2026-10-24T09:00:00.000Z", "2026-10-24T11:00:00+02:00",
            "2026-10-25T09:00:00Z"
        ]
        let artifacts = (0..<128).map { index in
            ChannelArtifact(file: .init(kind: "machine", path: "/\(index)"), title: "\(index)",
                            sharedAt: timestamps[index % timestamps.count])
        }
        let newest = artifacts.filter { $0.sharedAt == timestamps[4] }
        let tied = artifacts.filter { $0.sharedAt == timestamps[2] || $0.sharedAt == timestamps[3] }
        let undated = artifacts.filter { $0.sharedAt == nil || $0.sharedAt == "invalid" }
        #expect(artifacts.newestFirst == newest + tied + undated)
    }

    private func artifact(_ path: String, shared: String? = nil) -> ChannelArtifact {
        ChannelArtifact(file: .init(kind: "machine", path: path), title: path, sharedAt: shared,
                        url: "/api/serve/test/\(path)")
    }
}
