import Foundation
import Network

// Each channel gets a rolling HLS playlist served only on this Mac.
// FFmpeg reads the provider once while AVPlayer reads the local buffer.
final class LiveTimeShift {
    static let durations = [0, 5, 15, 30, 60, 90, 120]
    static var minutes: Int {
        get {
            guard let value = UserDefaults.standard.object(forKey: "timeShiftMinutes") as? Int,
                  durations.contains(value) else { return 120 }
            return value
        }
        set {
            guard durations.contains(newValue) else { return }
            UserDefaults.standard.set(newValue, forKey: "timeShiftMinutes")
        }
    }

    static let segmentSeconds = 3

    func clip(at position: Double) throws -> BufferClip {
        guard !stopped, position.isFinite, position >= 0 else { throw Failure("Live TV is still loading.") }
        return try BufferClip(source:directory, position:position)
    }

    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Relay-TimeShift-"+UUID().uuidString, isDirectory:true)
    private let process = Process()
    private let queue = DispatchQueue(label:"Relay.TimeShift")
    private var listener:NWListener?
    private var poll:Timer?
    private var stopped=false
    private var port:NWEndpoint.Port?
    private var started=Date()
    private var connections=Set<Connection>()
    private final class Connection:Hashable {
        let socket:NWConnection
        init(_ socket:NWConnection){self.socket=socket}
        static func ==(lhs:Connection,rhs:Connection)->Bool{lhs===rhs}
        func hash(into hasher:inout Hasher){hasher.combine(ObjectIdentifier(self))}
    }

    // In-progress recordings reuse the local HLS responder, without
    // opening a second provider stream or starting another transcoder.
    private let access=UUID().uuidString
    private var recordingResource: ((String)->Data?)?
    func serveRecording(resource:@escaping(String)->Data?, ready:@escaping(URL?)->Void) {
        recordingResource=resource
        do {try listen(ready)} catch {ready(nil)}
    }

