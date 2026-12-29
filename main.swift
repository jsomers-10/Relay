import Security
import UserNotifications
import WebKit
import AppKit

struct Source: Codable {
    var id = UUID().uuidString
    var name: String
    var url: String
    var epg: String
    var catalog:String?,direct:Bool?,xtream:Bool?
    var updated: Date?
    var synced: Date?
    var guideError:String?
    var playlist = PlaylistData()
    var guide = TVGuide()
    var guideLinks:[String] {
        if !epg.isEmpty{return [epg]}
        if !playlist.epgURLs.isEmpty{return playlist.epgURLs}
        if direct != true,let builtIn=SeriesPosters.endpoint(url,guide:true){return [builtIn.absoluteString]}
        return []
    }
}
extension Source {
    // Called on the playlist reader queue for both library and history playback.
    func remainingEpisodes(after current: MediaItem) -> ArraySlice<MediaItem> {
        guard current.kind == "series", !current.show.isEmpty else { return [] }
        let entries: [MediaItem]
        if let catalog {
            guard let db = try? Catalog(catalog,hidden:hidden) else { return [] }
            entries = (try? db.episodes(current.show, "")) ?? []
        } else {
            entries = visibleItems.filter { $0.kind == "series" &&
                $0.show.caseInsensitiveCompare(current.show) == .orderedSame }
        }
        var seen = Set<[String]>()
        let ordered = entries.filter { item in
            guard let link = URL(string:item.url),
                  streamSchemes.contains(link.scheme?.lowercased() ?? ""),
                  !link.isFileURL || url.hasPrefix("file:") else { return false }
            return seen.insert(item.watchIdentity).inserted
        }.sorted { ($0.season, $0.episode) < ($1.season, $1.episode) }
        guard let index = ordered.firstIndex(where: { $0.watchIdentity == current.watchIdentity }) else { return [] }
        return ordered.suffix(from:index + 1)
    }
}

