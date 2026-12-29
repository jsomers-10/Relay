import Foundation

// All playback checkpoints and library notifications run on the main thread.
// Stable identities survive playlist refreshes, which issue new catalog UUIDs.
private struct WatchEntry: Codable {
    var id=UUID().uuidString
    var source:String
    var item:MediaItem
    var position:Double
    var duration:Double
    var superseded: Bool?
    var recommended: Bool?
    var seriesKey: String? {
        guard item.kind == "series" else { return nil }
        let name = item.show.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").lowercased()
        return name.isEmpty ? nil : name
    }
    var row:[String:Any] {
        ["recommended":recommended == true,"id":id,"source":source,"kind":item.kind,"title":item.title,"show":item.show,
         "season":item.season,"episode":item.episode,"cover":item.seriesPoster ?? item.cover,
         "logo":item.logo,"year":item.metadata["year"] ?? "","description":item.description,"position":position,"duration":duration]
    }
}

extension MediaItem {
    var watchIdentity:[String] {
        func normalized(_ text:String)->String {text.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()}
        switch kind {
        case "live": return [kind, normalized(title),channelID]
        case "series" where !show.isEmpty && episode>0:
            return [kind, normalized(show),String(season),String(episode)]
        default: return [kind, normalized(title), metadata["year"] ?? ""]
        }
    }
}

final class WatchHistory {
    static let shared=WatchHistory()
    static let offlineSource="offline"
    private let file:URL
    private var entries=[WatchEntry]()
    private var removed=Set<String>()
    var changed:(()->Void)?
    func offlineProgress()->[String:(position:Double,duration:Double)] {
        var result=[String:(position:Double,duration:Double)]()
        for entry in entries where entry.source==Self.offlineSource {
            result[entry.item.title]=(entry.position,entry.duration)
        }
        return result
    }
    var rows: [[String:Any]] {
        // Entries are newest first. Keep every episode's progress available
        // to the episode browser while showing only one card per series.
        var seen = Set<String>()
        return entries.filter{$0.source != Self.offlineSource}.map { entry in
            var row = entry.row
            if let key = entry.seriesKey {
                row["continueWatching"] = entry.superseded != true && seen.insert(key).inserted
            }
            return row
        }
    }
    init(folder:URL=root){
        file=folder.appendingPathComponent("Playback.history")
        if let data=try? Data(contentsOf:file),let saved=try? PropertyListDecoder().decode([WatchEntry].self,from:data){entries=saved}
    }
    func item(_ id:String,source:String)->MediaItem? {
        entries.first{$0.id==id && $0.source==source}?.item
    }
    func removeSource(_ source:String){
        removed.insert(source)
        entries.removeAll{$0.source==source}
        persist()
    }
    fileprivate func position(_ ticket:WatchTicket)->Double{
        guard ticket.item.kind != "live",!ticket.restart else{return 0}
        return entries.first{$0.source==ticket.source && $0.item.watchIdentity==ticket.identity}?.position ?? 0
    }
    fileprivate func save(_ ticket:WatchTicket,_ seconds:Double,_ total:Double,ended:Bool){
        guard !removed.contains(ticket.source) else{return}
        let index=entries.firstIndex{$0.source==ticket.source && $0.item.watchIdentity==ticket.identity}
        let existing=index.map{entries.remove(at:$0)}
        if !ended {
            var item=ticket.item
            // Keep stream headers for future playback but omit the raw playlist line.
            item.raw=""
            var entry=WatchEntry(source:ticket.source,item:item,position:seconds,duration:total)
            if let existing{entry.id=existing.id}
            entries.insert(entry,at:0)
            if item.kind=="live" {
                var liveCount=0
                entries.removeAll{row in
                    guard row.item.kind=="live" else{return false}
                    liveCount+=1
                    return liveCount>24
                }
            }
        } else if let finished = existing {
            // Completing the newest episode should not restore an older card.
            if let key = finished.seriesKey, let index,
               !entries.prefix(index).contains(where: { $0.seriesKey == key }) {
                for n in entries.indices where entries[n].seriesKey == key {
                    entries[n].superseded = true
                }
            }
        } else { return }
        persist()
    }
    func recommend(_ next: MediaItem, after ticket: WatchTicket) {
        guard !removed.contains(ticket.source), next.kind == "series" else { return }
        ticket.finish()
        var item = next
        item.raw = ""
        if item.seriesPoster == nil { item.seriesPoster = ticket.item.seriesPoster }
        var entry = WatchEntry(source:ticket.source,item:item,position:0,duration:0,recommended:true)
        if let index = entries.firstIndex(where: { $0.source == ticket.source && $0.item.watchIdentity == item.watchIdentity }) {
            entry = entries.remove(at:index)
            entry.superseded = false
        }
        entries.insert(entry,at:0)
        persist()
    }
    private func persist(){
        do{
            try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            let bytes=try PropertyListEncoder().encode(entries)
            try bytes.write(to:file,options:.atomic)
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
        }catch{NSLog("Relay could not save playback history.")}
        changed?()
    }
}

final class WatchTicket {
    let source:String,item:MediaItem,restart:Bool
    fileprivate let identity:[String]
    private var savedAt:Double?
    private var complete=false
    private var waitingForSeek=false
    private var seekTime:Date?
    private lazy var resume=WatchHistory.shared.position(self)
    init(_ source:String,_ item:MediaItem,restart:Bool=false){
        self.source=source;self.item=item;self.restart=restart;identity=item.watchIdentity
    }
    func manualSeek(){resume=0;waitingForSeek=false;complete=false}
    func observe(_ position:Double,duration:Double,seekable:Bool,closing:Bool=false,seek:(Double)->Void){
        if item.kind=="live" {
            // Live streams may have no time base. The player confirms playback.
            if savedAt==nil {savedAt=0;WatchHistory.shared.save(self,0,0,ended:false)}
            return
        }
        guard !complete,position.isFinite,position>=0 else{return}
        let total=duration.isFinite && duration>0 ? duration:0
        if resume>0 {
            if !waitingForSeek {
                guard !closing,seekable,total>0 else{return}
                if resume<total {
                    waitingForSeek=true;seekTime=Date();seek(resume);return
                }
            }else if position<resume-0.5 {
                // Do not overwrite a previous position with the opening frames.
                if Date().timeIntervalSince(seekTime ?? Date())<12{return}
            }
            waitingForSeek=false;resume=0
        }
        guard position>0,closing || savedAt==nil || abs(position-(savedAt ?? 0))>=5 else{return}
        savedAt=position
        if total>0 && total-position<min(1,total*0.02) {finish();return}
        WatchHistory.shared.save(self,position,total,ended:false)
    }
    func finish(){
        guard !complete,item.kind != "live" else{return}
        complete=true
        WatchHistory.shared.save(self,0,0,ended:true)
    }
}
