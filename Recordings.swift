import AppKit
import AVFoundation

// Each recording has a private, stable ID. Only metadata and local media go on disk.
final class Recordings {
    static let shared=Recordings()
    struct Entry:Codable {
        var id=UUID().uuidString
        let title:String
        var date=Date()
        var duration=0.0
    }
    private let folder=root.appendingPathComponent("Recordings",isDirectory:true)
    private var index=[Entry]()
    private final class Session {
        let task=Process(),input=Pipe(),entry:Entry
        var stopping=false
        var onStop: (() -> Void)?
        var clip: BufferClip?
        var collectTimer: Timer?
        let progress = Pipe()
        var mediaSeconds = 0.0
        private var partialLine = ""

        // Live providers can send an initial burst of buffered video.
        // Measure encoded media time, including stalls, instead of wall time.
        func receive(_ bytes: Data) {
            let lines = (partialLine + String(decoding: bytes, as: UTF8.self)).components(separatedBy: "\n")
            partialLine = lines.last ?? ""
            for line in lines.dropLast() where line.hasPrefix("out_time_us=") {
                if let micros = Int64(line.dropFirst("out_time_us=".count)) {
                    mediaSeconds = max(mediaSeconds, Double(micros) / 1_000_000)
                }
            }
        }
        let done:()->Void
        init(_ e:Entry,_ callback:@escaping()->Void){entry=e;done=callback}
    }
    private var sessions=[String:Session]()
    private var viewers=[String:LiveTimeShift]()
    var changed:(()->Void)?
    var notice:((String)->Void)?
    private func url(_ id:String,_ ext:String="mp4")->URL {folder.appendingPathComponent(id+"."+ext)}
    var onSaved: ((String,URL,URL)->Void)?
    var completedFiles: [(title:String,video:URL,metadata:URL)] {
        index.compactMap { e in
            guard sessions[e.id] == nil, bytes(e.id)>0 else{return nil}
            return (e.title,url(e.id),url(e.id,"json"))
        }
    }
    private func bytes(_ id:String)->Int { (try? url(id).resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0 }
    private func save(_ entry:Entry)throws {
        try JSONEncoder().encode(entry).write(to:url(entry.id,"json"),options:.atomic)
    }
    init(){
        let files=(try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)) ?? []
        for file in files where file.pathExtension=="json"{
            guard let data=try? Data(contentsOf:file),let e=try? JSONDecoder().decode(Entry.self,from:data),
                  UUID(uuidString:e.id) != nil,e.id==file.deletingPathExtension().lastPathComponent,bytes(e.id)>0 else{continue}
            index.append(e)
            if e.duration==0{measure(e.id)}
        }
        index.sort{$0.date>$1.date}
    }
    var items:[[String:Any]]{
        index.map{e in
            let session = sessions[e.id]
            return ["id":e.id, "title":e.title, "date":e.date.timeIntervalSince1970*1000,
                    "duration":session?.clip?.elapsed ?? session?.mediaSeconds ?? e.duration,
                    "bytes":session?.clip?.bytes ?? bytes(e.id), "active":session != nil,
                    "finishing":session?.stopping ?? false]
        }
    }
    private func measure(_ id:String){
        let asset=AVURLAsset(url:url(id))
        Task { @MainActor [weak self] in
            guard let duration=try? await asset.load(.duration).seconds,duration.isFinite,duration>0,
                  let self,let n=index.firstIndex(where:{$0.id==id}) else{return}
            index[n].duration=duration
            try? save(index[n]);changed?()
        }
    }
    func handle(_ op:String,_ id:String,export:(MediaItem,URL)->Void){
        guard let e=index.first(where:{$0.id==id}) else{return}
        if op=="stopRecording"{stop(id);return}
        if op=="playRecording",let session=sessions[id] {watch(session);return}
        if op=="deleteRecording",viewers[id] != nil {notice?("Close the recording player first.");return}
        guard sessions[id]==nil else{notice?("Stop the recording first.");return}
        switch op{
        case "playRecording": playMedia(url(id),title:e.title,metadata:[:])
        case "exportRecording":
            let stamp=DateFormatter()
            stamp.dateFormat="yyyy-MM-dd HH.mm.ss"
            export(MediaItem(title:e.title+" "+stamp.string(from:e.date),kind:"movie"),url(id))
        case "deleteRecording":
            do {
                if FileManager.default.fileExists(atPath:url(id).path){try FileManager.default.removeItem(at:url(id))}
                try? FileManager.default.removeItem(at:url(id,"json"))
                index.removeAll{$0.id==id};changed?()
            }catch{notice?("Could not delete the recording.")}
        default:break
        }
    }
    private func watch(_ session:Session) {
        let id=session.entry.id, clip=session.clip
        guard viewers[id]==nil else {focusGrowingRecording();return}
        let video=url(id)
        let manifest=clip?.directory.appendingPathComponent("event.m3u8") ?? url(id,"m3u8")
        if let clip {try? clip.startViewing()}
        guard let text=try? String(contentsOf:manifest,encoding:.utf8),
              text.components(separatedBy:"#EXTINF:").count>=4 else {
            clip?.stopViewing()
            notice?("The recording is starting. Try Play again in a few seconds.")
            return
        }
        let server=LiveTimeShift()
        viewers[id]=server
        let buffered=clip?.directory
        let finish:()->Void={ [weak self] in
            guard let self else{return}
            self.viewers.removeValue(forKey:id)?.stop()
            clip?.stopViewing()
            if self.sessions[id]==nil && clip==nil {try? FileManager.default.removeItem(at:manifest)}
        }
        server.serveRecording(resource:{ name in
            if let buffered {
                if name=="live.m3u8" {return try? Data(contentsOf:manifest)}
                guard name.range(of:"^segment-[0-9]{9}\\.ts$",options:.regularExpression) != nil else{return nil}
                return try? Data(contentsOf:buffered.appendingPathComponent(name))
            }
            return Self.fragment(name,manifest:manifest,video:video)
        },ready:{ [weak self,weak server] local in
            guard let self,let server,self.viewers[id]===server else{return}
            guard let local else{finish();self.notice?("Recording playback failed.");return}
            watchActiveRecording(local,title:session.entry.title,done:finish)
        })
    }