struct Failure: LocalizedError {
    var errorDescription: String?
    init(_ s:String){ errorDescription=s }
}
let fm = FileManager.default
let root = fm.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("RelayIPTV")
func path(_ id:String)->URL { root.appendingPathComponent(id+".json") }
func encode<T:Encodable>(_ obj:T)throws->Data {
    let e=JSONEncoder(); e.dateEncodingStrategy = .millisecondsSince1970
    return try e.encode(obj)
}
func fetch(_ value:String,provider:Bool=false) async throws -> (Data,URL) {
    guard let url=URL(string:value) else { throw Failure("Check the source address.") }
    var data:Data
    var base=url
    if url.isFileURL { data=try Data(contentsOf:url) }
    else {
        guard ["http","https"].contains(url.scheme?.lowercased() ?? "") else { throw Failure("Use an HTTP or HTTPS link.") }
        var req=URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:90)
        req.setValue("VLC/3.0.21 LibVLC/3.0.21", forHTTPHeaderField:"User-Agent")
        let session=provider ? URLSession(configuration:.ephemeral,delegate:SameServer(),delegateQueue:nil) : URLSession.shared
        defer{if provider{session.finishTasksAndInvalidate()}}
        let (bytes,r)=try await session.data(for:req)
        guard let response=r as? HTTPURLResponse,(200..<300).contains(response.statusCode) else {throw Failure("Server returned HTTP \((r as? HTTPURLResponse)?.statusCode ?? 0). Check the link.")}
        data=bytes; base=r.url ?? url
    }
    if data.starts(with:[31,139]) {
        let tmp=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to:tmp); defer {try? fm.removeItem(at:tmp)}
        let p=Process(), pipe=Pipe()
        p.executableURL=URL(fileURLWithPath:"/usr/bin/gzip")
        p.arguments=["-dc",tmp.path]; p.standardOutput=pipe; try p.run()
        data=pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        if p.terminationStatus != 0 {throw Failure("Couldn’t decompress the feed.")}
    }
    return (data,base)
}
func removeCatalog(_ key:String?) {
    guard let key else{return}
    for suffix in ["",".source","-journal",".posters"]{try? fm.removeItem(at:root.appendingPathComponent(key+suffix))}
}
func importSource(_ s:inout Source,progress:@escaping(Int)->Void) async throws {
    let raw=s.url
    let address=streamAddress(String(raw.prefix{$0 != "|"}))
    guard let url=URL(string:address),let scheme=url.scheme?.lowercased(),streamSchemes.contains(scheme) else{throw Failure("Enter a playlist link, file or supported stream URL.")}
    if ["http","https"].contains(scheme),url.host?.isEmpty != false {throw Failure("Enter a link with a server name.")}
    let direct=s.direct==true || raw.contains("|") || !["http","https","file"].contains(scheme) || address != String(raw.prefix{$0 != "|"}) || ["ts","mp4","mkv","mov","aac","mp3","webm","mpd","flac","m4v"].contains(url.pathExtension.lowercased())
    if direct {
        var item=MediaItem(title:s.name,url:url.absoluteString)
        item.raw=raw
        item.metadata=try parseM3U(Data(raw.utf8),base:url).items.first?.metadata ?? [:]
        item.metadata["format"]=url.pathExtension.lowercased()=="m3u8" ? "HLS" : "Network stream"
        s.playlist=PlaylistData(sourceText:raw,items:[item]);s.catalog=nil
        return
    }
    let key=UUID().uuidString+".sqlite"
    let file=root.appendingPathComponent(key+".source")
    var base=url
    do {
        if url.isFileURL {
            try fm.copyItem(at:url,to:file)
        } else {
            var req=URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:120)
            req.setValue("VLC/3.0.21 LibVLC/3.0.21",forHTTPHeaderField:"User-Agent")
            let (tmp,r)=try await URLSession.shared.download(for:req)
            guard let response=r as? HTTPURLResponse,(200..<300).contains(response.statusCode) else {throw Failure("Server returned HTTP \((r as? HTTPURLResponse)?.statusCode ?? 0). Check the link.")}
            base=r.url ?? url
            try fm.moveItem(at:tmp,to:file)
        }
        let h=try FileHandle(forReadingFrom:file)
        let magic=try h.read(upToCount:2);try h.close()
        if magic==Data([31,139]) {
            let tmp=file.appendingPathExtension("unpacked")
            defer{try? fm.removeItem(at:tmp)}
            guard fm.createFile(atPath:tmp.path,contents:nil) else {throw Failure("Check free disk space.")}
            let out=try FileHandle(forWritingTo:tmp)
            let p=Process();p.executableURL=URL(fileURLWithPath:"/usr/bin/gzip")
            p.arguments=["-dc",file.path];p.standardOutput=out
            try p.run();p.waitUntilExit();try out.close()
            guard p.terminationStatus==0 else{throw Failure("Could not unpack this playlist.")}
            try fm.removeItem(at:file);try fm.moveItem(at:tmp,to:file)
        }
        s.playlist=try Catalog(key,create:true).build(file,base:base,name:s.name,original:url,progress:progress)
        s.catalog=key
    } catch {removeCatalog(key);throw error}
}
func refresh(_ source:Source, playlist:Bool,progress:@escaping(Int)->Void) async throws -> (Source,String) {
    var s=source
    if playlist {
        try await importSource(&s,progress:progress)
        s.updated=Date()
    }
    s.guideError=nil
    let feeds=s.guideLinks
    if feeds.isEmpty {
        s.guide=TVGuide(); s.synced=nil
        return (s,playlist ? "Saved" : "No XMLTV link found. Add one in Edit playlist.")
    }
    var guide=TVGuide()
    do {
        for link in feeds {
            if s.epg.isEmpty && URL(string:s.url)?.isFileURL != true && URL(string:link)?.isFileURL == true { continue }
            let (data,_)=try await fetch(link,provider:s.epg.isEmpty && s.playlist.epgURLs.isEmpty)
            let part=try parseXMLTV(data)
            guide.programmes.merge(part.programmes){ a,b in a.isEmpty ? b:a }
            guide.logos.merge(part.logos){a,_ in a}
            guide.aliases.merge(part.aliases){a,_ in a}
        }
        guard !guide.programmes.isEmpty else {throw Failure("No upcoming listings found.")}
        let used:Set<String>?
        if let catalog=s.catalog {
            used=try Catalog(catalog).matchingChannels(guide)
        } else {
            let channels=s.playlist.items.filter{$0.kind=="live"}
            used=channels.isEmpty ? nil:Set(channels.map{guide.key($0)})
        }
        if let used {
            guide.programmes=guide.programmes.filter{used.contains($0.key)}
            guard !guide.programmes.isEmpty else{throw Failure("No channel IDs or names matched this guide.")}
        }
        s.guide=guide; s.synced=Date()
        return (s,playlist ? "Playlist and guide updated" : "Guide updated")
    } catch {
        if !playlist { throw error }
        s.guideError=error.localizedDescription
        return (s,"Playlist updated. Guide unavailable. "+error.localizedDescription)
    }
}
final class RelayWindow:NSWindow {
    var dragRegions=[ClosedRange<CGFloat>]()
    override func sendEvent(_ event:NSEvent){
        let point=event.locationInWindow
        if event.type == .leftMouseDown,let view=contentView,point.y>=view.bounds.height-64,
           point.x>=96,dragRegions.contains(where:{$0.contains(point.x)}){
            if event.clickCount==2{performZoom(nil)}else{performDrag(with:event)}
            return
        }
        super.sendEvent(event)
    }
}
// The header spans the window for pointer tracking. Only the traffic lights and
// the empty space around them intercept events intended for the web view.
final class TrafficSymbol:NSImageView { override func hitTest(_ point:NSPoint)->NSView?{nil} }
final class WindowGrip:NSView {
    private let types:[NSWindow.ButtonType]=[.closeButton,.miniaturizeButton,.zoomButton]
    private var lights=[NSButton]()
    private var tracking:NSTrackingArea?
    private var glyphs=[NSImageView]()
    private(set) var compact=false
    var layoutChanged:((Bool)->Void)?
    private var fadeLink:CADisplayLink?
    private var startTime=0.0,duration=0.0
    private var startAlpha:CGFloat=1
    private var showingLights=true
    private var menuTracking:Timer?
    private func opacity(_ alpha:CGFloat){
        showingLights = !compact && alpha>0.5
        for light in lights{
            light.alphaValue=alpha
            light.isHidden=compact && alpha==0
        }
    }
    private func layout(compact next:Bool){
        guard next != compact else{return}
        compact=next
        layoutChanged?(next)
        startAlpha=lights.first?.alphaValue ?? 1
        let target:CGFloat=next ? 0:1
        duration=(next ? 0.24:0.18)*Double(abs(target-startAlpha))
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || duration<0.01 || window?.styleMask.contains(.fullScreen) != true{
            fadeLink?.invalidate();fadeLink=nil
            opacity(target);return
        }
        // Give the wordmark time to move out of the traffic lights' path.
        startTime=CACurrentMediaTime() + (!next && startAlpha<0.1 ? 0.08:0)
        opacity(startAlpha)
        if fadeLink==nil{
            let link=displayLink(target:self,selector:#selector(stepFade))
            fadeLink=link;link.add(to:.main,forMode:.common)
        }
    }
    @objc private func stepFade(){
        let t=max(0,min(1,(CACurrentMediaTime()-startTime)/duration))
        let target:CGFloat=compact ? 0:1
        if t>=1{
            fadeLink?.invalidate();fadeLink=nil;opacity(target)
        }else{
            opacity(startAlpha+(target-startAlpha)*CGFloat(t*t*(3-2*t)))
        }
    }
    // AppKit animates the detached window's alpha when the menu opens.
    // Hide its contents before hover so that animation has nothing to reveal.
    private weak var detachedBar:NSWindow?
    private weak var detachedContent:NSView?
    private var previousHidden=false
    private var previousIgnore=false
    private func hideDetachedBar(){
        guard let w=window,w.styleMask.contains(.fullScreen),
              let bar=w.standardWindowButton(.closeButton)?.window,bar !== w,
              let content=bar.contentView,content !== w.contentView else{return}
        if detachedContent !== content{
            restoreBar()
            detachedBar=bar
            detachedContent=content
            previousHidden=content.isHidden
            previousIgnore=bar.ignoresMouseEvents
        }
        if !content.isHidden{content.isHidden=true}
        if !bar.ignoresMouseEvents{bar.ignoresMouseEvents=true}
    }
    private func restoreBar(){
        detachedContent?.isHidden=previousHidden
        detachedBar?.ignoresMouseEvents=previousIgnore
        detachedContent=nil
        detachedBar=nil
    }
    @objc private func stopTrackingMenu(){
        menuTracking?.invalidate();menuTracking=nil
        restoreBar()
    }
    private func followMenu(){
        hideDetachedBar()
        guard menuTracking==nil else{return}
        // The system owns mouse events over the menu bar, including on
        // displays where the menu lies entirely above the window frame.
        let timer=Timer(timeInterval:0.05,repeats:true){[weak self] timer in
            guard let self,let w=self.window,w.styleMask.contains(.fullScreen) else{
                timer.invalidate();self?.stopTrackingMenu();return
            }
            guard w.isVisible,w.occlusionState.contains(.visible) else{return}
            self.hideDetachedBar()
            self.updatePointer(self.convert(w.mouseLocationOutsideOfEventStream,from:nil))
        }
        menuTracking=timer;RunLoop.main.add(timer,forMode:.common)
    }
    override func viewWillMove(toWindow newWindow:NSWindow?){
        if newWindow==nil{
            stopTrackingMenu()
            fadeLink?.invalidate();fadeLink=nil
        }
        super.viewWillMove(toWindow:newWindow)
    }
    override func hitTest(_ point:NSPoint)->NSView?{
        let local=convert(point,from:superview)
        guard showingLights,bounds.contains(local),local.x<84 else{return nil}
        return super.hitTest(point)
    }
    override func mouseDown(with event:NSEvent){window?.performDrag(with:event)}
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool{true}
    override func updateTrackingAreas(){
        super.updateTrackingAreas()
        if let tracking{removeTrackingArea(tracking)}
        let area=NSTrackingArea(rect:.zero,options:[.activeAlways,.inVisibleRect,.mouseEnteredAndExited,.mouseMoved,.enabledDuringMouseDrag],owner:self,userInfo:nil)
        addTrackingArea(area);tracking=area
    }
    func install(in window:NSWindow){
        let actions=[#selector(NSWindow.performClose(_:)),#selector(NSWindow.performMiniaturize(_:)),#selector(NSWindow.toggleFullScreen(_:))]
        for (index,type) in types.enumerated(){
            guard let button=NSWindow.standardWindowButton(type,for:window.styleMask) else{continue}
            button.setFrameOrigin(NSPoint(x:16+index*20,y:32-Int(button.frame.height/2)))
            button.target=window;button.action=actions[index]
            addSubview(button);lights.append(button)
            let glyph=TrafficSymbol(frame:button.bounds)
            glyph.imageScaling = .scaleNone
            glyph.isHidden=true
            glyph.setAccessibilityElement(false)
            button.addSubview(glyph);glyphs.append(glyph)
        }
        NotificationCenter.default.addObserver(self,selector:#selector(stopTrackingMenu),name:NSWindow.willExitFullScreenNotification,object:window)
        for name in [NSWindow.didEnterFullScreenNotification,NSWindow.didExitFullScreenNotification,NSWindow.didBecomeKeyNotification,NSWindow.didDeminiaturizeNotification]{
            NotificationCenter.default.addObserver(self,selector:#selector(sync),name:name,object:window)
        }
        sync()
    }
    @objc private func sync(){
        guard let window else{return}
        let full=window.styleMask.contains(.fullScreen)
        if full{followMenu()}else{stopTrackingMenu()}
        let labels=["Close","Minimize",full ? "Exit Full Screen":"Enter Full Screen"]
        for type in types{window.standardWindowButton(type)?.isHidden=true}
        for (index,button) in lights.enumerated(){
            button.toolTip=labels[index];button.setAccessibilityLabel(labels[index])
            button.isEnabled=index != 1 || !full
            glyphs[index].image=NSImage(size:button.bounds.size,flipped:false){rect in
                // Draw an opaque center to avoid doubling a native hover symbol.
                let center=NSPoint(x:rect.midX,y:rect.midY)
                let colors:[UInt32]=[0xff5f57,0xfebc2e,0x28c840]
                let rgb=colors[index]
                NSColor(srgbRed:CGFloat(rgb>>16)/255,green:CGFloat(rgb>>8&255)/255,blue:CGFloat(rgb&255)/255,alpha:1).setFill()
                NSBezierPath(ovalIn:rect.insetBy(dx:1,dy:1)).fill()
                NSColor.black.withAlphaComponent(0.68).set()
                let path=NSBezierPath();path.lineWidth=1.4;path.lineCapStyle = .round
                func pt(_ x:CGFloat,_ y:CGFloat)->NSPoint{NSPoint(x:center.x+x,y:center.y+y)}
                switch index {
                case 0:
                    path.move(to:pt(-2.7,-2.7));path.line(to:pt(2.7,2.7))
                    path.move(to:pt(-2.7,2.7));path.line(to:pt(2.7,-2.7));path.stroke()
                case 1:
                    path.move(to:pt(-3.4,0));path.line(to:pt(3.4,0));path.stroke()
                default:
                    for sign:CGFloat in [-1,1]{
                        let a:CGFloat=full ? 0.7:3.2, b:CGFloat=full ? 3.6:-1
                        path.move(to:pt(-sign*a,sign*a));path.line(to:pt(-sign*b,sign*a))
                        path.line(to:pt(-sign*a,sign*b));path.close()
                    }
                    path.fill()
                }
                return true
            }
        }
        updatePointer(convert(window.mouseLocationOutsideOfEventStream,from:nil))
    }
    private func updatePointer(_ p:NSPoint){
        let inside=bounds.contains(p)
        let full=window?.styleMask.contains(.fullScreen)==true
        // A revealed menu can sit above the content safe area or cover its
        // top edge. AppKit stops sending tracking-area moves while it is open.
        var overMenu=false
        if full,let window,let screen=window.screen{
            let global=window.convertPoint(toScreen:convert(p,to:nil))
            let margin=max(screen.frame.maxY-window.frame.maxY,screen.safeAreaInsets.top,NSStatusBar.system.thickness)
            overMenu=global.x>=window.frame.minX && global.x<window.frame.maxX &&
                global.y>=screen.frame.maxY-margin && global.y<=screen.frame.maxY
        }
        let hide=full && !inside && !overMenu
        layout(compact:hide)
        let hover=inside && NSRect(x:10,y:18,width:66,height:28).contains(p)
        for (i,light) in lights.enumerated(){
            glyphs[i].isHidden = !hover || !light.isEnabled
        }
    }
    override func mouseMoved(with event:NSEvent){updatePointer(convert(event.locationInWindow,from:nil))}
    override func mouseEntered(with event:NSEvent){mouseMoved(with:event)}
    override func mouseExited(with event:NSEvent){
        guard let window else{return}
        updatePointer(convert(window.mouseLocationOutsideOfEventStream,from:nil))
    }
}
final class Relay:NSObject,NSApplicationDelegate,NSWindowDelegate,WKScriptMessageHandler,WKNavigationDelegate {
    func window(_ window:NSWindow,willUseFullScreenPresentationOptions options:NSApplication.PresentationOptions)->NSApplication.PresentationOptions{
        // Relay embeds its controls in its own header. Do not slide in a
        // second AppKit title/toolbar alongside the system menu.
        options.subtracting(.autoHideToolbar)
    }
    private weak var windowGrip:WindowGrip?
    var window:NSWindow!
    var web:WKWebView!
    private var preview:ChannelPreview?
    private var previewRequest = 0
    private var previewsEnabled:Bool { defaults.object(forKey:"channelPreviews") as? Bool ?? true }
    private func stopPreview(){
        previewRequest += 1
        preview?.stop()
        preview = nil
    }
    func windowWillClose(_ notification:Notification){stopPreview()}
    func windowDidResignKey(_ notification:Notification){stopPreview()}
    var sources=[Source]()
    var guideSearchTask:Task<Void,Never>?
    struct StationPosition {
        let source:String
        let id:String
        let group:String
    }
    var previousStation:StationPosition?
    var tunedStation:StationPosition?
    var tuneSerial=0
    var reminders=[String:ProgramReminder]()
    var pendingReminders=Set<String>()
    let updater = RelayUpdater()
    var jobs=[MovieDownload]()
    private var counts=[String:Int]()
    private lazy var watchlist = Watchlist(folder:root)
    private lazy var cloud = RelayCloud(defaults:defaults)
    private func backup(_ immediate:Bool=false) {
        cloud.backup(watchlist.entries,sources:sources,immediate:immediate)
        if immediate && cloud.enabled {
            for item in Recordings.shared.completedFiles {cloud.copyRecording(item.title,item.video,item.metadata)}
        }
    }
    private func sendPreferences(){
        let groups=ChannelGroup.groups(current,defaults)
        let prefs=branding
        var labels=[String:String]()
        for member in groups.flatMap({$0.channels}) {
            let channelID=String(member.key.dropFirst(member.title.trimmingCharacters(in:.whitespacesAndNewlines).count+3))
            let item=MediaItem(title:member.title,channelID:channelID)
            labels[member.key]=prefs.display(item,current).title
        }
        emit("personalState",["source":current,"hidden":sources.first(where:{$0.id==current})?.hidden ?? [],"stationLabels":labels,"groups":String(decoding:(try? encode(groups)) ?? Data(),as:UTF8.self),
              "keys":RelayShortcuts.keys,"standard":RelayShortcuts.standard,"cloud":cloud.enabled,"cloudStatus":cloud.status,
              "captionStyle":CaptionStyle.read(defaults).json,"captionDefaults":CaptionStyle().json])
    }
    private var tmdb:TMDB?
    private let librarySearch = LibrarySearch()
    private var peopleTask: Task<Void,Never>?
    private var searchTask: Task<Void,Never>?
    private var tmdbUnavailable = false
    private var readingKey = false

    // Only launch and an explicit user action can request macOS authorization.
    // Reopening the window, unlocking the Mac and timed retries stay quiet.
    private func restoreTMDB(connect:Bool = false, launch:Bool = false) {
        guard tmdb == nil, !readingKey else{return}
        readingKey = true
        let interactive = launch || connect
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let result = TMDBKey.read(interactive:interactive)
            DispatchQueue.main.async {
                guard let self else{return}
                self.readingKey = false
                self.finishTMDBRead(result,connect:connect,launch:launch)
            }
        }
    }

    private func finishTMDBRead(_ result:TMDBKey.Read,connect:Bool,launch:Bool) {
        guard tmdb == nil else{return}
        let previous = tmdbUnavailable
        var retry = false
        switch result {
        case .saved(let value):
            tmdb = TMDB(value)
            tmdbUnavailable = false
            defaults.set(true,forKey:"tmdbConnected")
        case .missing:
            let expected = previous || defaults.bool(forKey:"tmdbConnected")
            tmdbUnavailable = expected && !connect
            retry = expected
            if connect {
                if expected {
                    defaults.removeObject(forKey:"tmdbConnected")
                    notice("No saved key was found. Choose Connect to set up TMDB again.")
                } else {connectTMDB()}
            }
        case .unavailable(let status):
            tmdbUnavailable = true
            retry = status == errSecNotAvailable || status == errSecInteractionNotAllowed
            if connect {notice("Keychain access is blocked. Unlock your login keychain and allow Relay access.")}
        }
        if launch && retry {
            DispatchQueue.main.asyncAfter(deadline:.now()+3) { [weak self] in
                guard let self,self.tmdbUnavailable else{return}
                self.restoreTMDB()
            }
        }
        if started && (tmdb != nil || previous != tmdbUnavailable) {
            emit("tmdbState",["connected":tmdb != nil,"unavailable":tmdbUnavailable,"quiet":!connect || tmdb == nil])
        }
    }

    @objc private func retryTMDB(_ notification:Notification) {
        if tmdbUnavailable {restoreTMDB()}
    }

    func sendWatchlist() {
        let rows = watchlist.entries.filter { entry in sources.contains{$0.id == entry.source} }
        if let data = try? encode(rows) {emit("watchlistState",["json":String(decoding:data,as:UTF8.self)])}
    }
    private func connectTMDB() {
        let sheet = NSAlert()
        sheet.messageText = "Connect TMDB"
        sheet.informativeText = "Enter your API Read Access Token or v3 API key. Relay saves it in macOS Keychain. With TMDB artwork on, browsing sends titles, years or IDs to TMDB. Opening an episode also sends its season and episode numbers."
        let field = NSSecureTextField(frame:NSMakeRect(0,0,320,28))
        field.placeholderString = "Read access token or API key"
        sheet.accessoryView = field
        sheet.addButton(withTitle:"Connect")
        sheet.addButton(withTitle:"Cancel")
        sheet.window.initialFirstResponder = field
        sheet.beginSheetModal(for:window) { [weak self] result in
            guard let self,result == .alertFirstButtonReturn else{return}
            let value = field.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
            field.stringValue = ""
            guard value.range(of:"^[A-Za-z0-9_.-]{20,4096}$",options:.regularExpression) != nil else {
                self.notice("Enter a TMDB API key or read access token.");return
            }
            let client = TMDB(value)
            self.notice("Checking TMDB access…")
            Task { @MainActor in
                guard await client.validate() else {self.notice("Couldn’t connect to TMDB. Check your key and connection.");return}
                guard self.tmdb == nil else{return}
                let status = await Task.detached { TMDBKey.insert(value) }.value
                if status == errSecDuplicateItem {self.restoreTMDB(connect:true);return}
                guard status == errSecSuccess else {self.notice("Couldn’t save the key in Keychain.");return}
                self.tmdbUnavailable = false
                self.tmdb = client
                self.defaults.set(true,forKey:"tmdbConnected")
                self.emit("tmdbState",["connected":true])
            }
        }
    }
    private var branding:StationPreferences {StationPreferences(defaults)}
    private var stationLookup:Task<Void,Never>?
    func sendHistory(){
        let prefs=branding
        var rows=WatchHistory.shared.rows.filter { row in
            guard let source=row["source"] as? String,let id=row["id"] as? String,
                  let hidden=defaults.stringArray(forKey:"hidden."+source),!hidden.isEmpty,
                  let item=WatchHistory.shared.item(id,source:source) else{return true}
            return !hidden.contains(item.kind+":"+item.group) && (item.kind != "live" || !hidden.contains(item.stationKey))
        }
        for n in rows.indices where rows[n]["kind"] as? String=="live" {
            guard let rowID=rows[n]["id"] as? String,let source=rows[n]["source"] as? String,
                  let item=WatchHistory.shared.item(rowID,source:source) else{continue}
            let display=prefs.display(item,source)
            rows[n]["title"]=display.title
            rows[n]["logo"]=display.logo
            if display.logo.hasPrefix("relaylogo:") {rows[n]["cover"]=item.logo}
        }
        emit("historyState",["items":rows])
    }
    lazy var schedule = RecordingSchedule(defaults:defaults)
    func sendRecordings(){
        let prefs=branding
        func labeled(_ row:[String:Any])->[String:Any] {
            guard let title=row["channel"] as? String,let id=row["channelID"] as? String,
                  let source=row["source"] as? String else{return row}
            var result=row
            result["displayChannel"]=prefs.display(MediaItem(title:title,channelID:id),source).title
            return result
        }
        emit("recordingState",["items":Recordings.shared.items,"plans":schedule.rows.map(labeled),"series":schedule.seriesRows.map(labeled)])
    }
    func applicationWillTerminate(_ notification:Notification){saveCurrentPlayback()}
    func updateCounts(){
        let pending=sources.compactMap{$0.catalog}.filter{counts[$0]==nil}
        if pending.isEmpty{return}
        reads.async{
            var values=[String:Int]()
            for name in pending{values[name]=try? Catalog(name).totalEntries()}
            let result=values
            DispatchQueue.main.async{
                self.counts.merge(result){_,n in n}
                self.emit("sourceCounts",["counts":self.sources.reduce(into:[String:Int]()){r,s in r[s.id]=self.counts[s.catalog ?? ""] ?? s.playlist.items.count}])
            }
        }
    }
    var accent:String{defaults.string(forKey:"relayAccent") ?? "#79baff"}
    func tintLogo(){
        guard let n=Int(accent.dropFirst(),radix:16) else{return}
        let color=NSColor(srgbRed:CGFloat((n>>16)&255)/255,green:CGFloat((n>>8)&255)/255,blue:CGFloat(n&255)/255,alpha:1)
        if accent.lowercased()=="#79baff"{NSApp.applicationIconImage=nil;return}
        NSApp.applicationIconImage=NSImage(size:NSSize(width:512,height:512),flipped:false){r in
            let ctx=NSGraphicsContext.current!.cgContext
            ctx.scaleBy(x:r.width/100,y:r.height/100)
            NSColor(srgbRed:0.08,green:0.11,blue:0.16,alpha:1).setFill()
            NSBezierPath(roundedRect:NSRect(x:5,y:5,width:90,height:90),xRadius:21,yRadius:21).fill()
            color.setFill()
            for (y,w) in [(66,52),(45,32),(24,20)]{
                NSBezierPath(roundedRect:NSRect(x:23,y:y,width:w,height:10),xRadius:4,yRadius:4).fill()
            }
            NSColor.white.setFill()
            let p=NSBezierPath();p.move(to:NSPoint(x:62,y:26));p.line(to:NSPoint(x:82,y:39));p.line(to:NSPoint(x:62,y:52));p.close();p.fill()
            return true
        }
    }
    let downloadFolder=FileManager.default.urls(for:.downloadsDirectory,in:.userDomainMask)[0].appendingPathComponent("Relay",isDirectory:true)
    var offline=OfflineLibrary()
    func scanOffline(){
        do {
            try offline.scan(downloadFolder)
            emit("offlineState",["files":offline.rows(.shared)])
        } catch {
            emit("offlineState",["files":[],"error":"Can’t read Downloads/Relay. Check Downloads folder access in System Settings."])
        }
    }
    func showDownloads(){
        emit("downloadState",["jobs":jobs.map{$0.info}])
    }
    func beginDownload(_ i:MediaItem,_ u:URL){
        guard i.kind=="movie" || i.kind=="series",["http","https","file"].contains(u.scheme?.lowercased() ?? "") else{notice("Downloads require a movie or episode with an HTTP, HTTPS or file URL.");return}
        if jobs.contains(where:{$0.url==u && $0.running}){notice("Already downloading");return}
        let job=MovieDownload(i,u,downloadFolder)
        job.paced = !defaults.bool(forKey:"fastDownloads") && !u.isFileURL
        if jobs.contains(where:{$0.running && ($0.paced || job.paced) && !$0.url.isFileURL && !u.isFileURL}) {
            notice("Wait for the current download to finish before starting another in playback-speed mode.")
            return
        }
        job.changed={ [weak self,weak job] in
            self?.showDownloads()
            if let job,job.finished != nil{self?.scanOffline();self?.notice("Saved to Downloads/Relay · "+job.title)}
            else if let job,!job.running && !job.stopped{self?.notice(job.message)}
        }
        jobs.insert(job,at:0);showDownloads();job.start()
    }
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply{
        guard jobs.contains(where:{$0.running}) else{schedule.prepareToQuit();return Recordings.shared.finishForQuit()}
        let alert=NSAlert()
        alert.messageText="Downloads are still running"
        alert.informativeText="Quitting Relay will cancel unfinished downloads."
        alert.addButton(withTitle:"Keep downloading")
        alert.addButton(withTitle:"Cancel downloads and quit")
        if alert.runModal() == .alertFirstButtonReturn{window.makeKeyAndOrderFront(nil);return .terminateCancel}
        for job in jobs where job.running{job.cancel();try? fm.removeItem(at:job.scratch)}
        schedule.prepareToQuit()
        return Recordings.shared.finishForQuit()
    }
    var busy=Set<String>()
    var retry=[String:Date]()
    var revision=0
    var guideParams=[String:String]()
    var filter=[String:String]()
    var showing=""
    let reads=DispatchQueue(label:"Relay.playlist.pages",qos:.userInitiated)
    let defaults=UserDefaults.standard
    var current:String {get {defaults.string(forKey:"active") ?? ""} set {defaults.set(newValue,forKey:"active")}}
    var hours:Int {get {defaults.integer(forKey:"hours")} set {defaults.set(newValue,forKey:"hours")}}
    func applicationDidFinishLaunching(_ notification:Notification){
        restoreReminders()
        updater.changed = { [weak self] in self?.emit("updateState", $0) }
        updater.canRestart = { [weak self] in
            guard let self else { return false }
            return self.busy.isEmpty && !self.jobs.contains(where: { $0.running }) &&
                !Recordings.shared.items.contains(where: { $0["active"] as? Bool == true }) &&
                !self.schedule.rows.contains(where: { ($0["start"] as? Double ?? 0) <= Date().addingTimeInterval(60).timeIntervalSince1970 * 1000 })
        }
        WatchHistory.shared.changed={ [weak self] in self?.sendHistory() }
        schedule.source = { [weak self] id in self?.sources.first { $0.id == id } }
        schedule.changed = { [weak self] in self?.sendRecordings() }
        schedule.notice = { [weak self] in self?.notice($0) }
        Recordings.shared.changed={ [weak self] in self?.sendRecordings() }
        cloud.changed={ [weak self] _ in self?.sendPreferences() }
        Recordings.shared.onSaved={ [weak self] title,video,metadata in self?.cloud.copyRecording(title,video,metadata) }
        Recordings.shared.notice={ [weak self] message in self?.notice(message) }
        tintLogo()
        let menu=NSMenu()
        for (name,items) in [("Relay",[("Quit Relay","terminate:","q")]),("Edit",[("Undo","undo:","z"),("Cut","cut:","x"),("Copy","copy:","c"),("Paste","paste:","v"),("Select All","selectAll:","a")]),("Window",[("Close","performClose:","w"),("Minimize","performMiniaturize:","m"),("Full Screen","toggleFullScreen:","f")])] {
            let sub=NSMenu(title:name);menu.addItem(withTitle:name,action:nil,keyEquivalent:"").submenu=sub
            for (title,action,key) in items {
                let item=sub.addItem(withTitle:title,action:Selector(action),keyEquivalent:key)
                if key=="f" {item.keyEquivalentModifierMask=[.control,.command]}
            }
        }
        NSApp.mainMenu=menu
        DispatchQueue.global(qos:.userInitiated).async { _=StationDirectory.shared }
        let c=WKWebViewConfiguration()
        c.setURLSchemeHandler(StationLogos(),forURLScheme:"relaylogo")
        c.userContentController.add(self,name:"relay")
        web=WKWebView(frame:.zero,configuration:c)
        web.navigationDelegate=self
        window=RelayWindow(contentRect:NSRect(x:0,y:0,width:1180,height:760),styleMask:[.titled,.closable,.miniaturizable,.resizable,.fullSizeContentView],backing:.buffered,defer:false)
        window.minSize=NSSize(width:900,height:600); window.title=""
        window.isReleasedWhenClosed = false
        window.delegate=self
        window.tabbingMode = .disallowed
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent=true
        window.titlebarSeparatorStyle = .none
        window.backgroundColor=NSColor(srgbRed:17/255,green:20/255,blue:25/255,alpha:1)
        web.setValue(false,forKey:"drawsBackground")
        window.appearance=NSAppearance(named:.darkAqua)
        // Keep AppKit traffic lights, centered in the same row as navigation.
        let frame=NSView()
        window.contentView=frame
        web.frame=frame.bounds;web.autoresizingMask=[.width,.height];frame.addSubview(web)
        let strip=WindowGrip(frame:NSRect(x:0,y:frame.bounds.height-64,width:frame.bounds.width,height:64))
        strip.autoresizingMask=[.minYMargin,.width];frame.addSubview(strip)
        windowGrip=strip
        strip.layoutChanged={ [weak self] compact in
            self?.emit("setWindowLayout",["compact":compact])
        }
        strip.install(in:window)
        window.acceptsMouseMovedEvents=true
        window.center();window.setFrameAutosaveName("RelayMain");window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
        web.loadHTMLString(try! String(contentsOf:Bundle.main.url(forResource:"index",withExtension:"html")!,encoding:.utf8),baseURL:nil)
    }
    // The recording schedule belongs to the app, independent of window visibility.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let window else { return true }

        if !window.isVisible { updater.check(automatic:true) }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        restoreTMDB()
        sendRecordings()
        showDownloads()
        return false
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        stopPreview()
        web.loadHTMLString(try! String(contentsOf:Bundle.main.url(forResource:"index",withExtension:"html")!,encoding:.utf8),baseURL:nil)
    }
    var started = false
    func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,decisionHandler:@escaping(WKNavigationActionPolicy)->Void){
        decisionHandler(action.request.url?.scheme=="about" ? .allow:.cancel)
    }
    func emit(_ name:String,_ args:[String:Any]=[:]){
        web.callAsyncJavaScript("window."+name+"(payload)",arguments:["payload":args],in:nil,in:.page){ result in
            if case .failure(let e)=result { NSLog("Relay UI %@",e.localizedDescription) }
        }
    }
    func notice(_ msg:String){emit("notice",["message":msg])}
    private var posterCache=[String:PosterIndex]()
    private var posterAttempts=[String:Date]()
    private func loadPosters(_ source:Source,_ key:String,_ endpoint:URL) {
        guard posterCache[key]==nil,Date().timeIntervalSince(posterAttempts[key] ?? .distantPast)>300 else{return}
        posterAttempts[key]=Date()
        let file=root.appendingPathComponent(key+".posters")
        let id=source.id
        Task { @MainActor in
            let index=await Task.detached(priority:.utility){ ()->PosterIndex? in
                if let stamp=try? file.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate,
                   Date().timeIntervalSince(stamp)<86400,
                   let bytes=try? Data(contentsOf:file),let cached=try? JSONDecoder().decode(PosterIndex.self,from:bytes){return cached}
                if let rows=try? await SeriesPosters.fetch(endpoint),!rows.isEmpty {
                    await VODDescriptions.shared.indexSeries(rows,source:source.url)
                    return PosterIndex(rows)
                }
                if let bytes=try? Data(contentsOf:file){return try? JSONDecoder().decode(PosterIndex.self,from:bytes)}
                return nil
            }.value
            guard let index, sources.contains(where:{$0.id==id && ($0.catalog ?? $0.id)==key}) else{return}
            posterCache[key]=index
            if current==id {state()}
            if !fm.fileExists(atPath:file.path) || ((try? file.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate).map{Date().timeIntervalSince($0)>=86400} ?? true){
                try? JSONEncoder().encode(index).write(to:file,options:.atomic)
            }
        }
    }
    func state(_ reload:Bool=true){
        if !sources.contains(where:{$0.id==current}) {current=sources.first?.id ?? ""}
        sendPreferences()
        let list:[[String:Any]]=sources.map{ s in
            var row:[String:Any]=["id":s.id,"name":s.name,"direct":s.direct==true,"automaticGuide":s.epg.isEmpty && !s.guideLinks.isEmpty,"hasGuide":!s.guideLinks.isEmpty]
            if let error=s.guideError {row["guideError"]=error}
            if let updated=s.updated{row["updated"]=updated.timeIntervalSince1970*1000}
            if let synced=s.synced{row["synced"]=synced.timeIntervalSince1970*1000}
            if let key=s.catalog{row["count"]=counts[key]}else{row["count"]=s.playlist.items.count}
            return row
        }
        emit("setStatus",["stationBranding":branding.enabled,"stationLogos":branding.logosEnabled,"tmdbArtwork":defaults.object(forKey:"tmdbArtwork") as? Bool ?? true,"channelPreviews":previewsEnabled,"tmdb":tmdb != nil,"tmdbUnavailable":tmdbUnavailable,"sources":list,"accent":accent,"active":current,"view":defaults.string(forKey:"guideView") ?? "grid","hours":hours,"showUpNext":showUpNext,"timeShiftMinutes":LiveTimeShift.minutes,"timeShiftDurations":LiveTimeShift.durations,"fastDownloads":defaults.bool(forKey:"fastDownloads"),"busy":Array(busy)])
        if reload {
            sendWatchlist()
            revision += 1
            let request=revision
            if let s=sources.first(where:{$0.id==current}) {
                let key=current
                if showing != key {filter=[:];showing=key}
                let stars=defaults.stringArray(forKey:"stars."+key) ?? []
                let showStars=stars.compactMap{entry->String? in
                    guard entry.hasPrefix("E:"),let values=try? JSONDecoder().decode([String].self,from:Data(entry.dropFirst(2).utf8)),let title=values.first else{return nil}
                    return "S:"+title
                }
                var parameters=filter.merging(["favorites":String(decoding:(try? encode(stars+showStars)) ?? Data(),as:UTF8.self)]){_,b in b}
                if let group=ChannelGroup.groups(key,defaults).first(where:{"::personal:"+$0.id==filter["group"]}) {
                    parameters["members"]=String(decoding:(try? encode(group.channels.map(\.key))) ?? Data(),as:UTF8.self)
                }else{parameters.removeValue(forKey:"members")}
                let prefs=branding
                let params=parameters
                guideParams=params
                let posterKey=s.catalog ?? s.id
                let endpoint=SeriesPosters.endpoint(s.url)
                let posters=posterCache[posterKey]
                if let endpoint,params["kind"]=="series" || params["kind"]==nil && s.catalog==nil && s.playlist.items.contains(where:{$0.kind=="series"}){
                    loadPosters(s,posterKey,endpoint)
                }
                reads.async {
                  do {
                    struct ViewData:Encodable {
                        var name:String,url:String,epg:String,header:String
                        var sourceText:String?
                        var page:CatalogPage?,direct:Bool?,automaticGuide:Bool?
                        var favorites:[String]?
                        var updated:Date?,synced:Date?
                        var items:[MediaItem]
                        var schedules:[String:[Programme]]
                        var logos:[String:String]
                    }
                    var v=ViewData(name:s.name,url:s.xtream==true ? "":s.url,epg:s.epg,header:s.playlist.header,sourceText:s.playlist.sourceText,updated:s.updated,synced:s.synced,items:s.visibleItems,schedules:[:],logos:[:])
                    v.favorites=stars
                    v.direct=s.direct
                    v.automaticGuide=s.epg.isEmpty && !s.guideLinks.isEmpty
                    if let catalog=s.catalog {
                        var page=try Catalog(catalog,hidden:s.hidden).page(params)
                        v.items=page.items;page.items=[];v.page=page
                    }
                    if v.items.first?.kind=="series",let endpoint,params["kind"]==nil,posters==nil {
                        DispatchQueue.main.async {self.loadPosters(s,posterKey,endpoint)}
                    }
                    for n in v.items.indices where v.items[n].kind=="series" {
                        let i=v.items[n]
                        if let cover=posters?.cover(for:i) {v.items[n].seriesPoster=cover}
                        else if endpoint != nil && i.seriesPoster==nil {v.items[n].seriesPoster=""}
                    }
                    for i in v.items where i.kind=="live" {
                        v.schedules[i.id]=s.guide.schedule(for:i)
                        v.logos[i.id]=s.guide.logo(for:i)
                    }
                    v.items=v.items.map{prefs.display($0,key)}
                    let d=try encode(v)
                    let json=String(decoding:d,as:UTF8.self)
                    DispatchQueue.main.async { if self.current==key && request==self.revision { self.emit("library",["json":json,"id":key,"revision":String(request)]) } }
                  } catch {
                    DispatchQueue.main.async {
                        guard request==self.revision,self.current==key else{return}
                        self.emit("libraryFailed",["message":error.localizedDescription])
                    }
                  }
                }
            } else {showing="";filter=[:];emit("library")}
        }
    }
    func update(_ source:Source,_ playlist:Bool,_ select:Bool=false,formToken:String="",backgroundRefresh:Bool=false){
        let key=source.id
        guard busy.insert(key).inserted else {return}
        retry[key]=Date();state(false)
        Task { @MainActor in
            defer {busy.remove(key);state(false)}
            do {
                let old=sources.first{$0.id==key}?.catalog
                let (s,message)=try await refresh(source,playlist:playlist){n in
                    DispatchQueue.main.async{self.emit("progress",["count":n,"key":key])}
                }
                do {
                try await Task.detached {
                    try encode(s).write(to:path(key),options:.atomic)
                    if s.xtream==true {try? fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:path(key).path)}
                }.value
                } catch {if s.catalog != old {removeCatalog(s.catalog)};throw error}
                if old != s.catalog {removeCatalog(old);posterCache[old ?? key]=nil;posterAttempts[old ?? key]=nil}
                if let idx=sources.firstIndex(where:{$0.id==key}) {sources[idx]=s} else {sources.append(s)}
                schedule.refreshSeries(key)
                if select {
                    current=key
                    filter=[:]
                    if let error=s.guideError {
                        self.emit("importError",["token":formToken,"field":"epg","savedID":key,"message":"Playlist saved. TV guide unavailable. "+error])
                    } else {
                        emit("saved",["token":formToken])
                    }
                }
                if old != s.catalog{updateCounts()}
                state(key==current)
                if !backgroundRefresh && (!select || s.guideError==nil) {notice(s.name+" · "+message)}
            } catch {
                if select {
                    emit("importError",["token":formToken,"field":source.xtream==true ? "server":"url","message":error.localizedDescription])
                } else {
                    if !playlist,let index=sources.firstIndex(where:{$0.id==key}) {
                        sources[index].guideError=error.localizedDescription
                    }
                    if !backgroundRefresh {notice(source.name+" · "+error.localizedDescription)}
                }
            }
        }
    }
    func automatic(_ opening:Bool){
        for s in sources where !s.guideLinks.isEmpty {
            if (opening && (hours==0 || s.synced==nil)) || (hours>0 && Date().timeIntervalSince(s.synced ?? .distantPast)>=Double(hours)*3600 && Date().timeIntervalSince(retry[s.id] ?? .distantPast)>600) {update(s,false,backgroundRefresh:true)}
        }
    }
    func userContentController(_ controller:WKUserContentController,didReceive m:WKScriptMessage){
        guard m.frameInfo.isMainFrame,let a=m.body as? [String:String],let op=a["op"] else{return}
        let key=a["id"] ?? current
        let src=sources.first{$0.id==key}
        defer {
            if ["view","hours","previewSetting","upNext","speed","accent","timeShift","favorite","removeSaved","watchlist","setGroups","shortcuts","stationBranding","stationLogos","tmdbArtwork","save","remove"].contains(op) {backup()}
        }
        switch op {
        case "visibility":
            guard let source=src,key==current,let json=a["json"],
                  let keys=try? JSONDecoder().decode([String].self,from:Data(json.utf8)) else{return}
            defaults.set(Array(Set(keys)).sorted(),forKey:"hidden."+source.id)
            if let kind=a["kind"],["movie","series"].contains(kind) {
                let fields=["kind","group","query","genre","year","language","rating","resolution"]
                filter=a.filter{fields.contains($0.key)}
            }
            filter["offset"]="0"
            sendHistory()
            state()
        case "guideSearch":searchGuide(a)
        case "remind":toggleReminder(a)
        case "setGroups":
            guard src != nil,key==current,let json=a["json"],let list=ChannelGroup.parse(json),let bytes=try? encode(list) else{return}
            defaults.set(bytes,forKey:"groups."+key)
            sendPreferences()
        case "shortcuts":
            guard let text=a["json"],let keys=try? JSONDecoder().decode([String:String].self,from:Data(text.utf8)),
                  Set(keys.keys)==Set(RelayShortcuts.standard.keys),Set(keys.values).count==keys.count,
                  keys.values.allSatisfy({!$0.isEmpty && $0.count<=12}) else{return}
            defaults.set(keys,forKey:"shortcuts")
            sendPreferences()
        case "cloudPreference":
            defaults.set(a["enabled"]=="true",forKey:"relayCloud");sendPreferences();backup(true)
        case "backupNow":backup(true)
        case "openCloud":
            if !NSWorkspace.shared.open(cloud.folder){notice("Enable iCloud Drive and run a backup first.")}
        case "captionStyle":
            guard let json=a["json"],let style=CaptionStyle.decode(json) else{return}
            if style != CaptionStyle.read(defaults) {
                defaults.set(style.json,forKey:CaptionStyle.preference)
                NotificationCenter.default.post(name:CaptionStyle.changed,object:nil)
                VLC.refreshCaptionStyle()
                backup()
            }
            sendPreferences()
        case "stationBranding","stationLogos":
            defaults.set(a["enabled"]=="true",forKey:op)
            sendHistory();sendRecordings();state()
        case "stationSearch":
            guard let text=a["query"],let token=a["token"],text.count<=120 else{return}
            let includeLogos=branding.enabled && branding.logosEnabled
            stationLookup?.cancel()
            stationLookup=Task { @MainActor in
                let results=await Task.detached {StationDirectory.shared.search(text,includeLogos:includeLogos)}.value
                if !Task.isCancelled {self.emit("stationResults",["token":token,"results":results])}
            }
        case "stationChoice":
            guard let s=src,key==current,branding.enabled,let itemID=a["item"],let choice=a["choice"],
                  choice.isEmpty || choice=="playlist" || StationDirectory.shared.stations[choice] != nil else{return}
            var item=s.playlist.items.first{$0.id==itemID}
            if let file=s.catalog {item=try? Catalog(file).item(itemID)}
            guard let item,item.kind=="live" else{notice("This channel is no longer available.");return}
            var choices=branding.choices
            choices[StationPreferences.key(item,key)]=choice.isEmpty ? nil:choice
            defaults.set(choices,forKey:"stationChoices")
            sendHistory();sendRecordings();state()
            notice(choice.isEmpty ? "Automatic matching restored":"Channel branding saved")
        case "tmdbArtwork":
            defaults.set(a["enabled"] == "true",forKey:"tmdbArtwork")
        case "poster":
            guard let token=a["token"] else{return}
            Task { @MainActor in
                var url=""
                if let client=tmdb,defaults.object(forKey:"tmdbArtwork") as? Bool != false,
                   let kind=a["kind"],["series","movie"].contains(kind),let name=a["name"] {
                    var item=MediaItem(title:name,kind:kind,show:name)
                    item.metadata["year"]=a["year"]
                    item.metadata[kind=="series" ? "tmdb-show-id":"tmdb-id"]=a["explicit"]
                    let result=try? await client.poster(item)
                    if self.tmdb === client {url=result ?? ""}
                }
                self.emit("posterReady",["token":token,"url":url])
            }
        case "previewSetting":
            defaults.set(a["enabled"] == "true",forKey:"channelPreviews")
            stopPreview()
        case "previewStop":
            stopPreview()
        case "preview":
            stopPreview()
            guard previewsEnabled, let source=src,key==current,let id=a["item"],
                  let x=Double(a["x"] ?? ""),let y=Double(a["y"] ?? ""),
                  let width=Double(a["width"] ?? ""),let height=Double(a["height"] ?? ""),
                  width>0,height>0,let host=web.superview else{return}
            let rect = NSRect(x:x,y:web.isFlipped ? y:web.bounds.height-y-height,width:width,height:height)
            guard web.bounds.contains(rect) else{return}
            let frame = web.convert(rect,to:host)
            let request = previewRequest
            reads.async {
                let match: MediaItem?
                if let file=source.catalog {match=try? Catalog(file).item(id)}
                else {match=source.playlist.items.first{$0.id==id}}
                DispatchQueue.main.async {
                    guard self.previewRequest==request,self.current==key,self.previewsEnabled,
                          self.window.isVisible,let item=match,item.kind=="live",
                          let url=URL(string:item.url),streamSchemes.contains(url.scheme?.lowercased() ?? ""),
                          !url.isFileURL || source.url.hasPrefix("file:") else{return}
                    let preview=ChannelPreview(frame:frame)
                    self.preview=preview
                    preview.start(item,url:url,in:host)
                }
            }
        case "trailer":
            guard let key=a["key"],let site=a["site"],let url=TMDB.trailerURL(site:site,key:key) else{return}
            NSWorkspace.shared.open(url)

        case "searchPeople", "personProfile":
            peopleTask?.cancel()
            guard let token = a["token"], let client = tmdb else { return }
            let library = sources
            peopleTask = Task { @MainActor in
                do {
                    var payload: [String:Any] = ["token":token]
                    if op == "searchPeople" {
                        guard let query = a["query"], !query.isEmpty else { return }
                        let page = max(1,Int(a["page"] ?? "") ?? 1)
                        let (people, more) = try await client.people(query,page:page)
                        payload["people"] = String(decoding:try encode(people),as:UTF8.self)
                        payload["more"] = more
                        payload["page"] = page
                    } else {
                        guard let id = Int(a["person"] ?? ""), id > 0 else { return }
                        let (actor, credits, works) = try await client.profile(id)
                        let movies = try await self.librarySearch.results(library,query:actor.name,kind:"",metadata:credits,branding:self.branding)
                        payload["works"] = String(decoding:try encode(works),as:UTF8.self)
                        payload["actor"] = String(decoding:try encode(actor),as:UTF8.self)
                        payload["movies"] = String(decoding:try encode(movies),as:UTF8.self)
                    }
                    guard self.tmdb === client, !Task.isCancelled else { return }
                    self.emit("peopleResults",payload)
                } catch {
                    if !Task.isCancelled {
                        self.emit("peopleResults",["token":token,"error":"Couldn’t load TMDB details. Please try again."])
                    }
                }
            }
        case "searchLibrary":
            searchTask?.cancel()
            guard let token = a["token"], let query = a["query"], !query.isEmpty else { return }
            let library = sources
            let kind = a["kind"] ?? ""
            searchTask = Task { @MainActor in
                do {
                    let hits = try await self.librarySearch.results(library,query:query,kind:kind,metadata:nil,branding:self.branding)
                    try Task.checkCancellation()
                    let count = hits.count
                    let limit = max(60,Int(a["limit"] ?? "") ?? 60)
                    let json = try encode(Array(hits.prefix(limit)))
                    self.emit("searchResults",["token":token,"count":count,"json":String(decoding:json,as:UTF8.self)])
                } catch {
                    if !Task.isCancelled {
                        self.emit("searchResults",["token":token,"error":"Couldn’t read a playlist. Try updating it in Settings."])
                    }
                }
            }
        case "searchOpen":
            guard let source = src, let id = a["item"],let token = a["token"] else { return }
            reads.async {
                var found = source.playlist.items.first { $0.id == id }
                if let file = source.catalog { found = try? Catalog(file).item(id) }
                let result = found
                DispatchQueue.main.async {
                    guard var item = result,self.sources.contains(where:{$0.id == key && $0.catalog == source.catalog}) else {
                        self.notice("This title is no longer available.");return
                    }
                    if item.kind == "series",let poster = self.posterCache[source.catalog ?? key]?.cover(for:item) {
                        item.seriesPoster = poster
                    }
                    guard let encoded = try? encode(item) else { return }
                    self.emit("searchTitle",["id":key,"token":token,"json":String(decoding:encoded,as:UTF8.self)])
                }
            }
        case "grip":
            (window as? RelayWindow)?.dragRegions=(a["ranges"] ?? "").split(separator:",").compactMap{part in
                let pair=part.split(separator:":").compactMap{Double($0)}
                guard pair.count==2,pair[0]<pair[1] else{return nil}
                return CGFloat(pair[0])...CGFloat(pair[1])
            }
        case "accent":
            guard let value=a["value"],value.first=="#",value.count==7,value.dropFirst().allSatisfy({$0.isHexDigit}) else{return}
            defaults.set(value,forKey:"relayAccent");tintLogo()
        case "editSource":
            if let s=src {
                let fields=s.xtream==true ? Xtream.fields(s.url) : nil
                emit("editSource",["guide":a["guide"] ?? "","id":s.id,"url":fields==nil ? s.url:"",
                    "epg":s.epg,"name":s.name,"direct":s.direct==true,"xtream":fields != nil,
                    "server":fields?.server ?? "","username":fields?.user ?? ""])
            }
        case "tmdbConnect":restoreTMDB(connect:true)
        case "tmdbSetup":
            NSWorkspace.shared.open(URL(string:"https://www.themoviedb.org/settings/api")!)
        case "tmdbPage":
            guard let id=Int(a["number"] ?? ""),id>0 else{return}
            let kind = a["type"] == "tv" ? "tv":"movie"
            if let url=URL(string:"https://www.themoviedb.org/\(kind)/\(id)"){NSWorkspace.shared.open(url)}
        case "tmdbDisconnect":
            guard tmdb != nil, !readingKey else{return}
            guard TMDBKey.disconnect() else {notice("Couldn’t remove the key from Keychain.");return}
            tmdbUnavailable = false
            tmdb = nil
            defaults.removeObject(forKey:"tmdbConnected")
            emit("tmdbState",["connected":false])
        case "watchlist":
            guard let source=src,let itemID=a["item"],let identity=a["value"] else{return}
            var item=source.playlist.items.first{$0.id==itemID}
            if let name=source.catalog {item=try? Catalog(name).item(itemID)}
            guard var item,["series","movie"].contains(item.kind) else {notice("This title is unavailable.");return}
            if item.kind == "series",let cover=posterCache[source.catalog ?? key]?.cover(for:item){item.seriesPoster=cover}
            let entry=WatchlistEntry(source:key,key:identity,item:item)
            do {
                try watchlist.set(entry,enabled:a["enabled"]=="true")
                sendWatchlist()
                if a["feedback"]=="true" {emit("watchSaved",a)}
            }
            catch {notice("Couldn’t save your Watchlist.")}
        case "removeSaved":
            do {try watchlist.replace(watchlist.entries.filter{$0.id != a["entry"]});sendWatchlist()}
            catch {notice("Couldn’t update your Watchlist.")}
        case "openSaved":
            guard let entry=watchlist.entries.first(where:{$0.id==a["entry"]}),
                  let source=sources.first(where:{$0.id==entry.source}) else{return}
            reads.async {
                let item=try? entry.resolve(in:source)
                DispatchQueue.main.async {
                    guard let item,let data=try? encode(item) else {
                        self.notice("This title is no longer in the playlist.");return
                    }
                    self.emit("savedTitle",["id":source.id,"json":String(decoding:data,as:UTF8.self)])
                }
            }
        case "description":
            guard let s=src,let id=a["item"],let token=a["token"] else{return}
            var item=s.playlist.items.first{$0.id==id}
            if let catalog=s.catalog{item=try? Catalog(catalog).item(id)}
            guard let item else{emit("descriptionReady",["token":token,"text":""]);return}
            if let client=tmdb {
                Task { @MainActor in
                    let result=try? await client.lookup(item,show:a["show"]=="true")
                    guard self.tmdb === client else{return}
                    let json=result.flatMap {try? encode($0)}.map{String(decoding:$0,as:UTF8.self)} ?? ""
                    self.emit("tmdbReady",["token":token,"json":json])
                }
            }
            Task { @MainActor in
                let text=await VODDescriptions.shared.description(for:item,source:s.url,show:a["show"]=="true")
                self.emit("descriptionReady",["token":token,"text":text])
            }
        case "seasonDetails":
            guard let client=tmdb,let token=a["token"],
                  let show=Int(a["show"] ?? ""),show>0,
                  let season=Int(a["season"] ?? ""),season>=0 else{return}
            Task { @MainActor in
                guard let episodes=try? await client.episodes(show:show,season:season),
                      self.tmdb === client,let payload=try? encode(episodes) else{return}
                self.emit("seasonReady",["token":token,"json":String(decoding:payload,as:UTF8.self)])
            }
        case "scheduleRecording","scheduleSeries":
            if let src, let item=a["item"], let start=Double(a["start"] ?? "") {
                schedule.add(src,item:item,milliseconds:start,series:op=="scheduleSeries")
            }
        case "cancelSeries":
            if let id=a["series"] {schedule.cancelSeries(id)}
        case "cancelSchedule":
            if let id=a["plan"] { schedule.cancel(id) }
        case "playRecording","exportRecording","stopRecording","deleteRecording":
            Recordings.shared.handle(op,a["recording"] ?? "",export:beginDownload)
        case "recordings":sendRecordings()
        case "checkUpdates": updater.check(automatic:false)
        case "installUpdate": updater.install()
        case "ready":
            updater.check(automatic:true)
            sendReminders()
            emit("setWindowLayout",["compact":windowGrip?.compact ?? false])
            sendHistory();sendRecordings()
            if started {state();return}
            NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(retryTMDB(_:)),name:NSWorkspace.sessionDidBecomeActiveNotification,object:nil)
            restoreTMDB(launch:true)
            started=true
            try? fm.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            let dec=JSONDecoder(); dec.dateDecodingStrategy = .millisecondsSince1970
            for file in (try? fm.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)) ?? [] where file.pathExtension=="json" {
                do {sources.append(try dec.decode(Source.self,from:Data(contentsOf:file)))} catch {notice("A saved playlist could not be read.")}
            }
            sources.sort{$0.name<$1.name};schedule.activate();state();updateCounts();automatic(true);backup(true)
            Timer.scheduledTimer(withTimeInterval:60,repeats:true){_ in self.automatic(false)}
        case "choose":
            guard src != nil else{return}
            current=key
            if a["kind"] != nil {showing=key;filter=a}
            state()
        case "view": defaults.set(a["value"]=="list" ? "list":"grid",forKey:"guideView");state(false)
        case "upNext":
            showUpNext = a["value"] != "hide"
            state(false)
        case "timeShift":
            if let minutes = Int(a["value"] ?? "") { LiveTimeShift.minutes = minutes }
            state(false)
        case "speed":defaults.set(a["value"]=="fast",forKey:"fastDownloads");state(false)
        case "hours":hours=Int(a["value"] ?? "") ?? 0;state(false);automatic(false)
        case "file":
            let p=NSOpenPanel();p.canChooseDirectories=false
            if p.runModal() == .OK,let url=p.url {emit("picked",["field":a["field"] ?? "url","url":url.absoluteString])}
        case "save":
            var s=Source(name:a["name"] ?? "",url:a["url"] ?? "",epg:a["epg"] ?? "")
            s.direct=a["direct"]=="true"
            if a["direct"]=="xtream" {
                let server=a["server"] ?? "",user=a["username"] ?? ""
                var password=a["password"] ?? ""
                if password.isEmpty,let old=src,old.xtream==true,let saved=Xtream.fields(old.url),
                   saved.server==server,saved.user==user {password=saved.password}
                guard let url=Xtream.playlist(server:server,user:user,password:password) else{
                    emit("importError",["token":a["token"] ?? "","field":password.isEmpty ? "password":"server",
                        "message":password.isEmpty ? "Enter the account password.":"Enter the server address and optional port without a playlist query."])
                    return
                }
                s.xtream=true;s.url=url
            }
            if let old=src {
                s.id=old.id
                if old.url==s.url && old.epg==s.epg {s.guide=old.guide;s.synced=old.synced}
            }
            update(s,true,true,formToken:a["token"] ?? "")
        case "remove":
            if let s=src,!busy.contains(key) {
                do {try fm.removeItem(at:path(key)); removeCatalog(s.catalog);posterCache[s.catalog ?? key]=nil;posterAttempts[s.catalog ?? key]=nil;try? fm.removeItem(at:root.appendingPathComponent(key+".posters")); defaults.removeObject(forKey:"stars."+s.id);defaults.set(branding.choices.filter{!$0.key.hasPrefix(s.id+"|")},forKey:"stationChoices");sources.removeAll{$0.id==s.id};defaults.removeObject(forKey:"hidden."+key);removeReminders(key);WatchHistory.shared.removeSource(key);try? watchlist.replace(watchlist.entries.filter{$0.source != key});schedule.removePlaylist(key);state();emit("saved")} catch {notice(error.localizedDescription)}
            }
        case "sync","reload": if let s=src {update(s,op=="sync")}
        case "favorite":
            guard src != nil,let value=a["value"] else{return}
            var stars=Set(defaults.stringArray(forKey:"stars."+key) ?? [])
            if a["enabled"]=="true"{stars.insert(value)}else{stars.remove(value)}
            defaults.set(Array(stars),forKey:"stars."+key)
        case "channels":
            guard key==current,let source=src,let catalog=source.catalog,
                  let token=a["revision"],token==String(revision),let offset=a["offset"] else{return}
            var params=guideParams
            params["kind"]="live";params["offset"]=offset
            let query=params,prefs=branding
            reads.async {
                do {
                    struct Batch:Encodable {
                        var items:[MediaItem]
                        var schedules=[String:[Programme]]()
                        var logos=[String:String]()
                    }
                    let page=try Catalog(catalog,hidden:source.hidden).page(query)
                    guard String(page.offset)==offset,!page.items.isEmpty else{throw Failure("Channel list changed. Reload the guide.")}
                    var batch=Batch(items:page.items.map{prefs.display($0,key)})
                    for i in page.items {
                        batch.schedules[i.id]=source.guide.schedule(for:i)
                        batch.logos[i.id]=source.guide.logo(for:i)
                    }
                    let json=String(decoding:try encode(batch),as:UTF8.self)
                    DispatchQueue.main.async {
                        if token==String(self.revision){self.emit("channels",["revision":token,"offset":offset,"json":json])}
                    }
                }catch{DispatchQueue.main.async {
                    if token==String(self.revision){self.emit("channels",["revision":token,"offset":offset])}
                }}
            }
        case "page":
            if key==current,src?.catalog != nil {filter=a;state()}
        case "episodes":
            guard let catalog=src?.catalog else{return}
            reads.async {
                do {
                    let entries=try Catalog(catalog,hidden:src?.hidden ?? []).episodes(a["show"] ?? "",a["group"] ?? "")
                    let d=try encode(entries)
                    DispatchQueue.main.async{if self.current==key {self.emit("episodesReady",["json":String(decoding:d,as:UTF8.self),"index":a["index"] ?? "0"])}}
                }catch{DispatchQueue.main.async{self.notice(error.localizedDescription)}}
            }
        case "raw":
            guard let catalog=src?.catalog else{
                if let s=src{
                    let text=s.playlist.sourceText ?? ([s.playlist.header]+s.playlist.items.map{$0.raw}).joined(separator:"\n")
                    emit("rawPage",["text":text,"offset":0,"length":text.utf8.count])
                }
                return
            }
            let offset=max(0,UInt64(a["offset"] ?? "") ?? 0)
            do {
                let h=try FileHandle(forReadingFrom:root.appendingPathComponent(catalog+".source"))
                defer {try? h.close()}
                let length=try h.seekToEnd()
                try h.seek(toOffset:offset)
                let chunk=try h.read(upToCount:131072) ?? Data()
                emit("rawPage",["text":String(data:chunk,encoding:.utf8) ?? String(decoding:chunk,as:UTF8.self),"offset":offset,"length":length])
            }catch{notice(error.localizedDescription)}
        case "downloads":showDownloads();scanOffline()
        case "playOffline","revealOffline":
            guard let id=a["file"],let file=offline.files[id],OfflineLibrary.available(file) else{
                scanOffline();notice("File unavailable. Check Downloads/Relay.");return
            }
            if op=="revealOffline" {NSWorkspace.shared.activateFileViewerSelecting([file]);return}
            let item=MediaItem(title:file.deletingPathExtension().lastPathComponent,url:file.absoluteString,kind:"movie")
            emit("closeBox")
            playMedia(file,title:item.title,metadata:[:],ticket:WatchTicket(WatchHistory.offlineSource,item,restart:a["restart"]=="true"))
        case "folder":
            do {try fm.createDirectory(at:downloadFolder,withIntermediateDirectories:true);NSWorkspace.shared.open(downloadFolder)}
            catch {notice("Cannot open the Downloads folder.")}
        case "reveal":
            if let dest=jobs.first(where:{$0.id==a["job"]})?.finished {
                NSWorkspace.shared.activateFileViewerSelecting([dest])
            }
        case "cancelDownload":jobs.first(where:{$0.id==a["job"]})?.cancel()
        case "multiview":
            guard let s=src, key==current, let payload=a["items"],
                  let ids=try? JSONDecoder().decode([String].self,from:Data(payload.utf8)),
                  (2...4).contains(ids.count),Set(ids).count==ids.count else{return}
            reads.async {
                let db=s.catalog.flatMap{try? Catalog($0)}
                let channels=ids.compactMap { id -> MediaItem? in
                    let item = db == nil ? s.playlist.items.first{$0.id==id} : try? db?.item(id)
                    guard let item,item.kind=="live",let url=URL(string:item.url),
                          streamSchemes.contains(url.scheme?.lowercased() ?? ""),
                          !url.isFileURL || s.url.hasPrefix("file:") else{return nil}
                    return item
                }
                DispatchQueue.main.async {
                    guard self.current==key,self.sources.contains(where:{$0.id==key && $0.catalog==s.catalog}) else{return}
                    guard channels.count==ids.count,Set(channels.map{$0.url}).count==ids.count else {
                        self.notice("Choose different live streams that are still in this playlist.");return
                    }
                    guard startMultiview(channels,source:key) else {
                        self.notice("Stop the current manual recording before starting Multiview.");return
                    }
                    self.emit("multiviewStarted")
                }
            }
        case "play","download","resume":
            stopPreview()
            guard let s=src else{return}
            let itemID=a["item"] ?? ""
            let saved=op=="resume" ? WatchHistory.shared.item(a["history"] ?? "",source:key):nil
            reads.async{
                var playable:MediaItem?
                if let catalog=s.catalog,let db=try? Catalog(catalog) {
                    if let saved{playable=try? db.currentItem(for:saved)}
                    else{playable=try? db.item(itemID)}
                }else if let saved{playable=s.playlist.items.first{$0.watchIdentity==saved.watchIdentity}}
                else{playable=s.playlist.items.first{$0.id==itemID}}
                let match=playable
                let upcoming = op == "download" ? [] : match.map { s.remainingEpisodes(after:$0) } ?? []
                DispatchQueue.main.async{
                    guard self.sources.contains(where:{$0.id==key && $0.catalog==s.catalog}) else{return}
                    guard var i=match,let u=URL(string:i.url),streamSchemes.contains(u.scheme?.lowercased() ?? ""),
                       !u.isFileURL || s.url.hasPrefix("file:") else{
                        self.notice(saved==nil ? "This stream address is unsupported.":"This title is no longer available in the playlist.");return
                    }
                    if i.kind=="series",let poster=self.posterCache[s.catalog ?? key]?.cover(for:i){i.seriesPoster=poster}
                    if i.kind=="live",i.logo.isEmpty{i.logo=s.guide.logo(for:i)}
                    if op=="download"{self.beginDownload(i,u)}
                    else if i.kind=="live" {
                        let scope=self.current==key && self.guideParams["kind"]=="live" ? self.guideParams:[:]
                        self.tune(s,i,scope)
                    }
                    else {
                        playMedia(u,title:i.title,metadata:i.metadata,
                            ticket:WatchTicket(key,i,restart:a["restart"]=="true"),upcoming:upcoming)
                    }
                }
            }
        default:break
        }
    }
}

