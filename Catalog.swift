import Foundation
import SQLite3

private let transient=unsafeBitCast(-1,to:sqlite3_destructor_type.self)
private final class Statement {
    let p:OpaquePointer
    let db:OpaquePointer
    init(_ db:OpaquePointer,_ sql:String)throws {
        self.db=db
        var raw:OpaquePointer?
        guard sqlite3_prepare_v2(db,sql,-1,&raw,nil)==SQLITE_OK,let raw else {throw Failure(String(cString:sqlite3_errmsg(db)))}
        p=raw
    }
    deinit {sqlite3_finalize(p)}
    func bind(_ values:[String])throws {
        sqlite3_reset(p)
        for (i,v) in values.enumerated(){
            guard sqlite3_bind_text(p,Int32(i+1),v,-1,transient)==SQLITE_OK else{throw Failure("Could not store playlist field.")}
        }
    }
    func next()throws->Bool {
        let r=sqlite3_step(p)
        guard r==SQLITE_ROW || r==SQLITE_DONE else{throw Failure(String(cString:sqlite3_errmsg(db)))}
        return r==SQLITE_ROW
    }
    func text(_ i:Int32=0)->String {sqlite3_column_text(p,i).map{String(cString:$0)} ?? ""}
    func item()throws->MediaItem {try JSONDecoder().decode(MediaItem.self,from:Data(text().utf8))}
}

struct CatalogPage:Codable {
    var items=[MediaItem]()
    var groups=[String]()
    var kind="",group="",query=""
    var total=0, count=0, offset=0, limit=64
}

