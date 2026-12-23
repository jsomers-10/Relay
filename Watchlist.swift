import Foundation

// Save a reference and display fields only. Resolve new IDs after a playlist refresh.
struct WatchlistEntry:Codable {
    let id:String
    let source:String
    let key:String
    var item:MediaItem
    init(source:String,key:String,item:MediaItem) {
        id = UUID().uuidString
        self.source = source
        self.key = key
        self.item = MediaItem(id:item.id,title:item.title,group:item.group,logo:item.logo,cover:item.cover,
            seriesPoster:item.seriesPoster,kind:item.kind,show:item.show,season:item.season,episode:item.episode,
            metadata:["year":item.metadata["year"] ?? ""])
    }
    func resolve(in source:Source) throws -> MediaItem? {
        if let name = source.catalog {
            let db = try Catalog(name)
            if item.kind == "series" {return try db.episodes(item.show,"").first}
            return try db.currentItem(for:item)
        }
        return source.playlist.items.first { other in
            item.kind == "series" ? other.kind == "series" && other.show == item.show : other.watchIdentity == item.watchIdentity
        }
    }
}

final class Watchlist {
    private let file:URL
    private(set) var entries:[WatchlistEntry]
    init(folder:URL) {
        file = folder.appendingPathComponent("Watchlist.plist")
        entries = (try? PropertyListDecoder().decode([WatchlistEntry].self,from:Data(contentsOf:file))) ?? []
    }
    func replace(_ next:[WatchlistEntry]) throws {
        let data = try PropertyListEncoder().encode(next)
        try data.write(to:file,options:.atomic)
        entries = next
    }
    func set(_ entry:WatchlistEntry,enabled:Bool) throws {
        var list = entries.filter { $0.source != entry.source || $0.key != entry.key }
        if enabled {list.insert(entry,at:0)}
        try replace(list)
    }
}
