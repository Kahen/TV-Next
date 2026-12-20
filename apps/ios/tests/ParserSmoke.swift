import Foundation

@main
struct ParserSmoke {
    static func main() throws {
        let playlist = """
        #EXTM3U
        #EXTINF:-1 group-title="News" tvg-id="sample",Sample Channel
        https://example.org/live.m3u8
        #EXTINF:-1,Evil Protocol
        javascript:alert(1)
        #EXTINF:-1,Embedded Credentials
        https://user:pass@example.org/video.mp4
        #EXTINF:-1,Movie
        https://example.org/movie.mp4
        """

        let channels = try M3UParser.parse(playlist)
        precondition(channels.count == 2, "Invalid streams should be rejected")
        precondition(channels[0].name == "Sample Channel")
        precondition(channels[0].group == "News")
        precondition(channels[0].tvgId == "sample")
        precondition(channels[1].name == "Movie")
        precondition(!MediaAddress.valid("javascript:alert(1)"))
        precondition(!MediaAddress.valid("https://user:secret@example.org/path"))
        precondition(!MediaAddress.valid("https://example.org/\n#EXTINF:-1"))

        do {
            _ = try M3UParser.parse(" ")
            fatalError("Empty M3U was not rejected")
        } catch PlaylistError.empty {
            // Expected.
        }

        do {
            _ = try M3UParser.parse(String(repeating: "a", count: 1_048_577))
            fatalError("Large M3U was not rejected")
        } catch PlaylistError.tooLarge {
            // Expected.
        }

        // A leading UTF-8 BOM must not hide playlist-wide catchup defaults.
        let bomPlaylist = "\u{FEFF}#EXTM3U catchup=\"append\" catchup-source=\"https://example.org/replay/{start}\"\n#EXTINF:-1,News\nhttps://example.org/live.m3u8"
        let bomChannels = try M3UParser.parse(bomPlaylist)
        precondition(bomChannels.count == 1)
        precondition(bomChannels[0].name == "News")
        precondition(bomChannels[0].catchup?.source == "https://example.org/replay/{start}")
        // An embedded BOM is not a valid URL prefix and must not be silently removed.
        let embeddedBOM = "#EXTM3U\n#EXTINF:-1,Invalid\n\u{FEFF}https://example.org/live.m3u8"
        let embeddedChannels = try M3UParser.parse(embeddedBOM)
        precondition(embeddedChannels.isEmpty)

        // Some IPTV exports put EXTGRP before EXTINF instead of after it.
        let grouped = try M3UParser.parse("""
        #EXTM3U
        #EXTGRP:Documentaries
        #EXTINF:-1,First
        https://example.org/first.m3u8
        #EXTINF:-1,Second
        https://example.org/second.m3u8
        #EXTGRP:Fallback
        #EXTINF:-1 group-title="Explicit",Third
        https://example.org/third.m3u8
        #EXTGRP:Pending
        #EXTINF:-1,Invalid
        javascript:alert(1)
        #EXTINF:-1,After Invalid
        https://example.org/fourth.m3u8
        """)
        precondition(grouped.count == 4)
        precondition(grouped[0].group == "Documentaries", "EXTGRP before EXTINF must apply")
        precondition(grouped[1].group == "Uncategorized", "Group must not leak into next channel")
        precondition(grouped[2].group == "Explicit", "Explicit group-title must override EXTGRP")
        precondition(grouped[3].group == "Uncategorized", "Invalid media line must clear pending group")

        let alternates = try M3UParser.parseImport("""
        #EXTM3U
        #EXTINF:-1 group-title="News" tvg-id="station" tvg-chno="007.2" catchup-source="?start={utc:0}",News One
        https://one.example/live
        https://two.example/live
        #EXTINF:-1,New Channel
        https://three.example/live
        javascript:alert(1)
        https://bare.example/live
        """).channels
        precondition(alternates.map(\.name) == ["News One", "News One", "New Channel", "bare.example"])
        precondition(alternates.map(\.group) == ["News", "News", "Uncategorized", "Uncategorized"])
        precondition(alternates[1].url == "https://two.example/live")
        precondition(alternates[1].tvgId == "station" && alternates[1].channelNumber == "007.2")
        precondition(alternates[1].catchup?.source == "?start={utc:0}")
        precondition(alternates[2].tvgId == nil && alternates[2].catchup == nil)

        // Some authorized IPTV exports use single-quoted EXTINF metadata.
        // A comma inside either quote style must not become the channel title.
        let quoted = try M3UParser.parse("""
        #EXTM3U
        #EXTINF:-1 group-title='Sports, HD' tvg-id='station-1' tvg-logo='https://example.org/logo.png',Match One
        https://example.org/one.m3u8
        #EXTINF:-1 group-title="News, Live" tvg-name='Fallback Station'
        https://example.org/two.m3u8
        #EXTINF:-1 group-title='Invalid',Bad
        javascript:alert(1)
        """)
        precondition(quoted.count == 2)
        precondition(quoted[0].name == "Match One")
        precondition(quoted[0].group == "Sports, HD")
        precondition(quoted[0].tvgId == "station-1")
        precondition(quoted[0].logo == "https://example.org/logo.png")
        precondition(quoted[1].name == "Fallback Station")
        precondition(quoted[1].group == "News, Live")

        let exported = M3UEncoder.serialize(channels)
        precondition(exported.hasPrefix("#EXTM3U\n"))
        let roundTrip = try M3UParser.parse(exported)
        precondition(roundTrip.count == 2)
        precondition(roundTrip[0].group == "News")
        precondition(roundTrip[0].tvgId == "sample")
        let sanitized = TVChannel(
            name: "Line\nBreak", url: "https://example.org/stream.mp4",
            group: "TV\"Group", logo: nil, tvgId: nil
        )
        var invalidNumber = sanitized
        invalidNumber.channelNumber = "1\n#EXTINF"
        let safe = M3UEncoder.serialize([invalidNumber])
        precondition(!safe.contains("tvg-chno"))
        for bad in ["", ".", "1.", ".1", "1..2", "1234567", "1.1234", "００１", "1\n2"] {
            precondition(TVChannel.validChannelNumber(bad) == nil)
        }
        precondition(TVChannel.validChannelNumber(" 123456.789 ") == "123456.789")
        precondition(!safe.contains("TV\"Group"))
        precondition(safe.contains("TV Group"))
        // The same synthetic fixture is asserted in Kotlin API tests.
        let guideA = "https://example.org/guide.xml.gz"
        let guideB = "https://example.org/fallback.xml"
        let stream = "\n#EXTINF:-1 tvg-url='https://example.org/ignore.xml',News\nhttps://example.org/live.m3u8"
        let doc = try M3UParser.parseDocument("#EXTM3U url-tvg='\(guideB)' tvg-url=\"\(guideA)\"" + stream)
        precondition(doc.channels.count == 1 && doc.epgSuggestion == guideA)
        let fallback = try M3UParser.parseDocument("#EXTM3U url-tvg='\(guideB)'" + stream)
        precondition(fallback.epgSuggestion == guideB)
        let bareGuide = "https://example.org/guide.xml.gz?region=CN&fmt=xml"
        for header in [
            "#EXTM3U tvg-url=\(bareGuide)",
            "#EXTM3U url-tvg=\(bareGuide)",
            "#EXTM3U url-tvg='\(guideB)' TVG-URL = \(bareGuide)",
            "#EXTM3U description=\"label tvg-url='\(guideB)'\" tvg-url=\(bareGuide)"
        ] {
            let guide = try M3UParser.parseDocument(header + stream)
            precondition(guide.channels.count == 1 && guide.epgSuggestion == bareGuide)
        }
        for header in [
            "#EXTM3U tvg-url=\(bareGuide) tvg-url='\(guideB)'",
            "#EXTM3U description=\"label tvg-url='\(guideB)'\"",
            "#EXTM3U description=\"unclosed tvg-url=\(bareGuide)",
            "#EXTM3U tvg-url=\(bareGuide),\(guideB)",
            "#EXTM3U tvg-url=https://user:pass@example.org/guide.xml",
            "#EXTM3U url-tvg=\(bareGuide)#fragment",
            "#EXTM3U tvg-url=../guide.xml",
            "#EXTM3U",
            "#EXTM3U tvg-url='\(guideA),\(guideB)'",
            "#EXTM3U tvg-url='\(guideA)' tvg-url='\(guideB)'",
            "#EXTM3U tvg-url='https://user:pass@example.org/guide.xml'",
            "#EXTM3U tvg-url='\(guideA)#fragment'"
        ] {
            let guide = try M3UParser.parseDocument(header + stream)
            precondition(guide.channels.count == 1 && guide.epgSuggestion == nil)
        }
        let empty = try M3UParser.parseDocument("#EXTM3U tvg-url='\(guideA)'")
        precondition(empty.epgSuggestion == nil)
        let legacyResult = try JSONDecoder().decode(TVPlaylistResponse.self, from: Data(#"{"channels":[],"total":0}"#.utf8))
        precondition(legacyResult.epgSuggestion == nil)

        let liveText = "\u{FEFF}" + [
            "新闻,#genre#",
            "Current News,https://example.org/primary.m3u8?args=a,b#https://example.org/backup.m3u8",
            "Credentials,https://user:pass@example.org/secret",
            "Private,https://example.org/private|Cookie=hidden",
            "Unsupported,rtsp://example.org/live",
            "纪录片,#GENRE#",
            "Documentary,https://example.org/doc.mp4"
        ].joined(separator: "\r\n")
        let localLive = try M3UParser.parseImport(liveText)
        precondition(localLive.channels.map(\.name) == ["Current News", "Current News", "Documentary"])
        precondition(localLive.channels.map(\.group) == ["新闻", "新闻", "纪录片"])
        precondition(localLive.channels[0].url == "https://example.org/primary.m3u8?args=a,b")
        precondition(localLive.channels.allSatisfy { $0.headers == nil })
        precondition(localLive.epgSuggestion == nil)
        let alternatives = (0..<23).map { "https://example.org/\($0)" }.joined(separator: "#")
        let bounded = try M3UParser.parseImport("Group,#genre#\nNews," + alternatives)
        precondition(bounded.channels.count == 20)
        let withTags = try M3UParser.parseImport(playlist)
        precondition(withTags.channels == channels)
        let direct = "https://example.org/movie.mp4?reflect=https://example.org/a,b"
        let bare = try M3UParser.parseImport(direct)
        precondition(bare.channels.first?.url == direct)

        let fixture = try String(contentsOfFile: "../../fixtures/p1-m3u-golden.m3u", encoding: .utf8)
        let expectedData = try Data(contentsOf: URL(fileURLWithPath: "../../fixtures/p1-m3u-golden.json"))
        let expected = try JSONDecoder().decode([TVChannel].self, from: expectedData)
        let actual = try M3UParser.parse(fixture)
        precondition(actual.count == expected.count, "Golden M3U channel count differs")
        for (found, wanted) in zip(actual, expected) {
            precondition(found.name == wanted.name, "Golden M3U name differs")
            precondition(found.url == wanted.url, "Golden M3U URL differs")
            precondition(found.group == wanted.group, "Golden M3U group differs")
            precondition(found.logo == wanted.logo, "Golden M3U logo differs")
            precondition(found.tvgId == wanted.tvgId, "Golden M3U tvg-id differs")
            precondition(found.tvgName == wanted.tvgName, "Golden M3U tvg-name differs")
            precondition(found.channelNumber == wanted.channelNumber, "Golden M3U tvg-chno differs")
        }
        let aliasExport = try M3UParser.parse(M3UEncoder.serialize(actual))
        precondition(aliasExport.map(\.tvgName) == actual.map(\.tvgName), "M3U tvg-name export loses the source alias")
        precondition(aliasExport.map(\.channelNumber) == actual.map(\.channelNumber), "M3U tvg-chno export differs")
        var declared = actual[0]
        var collision = actual[2]
        declared.channelNumber = "007.2"
        collision.channelNumber = "1"
        let automatic = actual[1]
        let entries = NativeNumberedChannel.playlist([declared, automatic, collision, actual[3]])
        precondition(entries.map(\.number) == ["007.2", "1", "1", "2"])
        precondition(NativeNumberedChannel.uniqueMatch(entries, query: "1") == nil)
        precondition(NativeNumberedChannel.uniqueMatch(entries, query: "007") == nil)
        precondition(NativeNumberedChannel.uniqueMatch(entries, query: " 007.2 ") == declared)
        precondition(NativeNumberedChannel.uniqueMatch(entries, query: "2") == actual[3])
        precondition(automatic.channelNumber == nil)
        var alternate = TVChannel(name: declared.name, url: "https://example.org/backup.m3u8",
                                  group: declared.group, logo: nil, tvgId: declared.tvgId,
                                  channelNumber: declared.channelNumber)
        let wrongGroup = TVChannel(name: declared.name, url: "https://example.org/other",
                                   group: "Other", logo: nil, tvgId: declared.tvgId,
                                   channelNumber: declared.channelNumber)
        let routes = [declared, alternate, wrongGroup, alternate]
        precondition(NativeLiveLineSelection(playlist: routes, selected: declared)?.next == alternate)
        precondition(NativeLiveLineSelection(playlist: routes, selected: alternate)?.next == declared)
        let otherChannel = TVChannel(name: "Other Channel", url: "https://example.org/another",
                                      group: declared.group, logo: nil, tvgId: nil)
        let list = routes + [otherChannel]
        precondition(NativeLiveChannelNeighbors(playlist: list, selected: alternate)?.next == otherChannel)
        precondition(NativeLiveChannelNeighbors(playlist: list, selected: otherChannel)?.previous == declared)
        precondition(NativeLiveChannelNeighbors(playlist: list, selected: wrongGroup) == nil)
        alternate.headersRequired = true
        precondition(NativeLiveLineSelection(playlist: [declared, alternate, wrongGroup], selected: declared) == nil)

        var lockedGroup = TVChannel(name: "Locked", url: "https://example.org/locked",
                                    group: "Locked", logo: nil, tvgId: nil)
        lockedGroup.headersRequired = true
        let channelSteppingPlaylist = [declared, lockedGroup, wrongGroup, otherChannel]
        precondition(NativeLiveChannelNeighbors(playlist: channelSteppingPlaylist, selected: declared, acrossGroups: true)?.previous == wrongGroup)
        precondition(NativeLiveChannelNeighbors(playlist: channelSteppingPlaylist, selected: otherChannel, acrossGroups: true)?.next == wrongGroup)
        precondition(NativeLiveChannelNeighbors(playlist: channelSteppingPlaylist, selected: wrongGroup, acrossGroups: true)?.previous == otherChannel)
        let onlyOneGroup = [declared, lockedGroup, otherChannel]
        precondition(NativeLiveChannelNeighbors(playlist: onlyOneGroup, selected: declared, acrossGroups: true)?.previous == nil)
        precondition(NativeLiveChannelNeighbors(playlist: onlyOneGroup, selected: declared, acrossGroups: true)?.next == otherChannel)

        let pltv = try String(contentsOfFile: "../../fixtures/fongmi-pltv-fallback.m3u", encoding: .utf8)
        let pltvChannels = try M3UParser.parse(pltv)
        precondition(pltvChannels.count == 6)
        precondition(pltvChannels[0].catchup?.replace == "/PLTV/,/TVOD/")
        precondition(pltvChannels[0].catchup?.source == "?playseek=${(b)yyyyMMddHHmmss}-${(e)yyyyMMddHHmmss}")
        precondition(pltvChannels[1].catchup == pltvChannels[0].catchup)
        precondition(pltvChannels[2].catchup?.source == "?custom={utc:0}")
        precondition(pltvChannels.dropFirst(3).allSatisfy { $0.catchup == nil })
        print("TV-Next native M3U import/export and golden parity tests passed")
    }
}
