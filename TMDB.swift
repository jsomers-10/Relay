import Foundation

struct TMDBCredit:Codable {
    let id:Int
    let name, role, portrait:String
}

struct TMDBEpisode:Encodable {
    let number:Int
    let title, overview, still:String
    let runtime:Int
}

struct TMDBWork:Encodable {
    let id:Int
    let title,type,year,role:String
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
    let backdrop:String
    let cast,crew:[TMDBCredit]
    var trailer: [String:String]?
}

actor TMDB {
    typealias JSON = [String:Any]
    private let credential:String
    private let session:URLSession
    private var cache = [String:TMDBInfo]()
    private var seasons = [String:[TMDBEpisode]]()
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
            if year.isEmpty {year = String(name[r].dropFirst().dropLast())}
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

    private static func image(_ value:Any?,size:String)->String {
        guard let path=value as? String,
              path.range(of:#"^/[A-Za-z0-9_.-]+\.(jpg|png|webp)$"#,options:.regularExpression) != nil
        else {return ""}
        return "https://image.tmdb.org/t/p/"+size+path
    }

    private func credits(_ entries:[JSON],crew:Bool) -> [TMDBCredit] {
        var ordered=[Int](),names=[Int:String](),pictures=[Int:String](),roles=[Int:[String]]()
        let field = crew ? "job":"character"
        for entry in entries {
            guard let id=entry["id"] as? Int,id>0,let name=entry["name"] as? String else{continue}
            if names[id] == nil {
                ordered.append(id)
                names[id]=name
                pictures[id]=Self.image(entry["profile_path"],size:"w185")
            }
            let jobs = entry[crew ? "jobs":"roles"] as? [JSON] ?? [entry]
            for job in jobs {
                if let role=job[field] as? String,!role.isEmpty,roles[id]?.contains(role) != true {
                    roles[id,default:[]].append(role)
                }
            }
        }
        return ordered.map { TMDBCredit(id:$0,name:names[$0] ?? "",role:roles[$0]?.joined(separator:", ") ?? "",portrait:pictures[$0] ?? "") }
    }

    // One request per selected season. Episode numbers can be sparse or out of order.
    func episodes(show:Int,season:Int) async throws -> [TMDBEpisode] {
        guard show>0,season>=0 else{return []}
        let path="tv/\(show)/season/\(season)"
        if let hit=seasons[path] {return hit}
        let response=try await get(path)
        var episodes=[TMDBEpisode]()
        for row in response["episodes"] as? [JSON] ?? [] {
            guard row["season_number"] as? Int == season,let n=row["episode_number"] as? Int,n>0,
                  let title=row["name"] as? String,!title.isEmpty else{continue}
            episodes.append(TMDBEpisode(number:n,title:title,overview:row["overview"] as? String ?? "",
                still:Self.image(row["still_path"],size:"w300"),runtime:row["runtime"] as? Int ?? 0))
        }
        if seasons.count>=60 {seasons.removeAll()}
        seasons[path]=episodes
        return episodes
    }

    private func match(_ type:String,_ name:String,_ year:String) async throws -> JSON? {
        let dateKey = type == "tv" ? "first_air_date":"release_date"
        let titleKey = type == "tv" ? "name":"title"
        var params = ["query":name,"include_adult":"false"]
        if !year.isEmpty {params[type == "tv" ? "first_air_date_year":"primary_release_year"] = year}
        let rows = try await get("search/"+type,params)["results"] as? [JSON] ?? []
        let matches = rows.filter { row in
            let names = [row[titleKey],row["original_"+titleKey]].compactMap{$0 as? String}
            return names.contains{PosterIndex.simplified($0)==PosterIndex.simplified(name)} &&
                (year.isEmpty || String((row[dateKey] as? String ?? "").prefix(4)) == year)
        }
        guard matches.count == 1 else{return nil}
        return matches[0]
    }

    func poster(_ item:MediaItem) async throws -> String {
        guard let (name,year)=Self.searchTitle(item) else{return ""}
        let type=item.kind=="series" ? "tv":"movie"
        let row:JSON?
        if let id=item.metadata[type=="tv" ? "tmdb-show-id":"tmdb-id"].flatMap(Int.init),id>0 {
            row=try await get("\(type)/\(id)")
        } else {
            row=try await match(type,name,year)
        }
        return Self.image(row?["poster_path"],size:"w500")
    }

    func lookup(_ item:MediaItem, show:Bool) async throws -> TMDBInfo? {
        guard ["series","movie"].contains(item.kind),let (name,year) = Self.searchTitle(item) else{return nil}
        let type = item.kind == "series" ? "tv":"movie"
        let episode = type == "tv" && !show && item.episode > 0
        let explicit = type == "tv" ? item.metadata["tmdb-show-id"] ?? item.metadata["series-tmdb-id"] :
            item.metadata["tmdb-id"] ?? item.metadata["tmdb_id"] ?? item.metadata["tmdb"]
        let key = [type,name,year,explicit ?? "",episode ? "\(item.season)/\(item.episode)":"show"].joined(separator:"\n")
        if let hit = cache[key] {return hit}
        // Episode requests reuse the show's match and metadata. The guest list,
        // episode title and still are specific to the numbered episode.
        let series = episode ? try await lookup(item,show:true) : nil
        if episode && series==nil {return nil}
        var id = series?.id ?? explicit.flatMap(Int.init)
        if id == nil {
            id = try await match(type,name,year)?["id"] as? Int
        }
        guard let id,id > 0 else{return nil}
        let path = "\(type)/\(id)"
        let endpoint=episode ? path+"/season/\(item.season)/episode/\(item.episode)" : path
        let detail=try await get(endpoint,["append_to_response":type=="tv" && !episode ? "aggregate_credits,videos":"credits,videos"])
        let score = detail["vote_average"] as? Double ?? 0
        let credits = (detail["aggregate_credits"] ?? detail["credits"]) as? JSON ?? [:]
        let people = (credits["cast"] as? [JSON] ?? []) + (credits["guest_stars"] as? [JSON] ?? [])
        let backdrop=Self.image(detail[episode ? "still_path":"backdrop_path"],size:"w1280")
        let dateKey = type == "tv" ? "first_air_date":"release_date"
        let titleKey = type == "tv" ? "name":"title"
        let info = TMDBInfo(id:id,type:type,title:detail[titleKey] as? String ?? name,
            overview:detail["overview"] as? String ?? "",image:series?.image ?? Self.image(detail["poster_path"],size:"w500"),
            year:String((detail[episode ? "air_date":dateKey] as? String ?? "").prefix(4)),
            rating:score > 0 ? String(format:"%.1f",score):"",
            runtime:detail["runtime"] as? Int ?? (detail["episode_run_time"] as? [Int])?.first ?? series?.runtime ?? 0,
            genres:series?.genres ?? (detail["genres"] as? [JSON] ?? []).compactMap{$0["name"] as? String},
            backdrop:backdrop.isEmpty ? series?.backdrop ?? "" : backdrop,
            cast:self.credits(people,crew:false),
            crew:self.credits(credits["crew"] as? [JSON] ?? [],crew:true),
            trailer:trailer(detail) ?? series?.trailer)
        if cache.count >= 96 {cache.removeAll()}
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

    func profile(_ id: Int) async throws -> (TMDBPerson,[MetadataMatch],[TMDBWork]) {
        let response = try await get("person/\(id)",["append_to_response":"combined_credits"])
        guard let actor = person(response), actor.id == id,
              let credits = response["combined_credits"] as? JSON else { throw URLError(.badServerResponse) }
        var matches = [MetadataMatch](),works=[TMDBWork](),seen=Set<String>()
        for medium in ["cast","crew"] {
            for work in credits[medium] as? [JSON] ?? [] {
                guard let workID = work["id"] as? Int,workID>0,
                      let type=work["media_type"] as? String,["tv","movie"].contains(type),
                      seen.insert(type+String(workID)).inserted else { continue }
                let tv=type=="tv", field=tv ? "name":"title"
                let year = String((work[tv ? "first_air_date":"release_date"] as? String ?? "").prefix(4))
                let role=work[medium=="crew" ? "job":"character"] as? String ?? ""
                if let title=work[field] as? String {
                    works.append(TMDBWork(id:workID,title:title,type:type,year:year,role:role))
                }
                for key in [field,"original_"+field] {
                    guard let name = work[key] as? String, !name.isEmpty else { continue }
                    matches.append(MetadataMatch(kind:tv ? "series":"movie",title:name,year:year,
                        reason:role,id:workID))
                }
            }
        }
        return (actor,matches,works.sorted{$0.year > $1.year})
    }
}
