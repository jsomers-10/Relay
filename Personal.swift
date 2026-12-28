import AppKit

struct ChannelGroup: Codable {
    struct Channel:Codable { let key:String; let title:String }
    let id:String
    let name:String
    let channels:[Channel]
    static func groups(_ source:String, _ defaults:UserDefaults)->[ChannelGroup] {
        guard let data=defaults.data(forKey:"groups."+source) else{return []}
        return (try? JSONDecoder().decode([ChannelGroup].self,from:data)) ?? []
    }
    static func parse(_ json:String) -> [ChannelGroup]? {
        guard let groups=try? JSONDecoder().decode([ChannelGroup].self,from:Data(json.utf8)),
              Set(groups.map(\.id)).count==groups.count,
              groups.allSatisfy({g in UUID(uuidString:g.id) != nil && !g.name.isEmpty && g.name.count<=80 &&
                  Set(g.channels.map(\.key)).count==g.channels.count && g.channels.allSatisfy{$0.key.hasPrefix("L:")} })
        else{return nil}
        return groups
    }
}

enum RelayShortcuts {
    static let standard = ["home":"⌘1","live":"⌘2","movie":"⌘3","series":"⌘4","search":"⌘K","settings":"⌘,",
                           "playPause":"Space","back":"←","forward":"→","fullscreen":"F","pip":"P","record":"R",
                           "channelNext":"↑","channelPrevious":"↓","channelLast":"L"]
    static var keys:[String:String] {
        var saved=UserDefaults.standard.dictionary(forKey:"shortcuts") as? [String:String] ?? [:]
        for (name,key) in standard where saved[name]==nil {
            let alternatives=[key,"⌥"+key,"⌃"+key,"⌃⌥"+key,"⌃⇧"+key,"⌘⇧"+key]
            saved[name]=alternatives.first{!saved.values.contains($0)} ?? key
        }
        return saved
    }
    static func match(_ event:NSEvent)->String? {
        let special:[UInt16:String]=[49:"Space",123:"←",124:"→",125:"↓",126:"↑"]
        guard let key = special[event.keyCode] ?? event.characters(byApplyingModifiers:[])?.uppercased() else{return nil}
        let f=event.modifierFlags
        let code=(f.contains(.control) ? "⌃":"")+(f.contains(.option) ? "⌥":"")+(f.contains(.shift) ? "⇧":"")+(f.contains(.command) ? "⌘":"")+key
        return keys.first{$0.value==code}?.key
    }
}

// Only completed exports go to iCloud. The working files stay local for uninterrupted capture.
final class RelayCloud {
    private let queue=DispatchQueue(label:"Relay.iCloud",qos:.utility)
    private let defaults:UserDefaults
    let drive:URL
    private let baseline:[String:Any]=["hours":0,"guideView":"grid","channelPreviews":true,"showUpNext":true,
        "timeShiftMinutes":120,"fastDownloads":false,"relayAccent":"#79baff","shortcuts":RelayShortcuts.standard,
        "stationBranding":true,"stationLogos":false,"tmdbArtwork":true,CaptionStyle.preference:CaptionStyle().json]
    private var task:DispatchWorkItem?
    private(set) var status="Preparing iCloud Drive…"
    var changed:((String)->Void)?
    var enabled:Bool { defaults.object(forKey:"relayCloud") as? Bool ?? true }
    init(defaults:UserDefaults,drive:URL=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")) {
        self.defaults=defaults;self.drive=drive
    }
    var folder:URL {drive.appendingPathComponent("Relay")}
    private func directory(_ name:String)throws->URL {
        guard FileManager.default.fileExists(atPath:drive.path) else{throw Failure("Enable iCloud Drive in System Settings.")}
        let url=folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true)
        return url
    }
    private func report(_ text:String) {
        DispatchQueue.main.async { [weak self] in self?.status=text;self?.changed?(text) }
    }
    func copyRecording(_ title:String,_ video:URL,_ metadata:URL){
        guard enabled else{return}
        queue.async { [self] in
            guard enabled else{return}
            do {
                let year=Calendar.current.component(.year,from:(try? video.resourceValues(forKeys:[.creationDateKey]).creationDate) ?? Date())
                let dest=try directory("Recordings/\(year)")
                let safe=String(title.components(separatedBy:CharacterSet(charactersIn:"/:").union(.controlCharacters)).joined(separator:" ").prefix(68))
                let file=dest.appendingPathComponent("\(safe) – \(video.deletingPathExtension().lastPathComponent).\(video.pathExtension)")
                guard !FileManager.default.fileExists(atPath:file.path) else{return}
                let tmp=dest.appendingPathComponent(".\(UUID().uuidString).partial")
                defer{try? FileManager.default.removeItem(at:tmp)}
                try FileManager.default.copyItem(at:video,to:tmp)
                try FileManager.default.moveItem(at:tmp,to:file)
                report("Recording saved in iCloud Drive")
            }catch{ report("Couldn’t copy a recording. Your local video is safe. Check iCloud Drive and available space.") }
        }
    }
    func backup(_ watchlist:[WatchlistEntry],sources:[Source],immediate:Bool=false){
        task?.cancel()
        guard enabled else {report("Off · Local copies are kept on this Mac");return}
        var settings=baseline
        for key in baseline.keys {if let value=defaults.object(forKey:key){settings[key]=value}}
        var stars=[String:[String]](),groups=[String:[ChannelGroup]]()
        for s in sources {
            stars[s.id]=defaults.stringArray(forKey:"stars."+s.id) ?? []
            groups[s.id]=ChannelGroup.groups(s.id,defaults)
        }
        let saved=watchlist.map{entry -> WatchlistEntry in
            var item=entry
            item.item.cover="";item.item.logo="";item.item.seriesPoster=nil;item.item.url="";item.item.raw=""
            return item
        }
        let job=DispatchWorkItem { [weak self] in
            guard let self, self.enabled else{return}
            do {
                let encoder=JSONEncoder()
                encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
                let parts=["Settings":try JSONSerialization.data(withJSONObject:settings,options:[.prettyPrinted,.sortedKeys]),"Favorites":try encoder.encode(stars),"Watchlist":try encoder.encode(saved),"Channel Groups":try encoder.encode(groups)]
                let current=try directory("Backups/Latest")
                _ = try directory("Recordings")
                let day=String(ISO8601DateFormatter().string(from:Date()).prefix(10))
                let snapshot=try directory("Backups/Daily/"+day)
                for (name,bytes) in parts {
                    for dir in [current,snapshot] {
                        let target=dir.appendingPathComponent(name+".json")
                        if dir==snapshot && FileManager.default.fileExists(atPath:target.path) {continue}
                        if (try? Data(contentsOf:target)) != bytes {try bytes.write(to:target,options:.atomic)}
                    }
                }
                report("Backed up at "+DateFormatter.localizedString(from:Date(),dateStyle:.none,timeStyle:.short))
            }catch{report("Backup unavailable. Check iCloud Drive access and storage.")}
        }
        task=job
        queue.asyncAfter(deadline:.now()+(immediate ? 0:0.75),execute:job)
    }
}
