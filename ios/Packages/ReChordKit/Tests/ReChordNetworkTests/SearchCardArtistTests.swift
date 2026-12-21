// ReChordNetworkTests — Artist card rows that list only "Song • 4:30" inherit the card's artist.

import Foundation
import Testing
import ReChordCore
@testable import ReChordNetwork

@Suite("Search card artist credit")
struct SearchCardArtistTests {
    private func listRow(videoId: String, title: String, subtitleRuns: [String]) -> [String: Any] {
        [
            "musicResponsiveListItemRenderer": [
                "playlistItemData": ["videoId": videoId],
                "flexColumns": [
                    ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": title]]]]],
                    ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": subtitleRuns.map { ["text": $0] }]]]
                ]
            ] as [String: Any]
        ]
    }

    @Test("Rows without an artist run inherit the artist card; explicit artists win")
    func cardRowsInheritArtist() throws {
        let card: [String: Any] = [
            "musicCardShelfRenderer": [
                "title": ["runs": [["text": "Daft Punk"]]],
                "onTap": [
                    "browseEndpoint": [
                        "browseId": "UCtest",
                        "browseEndpointContextSupportedConfigs": [
                            "browseEndpointContextMusicConfig": ["pageType": "MUSIC_PAGE_TYPE_ARTIST"]
                        ]
                    ]
                ],
                "contents": [
                    listRow(videoId: "v1", title: "The Game of Love", subtitleRuns: ["Song", " • ", "5:22"]),
                    listRow(videoId: "v2", title: "Other", subtitleRuns: ["Song", " • ", "Someone Else", " • ", "3:00"])
                ]
            ] as [String: Any]
        ]
        let page = InnerTubeParser.parseBrowsePage(["contents": [card]])
        let songs: [Song] = page.shelves.flatMap(\.items).compactMap {
            if case .song(let s) = $0 { return s }
            return nil
        }
        #expect(songs.first(where: { $0.videoId == "v1" })?.artist == "Daft Punk")
        #expect(songs.first(where: { $0.videoId == "v2" })?.artist == "Someone Else")
    }
}
