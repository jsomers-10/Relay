import WebKit
import CryptoKit

// The bundle is generated from public IPTV-org records. Playlist data never
// enters the directory or leaves the Mac for matching.
struct StationDirectory: Decodable {
    let stations:[String:[String]] // display name, country, preferred HTTPS logo
    let ids:[String:String]
    let names:[String:[String]]
    static let shared:StationDirectory = {
        guard let url=Bundle.main.url(forResource:"Stations",withExtension:"json"),
              let bytes=try? Data(contentsOf:url,options:.mappedIfSafe),
              let index=try? JSONDecoder().decode(Self.self,from:bytes) else {
            return Self(stations:[:],ids:[:],names:[:])
        }
        return index
    }()

    static func normalize(_ text:String)->String {
        String(String.UnicodeScalarView(text.lowercased().decomposedStringWithCompatibilityMapping.unicodeScalars.filter{CharacterSet.alphanumerics.contains($0) && !CharacterSet.nonBaseCharacters.contains($0) || $0=="+"}))
    }
    static let prefix=try! NSRegularExpression(pattern:#"(?i)^\s*\[?([a-z]{2}|USA|CAN|GBR)\]?\s*(?:[|:•–-]+|\])\s*"#)
    static let suffix=try! NSRegularExpression(pattern:#"(?i)(?:[\s|:()\[\]_-]+(?:UHD|FHD|HD|SD|4K|8K|1080[pi]?|720p?|2160p?|HEVC|H[.]?26[45]|\d{2}FPS))+[\s|)\]]*$"#)
    static func parts(_ value:String)->(String,String) {
        var text=value,country=""
        if let match=prefix.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)),
           let code=Range(match.range(at:1),in:text),let range=Range(match.range,in:text) {
            country=String(text[code]).uppercased()
            text.removeSubrange(range)
        }
        text=suffix.stringByReplacingMatches(in:text,range:NSRange(text.startIndex...,in:text),withTemplate:"")
        return (normalize(text),country)
    }
    func match(_ i:MediaItem)->String? {
        let raw=i.channelID.lowercased()
        let exact=ids[raw]
        if raw.contains("@"),let exact {return exact}
        let (name,prefix)=Self.parts(i.title)
        let country=prefix.isEmpty ? (i.metadata["tvg-country"] ?? "").uppercased():prefix
        let region=["GB":"UK","GBR":"UK","USA":"US","CAN":"CA"][country] ?? country
        func candidates(_ label:String)->[String] {
            (names[label] ?? []).filter { key in
                if let exact {return key==exact || key.hasPrefix(exact+"@")}
                return region.isEmpty || stations[key]?[1]==region
            }
        }
        let hits=candidates(name)
        if hits.count==1 {return hits[0]}
        if let exact {
            // Never collapse an unrecognized regional suffix into a national feed.
            if let label=stations[exact]?.first {
                let base=Self.normalize(label)
                if name.contains(base) && name != base {return nil}
            }
            return exact
        }
        guard hits.isEmpty,let other=i.metadata["tvg-name"],!other.isEmpty else{return nil}
        let alt=Self.parts(other).0
        if name.contains(alt) && name != alt {return nil}
        let secondary=candidates(alt)
        return secondary.count==1 ? secondary[0]:nil
    }

    func logo(_ key:String)->String {
        guard let row=stations[key],!row[2].isEmpty else{return ""}
        return "relaylogo://station/"+(key.addingPercentEncoding(withAllowedCharacters:.alphanumerics) ?? "")
    }
    func search(_ text:String,includeLogos:Bool)->[[String:String]] {
        let q=Self.normalize(text)
        guard !q.isEmpty else{return []}
        var keys=Set(names[q] ?? [])
        if let key=ids[text.lowercased()] {keys.insert(key)}
        let exact=keys
        // Prefer starts-with matches and avoid sorting the entire directory for one letter.
        for (name,values) in names where name.hasPrefix(q) {keys.formUnion(values)}
        let starts=keys
        if keys.count<60 {
            for (name,values) in names where name.contains(q) {keys.formUnion(values)}
        }
        return keys.sorted { a,b in
            let x=exact.contains(a),y=exact.contains(b)
            if x != y {return x}
            if starts.contains(a) != starts.contains(b) {return starts.contains(a)}
            if a.count != b.count {return a.count<b.count}
            return a<b
        }.prefix(60).compactMap { key in
            guard let row=stations[key] else{return nil}
            return ["id":key,"name":row[0],"country":row[1],"logo":includeLogos ? logo(key):""]
        }
    }
}

