import AppKit
import Security

enum SubtitleAccount {
    private static var query:[String:Any] {
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"local.relay.iptv.opensubtitles",kSecAttrAccount as String:"api"]
    }
    static func key()->String? {
        var q=query
        q[kSecReturnData as String]=true
        var result:CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&result)==errSecSuccess,let data=result as? Data else{return nil}
        return String(data:data,encoding:.utf8)
    }
    static func configure(window:NSWindow,defaults:UserDefaults,done:@escaping(String)->Void) {
        let alert=NSAlert()
        alert.messageText="OpenSubtitles"
        alert.informativeText="Use your OpenSubtitles.com API key. Relay saves it in Keychain and searches by TMDB ID, episode and language. Downloads count toward your daily quota."
        let text=NSSecureTextField(frame:NSRect(x:0,y:0,width:340,height:28))
        text.placeholderString="OpenSubtitles API key"
        alert.accessoryView=text;alert.window.initialFirstResponder=text
        alert.addButton(withTitle:"Save")
        alert.addButton(withTitle:"Cancel")
        if defaults.bool(forKey:"subtitleConnected") {alert.addButton(withTitle:"Disconnect")}
        alert.beginSheetModal(for:window) {response in
            if response == .alertThirdButtonReturn {
                let status=SecItemDelete(query as CFDictionary)
                guard status==errSecSuccess || status==errSecItemNotFound else{done("Keychain access unavailable.");return}
                defaults.set(false,forKey:"subtitleAuto");defaults.set(false,forKey:"subtitleConnected")
                done("OpenSubtitles disconnected");return
            }
            guard response == .alertFirstButtonReturn else{return}
            let value=text.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
            text.stringValue=""
            guard value.range(of:"^[A-Za-z0-9._-]{8,512}$",options:.regularExpression) != nil else{done("Check the OpenSubtitles API key.");return}
            Task { @MainActor in
                do {_ = try await SubtitleService(value).api("infos/languages")}
                catch {done("Couldn’t verify OpenSubtitles. Check the key and connection.");return}
                let fields=[kSecValueData as String:Data(value.utf8)]
                var status=SecItemAdd(query.merging(fields){_,n in n} as CFDictionary,nil)
                if status==errSecDuplicateItem {status=SecItemUpdate(query as CFDictionary,fields as CFDictionary)}
                guard status==errSecSuccess else{done("Couldn’t save the key in Keychain.");return}
                defaults.set(true,forKey:"subtitleConnected");defaults.set(true,forKey:"subtitleAuto")
                done("OpenSubtitles connected")
            }
        }
    }
}