    // Virtual segment names prevent a player from caching the changing
    // Content-Length of an MP4 that is still being written.
    private static func fragment(_ name:String,manifest:URL,video:URL)->Data? {
        if name=="live.m3u8" {
            guard let text=try? String(contentsOf:manifest,encoding:.utf8) else{return nil}
            var lines=[String]()
            for line in text.components(separatedBy:"\n") {
                if line.hasPrefix("#EXT-X-MAP:") {
                    guard let range=line.components(separatedBy:"BYTERANGE=\"").last?.split(separator:"\"").first else{return nil}
                    lines.append("#EXT-X-MAP:URI=\"\(range).mp4\"")
                } else if line.hasPrefix("#EXT-X-BYTERANGE:") {
                    lines.append(String(line.dropFirst("#EXT-X-BYTERANGE:".count))+".m4s")
                } else if line.hasPrefix("#") {
                    lines.append(line)
                    if line.hasPrefix("#EXT-X-PLAYLIST-TYPE:"){lines.append("#EXT-X-START:TIME-OFFSET=0,PRECISE=YES")}
                }
            }
            return Data((lines.joined(separator:"\n")+"\n").utf8)
        }
        guard name.hasSuffix(".mp4") || name.hasSuffix(".m4s") else{return nil}
        let parts=name.dropLast(4).split(separator:"@")
        guard parts.count==2,let size=Int(parts[0]),(1...64_000_000).contains(size),
              let offset=UInt64(parts[1]),let file=try? FileHandle(forReadingFrom:video) else{return nil}
        defer {try? file.close()}
        do {try file.seek(toOffset:offset);return try file.read(upToCount:size)} catch{return nil}
    }