final class Catalog {
    private let db:OpaquePointer
    init(_ name:String,create:Bool=false,hidden:[String]=[])throws {
        var pointer:OpaquePointer?
        let flags=create ? SQLITE_OPEN_CREATE|SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY
        let rc=sqlite3_open_v2(root.appendingPathComponent(name).path,&pointer,flags,nil)
        guard rc==SQLITE_OK,let pointer else {sqlite3_close(pointer);throw Failure("Could not open playlist index. Check free disk space.")}
        db=pointer
        try exec("PRAGMA temp_store=FILE; PRAGMA cache_size=-8192;")
        // A connection-local view keeps old catalogs and original playlist rows intact.
        if !hidden.isEmpty && !create {
            try exec("CREATE TEMP TABLE excluded (key TEXT PRIMARY KEY)")
            let insert=try Statement(db,"INSERT OR IGNORE INTO excluded VALUES(?)")
            for key in hidden {
                try insert.bind([key])
                _=try insert.next()
            }
            let channels=hidden.contains{$0.hasPrefix("L:")}
            let channelClause=channels ? "AND (kind!='live' OR ('L:' || lower(trim(json_extract(payload,'$.title'))) || '|' || json_extract(payload,'$.channelID')) NOT IN (SELECT key FROM excluded))" : ""
            try exec("""
                CREATE TEMP VIEW entries AS SELECT rowid AS rowid,* FROM main.entries
                WHERE (kind || ':' || category) NOT IN (SELECT key FROM excluded)
                \(channelClause)
                """)
        }
        if create {
            try exec("""
            PRAGMA journal_mode=DELETE;
            CREATE TABLE entries(id TEXT,kind TEXT,category TEXT,series TEXT,search TEXT,payload TEXT);
            BEGIN;
            """)
        }
    }
    deinit{sqlite3_close(db)}
    private func exec(_ sql:String)throws{
        guard sqlite3_exec(db,sql,nil,nil,nil)==SQLITE_OK else{throw Failure(String(cString:sqlite3_errmsg(db)))}
    }
    func build(_ file:URL,base:URL,name:String,original:URL?=nil,progress:@escaping(Int)->Void)throws->PlaylistData {
        let insert=try Statement(db,"INSERT INTO entries VALUES(?,?,?,?,?,?)")
        var count=0
        let add:(MediaItem)throws->Void={ item in
            try autoreleasepool {
                var item=item
                if item.metadata["format"]=="HLS",let original {item.url=original.absoluteString}
                let search=[item.title,item.show,item.group,item.channelID].joined(separator:" ").lowercased()
                let payload=String(decoding:try JSONEncoder().encode(item),as:UTF8.self)
                try insert.bind([item.id,item.kind,item.group,item.show,search,payload])
                _=try insert.next()
                count+=1
                if count%5000==0 {progress(count)}
            }
        }
        let lines=try FileLines(file)
        let first=lines.peek()
        let result:PlaylistData
        if first.hasPrefix("<?xml") || first.hasPrefix("<playlist") || base.pathExtension.lowercased()=="xspf" {
            let reader=XSPF(base,add)
            guard let parser=XMLParser(contentsOf:file) else {throw Failure("Cannot read XSPF.")}
            parser.delegate=reader;parser.shouldResolveExternalEntities=false
            let success=parser.parse()
            if let error=reader.problem {throw error}
            guard success,count>0 else {throw Failure("No playable XSPF tracks found.")}
            result=PlaylistData(header:"XSPF")
        } else {
            result=try readM3U(lines,base:base,name:name,sink:add)
            if lines.failed {throw Failure("The playlist could not be read completely.")}
        }
        progress(count)
        try exec("""
        CREATE UNIQUE INDEX lookup ON entries(id);
        CREATE INDEX byKind ON entries(kind);
        CREATE INDEX byGroup ON entries(kind,category);
        CREATE INDEX bySeries ON entries(kind,series);
        COMMIT;
        """)
        return result
    }
    private func rows(_ sql:String,_ values:[String]=[])throws->Statement {
        let stmt=try Statement(db,sql);try stmt.bind(values);return stmt
    }
    // Imported playlists get fresh IDs. Match the watched title against the new
    // index before resuming, so a refreshed stream URL is used.
    func currentItem(for saved:MediaItem)throws->MediaItem?{
        if let same=try item(saved.id){return same}
        let identity=saved.watchIdentity
        let candidates:Statement
        if saved.kind=="series" && !saved.show.isEmpty {
            candidates=try rows("SELECT payload FROM entries WHERE kind=? AND series=?",[saved.kind,saved.show])
        }else{
            candidates=try rows("SELECT payload FROM entries WHERE kind=? AND instr(search,?)=1",[saved.kind,saved.title.lowercased()])
        }
        var match:MediaItem?
        while try candidates.next(){
            let candidate=try candidates.item()
            guard candidate.watchIdentity==identity else{continue}
            if candidate.group==saved.group{return candidate}
            if match==nil{match=candidate}
        }
        return match
    }
    func totalEntries()throws->Int{
        let r=try rows("SELECT count(*) FROM entries")
        return try r.next() ? Int(r.text()) ?? 0:0
    }
    func item(_ id:String)throws->MediaItem? {
        let r=try rows("SELECT payload FROM entries WHERE id=?",[id])
        return try r.next() ? r.item():nil
    }
    func episodes(_ name:String,_ group:String)throws->[MediaItem] {
        let r=try rows("SELECT payload FROM entries WHERE kind='series' AND series IN (SELECT DISTINCT series FROM entries WHERE kind='series' AND lower(trim(series))=lower(trim(?))) AND (?='' OR category=?) ORDER BY rowid",[name,group,group])
        var items=[MediaItem]()
        var seen=Set<String>()
        while try r.next(){
            let item=try r.item()
            let key=item.episode>0 ? "\(item.season):\(item.episode)" : item.title.lowercased()
            if seen.insert(key).inserted{items.append(item)}
        }
        return items
    }
    func matchingChannels(_ guide:TVGuide)throws->Set<String>? {
        let r=try rows("SELECT payload FROM entries WHERE kind='live'")
        var used=Set<String>(),hasLive=false
        while try r.next(){
            hasLive=true
            let key=try autoreleasepool{guide.key(try r.item())}
            if guide.programmes[key] != nil {used.insert(key)}
            if used.count==guide.programmes.count{break}
        }
        return hasLive ? used:nil
    }
    private static let resolutions=["2160p":["2160","4k","uhd"],"1080p":["1080","fhd","full hd"],
                                    "720p":["720"],"480p":["480","sd"]]
    private static let facets:[String:String]={
        func fields(_ names:String...)->String {
            names.map{"coalesce(nullif(json_extract(payload,'$.metadata." + $0 + "'),''),'')"}.joined(separator:" || ' ' || ")
        }
        return [
            "genre":fields("genre","genres")+" || ' ' || category",
            "year":fields("year","release-year","release-date")+" || ' ' || json_extract(payload,'$.title') || ' ' || series",
            "language":fields("language","tvg-language","audio-language","lang")+" || ' ' || category",
            "rating":"coalesce(nullif(json_extract(payload,'$.metadata.rating'),''),json_extract(payload,'$.metadata.imdb-rating'))",
            "resolution":fields("resolution","quality","tvg-resolution")+" || ' ' || search"
        ]
    }()
    func channelIDs(_ group:String)throws->[String] {
        let filter=group.isEmpty ? "":" AND category=?"
        let r=try rows("SELECT id FROM entries WHERE kind='live'"+filter+" ORDER BY rowid",group.isEmpty ? []:[group])
        var result=[String]()
        while try r.next(){result.append(r.text())}
        return result
    }
    func visitChannels(_ visit:(MediaItem)throws->Void)throws {
        let r=try rows("SELECT payload FROM entries WHERE kind='live' ORDER BY rowid")
        while try r.next(){try visit(r.item())}
    }
    func page(_ params:[String:String])throws->CatalogPage {
        var result=CatalogPage()
        let total=try rows("SELECT count(*) FROM entries");_=try total.next()
        result.total=Int(total.text()) ?? 0
        var kind=params["kind"] ?? ""
        if kind.isEmpty {
            let k=try rows("SELECT kind FROM entries ORDER BY CASE kind WHEN 'live' THEN 0 ELSE 1 END,rowid LIMIT 1")
            if try k.next(){kind=k.text()}
        }
        result.kind=kind
        let categories=try rows("SELECT DISTINCT category FROM entries WHERE kind=? AND category<>'' ORDER BY category",[kind])
        while try categories.next(){result.groups.append(categories.text())}
        let group=params["group"] ?? "", q=params["query"] ?? ""
        result.group=(group=="::stars" || result.groups.contains(group)) ? group:"";result.query=q
        var clause=" FROM entries WHERE kind=?",args=[kind]
        let title="lower(trim(json_extract(payload,'$.title')))"
        let movie=title+" || '|' || coalesce(json_extract(payload,'$.metadata.year'),'')"
        if kind=="live", group.hasPrefix("::personal:"),let members=params["members"] {
            result.group=group
            let identity="'L:' || "+title+" || '|' || json_extract(payload,'$.channelID')"
            let matches=" FROM entries AS e JOIN json_each(?) AS m ON ("+identity+")=m.value WHERE kind='live' GROUP BY m.key"
            let ids="SELECT min(e.rowid) AS pos, cast(m.key as integer) AS rank"+matches
            let n=try rows("SELECT count(*) FROM ("+ids+")",[members])
            _=try n.next();result.count=Int(n.text()) ?? 0
            result.offset=min(max(0,Int(params["offset"] ?? "") ?? 0),max(0,result.count-1)/result.limit*result.limit)
            let r=try rows("SELECT payload FROM ("+ids+") x JOIN entries e ON e.rowid=x.pos ORDER BY x.rank LIMIT ? OFFSET ?",[members,String(result.limit),String(result.offset)])
            while try r.next(){result.items.append(try r.item())}
            return result
        }
        if group=="::stars" {
            let identity=kind=="series" ? "'S:' || lower(trim(series))" : kind=="movie" ? "'M:' || "+movie : "'L:' || "+title+" || '|' || json_extract(payload,'$.channelID')"
            clause+=" AND ("+identity+") IN (SELECT value FROM json_each(?))"
            args.append(params["favorites"] ?? "[]")
        } else if !result.group.isEmpty {clause+=" AND category=?";args.append(group)}
        if !q.trimmingCharacters(in:.whitespaces).isEmpty {clause+=" AND instr(search,?)>0";args.append(q.trimmingCharacters(in:.whitespaces).lowercased())}
        if kind=="movie" || kind=="series" {
            for (key,expression) in Self.facets {
                guard let value=params[key]?.lowercased(),!value.isEmpty else{continue}
                if key=="rating" {
                    clause+=" AND CAST(("+expression+") AS REAL)>=CAST(? AS REAL)"
                }else if key=="resolution" {
                    let terms=Self.resolutions[value] ?? [value]
                    clause+=" AND ("+terms.map{_ in "instr(lower("+expression+"),?)>0"}.joined(separator:" OR ")+")"
                    args+=terms
                    continue
                }else{
                    clause+=" AND instr(lower("+expression+"),?)>0"
                }
                args.append(value)
            }
        }
        var sql="SELECT rowid"+clause
        let grouping=kind=="series" ? "lower(trim(series))" : kind=="movie" ? movie : ""
        if !grouping.isEmpty {sql="SELECT min(rowid)"+clause+" GROUP BY "+grouping}
        let n=try rows("SELECT count(*) FROM ("+sql+")",args)
        _=try n.next();result.count=Int(n.text()) ?? 0
        result.offset=min(max(0,Int(params["offset"] ?? "") ?? 0),max(0,result.count-1)/result.limit*result.limit)
        sql += !grouping.isEmpty ? " ORDER BY min(rowid)" : " ORDER BY rowid"
        let r=try rows("SELECT payload FROM entries WHERE rowid IN ("+sql+" LIMIT ? OFFSET ?) ORDER BY rowid",args+[String(result.limit),String(result.offset)])
        while try r.next(){result.items.append(try r.item())}
        return result
    }
}