struct StationPreferences:Equatable {
    let enabled:Bool
    let logosEnabled:Bool
    let choices:[String:String]
    init(_ defaults:UserDefaults) {
        enabled=defaults.object(forKey:"stationBranding") as? Bool ?? true
        logosEnabled=defaults.bool(forKey:"stationLogos")
        choices=defaults.dictionary(forKey:"stationChoices") as? [String:String] ?? [:]
    }
    static func key(_ item:MediaItem,_ source:String)->String {
        source+"|"+item.watchIdentity.joined(separator:"\u{1f}")
    }
    // Only decorate disposable presentation copies, never catalog or guide rows.
    func display(_ item:MediaItem,_ source:String)->MediaItem {
        guard enabled,item.kind=="live" else{return item}
        let db=StationDirectory.shared
        let override=choices.isEmpty ? nil:choices[Self.key(item,source)]
        var copy=item
        copy.stationChoice=override
        guard let id=override ?? db.match(item),let row=db.stations[id] else{return copy}
        copy.stationID=id
        copy.stationRegion=row[1]
        copy.playlistTitle=item.title
        copy.title=row[0]
        if logosEnabled {
            let image=db.logo(id)
            if !image.isEmpty {copy.logo=image}
        }
        return copy
    }
}

// Only directory URLs can be fetched. Keep a bounded, per-Mac cache for offline use.
@MainActor final class StationLogos:NSObject,WKURLSchemeHandler {
    private var requests=[ObjectIdentifier:Task<Void,Never>]()
    private let cache=LogoCache()
    func webView(_ webView:WKWebView,start task:WKURLSchemeTask) {
        let token=ObjectIdentifier(task)
        requests[token]=Task {
            defer {if !Task.isCancelled {requests[token]=nil}}
            do {
                guard let request=task.request.url,let link=StationDirectory.shared.stations[request.lastPathComponent]?[2],
                      let url=URL(string:link),url.scheme=="https" else{throw URLError(.badURL)}
                let bytes=try await cache.read(url)
                guard !Task.isCancelled else{return}
                task.didReceive(URLResponse(url:request,mimeType:"image/png",expectedContentLength:bytes.count,textEncodingName:nil))
                task.didReceive(bytes)
                task.didFinish()
            } catch {if !Task.isCancelled {task.didFailWithError(error)}}
        }
    }
    func webView(_ webView:WKWebView,stop task:WKURLSchemeTask) {
        requests.removeValue(forKey:ObjectIdentifier(task))?.cancel()
    }
}

private actor LogoCache {
    let folder=FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0].appendingPathComponent("Relay/StationLogos")
    let session:URLSession
    var pending=[URL:Task<Data,Error>]()
    var failures=[URL:Date]()
    var writes=0
    init() {
        let config=URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest=10
        config.httpShouldSetCookies=false
        config.urlCache=nil
        session=URLSession(configuration:config,delegate:SameServer(),delegateQueue:nil)
    }
    func read(_ url:URL) async throws -> Data {
        if let job=pending[url] {return try await job.value}
        let file=folder.appendingPathComponent(SHA256.hash(data:Data(url.absoluteString.utf8)).map{String(format:"%02x",$0)}.joined())
        if let bytes=try? Data(contentsOf:file) {return bytes}
        if let until=failures[url],until>Date() {throw URLError(.resourceUnavailable)}
        let job=Task<Data,Error> {
            let (bytes,response)=try await session.data(from:url)
            guard (response as? HTTPURLResponse)?.statusCode==200,bytes.count<=5_000_000,
                  response.mimeType?.hasPrefix("image/")==true,
                  let image=NSImage(data:bytes),image.size.width>0,image.size.height>0,
                  image.size.width<=4096,image.size.height<=4096,let tiff=image.tiffRepresentation,
                  let png=NSBitmapImageRep(data:tiff)?.representation(using:.png,properties:[:]) else{throw URLError(.cannotDecodeContentData)}
            try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            try? png.write(to:file,options:.atomic)
            writes+=1
            if writes%64==1 {trim()}
            return png
        }
        pending[url]=job
        defer {pending[url]=nil}
        do {return try await job.value}
        catch {failures[url]=Date().addingTimeInterval(300);throw error}
    }
    func trim() {
        let fm=FileManager.default
        guard let files=try? fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:[.contentModificationDateKey,.fileSizeKey]) else{return}
        var size=0
        let rows=files.compactMap { url -> (URL,Date,Int)? in
            guard let info=try? url.resourceValues(forKeys:[.contentModificationDateKey,.fileSizeKey]),
                  let date=info.contentModificationDate,let count=info.fileSize else{return nil}
            return (url,date,count)
        }
        for (url,_,bytes) in rows.sorted(by:{$0.1>$1.1}) {
            size+=bytes
            if size>150_000_000 {try? fm.removeItem(at:url)}
        }
    }
}