    func start(_ source:URL,title:String,metadata:[String:String],capture:(() throws -> BufferClip)? = nil,onStop:(() -> Void)? = nil,done:@escaping()->Void)->String?{
        let tool=MovieDownload(MediaItem(title:title,metadata:metadata),source,folder)
        guard let ffmpeg=tool.ffmpeg else{notice?("Install FFmpeg to record live TV.");return nil}
        let entry=Entry(title:title),session=Session(entry,done)
        session.onStop = onStop
        let process=session.task
        process.executableURL=ffmpeg
        var args=["-hide_banner","-loglevel","error","-n","-fflags","+genpts+discardcorrupt","-analyzeduration","2000000","-probesize","3000000"]
        if capture != nil {
            args += ["-protocol_whitelist","file","-f","hls"]
        } else if source.isFileURL{
            args+=["-protocol_whitelist","file,crypto","-re"]
        }else{
            args+=["-protocol_whitelist","http,https,tcp,tls,crypto,httpproxy,udp,rtp,rtmp,rtmps,srt","-rw_timeout","12000000"]
            if ["http","https"].contains(source.scheme?.lowercased() ?? ""){
                args+=["-user_agent",tool.agent]
                if let ref=tool.referrer{args+=["-referer",ref]}
            }
        }
        // Independent MP4 fragments keep completed portions readable after interruption.
        if capture == nil {
            if !source.isFileURL && onStop != nil { args.append("-re") }
            args += ["-i",source.isFileURL ? source.path:source.absoluteString]
        }
        args += ["-map","0:V:0","-map","0:a:0?","-sn","-dn","-map_metadata","-1",
               "-vf","scale=trunc(iw/2)*2:trunc(ih/2)*2","-pix_fmt","yuv420p","-c:v","libx264",
               "-preset","veryfast","-crf","19","-force_key_frames","expr:gte(t,n_forced*2)",
               "-c:a","aac","-ar","48000","-b:a","384k"]
        if capture == nil {
            // One fragmented MP4 remains the finished file. The small EVENT
            // index exposes committed fragments as the encoder writes them.
            args += ["-f","hls","-hls_time","2","-hls_playlist_type","event",
                     "-hls_flags","single_file+independent_segments","-hls_segment_type","fmp4",
                     "-hls_segment_filename",url(entry.id).path,url(entry.id,"m3u8").path]
        } else {
            args += ["-movflags","+frag_keyframe+empty_moov+default_base_moof","-flush_packets","1",url(entry.id).path]
        }
        process.arguments=["-progress","pipe:1","-nostats"] + args
        process.standardInput=session.input
        process.standardOutput = session.progress
        process.standardError = FileHandle.nullDevice
        session.progress.fileHandleForReading.readabilityHandler = { [weak session] handle in
            let bytes = handle.availableData
            guard !bytes.isEmpty else { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { [weak session] in session?.receive(bytes) }
        }
        process.terminationHandler={ [weak self] _ in
            DispatchQueue.main.async{self?.complete(entry.id)}
        }
        do{
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            if let capture {
                let clip = try capture()
                session.clip = clip
                let timer = Timer(timeInterval:0.5,repeats:true) { [weak self, weak session] _ in
                    guard let session, !session.stopping else { return }
                    do { try session.clip?.collect() }
                    catch { self?.stop(session.entry.id) }
                }
                session.collectTimer = timer
                RunLoop.main.add(timer,forMode:.common)
            }
            try save(entry)
            if session.clip == nil { try process.run() }
        }catch{
            session.collectTimer?.invalidate()
            session.clip?.cleanup()
            session.progress.fileHandleForReading.readabilityHandler = nil
            try? FileManager.default.removeItem(at:url(entry.id,"json"))
            notice?("Could not start recording. Check FFmpeg and available disk space.")
            return nil
        }
        sessions[entry.id]=session
        index.insert(entry,at:0)
        changed?()
        return entry.id
    }
    private func complete(_ id:String){
        guard let session=sessions.removeValue(forKey:id) else{return}
        session.collectTimer?.invalidate()
        session.clip?.cleanup()
        if viewers[id]==nil {try? FileManager.default.removeItem(at:url(id,"m3u8"))}
        session.progress.fileHandleForReading.readabilityHandler = nil
        if let n = index.firstIndex(where: { $0.id == id }) {
            index[n].duration = session.mediaSeconds
        }
        if !session.stopping {session.onStop?()}
        session.done()
        if bytes(id)<2048{
            try? FileManager.default.removeItem(at:url(id));try? FileManager.default.removeItem(at:url(id,"json"))
            index.removeAll{$0.id==id}
            notice?("No video recorded. The stream may have been too short or blocked a second connection.")
        }else{
            if let entry=index.first(where:{$0.id == id}) {try? save(entry)}
            onSaved?(session.entry.title,url(id),url(id,"json"))
            measure(id)
            if (!session.stopping || session.clip != nil) && session.task.terminationStatus != 0 {notice?("Recording interrupted. Check the saved portion in Home.")}
            else{notice?("Saved to Home › Recordings")}
        }
        changed?()
        if sessions.isEmpty, let completion = onFinalSave {
            onFinalSave = nil
            completion()
        }
    }
    func stop(_ id:String){
        guard let s=sessions[id],!s.stopping else{return}
        s.stopping=true
        s.onStop?()
        if let clip = s.clip {
            s.collectTimer?.invalidate()
            do {
                let manifest = try clip.finish()
                var args = s.task.arguments ?? []
                guard let index = args.firstIndex(of:"-map") else { throw Failure("Missing output mapping.") }
                args.insert(contentsOf:["-i",manifest.path,"-ss",String(clip.offset),"-t",String(clip.elapsed)],at:index)
                s.task.arguments = args
                try s.task.run()
                changed?()
            } catch {
                complete(id)
            }
            return
        }
        guard s.task.isRunning else{return}
        s.task.interrupt()
        DispatchQueue.global().asyncAfter(deadline:.now()+4){
            if s.task.isRunning{s.task.terminate()}
        }
    }
    private var onFinalSave: (() -> Void)?
    func finishForQuit() -> NSApplication.TerminateReply {
        for id in Array(sessions.keys) { stop(id) }
        if sessions.isEmpty { return .terminateNow }
        onFinalSave = { NSApp.reply(toApplicationShouldTerminate:true) }
        return .terminateLater
    }
}

final class LiveRecordButton:NSButton{
    var capture: (() throws -> BufferClip)?
    var recording:String?
    var source:URL?
    var channel=""
    var metadata=[String:String]()
    func configure(_ url:URL,_ name:String,_ fields:[String:String]){
        source=url;channel=name;metadata=fields
        target=self;action = #selector(toggleRecording);isBordered=false
        imagePosition = .imageOnly; heightAnchor.constraint(equalToConstant:28).isActive=true
        redraw()
    }
    private func redraw(){
        let name=recording==nil ? "Record live TV":"Stop recording"
        toolTip=name;setAccessibilityLabel(name)
        image=NSImage(systemSymbolName:recording==nil ? "record.circle":"stop.circle.fill",accessibilityDescription:name)
        contentTintColor = .systemRed
    }
    @objc func toggleRecording(){
        if recording != nil{finish();return}
        guard let source else{return}
        recording=Recordings.shared.start(source,title:channel,metadata:metadata,capture:capture,onStop:{ [weak self] in
            self?.recording = nil
            self?.redraw()
        }){[weak self] in
            self?.isEnabled=true;self?.redraw()
        }
        redraw()
    }
    func finish(){
        if let recording { Recordings.shared.stop(recording) }
    }
}

// Persist channel identity and airtime only. Resolve the current stream from
// the playlist at recording time so refreshed links and headers are used.
final class RecordingSchedule {
    struct Plan: Codable {
        let id: String
        let source: String
        let channel: MediaItem
        let title: String
        let start: Date
        let end: Date
        var seriesID:String?
    }
    private struct Series:Codable {
        let id:String
        let source:String
        let channel:MediaItem
        let title:String
        var skipped=[Date]()
    }
    private var rules:[Series]
    private let rulesKey="recordingSeries"
    private let defaults: UserDefaults
    private let key = "recordingSchedule"
    private var plans: [Plan]
    private var running = [String:String]()
    private var timer: Timer?
    private var activity: NSObjectProtocol?
    private var waitingActivity: NSObjectProtocol?
    private var quitting = false
    var source: ((String) -> Source?)?
    var changed: (() -> Void)?
    var notice: ((String) -> Void)?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        rules = defaults.data(forKey:rulesKey).flatMap { try? JSONDecoder().decode([Series].self,from:$0) } ?? []
        plans = defaults.data(forKey:key).flatMap { try? JSONDecoder().decode([Plan].self, from:$0) } ?? []
    }