extension MediaItem {
    var stationKey:String {
        let name=title.trimmingCharacters(in:.whitespacesAndNewlines)
        let folded=name.unicodeScalars.map{(65...90).contains($0.value) ? String($0).lowercased():String($0)}.joined()
        return "L:"+folded+"|"+channelID
    }
}
extension Source {
    var hidden:[String] {UserDefaults.standard.stringArray(forKey:"hidden."+id) ?? []}
    var visibleItems:[MediaItem] {
        let excluded=Set(hidden)
        if excluded.isEmpty{return playlist.items}
        return playlist.items.filter{!excluded.contains($0.kind+":"+$0.group) && ($0.kind != "live" || !excluded.contains($0.stationKey))}
    }
    func eachChannel(_ visit:(MediaItem)throws->Void)throws {
        if let catalog {try Catalog(catalog,hidden:hidden).visitChannels(visit)}
        else {for item in visibleItems where item.kind=="live" {try visit(item)}}
    }
    func stationIDs(_ params:[String:String])throws->[String] {
        let group=params["group"] ?? ""
        if let catalog, !group.hasPrefix("::") {
            return try Catalog(catalog,hidden:hidden).channelIDs(group)
        }
        var ids=[String](),members=[String:String]()
        let favorites=Set(UserDefaults.standard.stringArray(forKey:"stars."+id) ?? [])
        try eachChannel { item in
            if group.hasPrefix("::personal:") {
                if members[item.stationKey]==nil {members[item.stationKey]=item.id}
            }else if group.isEmpty || item.group==group || (group=="::stars" && favorites.contains(item.stationKey)){
                ids.append(item.id)
            }
        }
        if group.hasPrefix("::personal:") {
            let list=ChannelGroup.groups(id,UserDefaults.standard).first{"::personal:"+$0.id==group}
            return list?.channels.compactMap{members[$0.key]} ?? []
        }
        return ids
    }
}

