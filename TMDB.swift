import Foundation
import Security
import LocalAuthentication

// Only the native settings sheet handles the user's TMDB credential.
enum TMDBKey {
    // These identifiers and the login Keychain backend predate 2.10.2.
    // Neither the release version nor the signing hash belongs in this lookup.
    private static let query:[String:Any] = [
        kSecClass as String:kSecClassGenericPassword,
        kSecAttrService as String:"local.relay.iptv.tmdb",
        kSecAttrAccount as String:"metadata"
    ]
    enum Read {
        case saved(String), missing, unavailable(OSStatus)
    }
    static func read(interactive:Bool = true) -> Read {
        var q = query
        q[kSecReturnData as String] = true
        if !interactive {
            let context = LAContext()
            context.interactionNotAllowed = true
            q[kSecUseAuthenticationContext as String] = context
        }
        var result:CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary,&result)
        if status == errSecItemNotFound {return .missing}
        guard status == errSecSuccess else {return .unavailable(status)}
        guard let data = result as? Data,let value = String(data:data,encoding:.utf8),
              !value.isEmpty else {return .unavailable(errSecDecode)}
        return .saved(value)
    }
    // Setup is insert-only. If another copy saved a key since lookup, read
    // that item again instead of overwriting a credential we couldn't access.
    static func insert(_ value:String) -> OSStatus {
        var item = query
        item[kSecValueData as String] = Data(value.utf8)
        return SecItemAdd(item as CFDictionary,nil)
    }

    static func disconnect() -> Bool {
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

struct TMDBInfo:Codable {
    let id:Int
    let type:String
    let title:String
    let overview:String
    let image:String
    let year:String
    let rating:String
    let runtime:Int
    let genres:[String]
    let cast:[String]
    var trailer: [String:String]?
}

actor TMDB {
    typealias JSON = [String:Any]
    private let credential:String
    private let session:URLSession
    private var cache = [String:TMDBInfo]()
    private var genreLists = [String:[JSON]]()
    init(_ credential:String, configuration:URLSessionConfiguration = .ephemeral) {
        self.credential = credential
        configuration.timeoutIntervalForRequest = 12
        configuration.urlCache = nil
        session = URLSession(configuration:configuration,delegate:SameServer(),delegateQueue:nil)
    }
    deinit {session.finishTasksAndInvalidate()}

    private func get(_ path:String,_ params:[String:String] = [:]) async throws -> JSON {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "api.themoviedb.org"
        parts.path = "/3/"+path
        let legacy = credential.range(of:"^[0-9a-fA-F]{32}$",options:.regularExpression) != nil
        var values = params
        if legacy {values["api_key"] = credential}
        if !values.isEmpty {parts.queryItems = values.map {URLQueryItem(name:$0.key,value:$0.value)}}
        guard let url = parts.url else {throw URLError(.badURL)}
        var request = URLRequest(url:url)
        if !legacy {request.setValue("Bearer "+credential,forHTTPHeaderField:"Authorization")}
        let (data,response) = try await session.data(for:request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with:data) as? JSON else {throw URLError(.badServerResponse)}
        return json
    }
    func validate() async -> Bool {
        (try? await get("configuration")["images"] as? JSON) != nil
    }
    static func searchTitle(_ item:MediaItem) -> (String,String)? {
        var name = item.kind == "series" ? item.show : item.title
        guard !name.contains("://"), !name.contains("/"), !name.contains("@"),
              !name.contains("="), !name.contains("?"), name.count < 200 else{return nil}
        var year = item.metadata["year"] ?? item.metadata["release-year"] ?? ""
        if let r = name.range(of:#"[\[(](?:19|20)\d{2}[\])]"#,options:.regularExpression) {
            year = String(name[r].dropFirst().dropLast())
            name.removeSubrange(r)
        }
        name = name.replacingOccurrences(of:#"(?i)\s*[\[(| -]*(?:4K|UHD|FHD|HD|1080P|720P|2160P)[\]) ]*$"#,with:"",options:.regularExpression)
            .trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty else{return nil}
        return (name,year.count == 4 && Int(year) != nil ? year:"")
    }

    static func trailerURL(site:String,key:String) -> URL? {
        switch site {
        case "YouTube" where key.range(of:"^[A-Za-z0-9_-]{11}$",options:.regularExpression) != nil:
            return URL(string:"https://www.youtube.com/watch?v="+key)
        case "Vimeo" where key.range(of:"^[0-9]{1,15}$",options:.regularExpression) != nil:
            return URL(string:"https://vimeo.com/"+key)
        default:return nil
        }
    }

    private func trailer(_ item:JSON) -> [String:String]? {
        let videos = (item["videos"] as? JSON)?["results"] as? [JSON] ?? []
        var fallback:[String:String]?
        for video in videos {
            guard video["type"] as? String == "Trailer",let key=video["key"] as? String,
                  let site=video["site"] as? String,Self.trailerURL(site:site,key:key) != nil else{continue}
            let link = ["site":site,"key":key]
            if video["official"] as? Bool == true {return link}
            if fallback == nil {fallback = link}
        }
        return fallback
    }

    func lookup(_ item:MediaItem, show:Bool) async throws -> TMDBInfo? {
        guard ["series","movie"].contains(item.kind),let (name,year) = Self.searchTitle(item) else{return nil}
        let type = item.kind == "series" ? "tv":"movie"
        let episode = type == "tv" && !show && item.episode > 0
        let explicit = type == "tv" ? item.metadata["tmdb-show-id"] ?? item.metadata["series-tmdb-id"] :
            item.metadata["tmdb-id"] ?? item.metadata["tmdb_id"] ?? item.metadata["tmdb"]
        let key = [type,name,year,explicit ?? "",episode ? "\(item.season)/\(item.episode)":"show"].joined(separator:"\n")
        if let hit = cache[key] {return hit}
        let dateKey = type == "tv" ? "first_air_date":"release_date"
        let titleKey = type == "tv" ? "name":"title"
        var id = explicit.flatMap(Int.init)
        if id == nil {
            var params = ["query":name,"include_adult":"false"]
            if !year.isEmpty {params[type == "tv" ? "first_air_date_year":"primary_release_year"] = year}
            let rows = try await get("search/"+type,params)["results"] as? [JSON] ?? []
            let matches = rows.filter { row in
                let names = [row[titleKey],row["original_"+titleKey]].compactMap{$0 as? String}
                return names.contains{PosterIndex.simplified($0)==PosterIndex.simplified(name)} &&
                    (year.isEmpty || String((row[dateKey] as? String ?? "").prefix(4)) == year)
            }
            guard matches.count == 1 else{return nil}
            id = matches[0]["id"] as? Int
        }
        guard let id,id > 0 else{return nil}
        let path = "\(type)/\(id)"
        let base = try await get(path,["append_to_response":"credits,videos"])
        var detail = base
        if episode {detail = try await get(path+"/season/\(item.season)/episode/\(item.episode)",["append_to_response":"videos"])}
        let poster = base["poster_path"] as? String ?? ""
        let valid = poster.range(of:#"^/[A-Za-z0-9_.-]+\.(jpg|png)$"#,options:.regularExpression) != nil
        let score = detail["vote_average"] as? Double ?? 0
        let people = (base["credits"] as? JSON)?["cast"] as? [JSON] ?? []
        let info = TMDBInfo(id:id,type:type,title:detail[titleKey] as? String ?? name,
            overview:detail["overview"] as? String ?? "",image:valid ? "https://image.tmdb.org/t/p/w500"+poster:"",
            year:String((detail[episode ? "air_date":dateKey] as? String ?? "").prefix(4)),
            rating:score > 0 ? String(format:"%.1f",score):"",
            runtime:detail["runtime"] as? Int ?? (base["episode_run_time"] as? [Int])?.first ?? 0,
            genres:(base["genres"] as? [JSON] ?? []).compactMap{$0["name"] as? String},
            cast:Array(people.compactMap{$0["name"] as? String}.prefix(5)),
            trailer:trailer(detail) ?? (episode ? trailer(base) : nil))
        if cache.count >= 500 {cache.removeAll()}
        cache[key] = info
        return info
    }
}

extension TMDB {
    // Resolve credits and discovery results against local titles before displaying them.
    func searchMetadata(_ query: String) async throws -> [MetadataMatch] {
        let text = searchText(query)
        let terms = text.components(separatedBy:" ")
        let year = terms.first { $0.count == 4 && (1880...2200).contains(Int($0) ?? 0) }
        let genre = terms.filter { $0 != year }.joined(separator:" ")
        var matches = [MetadataMatch]()
        func collect(_ rows: [JSON], type: String? = nil, reason: String) {
            for row in rows {
                guard let medium = type ?? row["media_type"] as? String,
                      ["movie","tv"].contains(medium), let id = row["id"] as? Int else { continue }
                let tv = medium == "tv"
                let date = row[tv ? "first_air_date":"release_date"] as? String ?? ""
                if let year, !date.hasPrefix(year) { continue }
                let field = tv ? "name":"title"
                for key in [field,"original_"+field] {
                    guard let name = row[key] as? String else { continue }
                    matches.append(MetadataMatch(kind:tv ? "series":"movie",title:name,
                        year:String(date.prefix(4)),reason:reason,id:id))
                }
            }
        }
        var discovery = false
        for type in ["movie","tv"] {
            try Task.checkCancellation()
            if genreLists[type] == nil {
                let response = try await get("genre/"+type+"/list")
                genreLists[type] = response["genres"] as? [JSON] ?? []
            }
            let selected = genreLists[type]?.first { row in
                let name = searchText(row["name"] as? String ?? "")
                return name == genre || (genre == "sci fi" && name.hasPrefix("sci")) ||
                    (type == "tv" && name.split(separator:" ").contains(Substring(genre)))
            }
            guard selected != nil || genre.isEmpty else { continue }
            discovery = true
            var params = ["include_adult":"false"]
            if let id = selected?["id"] as? Int { params["with_genres"] = String(id) }
            if let year { params[type == "movie" ? "primary_release_year":"first_air_date_year"] = year }
            for page in 1...3 {
                try Task.checkCancellation()
                params["page"] = String(page)
                let response = try await get("discover/"+type,params)
                collect(response["results"] as? [JSON] ?? [],type:type,reason:query)
                if page >= (response["total_pages"] as? Int ?? 1) { break }
            }
        }
        if discovery { return matches }
        let response = try await get("search/person",["query":genre,"include_adult":"false"])
        let people = response["results"] as? [JSON] ?? []
        for person in people.prefix(3) {
            try Task.checkCancellation()
            guard let id = person["id"] as? Int,let name = person["name"] as? String else { continue }
            let credits = try await get("person/\(id)/combined_credits")
            collect(credits["cast"] as? [JSON] ?? [],reason:name+" · Cast")
            let directors = (credits["crew"] as? [JSON] ?? []).filter { $0["job"] as? String == "Director" }
            collect(directors,reason:name+" · Director")
        }
        return matches
    }
}

struct TMDBPerson: Encodable {
    let id: Int
    let name, portrait, knownFor, biography: String
}

extension TMDB {
    private func person(_ row: JSON) -> TMDBPerson? {
        guard let id = row["id"] as? Int, id > 0, let name = row["name"] as? String else { return nil }
        let path = row["profile_path"] as? String ?? ""
        let valid = path.range(of:#"^/[A-Za-z0-9_-]+\.(jpg|png)$"#,options:.regularExpression) != nil
        let works = (row["known_for"] as? [JSON] ?? []).compactMap { work in
            work["title"] as? String ?? work["name"] as? String
        }
        return TMDBPerson(id:id, name:name, portrait:valid ? "https://image.tmdb.org/t/p/w185"+path : "",
                          knownFor:works.isEmpty ? row["known_for_department"] as? String ?? "" : works.joined(separator:" · "),
                          biography:row["biography"] as? String ?? "")
    }

    func people(_ query: String, page: Int) async throws -> ([TMDBPerson], Bool) {
        let response = try await get("search/person",["query":query,"include_adult":"false","page":String(page)])
        let rows = response["results"] as? [JSON] ?? []
        return (rows.compactMap(person), page < min(500,response["total_pages"] as? Int ?? 1))
    }

    func profile(_ id: Int) async throws -> (TMDBPerson,[MetadataMatch]) {
        let response = try await get("person/\(id)",["append_to_response":"movie_credits"])
        guard let actor = person(response), actor.id == id,
              let credits = response["movie_credits"] as? JSON,
              let cast = credits["cast"] as? [JSON] else { throw URLError(.badServerResponse) }
        var matches = [MetadataMatch]()
        for movie in cast {
            guard let movieID = movie["id"] as? Int else { continue }
            let year = String((movie["release_date"] as? String ?? "").prefix(4))
            for field in ["title","original_title"] {
                guard let name = movie[field] as? String, !name.isEmpty else { continue }
                matches.append(MetadataMatch(kind:"movie",title:name,year:year,
                    reason:movie["character"] as? String ?? "",id:movieID))
            }
        }
        return (actor,matches)
    }
}
