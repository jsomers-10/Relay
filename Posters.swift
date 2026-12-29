import Foundation

final class SameServer:NSObject,URLSessionTaskDelegate {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping(URLRequest?)->Void){
        let old=task.originalRequest?.url
        completionHandler(request.url?.scheme=="https" && request.url?.host==old?.host && request.url?.port==old?.port ? request:nil)
    }
}
// PHP decodes a literal plus in a query as a space.
extension URLComponents {
    mutating func setProviderQuery(_ items:[URLQueryItem]) {
        queryItems=items
        percentEncodedQuery=percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
    }
}

enum Xtream {
    static func playlist(server:String,user:String,password:String)->String? {
        let address=server.contains("://") ? server : "https://"+server
        guard !server.isEmpty,!server.contains(where:{$0.isWhitespace || $0=="\\" || $0=="|"}),
              var parts=URLComponents(string:address),
              ["https","http"].contains(parts.scheme?.lowercased() ?? ""),
              parts.host?.isEmpty==false,parts.user==nil,parts.password==nil,
              parts.query==nil,parts.fragment==nil,(1...65535).contains(parts.port ?? 443),
              !user.isEmpty,!password.isEmpty else{return nil}
        while parts.percentEncodedPath.hasSuffix("/") {parts.percentEncodedPath.removeLast()}
        if !parts.path.hasSuffix("/get.php") {parts.percentEncodedPath+="/get.php"}
        parts.setProviderQuery([.init(name:"username",value:user),.init(name:"password",value:password),
                                .init(name:"type",value:"m3u_plus"),.init(name:"output",value:"ts")])
        return parts.url?.absoluteString
    }
    static func fields(_ playlist:String)->(server:String,user:String,password:String)? {
        guard var parts=URLComponents(string:playlist),parts.path.hasSuffix("/get.php"),
              let fields=parts.queryItems,let user=fields.first(where:{$0.name=="username"})?.value,
              let password=fields.first(where:{$0.name=="password"})?.value else{return nil}
        parts.query=nil
        parts.percentEncodedPath=String(parts.percentEncodedPath.dropLast(8))
        guard let server=parts.string else{return nil}
        return (server,user,password)
    }
}

enum SeriesPosters {
    static func endpoint(_ source:String,guide:Bool=false)->URL?{
        guard var parts=URLComponents(string:source),parts.scheme?.lowercased()=="https",parts.path.hasSuffix("/get.php"),
              let fields=parts.queryItems,let user=fields.first(where:{$0.name=="username"}),let pass=fields.first(where:{$0.name=="password"}) else{return nil}
        parts.path=String(parts.path.dropLast(7))+(guide ? "xmltv.php":"player_api.php")
        parts.setProviderQuery(guide ? [user,pass]:[user,pass,URLQueryItem(name:"action",value:"get_series")])
        parts.fragment=nil
        return parts.url
    }
    static func fetch(_ url:URL)async throws->[[String:Any]]{
        let config=URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest=40
        let session=URLSession(configuration:config,delegate:SameServer(),delegateQueue:nil)
        defer{session.finishTasksAndInvalidate()}
        var request=URLRequest(url:url)
        request.setValue("VLC/3.0.21 LibVLC/3.0.21",forHTTPHeaderField:"User-Agent")
        let (data,response)=try await session.data(for:request)
        guard let http=response as? HTTPURLResponse,http.statusCode==200 else{throw URLError(.badServerResponse)}
        guard let rows=try JSONSerialization.jsonObject(with:data) as? [[String:Any]] else{throw URLError(.cannotParseResponse)}
        return rows
    }
}

struct PosterIndex:Codable {
    private var exact=[String:String]()
    private var loose=[String:String]()
    static func key(_ text:String)->String{
        text.folding(options:[.caseInsensitive,.diacriticInsensitive,.widthInsensitive],locale:Locale(identifier:"en_US_POSIX")).trimmingCharacters(in:.whitespacesAndNewlines)
    }
    static func simplified(_ text:String)->String{
        key(text).replacingOccurrences(of:#"\s*[\[(](?:19|20)\d{2}[\])]\s*$"#,with:"",options:.regularExpression).filter{$0.isLetter || $0.isNumber}
    }
    init(_ rows:[[String:Any]]){
        for row in rows{
            guard let cover=row["cover"] as? String,let url=URL(string:cover),["http","https"].contains(url.scheme?.lowercased() ?? ""),url.host != nil else{continue}
            for field in ["name","title"] {
                guard let title=row[field] as? String,!title.isEmpty else{continue}
                let k=Self.key(title),l=Self.simplified(title)
                if !k.isEmpty{exact[k]=(exact[k] ?? cover)==cover ? cover:""}
                if !l.isEmpty{loose[l]=(loose[l] ?? cover)==cover ? cover:""}
            }
        }
    }
    func cover(_ show:String)->String?{
        let value=exact[Self.key(show)] ?? loose[Self.simplified(show)]
        return value?.isEmpty == false ? value:nil
    }
}

extension PosterIndex {
    func cover(for item:MediaItem)->String? {
        for hint in [item.metadata["year"],item.metadata["release-year"],item.group] {
            if let y=hint,y.count==4,let year=Int(y),(1900...2100).contains(year),
               let match=exact[Self.key(item.show+" ("+y+")")],!match.isEmpty{return match}
        }
        return cover(item.show)
    }
}