struct GuideMatch:Encodable {
    let source,item,channel,key,title,subtitle:String
    let start,end:Date
}
struct ProgramReminder:Codable {
    let id,source,key,channel,title:String
    let start:Date
    var fire:Date {start.addingTimeInterval(-300)}
}
extension Relay:UNUserNotificationCenterDelegate {
    func searchGuide(_ input:[String:String]) {
        guideSearchTask?.cancel()
        guard let token=input["token"],let query=input["query"],!query.isEmpty else{return}
        let library=sources,prefs=branding,limit=max(60,Int(input["limit"] ?? "") ?? 60)
        guideSearchTask=Task.detached(priority:.userInitiated){ [weak self] in
            var matches=[GuideMatch](),failed=false
            let now=Date()
            for source in library where !source.guide.programmes.isEmpty {
                if Task.isCancelled{return}
                var hits=[String:[Programme]]()
                for (key,programs) in source.guide.programmes {
                    if Task.isCancelled{return}
                    let found=programs.filter { p in
                        p.end>now && (p.title.localizedStandardContains(query) || p.subtitle.localizedStandardContains(query))
                    }
                    if !found.isEmpty {hits[key]=found}
                }
                if hits.isEmpty{continue}
                do {
                    try source.eachChannel { item in
                        try Task.checkCancellation()
                        guard let listings=hits[source.guide.key(item)] else{return}
                        let channel=prefs.display(item,source.id).title
                        for p in listings {
                            matches.append(GuideMatch(source:source.id,item:item.id,channel:channel,key:item.stationKey,
                                title:p.title,subtitle:p.subtitle,start:p.start,end:p.end))
                        }
                    }
                }catch{failed=true}
            }
            if Task.isCancelled{return}
            matches.sort{($0.start,$0.channel,$0.source,$0.item)<($1.start,$1.channel,$1.source,$1.item)}
            let payload=String(decoding:(try? encode(Array(matches.prefix(limit)))) ?? Data(),as:UTF8.self)
            let count=matches.count,partial=failed
            await MainActor.run { [weak self] in
                self?.emit("guideResults",["token":token,"json":payload,"count":count,"partial":partial])
            }
        }
    }

