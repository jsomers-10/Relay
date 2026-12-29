import Foundation

// Never send an item URL to a search service. Only use the configured HTTPS
// playlist's own metadata endpoint, with the redirects restricted by SameServer.
actor VODDescriptions {
    static let shared=VODDescriptions()
    struct Show {
        let id:String,plot:String
    }
    struct SeriesIndex {
        var exact=[String:String](),loose=[String:String](),plots=[String:String]()
        init(_ rows:[[String:Any]]){
            for row in rows {
                guard let id=VODDescriptions.number(row["series_id"]) else{continue}
                let plot=VODDescriptions.plot(row)
                if !plot.isEmpty{plots[id]=plot}
                for field in ["name","title"] {
                    guard let name=row[field] as? String else{continue}
                    let k=PosterIndex.key(name),simple=PosterIndex.simplified(name)
                    // Mark conflicting aliases ambiguous rather than using the first remake.
                    if !k.isEmpty{exact[k]=(exact[k] ?? id)==id ? id:""}
                    if !simple.isEmpty{loose[simple]=(loose[simple] ?? id)==id ? id:""}
                }
            }
        }
        func match(_ item:MediaItem)->Show?{
            for y in [item.metadata["year"],item.metadata["release-year"],item.group] {
                if let y,let year=Int(y),(1900...2100).contains(year),
                   let id=exact[PosterIndex.key(item.show+" ("+y+")")], !id.isEmpty{
                    return Show(id:id,plot:plots[id] ?? "")
                }
            }
            guard let id=exact[PosterIndex.key(item.show)] ?? loose[PosterIndex.simplified(item.show)], !id.isEmpty else{return nil}
            return Show(id:id,plot:plots[id] ?? "")
        }
    }
    struct Details {
        let overview:String
        var byID=[String:String](),byNumber=[String:String]()
        init(_ json:[String:Any]){
            let info=json["info"] as? [String:Any] ?? [:]
            let plot=VODDescriptions.plot(info)
            overview=plot.isEmpty ? VODDescriptions.plot(json):plot
            var seasons=json["episodes"] as? [String:[[String:Any]]] ?? [:]
            if let array=json["episodes"] as? [[[String:Any]]] {
                for (index,entries) in array.enumerated(){seasons[String(index)]=entries}
            }
            for (key,episodes) in seasons{
                for e in episodes{
                    let info=VODDescriptions.plot(e["info"] as? [String:Any] ?? [:])
                    let text=info.isEmpty ? VODDescriptions.plot(e):info
                    guard !text.isEmpty else{continue}
                    if let id=VODDescriptions.number(e["id"]){byID[id]=text}
                    guard let season=VODDescriptions.number(e["season"] ?? key),
                          let number=VODDescriptions.number(e["episode_num"]) else{continue}
                    let k=season+":"+number
                    byNumber[k]=(byNumber[k] ?? text)==text ? text:""
                }
            }
        }
        func episode(_ item:MediaItem)->String{
            if let id=VODDescriptions.streamID(item),let match=byID[id]{return match}
            return byNumber["\(item.season):\(item.episode)"] ?? ""
        }
    }
    private var lists=[URL:(Date,SeriesIndex)]()
    private var pending=[URL:Task<SeriesIndex?,Never>]()
    private var saved=[URL:(Date,Details)]()
    private var loading=[URL:Task<Details?,Never>]()
    private static func number(_ value:Any?)->String?{
        guard let raw=(value as? String) ?? (value as? NSNumber)?.stringValue,let n=Int64(raw),n>=0 else{return nil}
        return String(n)
    }
    static func streamID(_ item:MediaItem)->String?{
        for k in ["stream-id","stream_id",item.kind=="movie" ? "vod-id":"episode-id"]{
            if let id=number(item.metadata[k]) {return id}
        }
        guard let url=URL(string:item.url),url.pathComponents.contains(item.kind=="movie" ? "movie":"series") else{return nil}
        return number(url.deletingPathExtension().lastPathComponent)
    }
    static func clean(_ value:String)->String{
        let text=value.trimmingCharacters(in:.whitespacesAndNewlines)
        if ["null","n/a","none","-","no description","no description available"].contains(text.lowercased()){return ""}
        return text
    }
    static func plot(_ row:[String:Any])->String{
        for k in ["plot","description","overview","summary","synopsis","tvg-description","tvg-desc","desc","tvg-plot","tvg-summary","tvg-overview","tvg-synopsis","vod-description","movie-description","episode-description","episode-plot"]{
            if let value=row[k] as? String {
                let text=clean(value)
                if !text.isEmpty{return text}
            }
        }
        return ""
    }
    static func endpoint(_ url:URL,_ kind:String,_ id:String)->URL?{
        guard let id=number(id),var parts=URLComponents(url:url,resolvingAgainstBaseURL:false) else{return nil}
        var fields=(parts.queryItems ?? []).filter{$0.name=="username" || $0.name=="password"}
        fields.append(URLQueryItem(name:"action",value:kind=="movie" ? "get_vod_info":"get_series_info"))
        fields.append(URLQueryItem(name:kind=="movie" ? "vod_id":"series_id",value:id))
        parts.setProviderQuery(fields)
        return parts.url
    }
    private static func fetch(_ url:URL) async throws->Details{
        let config=URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest=12
        config.timeoutIntervalForResource=20
        let session=URLSession(configuration:config,delegate:SameServer(),delegateQueue:nil)
        defer{session.finishTasksAndInvalidate()}
        var req=URLRequest(url:url)
        req.setValue("VLC/3.0.21 LibVLC/3.0.21",forHTTPHeaderField:"User-Agent")
        let (data,response)=try await session.data(for:req)
        guard (response as? HTTPURLResponse)?.statusCode==200,
            let payload=try JSONSerialization.jsonObject(with:data) as? [String:Any] else{throw URLError(.cannotParseResponse)}
        return Details(payload)
    }
    private func cacheIndex(_ index:SeriesIndex,_ endpoint:URL){
        if lists.count>=3,let oldest=lists.min(by:{$0.value.0<$1.value.0}){lists.removeValue(forKey:oldest.key)}
        lists[endpoint]=(Date(),index)
    }
    func indexSeries(_ rows:[[String:Any]],source:String){
        guard let url=SeriesPosters.endpoint(source) else{return}
        cacheIndex(SeriesIndex(rows),url)
    }
    private func series(_ url:URL) async->SeriesIndex?{
        if let (date,index)=lists[url],Date().timeIntervalSince(date)<86400{return index}
        if let task=pending[url]{return await task.value}
        let task=Task.detached(priority:.utility){ ()->SeriesIndex? in
            guard let rows=try? await SeriesPosters.fetch(url) else{return nil}
            return SeriesIndex(rows)
        }
        pending[url]=task
        let result=await task.value
        pending[url]=nil
        if let result{cacheIndex(result,url)}
        return result
    }
    private func details(_ endpoint:URL) async->Details?{
        if let (time,info)=saved[endpoint],Date().timeIntervalSince(time)<86400{return info}
        if let task=loading[endpoint]{return await task.value}
        let task=Task{try? await Self.fetch(endpoint)}
        loading[endpoint]=task
        let result=await task.value
        loading[endpoint]=nil
        if let result{
            if saved.count>=64,let oldest=saved.min(by:{$0.value.0<$1.value.0}){saved.removeValue(forKey:oldest.key)}
            saved[endpoint]=(Date(),result)
        }
        return result
    }
    func description(for item:MediaItem,source:String,show:Bool=false) async->String{
        guard item.kind=="movie" || item.kind=="series" else{return ""}
        if show{
            for k in ["series-description","series-plot","show-description","show-plot"]{
                if let s=item.metadata[k],!Self.clean(s).isEmpty{return Self.clean(s)}
            }
        }else{
            let text=Self.clean(item.description)
            if !text.isEmpty{return text}
            let fromMeta=Self.plot(item.metadata)
            if !fromMeta.isEmpty{return fromMeta}
        }
        guard let url=SeriesPosters.endpoint(source) else{return ""}
        if item.kind=="movie"{
            guard let id=Self.streamID(item),let request=Self.endpoint(url,item.kind,id) else{return ""}
            return await details(request)?.overview ?? ""
        }
        let seriesID:String
        if let explicit=Self.number(item.metadata["series-id"] ?? item.metadata["series_id"]){seriesID=explicit}
        else{
            guard let match=await series(url)?.match(item) else{return ""}
            if show && !match.plot.isEmpty{return match.plot}
            seriesID=match.id
        }
        guard let request=Self.endpoint(url,"series",seriesID),let info=await details(request) else{return ""}
        return show ? info.overview:info.episode(item)
    }
}
