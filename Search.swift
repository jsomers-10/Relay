import Foundation

func searchText(_ value: String) -> String {
    let folded = value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier:"en_US_POSIX"))
    return folded.split { !$0.isLetter && !$0.isNumber }.joined(separator:" ")
}

struct SearchHit: Encodable {
    let source, id, kind, title, image: String
    var reason = ""
}

struct MetadataMatch {
    let kind, title, year, reason: String
    let id: Int
}

private struct SearchEntry {
    let hit: SearchHit
    let title, extra, year, tmdbID: String
    let words: [String]

    init(_ original:MediaItem, source:String, branding:StationPreferences) {
        let item=branding.display(original,source)
        let series = item.kind == "series"
        let name = series ? item.show : item.title
        hit = SearchHit(source:source, id:item.id, kind:item.kind, title:name,
                        image:item.logo.hasPrefix("relaylogo:") ? item.logo : series ? (item.seriesPoster ?? item.cover) : (item.cover.isEmpty ? item.logo : item.cover))
        let metadata = item.metadata
        let parsed = item.kind == "live" ? nil : TMDB.searchTitle(item)
        title = searchText(parsed?.0 ?? name)
        year = parsed?.1 ?? ""
        words = title.components(separatedBy:" ")
        tmdbID = series ? metadata["tmdb-show-id"] ?? metadata["series-tmdb-id"] ?? "" :
            metadata["tmdb-id"] ?? metadata["tmdb_id"] ?? metadata["tmdb"] ?? ""
        let tags = ["genre","genres","director","cast","actors","year"].compactMap { metadata[$0] }
        extra = searchText(([name,year,item.group,item.channelID] + tags + (item.playlistTitle.map{[$0]} ?? [])).joined(separator:" "))
    }

    func score(_ query: String, terms: [String]) -> Int {
        if title == query { return 100 }
        if title.hasPrefix(query) { return 90 }
        if title.contains(query) { return 80 }
        if terms.allSatisfy({ title.contains($0) }) { return 75 }
        if extra.contains(query) { return 45 }
        for term in terms where !title.contains(term) {
            if term.count < 4 || !words.contains(where: { closeSpelling(term,$0) }) { return 0 }
        }
        return 60
    }
}

// Bounded edit distance with adjacent transpositions for common typing errors.
private func closeSpelling(_ term: String, _ word: String) -> Bool {
    let limit = term.count >= 8 ? 2 : 1
    guard abs(term.count - word.count) <= limit else { return false }
    let a = Array(term), b = Array(word)
    var previous = Array(0...b.count)
    var older = previous
    for i in a.indices {
        var row = [i+1]
        for j in b.indices {
            var cost = min(previous[j+1]+1, row[j]+1, previous[j]+(a[i] == b[j] ? 0 : 1))
            if i > 0 && j > 0 && a[i] == b[j-1] && a[i-1] == b[j] {
                cost = min(cost, older[j-1]+1)
            }
            row.append(cost)
        }
        if row.min()! > limit { return false }
        older = previous
        previous = row
    }
    return previous.last! <= limit
}

actor LibrarySearch {
    private var catalogs = [String:[SearchEntry]]()

    private var visibility=[String:[String]]()
    private var previous:StationPreferences?
    func results(_ sources: [Source], query: String, kind: String, metadata: [MetadataMatch]?,branding:StationPreferences) throws -> [SearchHit] {
        if previous != branding {catalogs.removeAll();previous=branding}
        let current = Set(sources.compactMap(\.catalog))
        catalogs = catalogs.filter { current.contains($0.key) }
        let text = searchText(query)
        guard !text.isEmpty else { return [] }
        let terms = text.components(separatedBy:" ")
        let matches = Dictionary(grouping:metadata ?? []) { $0.kind + "/" + searchText($0.title) }
        let ids = Dictionary(grouping:metadata ?? []) { $0.kind + "/" + String($0.id) }
        var ranked = [(Int,SearchHit)]()
        for source in sources {
            var entries = [SearchEntry]()
            if let file = source.catalog {
                if let cached = catalogs[file],visibility[file]==source.hidden { entries = cached }
                else {
                    let hidden=source.hidden
                    try Catalog(file,hidden:hidden).searchItems { entries.append(SearchEntry($0,source:source.id,branding:branding)) }
                    visibility[file]=hidden
                    catalogs[file] = entries
                }
            } else {
                var seen = Set<String>()
                for item in source.visibleItems where item.kind != "series" || seen.insert(item.show).inserted {
                    entries.append(SearchEntry(item,source:source.id,branding:branding))
                }
            }
            var seen = Set<String>()
            for entry in entries {
                try Task.checkCancellation()
                var hit = entry.hit
                if !kind.isEmpty && kind != hit.kind { continue }
                let key = hit.kind + "/" + entry.title
                let score: Int
                if metadata != nil {
                    let exact = ids[hit.kind + "/" + entry.tmdbID]?.first
                    let named = matches[key]?.first { entry.year.isEmpty || $0.year == entry.year }
                    guard let match = exact ?? (entry.tmdbID.isEmpty ? named : nil) else { continue }
                    hit.reason = match.reason
                    score = exact == nil ? 80 : 100
                } else {
                    score = entry.score(text,terms:terms)
                    if score == 0 { continue }
                }
                if hit.kind != "live" && !seen.insert(key + "/" + entry.year).inserted { continue }
                ranked.append((score,hit))
            }
        }
        // Exact titles make spelling suggestions unnecessary for this query.
        if metadata == nil && ranked.contains(where: { $0.0 == 100 }) {
            ranked.removeAll { $0.0 == 60 }
        }
        ranked.sort {
            if $0.0 != $1.0 { return $0.0 > $1.0 }
            return $0.1.title < $1.1.title
        }
        return ranked.map { $0.1 }
    }
}