    private func listen(_ ready:((URL?)->Void)?=nil) throws {
        let parameters=NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:.any)
        let server=try NWListener(using:parameters)
        listener=server
        server.stateUpdateHandler={ [weak self] state in
            DispatchQueue.main.async {
                guard let self,!self.stopped else{return}
                switch state {
                case .ready:
                    self.port=self.listener?.port
                    if let port=self.port {ready?(URL(string:"http://127.0.0.1:\(port.rawValue)/\(self.access)/live.m3u8"))}
                case .failed:ready?(nil)
                default:break
                }

            }
        }
        server.newConnectionHandler={ [weak self] socket in
            guard let self else{socket.cancel();return}
            let connection=Connection(socket)
            self.connections.insert(connection)
            socket.start(queue:self.queue)
            self.read(connection,Data())
        }
        server.start(queue:queue)
    }

    func start(_ source:URL, metadata:[String:String], minutes:Int, completion:@escaping(URL?)->Void) -> Bool {
        guard minutes > 0, Self.durations.contains(minutes) else { return false }
        // A zero-length HLS list would retain every segment indefinitely.
        let segmentSeconds = Self.segmentSeconds
        let segmentCount = minutes * 60 / segmentSeconds
        let tool=MovieDownload(MediaItem(title:"Live TV",metadata:metadata),source,directory)
        guard let ffmpeg=tool.ffmpeg else{return false}
        do {
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            try listen()
            process.executableURL=ffmpeg
            var arguments=["-hide_banner","-nostdin","-loglevel","error","-fflags","+genpts+discardcorrupt"]
            if source.isFileURL {arguments += ["-re"]}
            else {
                arguments += ["-rw_timeout","15000000"]
                if ["http","https"].contains(source.scheme?.lowercased() ?? "") {
                    arguments += ["-user_agent",tool.agent]
                    if let referrer=tool.referrer{arguments += ["-referer",referrer]}
                }
            }
            arguments += ["-i",source.isFileURL ? source.path:source.absoluteString,
                "-map","0:V:0","-map","0:a:0?","-sn","-dn",
                "-vf","scale=trunc(iw/2)*2:trunc(ih/2)*2","-pix_fmt","yuv420p",
                "-c:v","libx264","-a53cc","1","-preset","ultrafast","-crf","22","-force_key_frames","expr:gte(t,n_forced*\(segmentSeconds))",
                "-c:a","aac","-b:a","384k","-ar","48000",
                "-f","hls","-hls_time",String(segmentSeconds),"-hls_list_size",String(segmentCount),"-hls_delete_threshold","3",
                "-hls_flags","delete_segments+independent_segments+temp_file+omit_endlist+program_date_time",
                "-hls_segment_filename",directory.appendingPathComponent("segment-%09d.ts").path,
                directory.appendingPathComponent("live.m3u8").path]
            process.arguments=arguments
            process.standardOutput=FileHandle.nullDevice
            process.standardError=FileHandle.nullDevice
            let folder=directory
            process.terminationHandler={ [weak self] _ in
                DispatchQueue.main.async {
                    if self?.stopped != false{try? FileManager.default.removeItem(at:folder)}
                }
            }
            try process.run()
        } catch {
            stop()
            return false
        }
        started=Date()
        poll=Timer.scheduledTimer(withTimeInterval:0.25,repeats:true){[weak self] timer in
            guard let self else{timer.invalidate();return}
            if self.stopped || !self.process.isRunning || Date().timeIntervalSince(self.started)>35 {
                timer.invalidate()
                self.stop()
                completion(nil)
                return
            }
            if let port=self.port,
               let playlist=try? String(contentsOf:self.directory.appendingPathComponent("live.m3u8"),encoding:.utf8),
               playlist.components(separatedBy:"#EXTINF:").count>=4 {
                timer.invalidate()
                let entry=self.prepareCaptionPlaylist(playlist) ? "master.m3u8" : "live.m3u8"
                completion(URL(string:"http://127.0.0.1:\(port.rawValue)/"+entry))
            }
        }
        return true
    }

    // AVFoundation discovers in-band CEA-608 via the HLS multivariant
    // playlist. Advertise it only when a buffered segment has valid 608 data.
    private func prepareCaptionPlaylist(_ playlist:String) -> Bool {
        let names=playlist.split(whereSeparator:\.isNewline).filter {
            $0.range(of:"^segment-[0-9]{9}\\.ts$",options:.regularExpression) != nil
        }
        let marker=Data([0xb5,0x00,0x31,0x47,0x41,0x39,0x34,0x03])
        for name in names.suffix(3) {
            let file=directory.appendingPathComponent(String(name))
            guard let handle=try? FileHandle(forReadingFrom:file) else{continue}
            defer {try? handle.close()}
            guard let bytes=try? handle.read(upToCount:2*1024*1024) else{continue}
            var offset=bytes.startIndex
            while let region=bytes.range(of:marker,in:offset..<bytes.endIndex) {
                let header=region.upperBound
                offset=header
                guard header+2<bytes.endIndex else{break}
                let flags=bytes[header], packetCount=Int(flags & 0x1f)
                guard flags & 0x40 != 0,packetCount>0 else{continue}
                let first=header+2
                for index in 0..<packetCount {
                    let packet=first+index*3
                    guard packet+2<bytes.endIndex else{break}
                    let kind=bytes[packet]
                    if kind==0xfc || kind==0xfd {
                        return writeCaptionPlaylist()
                    }
                }
            }
        }
        return false
    }

    private func writeCaptionPlaylist() -> Bool {
        var lines=["#EXTM3U","#EXT-X-VERSION:6"]
        lines.append(#"#EXT-X-MEDIA:TYPE=CLOSED-CAPTIONS,GROUP-ID="cc",NAME="CC1",DEFAULT=NO,AUTOSELECT=NO,INSTREAM-ID="CC1""#)
        lines += ["#EXT-X-STREAM-INF:BANDWIDTH=32000000,CLOSED-CAPTIONS=\"cc\"","live.m3u8",""]
        do {
            try lines.joined(separator:"\n").write(to:directory.appendingPathComponent("master.m3u8"),atomically:true,encoding:.utf8)
            return true
        } catch {return false}
    }

    var isRunning:Bool{process.isRunning}
    func stop(){
        guard !stopped else{return}
        stopped=true
        poll?.invalidate();poll=nil
        listener?.cancel();listener=nil
        queue.async{[self] in
            for connection in connections{connection.socket.cancel()}
            connections.removeAll()
        }
        if process.isRunning{process.terminate()}
        try? FileManager.default.removeItem(at:directory)
    }

    private func finish(_ connection:Connection){
        connection.socket.cancel()
        connections.remove(connection)
    }

    private func read(_ connection:Connection,_ received:Data){
        connection.socket.receive(minimumIncompleteLength:1,maximumLength:8192){[weak self] bytes,_,complete,error in
            guard let self else{connection.socket.cancel();return}
            var request=received
            if let bytes{request.append(bytes)}
            if request.count>16384 || error != nil{self.finish(connection);return}
            if request.range(of:Data("\r\n\r\n".utf8)) != nil {
                self.respond(connection,String(decoding:request,as:UTF8.self))
            } else if complete{self.finish(connection)}
            else{self.read(connection,request)}
        }
    }

    private func respond(_ connection:Connection,_ request:String){
        let lines=request.components(separatedBy:"\r\n")
        let words=lines.first?.split(separator:" ") ?? []
        guard words.count>=2,words[0]=="GET" || words[0]=="HEAD" else{send(connection,"405 Method Not Allowed",Data());return}
        let path=String(words[1].dropFirst())
        let name:String, content:Data?
        if let recordingResource, path.hasPrefix(access+"/") {
            name=String(path.dropFirst(access.count+1))
            content=recordingResource(name)
        } else {
            name=path
            guard recordingResource==nil, name=="master.m3u8" || name=="live.m3u8" || name.range(of:"^segment-[0-9]{9}\\.ts$",options:.regularExpression) != nil else {
                send(connection,"404 Not Found",Data());return
            }
            content=try? Data(contentsOf:directory.appendingPathComponent(name))
        }
        guard let bytes=content else{send(connection,"404 Not Found",Data());return}
        let mime=name.hasSuffix(".ts") ? "video/mp2t":name.hasSuffix(".m3u8") ? "application/vnd.apple.mpegurl":"video/mp4"
        var body=bytes
        var status="200 OK"
        var headers="Content-Type: \(mime)\r\nCache-Control: no-store\r\nAccept-Ranges: bytes\r\n"
        if let line=lines.first(where:{$0.lowercased().hasPrefix("range: bytes=")}) {
            let parts=line.dropFirst("range: bytes=".count).split(separator:"-",omittingEmptySubsequences:false)
            if parts.count==2,let start=Int(parts[0]),start>=0,start<bytes.count {
                let end=min(bytes.count-1,Int(parts[1]) ?? bytes.count-1)
                if end>=start {
                    body=bytes.subdata(in:start..<(end+1))
                    status="206 Partial Content"
                    headers+="Content-Range: bytes \(start)-\(end)/\(bytes.count)\r\n"
                }
            }
        }
        send(connection,status,body,headers:headers,head:words[0]=="HEAD")
    }

    private func send(_ connection:Connection,_ status:String,_ body:Data,headers:String="",head:Bool=false){
        var data=Data("HTTP/1.1 \(status)\r\n\(headers)Content-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
        if !head{data.append(body)}
        connection.socket.send(content:data,completion:.contentProcessed{[weak self] _ in self?.finish(connection)})
    }
}

// Keep only the HLS segments needed for this recording. Links survive the
// rolling buffer's eviction and closing the player, without copying the video.
final class BufferClip {
    let directory: URL
    let offset: Double
    private let source: URL
    private let began = ProcessInfo.processInfo.systemUptime
    private let firstSegment: Int
    private var next: Int
    private(set) var bytes = 0
    private(set) var length: Double?
    var elapsed: Double { length ?? max(0, ProcessInfo.processInfo.systemUptime - began) }

    init(source: URL, position: Double) throws {
        self.source = source
        directory = source.deletingLastPathComponent().appendingPathComponent("Relay-Clip-" + UUID().uuidString)
        // TimeShift forces a keyframe every three seconds. Segment numbering
        // continues from zero even after the first segments have expired.
        let first = max(0, Int(position / Double(LiveTimeShift.segmentSeconds)) - 1)
        firstSegment = first
        next = first
        offset = position - Double(first * LiveTimeShift.segmentSeconds)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        do { try collect() } catch { cleanup(); throw error }
    }

    func collect() throws {
        let files = FileManager.default
        // A rewound viewer may have hours buffered ahead of the playhead.
        // Never include that whole backlog when a new recording is started.
        let last = Int((offset + elapsed) / Double(LiveTimeShift.segmentSeconds))
        while next <= last + firstSegment + 1 {
            let name = String(format:"segment-%09d.ts",next)
            let original = source.appendingPathComponent(name)
            guard files.fileExists(atPath:original.path) else { break }
            let link = directory.appendingPathComponent(name)
            try files.linkItem(at:original,to:link)
            bytes += (try? link.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0
            next += 1
        }
        try? publish()
    }

    func finish() throws -> URL {
        length = elapsed
        try collect()
        guard next > firstSegment else { throw Failure("No frames available.") }
        // Preserve the original continuous MPEG-TS clock across segment
        // boundaries. Inferring duration from each file accumulates AAC padding.
        let manifest = directory.appendingPathComponent("clip.m3u8")
        let seconds = LiveTimeShift.segmentSeconds
        var lines = ["#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-TARGETDURATION:\(seconds + 1)"]
        for index in firstSegment..<next {
            lines.append("#EXTINF:\(seconds),")
            lines.append(String(format:"segment-%09d.ts",index))
        }
        lines.append("#EXT-X-ENDLIST")
        try lines.joined(separator:"\n").appending("\n").write(to:manifest,atomically:true,encoding:.utf8)
        return manifest
    }

    private var viewing=false
    private var finished=false
    private var publishedCount=0
    func startViewing() throws {
        viewing=true
        try publish()
    }
    func stopViewing(){
        viewing=false
        if finished {cleanup()}
    }
    // Expose only the portion following Record, not the whole time-shift window.
    private func publish() throws {
        guard viewing else{return}
        let duration=Double(LiveTimeShift.segmentSeconds)
        let count=min(next-firstSegment,Int((offset+elapsed)/duration))
        guard count>publishedCount || length != nil else{return}
        let skip=Int(offset/duration)
        var lines=["#EXTM3U","#EXT-X-VERSION:6","#EXT-X-TARGETDURATION:\(LiveTimeShift.segmentSeconds)",
                   "#EXT-X-PLAYLIST-TYPE:EVENT","#EXT-X-START:TIME-OFFSET=\(offset-Double(skip)*duration),PRECISE=YES"]
        if count>skip {
            for index in (firstSegment+skip)..<(firstSegment+count) {
                lines.append("#EXTINF:\(duration),")
                lines.append(String(format:"segment-%09d.ts",index))
            }
        }
        if length != nil {lines.append("#EXT-X-ENDLIST")}
        try (lines.joined(separator:"\n")+"\n").write(to:directory.appendingPathComponent("event.m3u8"),atomically:true,encoding:.utf8)
        publishedCount=count
    }
    func cleanup() {
        finished=true
        if !viewing {try? FileManager.default.removeItem(at:directory)}
    }
}
