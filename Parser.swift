import Foundation

struct PlaylistData: Codable {
    var sourceText:String?
    var header = ""
    var epgURLs = [String]()
    var items = [MediaItem]()
}
struct MediaItem: Identifiable, Codable, Hashable {
    var id = UUID().uuidString
    var title = "", url = "", group = "", logo = "", cover = "", description = "", channelID = ""
    var seriesPoster:String?
    var playlistTitle:String?, stationID:String?, stationChoice:String?, stationRegion:String?
    var kind = "live", show = ""
    var season = 1, episode = 0
    var metadata = [String:String]()
    var raw = ""
}
struct Programme: Identifiable, Codable, Hashable {
    var id = UUID().uuidString
    var title = "", subtitle = "", description = "", icon = ""
    var start = Date(), end = Date()
    var metadata = [String:String]()
}
struct TVGuide: Codable {
    var programmes = [String:[Programme]]()
    var logos = [String:String]()
    var aliases = [String:String]()
    // Keep punctuation-insensitive matches separate from authoritative IDs.
    static func simplified(_ name:String) -> String {
        name.lowercased().filter { $0.isLetter || $0.isNumber }
    }
    mutating func indexNames() {
        let names=aliases
        for (name,id) in names where !name.hasPrefix("~") {
            let k="~"+Self.simplified(name)
            if k=="~" {continue}
            aliases[k] = (aliases[k] ?? id)==id ? id : ""
        }
    }
    func key(_ item: MediaItem) -> String {
        let options = [item.channelID, item.metadata["tvg-name"] ?? "", item.title]
        for name in options where !name.isEmpty {
            if programmes[name] != nil { return name }
            if let id = aliases[name.lowercased()], programmes[id] != nil { return id }
        }
        let base=item.channelID.replacingOccurrences(of:"(?i)@(sd|hd|fhd|uhd|4k|1080p|720p)$",with:"",options:.regularExpression)
        var cleaned=[base]
        for label in options.dropFirst() where !label.isEmpty {
            let name=label.replacingOccurrences(of:#"(?i)(?:\s+(?:\[Geo-blocked\]|\[Not 24/7\]|\(\d{3,4}p\)|HD|SD|UHD|FHD|4K))+$"#,with:"",options:.regularExpression)
            cleaned.append(name)
        }
        for name in cleaned where !name.isEmpty {
            if let id=aliases[name.lowercased()], programmes[id] != nil {return id}
            if let id=aliases["~"+Self.simplified(name)], !id.isEmpty, programmes[id] != nil {return id}
        }
        for name in options where !name.isEmpty {
            if logos[name] != nil { return name }
            if let id = aliases[name.lowercased()] { return id }
        }
        return item.channelID
    }
    func schedule(for item: MediaItem) -> [Programme] { programmes[key(item)] ?? [] }
    func logo(for item: MediaItem) -> String { logos[key(item)] ?? "" }
}
private struct FeedError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}
private extension String {
    var clean: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    func captures(_ pattern: NSRegularExpression) -> [String]? {
        guard let match = pattern.firstMatch(in:self, range:NSRange(startIndex..., in:self)) else { return nil }
        return (0..<match.numberOfRanges).map {
            guard let range = Range(match.range(at:$0), in:self) else { return "" }
            return String(self[range])
        }
    }
}
private let attributes = try! NSRegularExpression(pattern: #"([\w.-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s]+))"#)
private func fields(_ text:String) -> [String:String] {
    var result = [String:String]()
    for match in attributes.matches(in:text,range:NSRange(text.startIndex..., in:text)) {
        let parts = (1...4).compactMap { match.range(at:$0).location == NSNotFound ? nil : (text as NSString).substring(with:match.range(at:$0)) }
        if parts.count == 2 { result[parts[0].lowercased()] = parts[1].clean }
    }
    return result
}
private let episodes = [
    #"(?i)^(.*?)[\s._\-–:|\[]*\bS(?:eason)?[ ._-]*(\d{1,4})[\s._\-–:|]*E(?:p(?:isode)?)?[ ._-]*(\d{1,5})(?!\d)"#,
    #"(?i)^(.*?)[\s._\-–:|\[]*\b(\d{1,2})x(\d{1,4})\b"#,
    #"(?i)^(.*?)[\s._\-–:|\[]*\bS(?:eason)?[ ._-]*(\d{1,4})\b()"#,
    #"(?i)^(.*?)[\s._\-–:|\[]*\b()E(?:p(?:isode)?)?[ ._-]*(\d{1,5})(?!\d)"#
].map { try! NSRegularExpression(pattern:$0) }
private let seriesGroup = try! NSRegularExpression(pattern:#"(?i)\b(series|tv[ ._-]*shows?|seasons?)\b"#)
private let movieGroup = try! NSRegularExpression(pattern:#"(?i)\b(movies?|films?|vod|cinema)\b"#)
private func separateInfo(_ info:String) -> (String,String) {
    var quote:Character?, last:Character?
    for i in info.indices {
        let c = info[i]
        if quote != nil {
            if c == quote && last != "\\" { quote = nil }
        } else if c == "\"" || (c == "'" && last == "=") { quote = c }
        else if c == "," { return (String(info[..<i]),String(info[info.index(after:i)...]).clean) }
        last = c
    }
    return (info,"")
}
func parseM3U(_ data:Data, base:URL? = nil) throws -> PlaylistData {
    let source = String(data:data,encoding:.utf8) ?? String(data:data,encoding:.isoLatin1) ?? ""
    var result=try readM3U(source.split(whereSeparator: { $0.isNewline }).lazy.map(String.init),base:base)
    result.sourceText=source
    return result
}
let streamSchemes:Set<String>=["http","https","rtsp","rtsps","rtmp","rtmps","rtp","udp","srt","mms","mmsh","mmst","rtmpt","rist","ftp","file"]
func streamAddress(_ value:String)->String {
    var path=value
    for prefix in ["vlc://","vlc:","hls://","hls:"] where path.lowercased().hasPrefix(prefix) {
        let nested=String(path.dropFirst(prefix.count))
        if nested.contains("://") {path=nested;break}
        if let decoded=nested.removingPercentEncoding, decoded.contains("://"){path=decoded;break}
        if prefix=="hls://" {path="https://"+nested;break}
    }
    return path
}
func readM3U<Lines:Sequence>(_ lines:Lines,base:URL?,name:String="Stream",sink:((MediaItem)throws->Void)?=nil)throws->PlaylistData where Lines.Element==String {
    var playlist=PlaylistData(), count=0
    func append(_ item:MediaItem)throws {
        if let sink {try sink(item)} else {playlist.items.append(item)}
        count+=1
    }
    var pending = [String](), info = "", display = "", meta = [String:String]()
    func resolve(_ value:String) -> String {
        guard !value.isEmpty else { return "" }
        return URL(string:value,relativeTo:base)?.absoluteURL.absoluteString ?? value
    }
    func get(_ keys:String...) -> String {
        for key in keys { if let s = meta[key], !s.isEmpty { return s } }
        return ""
    }
    for row in lines {
        let line = String(row).clean.trimmingCharacters(in:CharacterSet(charactersIn:"\u{FEFF}"))
        if line.isEmpty { continue }
        if line.hasPrefix("#") {
            let directive = line.prefix(while: { $0 != ":" && !$0.isWhitespace }).uppercased()
            let value = String(line.dropFirst(directive.count+1)).clean
            if directive == "#EXTM3U" {
                playlist.header = line
                let header = fields(value)
                for key in ["x-tvg-url","url-tvg","tvg-url","epg-url","x-epg-url"] {
                    for part in (header[key] ?? "").split(whereSeparator: { $0 == "," || $0 == ";" || $0.isWhitespace }) {
                        let link = resolve(String(part))
                        if !playlist.epgURLs.contains(link) { playlist.epgURLs.append(link) }
                    }
                }
                continue
            }
            if count==0 && ["#EXT-X-STREAM-INF","#EXT-X-I-FRAME-STREAM-INF","#EXT-X-TARGETDURATION","#EXT-X-MEDIA-SEQUENCE","#EXT-X-PART-INF","#EXT-X-PLAYLIST-TYPE"].contains(directive) {
                guard let base else {throw FeedError("An HLS manifest needs a stream address.")}
                var hls=MediaItem(title:name,url:base.absoluteString)
                hls.raw=playlist.header+"\n"+line
                hls.metadata=["format":"HLS"]
                try append(hls)
                return playlist
            }
            if directive == "#EXTINF" {
                (info,display) = separateInfo(value)
                meta.merge(fields(info)) { _, current in current }
                if let n = info.split(whereSeparator: { $0.isWhitespace }).first, Double(n) != nil { meta["duration"] = String(n) }
            } else if directive == "#EXTGRP" { meta["group-title"] = value }
            else if directive == "#EXTIMG" { meta["cover"] = value }
            else if ["#EXTDESC","#EXTDESCRIPTION","#EXTPLOT"].contains(directive) { meta["description"] = value }
            else if directive == "#EXTVLCOPT" || directive == "#KODIPROP" {
                let pair = value.split(separator:"=",maxSplits:1)
                if pair.count == 2 { meta[String(pair[0]).lowercased()] = String(pair[1]) }
            } else if directive == "#PLAYLIST" || directive == "#EXTENC" {
                playlist.header += "\n" + line
                continue
            }
            pending.append(line)
            continue
        }
        let parts = line.split(separator:"|",maxSplits:1,omittingEmptySubsequences:false)
        let path = streamAddress(String(parts[0]).clean)
        // Reject login pages and provider error documents returned with status 200.
        if path.isEmpty || (!playlist.header.contains("#EXTM3U") && info.isEmpty && !path.contains("://")) || path.hasPrefix("<") || path.hasPrefix("{") {
            continue
        }
        if parts.count == 2 {
            for field in parts[1].split(separator:"&") {
                let pair = field.split(separator:"=",maxSplits:1)
                if pair.count == 2 { meta[pair[0].lowercased()] = String(pair[1]).removingPercentEncoding ?? String(pair[1]) }
            }
        }
        guard let link = URL(string:resolve(path)), let scheme = link.scheme?.lowercased(),
              streamSchemes.contains(scheme),
              scheme != "file" || base?.isFileURL == true else {
            pending.removeAll(); meta.removeAll(); display = ""; info = ""
            continue
        }
        var item = MediaItem()
        item.raw = (pending + [line]).joined(separator:"\n")
        item.url = link.absoluteString
        item.metadata = meta
        item.title = [display,get("tvg-name","title","name"),link.deletingPathExtension().lastPathComponent,link.host ?? "Stream"].first { !$0.isEmpty } ?? "Stream"
        item.group = get("group-title","group","category","genre")
        item.logo = resolve(get("tvg-logo","logo","channel-logo"))
        item.cover = resolve(get("cover","tvg-cover","cover-art","poster","tvg-poster","image","thumbnail","artwork","movie-image","tvg-logo","logo"))
        item.description = get("description","tvg-description","tvg-desc","desc","plot","summary","overview","synopsis","tvg-plot","tvg-summary","tvg-overview","tvg-synopsis","vod-description","movie-description","episode-description","episode-plot")
        item.channelID = get("tvg-id","channel-id","epg-id")
        let type = get("type","tvg-type","content-type","media-type","stream-type").lowercased()
        let series = get("series-name","tvg-series","series","show","show-title","tv-show")
        let season = Int(get("season","season-num","season-number","tvg-season"))
        let episode = Int(get("episode","episode-num","episode-number","tvg-episode"))
        let urlPath = link.path.lowercased()
        let captured = episodes.lazy.compactMap { item.title.captures($0) }.first
        let live = ["channel","tv","live","radio"].contains(type) || urlPath.contains("/live/")
            || (!item.channelID.isEmpty && type.isEmpty && ["m3u8","ts","mpd"].contains(link.pathExtension.lowercased())
                && captured == nil && season == nil && episode == nil && series.isEmpty && !urlPath.contains("/movie/") && !urlPath.contains("/series/"))
        if !live && (captured != nil || season != nil || episode != nil || !series.isEmpty || urlPath.contains("/series/") || type.captures(seriesGroup) != nil || item.group.captures(seriesGroup) != nil || type == "episode") {
            item.kind = "series"
            let poster=get("series-poster","series-cover","show-poster","show-cover","tvg-series-logo","poster","tvg-poster")
            if !poster.isEmpty {item.seriesPoster=resolve(poster)}
            let inferred = captured?[1].clean ?? ""
            item.show = !series.isEmpty ? series : !inferred.isEmpty ? inferred : item.title
            item.season = season ?? Int(captured?[2] ?? "") ?? 1
            item.episode = episode ?? Int(captured?[3] ?? "") ?? 0
        } else if !live && (urlPath.contains("/movie/") || type.captures(movieGroup) != nil || item.group.captures(movieGroup) != nil || ["mp4","mkv","avi","mov","m4v","webm"].contains(link.pathExtension.lowercased()) || (Double(meta["duration"] ?? "") ?? 0) > 0) {
            item.kind = "movie"
        }
        try append(item)
        pending.removeAll(); meta.removeAll(); display = ""; info = ""
    }
    if count==0 { throw FeedError("No playable entries found. Check the M3U playlist link.") }
    return playlist
}

private func xmlDate(_ value:String?) -> Date? {
    guard let value = value else { return nil }
    let bytes = Array(value.utf8)
    func number(_ offset:Int, _ length:Int = 2) -> Int? {
        guard offset+length <= bytes.count else { return nil }
        var n = 0
        for i in offset..<(offset+length) {
            guard (48...57).contains(bytes[i]) else { return nil }
            n = n*10+Int(bytes[i])-48
        }
        return n
    }
    guard let year = number(0,4), let month = number(4), let day = number(6),
          let hour = number(8), let minute = number(10), month > 0, month <= 12,
          day > 0, day <= 31, hour <= 23, minute <= 59 else { return nil }
    var zone = 0
    if let i = bytes.firstIndex(where: { $0 == 43 || $0 == 45 }), let h = number(i+1) {
        let m = number(i+3) ?? number(i+4) ?? 0
        zone = (bytes[i] == 45 ? -1 : 1) * (h * 3600 + m * 60)
    }
    // Gregorian civil date to days since 1970, using March as month 0.
    let y = year - (month < 3 ? 1 : 0)
    let m = month + (month < 3 ? 9 : -3)
    let days = 365*y + y/4 - y/100 + y/400 + (153*m+2)/5 + day - 719469
    return Date(timeIntervalSince1970:Double(days*86400 + hour*3600 + minute*60 + (number(12) ?? 0) - zone))
}

private final class GuideReader:NSObject, XMLParserDelegate {
    var guide = TVGuide(), isTV = false
    let earliest:Date, latest:Date
    var channel:String?, programme:Programme?, station:String?, buffer = ""
    init(_ now:Date) {
        earliest = Calendar.current.startOfDay(for:now)
        // Cache an extra day for the rolling window between scheduled refreshes.
        latest = now.addingTimeInterval(8*86400)
    }
    func parser(_ parser:XMLParser, didStartElement tag:String, namespaceURI:String?, qualifiedName:String?, attributes attrs:[String:String]) {
        buffer = ""
        switch tag {
        case "tv": isTV = true
        case "channel":
            station = attrs["id"]
            if let id = station { guide.aliases[id.lowercased()] = id }
        case "programme":
            guard let id = attrs["channel"], let start = xmlDate(attrs["start"]), start < latest else { return }
            let end = xmlDate(attrs["stop"]) ?? start
            guard end > earliest || (end <= start && start > earliest.addingTimeInterval(-86400)) else { return }
            channel = id
            programme = Programme(start:start,end:end,metadata:attrs)
            guide.aliases[id.lowercased()] = id
        case "icon":
            if let src = attrs["src"] {
                if let id = station { guide.logos[id] = src }
                else if programme?.icon.isEmpty == true { programme?.icon = src }
            }
        default: break
        }
        if programme != nil && tag != "programme" {
            for (key,value) in attrs { programme?.metadata[tag+"."+key] = value }
        }
    }
    func parser(_ parser:XMLParser, foundCharacters string:String) {
        if station != nil || programme != nil { buffer += string }
    }
    func parser(_ parser:XMLParser, foundCDATA data:Data) {
        if station != nil || programme != nil { buffer += String(decoding:data,as:UTF8.self) }
    }
    func parser(_ parser:XMLParser, didEndElement tag:String, namespaceURI:String?, qualifiedName:String?) {
        defer { buffer = "" }
        if tag == "channel" { station = nil; return }
        if let id = station, tag == "display-name" { guide.aliases[buffer.clean.lowercased()] = id }
        guard let id = channel, programme != nil else { return }
        let value = buffer.clean
        if tag == "programme" {
            var p = programme!
            if p.title.isEmpty { p.title = "Untitled" }
            guide.programmes[id,default:[]].append(p)
            programme = nil; channel = nil
        } else if !value.isEmpty {
            switch tag {
            case "title" where programme?.title.isEmpty == true: programme?.title = value
            case "sub-title" where programme?.subtitle.isEmpty == true: programme?.subtitle = value
            case "desc" where programme?.description.isEmpty == true: programme?.description = value
            default:
                let previous = programme?.metadata[tag]
                programme?.metadata[tag] = (previous.map { $0 + ", " } ?? "") + value
            }
        }
    }
}
func parseXMLTV(_ data:Data, now:Date = Date()) throws -> TVGuide {
    let reader = GuideReader(now)
    let parser = XMLParser(data:data)
    parser.shouldResolveExternalEntities = false
    parser.delegate = reader
    guard parser.parse(), reader.isTV else { throw FeedError("Could not read the XMLTV guide. Check the EPG link.") }
    let ids = Array(reader.guide.programmes.keys)
    for id in ids {
        var schedule = reader.guide.programmes.removeValue(forKey:id)!
        schedule.sort { $0.start < $1.start }
        for i in schedule.indices where schedule[i].end <= schedule[i].start {
            let next = i+1 < schedule.count ? schedule[i+1].start : schedule[i].start.addingTimeInterval(1800)
            schedule[i].end = next
        }
        schedule.removeAll { $0.end <= reader.earliest || $0.end <= $0.start }
        if !schedule.isEmpty { reader.guide.programmes[id] = schedule }
    }
    reader.guide.indexNames()
    return reader.guide
}