private final class FileLines:Sequence,IteratorProtocol {
    let fp:UnsafeMutablePointer<FILE>
    var buffer:UnsafeMutablePointer<CChar>?
    var capacity=0
    var failed:Bool{ferror(fp) != 0}
    init(_ url:URL)throws{
        guard let f=fopen(url.path,"rb") else {throw Failure("Could not read the playlist file.")}
        fp=f
    }
    deinit{free(buffer);fclose(fp)}
    func peek()->String {
        var bytes=[UInt8](repeating:0,count:4096)
        let n=fread(&bytes,1,bytes.count,fp);rewind(fp)
        return String(decoding:bytes.prefix(n),as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines.union(CharacterSet(charactersIn:"\u{feff}")))
    }
    func next()->String? {
        let n=getline(&buffer,&capacity,fp)
        guard n>0,let buffer else{return nil}
        let bytes=UnsafeRawBufferPointer(start:buffer,count:n)
        return String(bytes:bytes,encoding:.utf8) ?? String(bytes:bytes,encoding:.isoLatin1) ?? String(decoding:bytes,as:UTF8.self)
    }
}

private final class XSPF:NSObject,XMLParserDelegate {
    let base:URL,add:(MediaItem)throws->Void
    var problem:Error?
    var item:MediaItem?,value=""
    init(_ base:URL,_ add:@escaping(MediaItem)throws->Void){self.base=base;self.add=add}
    func parser(_ parser:XMLParser,didStartElement name:String,namespaceURI:String?,qualifiedName:String?,attributes:[String:String]){
        value=""
        if name=="track"{item=MediaItem()}
    }
    func parser(_ parser:XMLParser,foundCharacters text:String){value+=text}
    func parser(_ parser:XMLParser,foundCDATA data:Data){value+=String(decoding:data,as:UTF8.self)}
    func parser(_ parser:XMLParser,didEndElement name:String,namespaceURI:String?,qualifiedName:String?){
        guard var i=item else{return}
        let text=value.trimmingCharacters(in:.whitespacesAndNewlines)
        value=""
        switch name {
        case "location":
            if i.url.isEmpty,let u=URL(string:streamAddress(text),relativeTo:base)?.absoluteURL,streamSchemes.contains(u.scheme?.lowercased() ?? ""),!u.isFileURL || base.isFileURL {i.url=u.absoluteString}
        case "title":i.title=text
        case "image":i.logo=URL(string:text,relativeTo:base)?.absoluteString ?? "";i.cover=i.logo
        case "annotation":i.description=text
        case "album":i.group=text
        case "vlc:option":
            let parts=text.split(separator:"=",maxSplits:1)
            if parts.count==2{i.metadata[parts[0].lowercased()]=String(parts[1])}
        case "track":
            item=nil
            guard !i.url.isEmpty else{return}
            if i.title.isEmpty{i.title=URL(string:i.url)?.lastPathComponent ?? "Stream"}
            if ["mp4","mov","mkv","avi","webm"].contains(URL(string:i.url)?.pathExtension.lowercased() ?? ""){i.kind="movie"}
            i.raw=i.url
            do{try add(i)}catch{problem=error;parser.abortParsing()}
            return
        default:break
        }
        if !text.isEmpty{i.metadata[name]=text}
        item=i
    }
}

extension Catalog {
    // Read one representative episode per series using the existing series index.
    func searchItems(_ visit: (MediaItem) -> Void) throws {
        for sql in [
            "SELECT payload FROM entries WHERE kind IN ('live','movie')",
            "SELECT payload FROM entries WHERE rowid IN (SELECT min(rowid) FROM entries WHERE kind='series' GROUP BY series)"
        ] {
            let result = try rows(sql)
            while try result.next() {
                visit(try result.item())
            }
        }
    }
}