    var rows: [[String:Any]] {
        plans.map { plan in
            ["id":plan.id, "source":plan.source, "channel":plan.channel.title,
             "channelID":plan.channel.channelID, "group":plan.channel.group,
             "title":plan.title, "start":plan.start.timeIntervalSince1970 * 1000,
             "end":plan.end.timeIntervalSince1970 * 1000, "recording":running[plan.id] ?? "", "seriesID":plan.seriesID ?? ""]
        }
    }

    var seriesRows:[[String:Any]] {
        rules.map { rule in
            ["id":rule.id,"source":rule.source,"title":rule.title,"channel":rule.channel.title,
             "channelID":rule.channel.channelID,"group":rule.channel.group]
        }
    }
    func activate() {
        for id in Set(rules.map(\.source)) { refreshSeries(id) }
        NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.didWakeNotification,object:nil,queue:.main) { [weak self] _ in self?.tick() }
        NotificationCenter.default.addObserver(forName:.NSSystemClockDidChange,object:nil,queue:.main) { [weak self] _ in self?.tick() }
        tick()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(rules) {defaults.set(data,forKey:rulesKey)}
        if let data = try? JSONEncoder().encode(plans) { defaults.set(data,forKey:key) }
        changed?()
    }

    func add(_ playlist: Source, item: String, milliseconds: Double, series:Bool = false) {
        let channel: MediaItem?
        if let catalog = playlist.catalog {
            channel = try? Catalog(catalog).item(item)
        } else {
            channel = playlist.playlist.items.first { $0.id == item }
        }
        guard let channel, channel.kind == "live",
              let program = playlist.guide.schedule(for:channel).first(where: {
                  abs($0.start.timeIntervalSince1970 * 1000 - milliseconds) < 1
              }), program.end > Date(), program.end > program.start else {
            notice?("This listing has changed or ended. Check the guide.")
            return
        }
        let identity = MediaItem(id:channel.id,title:channel.title,group:channel.group,channelID:channel.channelID)
        let title = Self.showTitle(program.title)
        if series {
            guard !title.isEmpty,title.lowercased() != "untitled" else{notice?("This listing has no show title.");return}
            guard !rules.contains(where: {
                $0.source==playlist.id && $0.channel.watchIdentity==identity.watchIdentity &&
                $0.channel.group==identity.group && $0.title.caseInsensitiveCompare(title) == .orderedSame
            }) else {notice?("Already recording this series");return}
            rules.append(Series(id:UUID().uuidString,source:playlist.id,channel:identity,title:title))
            notice?("Recording every airing of " + title + " on " + channel.title)
            refreshSeries(playlist.id)
            return
        }
        guard !plans.contains(where: {
            $0.source == playlist.id && $0.channel.watchIdentity == channel.watchIdentity &&
            $0.channel.group == channel.group && $0.start == program.start
        }) else { notice?("Already scheduled"); return }
        for i in rules.indices where rules[i].source == playlist.id && rules[i].channel.watchIdentity == identity.watchIdentity &&
            rules[i].channel.group == identity.group && rules[i].title.caseInsensitiveCompare(title) == .orderedSame {
            rules[i].skipped.removeAll{$0==program.start}
        }
        let plan = Plan(id:UUID().uuidString, source:playlist.id, channel:identity,
                        title:program.title, start:program.start, end:program.end)
        plans.append(plan)
        plans.sort { $0.start < $1.start }
        save()
        if plan.start > Date() { notice?("Scheduled · " + plan.title) }
        tick()
    }

    static func showTitle(_ name:String)->String {
        name.replacingOccurrences(of:#"(?i)\s+(?:[-–—:|]\s*)?(?:S\d{1,3}\s*E\d{1,4}|season\s+\d{1,3}\s*[,·:-]?\s*episode\s+\d{1,4})\b.*$"#,with:"",options:.regularExpression)
            .split(whereSeparator:{$0.isWhitespace}).joined(separator:" ")
    }

    // Reconcile future airings whenever the provider sends a new guide.
    // Preserve timers already running, and remember individual skipped slots.
    func refreshSeries(_ id:String) {
        guard rules.contains(where:{$0.source == id}),let playlist=source?(id) else{return}
        let now=Date()
        for i in rules.indices where rules[i].source==id {
            rules[i].skipped.removeAll{$0 < now.addingTimeInterval(-86400)}
            let rule=rules[i]
            guard let channel=lookup(playlist,rule.channel) else{continue}
            let guide=playlist.guide.schedule(for:channel)
            guard !guide.isEmpty else{continue}
            let skipped=Set(rule.skipped)
            let matches=guide.filter{$0.end>now && $0.start<$0.end && !skipped.contains($0.start) &&
                Self.showTitle($0.title).caseInsensitiveCompare(rule.title) == .orderedSame}
            let times=Set(matches.map(\.start))
            plans.removeAll{ $0.seriesID==rule.id && running[$0.id]==nil && !times.contains($0.start) }
            for listing in matches {
                let existing=plans.firstIndex{
                    $0.source == id && $0.channel.watchIdentity==rule.channel.watchIdentity &&
                    $0.channel.group==rule.channel.group && $0.start==listing.start
                }
                let old=existing.map{plans[$0]}
                let plan=Plan(id:old?.id ?? UUID().uuidString,source:id,channel:rule.channel,
                              title:listing.title,start:listing.start,end:listing.end,seriesID:rule.id)
                if let existing {plans[existing]=plan} else {plans.append(plan)}
            }
        }
        plans.sort{$0.start<$1.start}
        save()
        tick()
    }

    func cancelSeries(_ id:String) {
        rules.removeAll{$0.id==id}
        plans.removeAll{$0.seriesID==id && running[$0.id]==nil}
        for i in plans.indices where plans[i].seriesID==id {plans[i].seriesID=nil}
        save()
        arm()
    }

    func cancel(_ id: String) {
        guard let index = plans.firstIndex(where: { $0.id == id }) else { return }
        let plan=plans.remove(at:index)
        if plan.end>Date(), let i=rules.firstIndex(where:{$0.id==plan.seriesID}) {
            rules[i].skipped.append(plan.start)
        }
        if let recording = running.removeValue(forKey:id) { Recordings.shared.stop(recording) }
        save()
        arm()
    }

    func removePlaylist(_ id: String) {
        for rule in rules where rule.source==id {cancelSeries(rule.id)}
        for plan in plans where plan.source == id && running[plan.id] == nil { cancel(plan.id) }
    }

    private func lookup(_ playlist:Source,_ saved:MediaItem)->MediaItem? {
        if let catalog=playlist.catalog {return try? Catalog(catalog).currentItem(for:saved)}
        let matches=playlist.playlist.items.filter{$0.watchIdentity==saved.watchIdentity}
        return matches.first{$0.id==saved.id} ?? matches.first{$0.group==saved.group} ?? matches.first
    }

    private func channelFor(_ plan: Plan) -> MediaItem? {
        guard let playlist = source?(plan.source) else { return nil }
        let channel=lookup(playlist,plan.channel)
        guard let channel, channel.kind == "live", let url = URL(string:channel.url),
              streamSchemes.contains(url.scheme?.lowercased() ?? ""),
              !url.isFileURL || playlist.url.hasPrefix("file:") else { return nil }
        return channel
    }

    private func tick() {
        guard !quitting else { return }
        for plan in plans {
            if plan.end <= Date() {
                if running[plan.id] == nil { notice?("Missed recording · " + plan.title) }
                cancel(plan.id)
                continue
            }
            guard plan.start <= Date(), running[plan.id] == nil else { continue }
            guard let channel = channelFor(plan), let url = URL(string:channel.url) else {
                notice?("Channel unavailable · " + plan.title)
                cancel(plan.id)
                continue
            }
            let result = Recordings.shared.start(url,title:plan.title + " · " + channel.title,metadata:channel.metadata) { [weak self] in
                guard let self, !self.quitting else { return }
                self.cancel(plan.id)
            }
            if let recording = result {
                running[plan.id] = recording
                changed?()
                notice?("Recording · " + plan.title)
            } else { cancel(plan.id) }
        }
        arm()
    }

    private func arm() {
        timer?.invalidate()
        // Avoid App Nap delaying the start timer after the last window closes.
        // Allow normal system sleep while waiting for the next program.
        if !plans.isEmpty && running.isEmpty {
            if waitingActivity == nil {
                waitingActivity = ProcessInfo.processInfo.beginActivity(
                    options: .userInitiatedAllowingIdleSystemSleep, reason: "Waiting for scheduled live TV")
            }
        } else if let waitingActivity {
            ProcessInfo.processInfo.endActivity(waitingActivity)
            self.waitingActivity = nil
        }
        if !running.isEmpty && activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options:.userInitiated,reason:"Recording live TV")
        } else if running.isEmpty, let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
        guard !quitting, let next = plans.map({ running[$0.id] == nil ? $0.start : $0.end }).min() else { return }
        let scheduled = Timer(fire:next,interval:0,repeats:false) { [weak self] _ in self?.tick() }
        timer = scheduled
        RunLoop.main.add(scheduled,forMode:.common)
    }

    func prepareToQuit() {
        quitting = true
        timer?.invalidate()
    }
}