final class SubtitleService {
    typealias JSON=[String:Any]
    private let key:String
    private let session:URLSession
    init(_ key:String,config:URLSessionConfiguration = .ephemeral){
        self.key=key
        config.timeoutIntervalForRequest=14
        config.urlCache=nil
        session=URLSession(configuration:config,delegate:SameServer(),delegateQueue:nil)
    }
    deinit{session.finishTasksAndInvalidate()}
    func api(_ route:String,query:[String:String]=[:],post:JSON?=nil) async throws -> JSON {
        var parts=URLComponents(string:"https://api.opensubtitles.com/api/v1/"+route)!
        if !query.isEmpty {parts.queryItems=query.keys.sorted().map{URLQueryItem(name:$0,value:query[$0])}}
        var req=URLRequest(url:parts.url!)
        req.setValue(key,forHTTPHeaderField:"Api-Key")
        req.setValue("Relay v3.0.0",forHTTPHeaderField:"User-Agent")
        req.setValue("application/json",forHTTPHeaderField:"Accept")
        if let post {
            req.httpMethod="POST"
            req.httpBody=try JSONSerialization.data(withJSONObject:post)
            req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        }
        let (data,response)=try await session.data(for:req)
        guard let http=response as? HTTPURLResponse else{throw Failure("OpenSubtitles unavailable")}
        if http.statusCode==406 || http.statusCode==429 {throw Failure("OpenSubtitles download limit reached")}
        guard http.statusCode==200,let obj=try JSONSerialization.jsonObject(with:data) as? JSON else{throw Failure("OpenSubtitles unavailable")}
        return obj
    }
    func fetch(id:Int,item:MediaItem,language:String) async throws -> Data? {
        let tv=item.kind=="series"
        var query=["languages":language,"type":tv ? "episode":"movie","order_by":"download_count","order_direction":"desc"]
        if tv {
            guard item.episode>0 else{return nil}
            query["parent_tmdb_id"]=String(id);query["season_number"]=String(item.season);query["episode_number"]=String(item.episode)
        }else{query["tmdb_id"]=String(id)}
        let result=try await api("subtitles",query:query)
        for row in result["data"] as? [JSON] ?? [] {
            guard let a=row["attributes"] as? JSON,a["language"] as? String==language,
                  let details=a["feature_details"] as? JSON,
                  details[tv ? "parent_tmdb_id":"tmdb_id"] as? Int==id,
                  let files=a["files"] as? [JSON],files.count==1,let file=files[0]["file_id"] as? Int else{continue}
            if tv && (details["season_number"] as? Int != item.season || details["episode_number"] as? Int != item.episode){continue}
            try Task.checkCancellation()
            let download=try await api("download",post:["file_id":file,"sub_format":"srt"])
            guard let link=download["link"] as? String,let url=URL(string:link),url.scheme=="https",
                  let host=url.host,host.hasSuffix(".opensubtitles.com") || host=="opensubtitles.com" || host.hasSuffix(".opensubtitles.org") else{return nil}
            let (data,response)=try await session.data(from:url)
            guard (response as? HTTPURLResponse)?.statusCode==200,data.count<10_000_000 else{return nil}
            return data
        }
        return nil
    }
}

func loadSubtitles(_ item:MediaItem,captions:RelayCaptions) {
    let defaults=UserDefaults.standard
    captions.online=nil
    captions.subtitleTask?.cancel()
    guard defaults.bool(forKey:"subtitleAuto"),defaults.bool(forKey:"subtitleConnected"),
          let client=relay.metadataClient,["series","movie"].contains(item.kind) else{return}
    let lang=defaults.string(forKey:"subtitleLanguage") ?? "en"
    let generation=captions.generation
    captions.subtitleTask=Task { @MainActor [weak captions] in
        do {
            guard let match=try await client.lookup(item,show:item.kind=="series") else{return}
            guard !Task.isCancelled,captions?.generation==generation else{return}
            guard lang.range(of:"^[a-z]{2}(-[a-z]{2})?$",options:.regularExpression) != nil else{return}
            let name="\(item.kind)-\(match.id)-\(item.season)-\(item.episode)-\(lang).srt"
            let folder=root.appendingPathComponent("Subtitles")
            let file=folder.appendingPathComponent(name)
            // Reuse the exact title/episode/language match without spending another download.
            let data:Data
            if let previous=try? Data(contentsOf:file),previous.count<10_000_000 {
                data=previous
            } else {
                guard let key=await Task.detached(operation:{SubtitleAccount.key()}).value else{throw Failure("Allow OpenSubtitles access in Keychain")}
                guard !Task.isCancelled,let bytes=try await SubtitleService(key).fetch(id:match.id,item:item,language:lang) else{return}
                data=bytes
            }
            guard let text=String(data:data,encoding:.utf8) ?? String(data:data,encoding:.windowsCP1252) else{return}
            let parsed=CaptionCue.parse(text)
            guard let captions,!Task.isCancelled,captions.generation==generation,!parsed.isEmpty else{return}
            if !FileManager.default.fileExists(atPath:file.path) {
                try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                try? data.write(to:file,options:.atomic)
            }
            captions.online=(parsed,"OpenSubtitles · "+lang.uppercased())
            captions.selectOnline()
        } catch {
            if let captions, captions.generation==generation,!Task.isCancelled,let failure=error as? Failure {
                captions.display(failure.localizedDescription,temporary:true)
            }
        }
    }
}
