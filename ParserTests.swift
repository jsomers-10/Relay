import Foundation
@main enum ParserTests {
 static func main() throws {
 let m3u = """
 #EXTM3U x-tvg-url="a.xml,b.xml"
 #EXTINF:-1 tvg-id="abc" group-title="Coast, West" tvg-logo="images/logo.png" custom="Extra",News, West
 #EXTVLCOPT:http-user-agent=Sample
 https://example.com/live/1.ts|User-Agent=Test%20Player
 #EXTINF:-1 tvg-cover='poster.jpg' description="Blurb",Cape S04E02 - Beach
 ../series/123.mkv
 #EXTINF:-1,Cape 1x04
 /series/4
 #EXTINF:-1 season="4" episode="12" series-name="Cape",Ice
 /shows/4
 #EXTINF:300,A Film
 /movie/1
 #EXTINF:-1,Cape - Season 4 Episode 7
 /shows/7
 """
 let list = try parseM3U(Data(m3u.utf8),base:URL(string:"https://example.net/p/list.m3u"))
 let items = list.items
 assert(list.epgURLs == ["https://example.net/p/a.xml","https://example.net/p/b.xml"])
 assert(items.count == 6 && items[0].metadata["user-agent"] == "Test Player")
 assert(items[0].group == "Coast, West" && items[0].title == "News, West" && items[0].metadata["custom"] == "Extra")
 assert(items[0].raw.contains("http-user-agent") && items[0].logo == "https://example.net/p/images/logo.png")
 assert(items[1].description == "Blurb" && items[1].cover == "https://example.net/p/poster.jpg")
 assert(items.filter { $0.kind == "series" && $0.show == "Cape" }.map(\.season) == [4,1,4,4])
 assert(items.filter { $0.kind == "series" }.map(\.episode) == [2,4,12,7])
 assert(items[4].kind == "movie")
 let xml = """
 <tv><channel id="ABC"><display-name>News, West</display-name><icon src="logo"/></channel>
 <programme channel="ABC" start="20250302003000 +0130" stop="20250302013000 +0130"><title>Evening</title><sub-title>Today</sub-title><desc><![CDATA[A&B]]></desc><icon src="still"/><category>Local</category><category>News</category></programme>
 <programme channel="ABC" start="202503011600 -0500"><title>Earlier</title></programme>
 <programme channel="extra" start="20250309000000 +0000"><title>Reserve</title></programme>
 <programme channel="ABC" start="20250310000000 +0000"><title>Later</title></programme>
 </tv>
 """
 let iso = ISO8601DateFormatter()
 let guide = try parseXMLTV(Data(xml.utf8),now:iso.date(from:"2025-03-01T12:00:00Z")!)
 let shows = guide.schedule(for:items[0])
 assert(guide.logo(for:items[0]) == "logo" && shows.count == 2 && guide.programmes["extra"]?.first?.title == "Reserve")
 assert(shows[0].title == "Earlier" && shows[0].end == shows[1].start)
 assert(shows[1].start == iso.date(from:"2025-03-01T23:00:00Z"))
 assert(shows[1].icon == "still" && shows[1].description == "A&B" && shows[1].metadata["category"] == "Local, News")
 assert(guide.schedule(for:MediaItem(title:"News, West")) == shows)
 assert((try? parseXMLTV(Data("<html/>".utf8))) == nil)
 assert((try? parseM3U(Data("<html/>".utf8),base:URL(string:"https://example.net/login"))) == nil)
 var stations = TVGuide()
 stations.programmes=["Das.Erste.de":shows,"DasErste.de@HD":[shows[0]],"Other.de":shows]
 stations.aliases=["das.erste.de":"Das.Erste.de","other.de":"Other.de","das.erste":"Das.Erste.de","das erste":"Das.Erste.de"]
 stations.indexNames()
 assert(stations.schedule(for:MediaItem(channelID:"DasErste.de@SD")).count==2)
 assert(stations.schedule(for:MediaItem(channelID:"DasErste.de@HD")).count==1)
 assert(stations.schedule(for:MediaItem(title:"Das Erste HD (1080p)")).count==2)
 assert(stations.schedule(for:MediaItem(channelID:"Other.de@West")).isEmpty)
 stations.aliases["das-erste.de"]="Other.de"
 stations.indexNames()
 assert(stations.schedule(for:MediaItem(channelID:"DasErste.de@SD")).isEmpty)
 let master = try parseM3U(Data("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=500000\nlow.m3u8\n#EXT-X-STREAM-INF:BANDWIDTH=2000000\nhigh.m3u8".utf8),base:URL(string:"https://example.net/master.m3u8"))
 assert(master.items.count==1 && master.items[0].url=="https://example.net/master.m3u8")
 let media = try parseM3U(Data("#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:10\n#EXTINF:9,\npart.ts".utf8),base:URL(string:"https://example.net/stream.m3u8"))
 assert(media.items.count==1 && media.items[0].url=="https://example.net/stream.m3u8")
 let vlc = try parseM3U(Data("#EXTM3U\n#EXTINF:-1,Camera\n#EXTVLCOPT:network-caching=1200\nvlc://rtsp://example.net/camera".utf8))
 assert(vlc.items.first?.url=="rtsp://example.net/camera" && vlc.items.first?.metadata["network-caching"]=="1200")
 assert(streamAddress("vlc://https%3A%2F%2Fexample.net%2Fx")=="https://example.net/x")
 print("M3U, HLS, VLC and XMLTV parser tests passed")
 }
}