    func userNotificationCenter(_ center:UNUserNotificationCenter,willPresent notification:UNNotification,
        withCompletionHandler completionHandler:@escaping (UNNotificationPresentationOptions)->Void){
        completionHandler([.banner,.sound])
    }
    func restoreReminders(){
        if Bundle.main.bundleIdentifier=="local.relay.iptv" {UNUserNotificationCenter.current().delegate=self}
        if let data=defaults.data(forKey:"programReminders"),
           let saved=try? JSONDecoder().decode([String:ProgramReminder].self,from:data){reminders=saved}
        Timer.scheduledTimer(withTimeInterval:15,repeats:true){ [weak self] _ in
            guard let self else{return}
            let due=self.reminders.values.filter{$0.fire<=Date()}
            if due.isEmpty{return}
            for reminder in due where reminder.start>Date(){
                if self.defaults.bool(forKey:"localReminder."+reminder.id){
                    self.notice(reminder.title+" starts soon on "+reminder.channel)
                }
            }
            self.removeReminderIDs(due.map(\.id),cancel:false)
        }
    }
    func sendReminders(){
        if let payload=try? encode(Array(reminders.values)){
            emit("reminderState",["json":String(decoding:payload,as:UTF8.self)])
        }
    }
    func persistReminders(){
        defaults.set(try? JSONEncoder().encode(reminders),forKey:"programReminders")
        sendReminders()
    }
    func removeReminderIDs(_ ids:[String],cancel:Bool=true){
        if cancel && Bundle.main.bundleIdentifier=="local.relay.iptv" {
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers:ids)
        }
        for id in ids {reminders[id]=nil;defaults.removeObject(forKey:"localReminder."+id)}
        persistReminders()
    }
    func removeReminders(_ source:String){
        removeReminderIDs(reminders.values.filter{$0.source==source}.map(\.id))
    }
    func toggleReminder(_ a:[String:String]){
        if let id=a["cancel"],reminders[id] != nil {removeReminderIDs([id]);return}
        guard let source=a["id"],let key=a["key"],let title=a["title"],let channel=a["channel"],
              let raw=a["start"],let ms=Double(raw),ms.isFinite else{return}
        let start=Date(timeIntervalSince1970:ms/1000)
        let slot=source+"|"+key+"|"+raw
        guard start>Date(),!reminders.values.contains(where:{$0.source==source && $0.key==key && $0.start==start}),
              pendingReminders.insert(slot).inserted else{return}
        let reminder=ProgramReminder(id:UUID().uuidString,source:source,key:key,channel:channel,title:title,start:start)
        Task { @MainActor in
            defer {pendingReminders.remove(slot)}
            var system=false
            if Bundle.main.bundleIdentifier=="local.relay.iptv" {
                let center=UNUserNotificationCenter.current()
                if (try? await center.requestAuthorization(options:[.alert,.sound]))==true {
                    let content=UNMutableNotificationContent()
                    content.title=title
                    content.body=channel+" · Starts "+DateFormatter.localizedString(from:start,dateStyle:.none,timeStyle:.short)
                    content.sound = .default
                    let trigger=UNTimeIntervalNotificationTrigger(timeInterval:max(1,reminder.fire.timeIntervalSinceNow),repeats:false)
                    do {
                        try await center.add(UNNotificationRequest(identifier:reminder.id,content:content,trigger:trigger))
                        system=true
                    }catch{system=false}
                }
            }
            guard sources.contains(where:{$0.id==source}),start>Date() else{
                if system{UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers:[reminder.id])}
                return
            }
            if !system{defaults.set(true,forKey:"localReminder."+reminder.id)}
            reminders[reminder.id]=reminder
            persistReminders()
            notice(system ? "Reminder set for "+channel : "Notifications unavailable. Keep Relay open for an in-app reminder.")
        }
    }

    func tune(_ source:Source,_ item:MediaItem,_ params:[String:String]){
        guard let url=URL(string:item.url),streamSchemes.contains(url.scheme?.lowercased() ?? ""),
              !url.isFileURL || source.url.hasPrefix("file:") else{return}
        let key=source.id
        tuneSerial+=1
        if let tuned=tunedStation,tuned.source != key || tuned.id != item.id {previousStation=tuned}
        tunedStation=StationPosition(source:key,id:item.id,group:params["group"] ?? "")
        playMedia(url,title:branding.display(item,key).title,metadata:item.metadata,live:true,ticket:WatchTicket(key,item),
            programAt:{ [weak self] date in
                self?.sources.first{$0.id==key}?.guide.schedule(for:item).first{$0.start<=date && date<$0.end}
            },surf:{ [weak self] action in
                self?.surf(action,source:key,channel:item.id,params:params)
            })
    }
    func surf(_ action:String,source:String,channel:String,params:[String:String]){
        let last=action=="channelLast"
        let current=StationPosition(source:source,id:channel,group:params["group"] ?? "")
        guard let position=last ? previousStation:current else{NSSound.beep();return}
        let target=position.source,id=position.id
        let targetGroup=position.group
        guard let s=sources.first(where:{$0.id==target}) else{return}
        tuneSerial+=1
        let serial=tuneSerial
        reads.async {
            do {
                var scope=["group":targetGroup]
                var ids=try s.stationIDs(scope)
                if !targetGroup.isEmpty && !ids.contains(id) {
                    scope=[:]
                    ids=try s.stationIDs(scope)
                }
                guard !ids.isEmpty,let position=ids.firstIndex(of:id) else{throw Failure("Channel unavailable")}
                let step=last ? 0 : action=="channelNext" ? 1 : -1
                let next=ids[(position+step+ids.count)%ids.count]
                guard target != source || next != channel else{return}
                let item:MediaItem?
                if let file=s.catalog {item=try Catalog(file).item(next)}
                else {item=s.playlist.items.first{$0.id==next}}
                guard let item,item.kind=="live" else{throw Failure("Channel unavailable")}
                let chosen=scope
                DispatchQueue.main.async {
                    guard self.tuneSerial==serial,canSurf(source,channel),
                          self.sources.contains(where:{$0.id==target && $0.catalog==s.catalog}) else{return}
                    self.tune(s,item,chosen)
                }
            }catch{DispatchQueue.main.async{NSSound.beep()}}
        }
    }
}

let app=NSApplication.shared
let relay=Relay()
app.setActivationPolicy(.regular)
app.delegate=relay
app.run()
