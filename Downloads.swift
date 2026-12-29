import AppKit
import AVFoundation

// Only completed MP4s are moved into the visible downloads folder.
final class MovieDownload {
    let id=UUID().uuidString
    let title:String
    let url:URL
    let metadata:[String:String]
    let folder:URL
    var changed:(()->Void)?
    var message="Preparing…"
    var finished:URL?
    var stopped=false
    var running=true
    var worker:Process?
    var paced=false
    private var capturing=false
    private var duration=0.0, position=0.0
    private var logTail=""
    private var fraction:Double {
        if capturing && duration>0{return min(0.999,position/duration)}
        return transfer?.fraction ?? -1
    }
    private func clock(_ value:Double)->String {
        let t=Int(value)
        return String(format:"%d:%02d:%02d",t/3600,t/60%60,t%60)
    }
    // Parse only FFmpeg's duration and position. Never surface provider URLs.
    private func updateTime(_ data:Data){
        let lines=(logTail+String(decoding:data,as:UTF8.self)).components(separatedBy:.newlines)
        logTail=String((lines.last ?? "").suffix(512))
        for line in lines.dropLast(){
            let text=line.trimmingCharacters(in:.whitespaces)
            let header=text.hasPrefix("Duration: ")
            guard header || text.hasPrefix("frame="),
                  let range=text.range(of:header ? "Duration: ":"time=") else{continue}
            let parts=text[range.upperBound...].prefix{ $0.isNumber || $0=="." || $0==":" }.split(separator:":")
            guard parts.count==3,let h=Double(parts[0]),let m=Double(parts[1]),let s=Double(parts[2]),h<100000,m<60,s<61 else{continue}
            let seconds=h*3600+m*60+s
            if header {duration=seconds} else {position=max(position,seconds)}
        }
    }
    private func capture(){
        guard let ffmpeg else{finish("Playback speed requires FFmpeg. Choose Fast in Settings for direct MP4 files.");return}
        let p=Process(),pipe=Pipe()
        p.executableURL=ffmpeg
        var args=["-hide_banner","-nostdin","-loglevel","info","-stats","-xerror","-protocol_whitelist","http,https,tcp,tls,crypto,httpproxy","-rw_timeout","120000000","-user_agent",agent]
        if let ref=referrer{args+=["-referer",ref]}
        // Pace demuxing by media timestamps. Keep a local source for any conversion retry.
        args+=["-re","-i",url.absoluteString,"-map","0:V:0","-map","0:a","-c","copy","-f","matroska",input.path]
        p.arguments=args;p.standardOutput=FileHandle.nullDevice;p.standardError=pipe
        pipe.fileHandleForReading.readabilityHandler={ [weak self] handle in
            let data=handle.availableData
            if data.isEmpty{handle.readabilityHandler=nil;return}
            DispatchQueue.main.async{[weak self] in
                if let self,self.capturing{self.updateTime(data)}
            }
        }
        p.terminationHandler={ [weak self] proc in
            pipe.fileHandleForReading.readabilityHandler=nil
            DispatchQueue.main.async {
                guard let self else{return}
                self.capturing=false;self.worker=nil
                if self.stopped{self.finish("Canceled");return}
                guard proc.terminationStatus==0 else{self.finish("Playback-speed download failed. Check the stream or choose Fast in Settings.");return}
                self.convert(self.input)
            }
        }
        worker=p;capturing=true
        do{try p.run();status("Downloading at playback speed…")}
        catch{pipe.fileHandleForReading.readabilityHandler=nil;capturing=false;finish("Could not start FFmpeg.")}
    }
    var transfer:MovieTransfer?
    var timer:Timer?
    var scratch:URL {folder.appendingPathComponent("."+id,isDirectory:true)}
    var input:URL {scratch.appendingPathComponent("source")}
    var output:URL {scratch.appendingPathComponent("video.mp4")}
    var ffmpeg:URL? {
        for path in ["/opt/homebrew/bin/ffmpeg","/usr/local/bin/ffmpeg","/Applications/ClipGrab.app/Contents/MacOS/ffmpeg"] where FileManager.default.isExecutableFile(atPath:path){return URL(fileURLWithPath:path)}
        return nil
    }
    init(_ item:MediaItem,_ source:URL,_ folder:URL) {
        title=item.title;url=source;metadata=item.metadata;self.folder=folder
    }
    var info:[String:Any] {["id":id,"title":title,"status":message,"running":running,"complete":finished != nil,"fraction":fraction]}
    func status(_ text:String){
        message=text;changed?()
    }
    func finish(_ text:String){
        running=false;timer?.invalidate();timer=nil;transfer=nil;worker=nil
        try? FileManager.default.removeItem(at:scratch)
        status(text)
    }
    func cancel(){
        guard running else{return}
        stopped=true
        status("Canceling…")
        if let transfer {transfer.cancel()}
        if let worker,worker.isRunning{worker.terminate()}
    }
    func start(){
        do{
            try FileManager.default.createDirectory(at:scratch,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        }catch{finish("Cannot write to Downloads. Check Finder permissions and available space.");return}
        timer=Timer.scheduledTimer(withTimeInterval:0.8,repeats:true){[weak self] _ in
            guard let self,!self.stopped else{return}
            if self.capturing {
                var label="Playback speed · "+self.clock(self.position)
                if self.duration>0{label+=" of "+self.clock(self.duration)+String(format:" · %.1f%%",100*self.fraction)}
                self.status(label)
            }else if let t=self.transfer {
                self.status(t.progress())
            }else if self.worker != nil,let bytes=try? self.output.resourceValues(forKeys:[.fileSizeKey]).fileSize {
                self.status("Creating MP4 · "+ByteCountFormatter.string(fromByteCount:Int64(bytes),countStyle:.file))
            }
        }
        if paced && !url.isFileURL{capture();return}
        if url.isFileURL || url.pathExtension.lowercased()=="m3u8"{convert(url);return}
        var req=URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:120)
        req.setValue(agent,forHTTPHeaderField:"User-Agent")
        if let ref=referrer{req.setValue(ref,forHTTPHeaderField:"Referer")}
        let destination=input
        transfer=MovieTransfer(req,to:destination){[weak self] success in
            guard let self else{return}
            self.transfer=nil
            guard success else{self.finish(self.stopped ? "Canceled":"Download failed. Check the stream and available space.");return}
            self.status("Verifying download…")
            Task { @MainActor in
                do {
                    let h=try FileHandle(forReadingFrom:destination)
                    let prefix=try h.read(upToCount:256) ?? Data();try h.close()
                    let manifest=String(decoding:prefix,as:UTF8.self).contains("#EXTM3U")
                    if prefix.count>12 && String(decoding:prefix[4..<8],as:UTF8.self)=="ftyp" &&
                        ["isom","mp41","mp42","avc1","iso2","iso5","iso6"].contains(String(decoding:prefix[8..<12],as:UTF8.self)){
                        try FileManager.default.moveItem(at:destination,to:self.output)
                        let valid=await Self.playableMP4(self.output)
                        if self.stopped{self.finish("Canceled");return}
                        if valid{self.save();return}
                        try FileManager.default.moveItem(at:self.output,to:destination)
                    }
                    self.convert(manifest ? self.url:destination)
                }catch{self.finish("Could not prepare the downloaded file.")}
            }
        }
        status("Downloading…");transfer?.start()
    }
    private func header(_ keys:[String])->String?{
        keys.compactMap{metadata[$0]}.first{!$0.contains("\r") && !$0.contains("\n")}
    }
    var agent:String {header(["user-agent","http-user-agent","user_agent"]) ?? "VLC/3.0.21 LibVLC/3.0.21"}
    var referrer:String? {header(["http-referrer","http-referer","referer"])}
    func convert(_ source:URL,reencode:Bool=false){
        if stopped {finish("Canceled");return}
        let p=Process()
        guard let ffmpeg else{finish("FFmpeg is required to convert this video.");return}
        p.executableURL=ffmpeg
        var args=["-hide_banner","-nostdin","-loglevel","error","-y","-xerror"]
        if !source.isFileURL {
            args += ["-protocol_whitelist","http,https,tcp,tls,crypto,httpproxy","-rw_timeout","120000000","-user_agent",agent]
            if let ref=referrer{args+=["-referer",ref]}
        }else{args += ["-protocol_whitelist","file,crypto"]}
        args += ["-i",source.isFileURL ? source.path:source.absoluteString,"-map","0:V:0","-map","0:a","-sn","-dn","-map_metadata","-1","-map_chapters","-1"]
        if reencode {args += ["-c:v","libx264","-preset","veryfast","-crf","20","-pix_fmt","yuv420p","-vf","scale=trunc(iw/2)*2:trunc(ih/2)*2"]}
        else {args+=["-c:v","copy"]}
        args+=["-c:a","aac","-ar","48000","-b:a","384k","-movflags","+faststart",output.path]
        p.arguments=args;p.standardOutput=FileHandle.nullDevice;p.standardError=FileHandle.nullDevice
        p.terminationHandler={ [weak self] proc in
            guard let self else{return}
            Task { @MainActor in
                let valid:Bool
                if proc.terminationStatus==0 && !self.stopped {
                    valid=await Self.playableMP4(self.output,expected:self.duration)
                } else {valid=false}

                self.worker=nil
                if self.stopped {self.finish("Canceled");return}
                if !valid {
                    if !reencode {self.convert(source,reencode:true)}
                    else {self.finish(self.paced ? "Could not verify the full recording. Try Fast in Settings." : "Could not verify MP4 video and audio. Check the source and available space.")}
                    return
                }
                self.save()
            }
        }
        worker=p
        do{try p.run();status(reencode ? "Converting video…":"Creating MP4…")}
        catch{finish("Could not start FFmpeg.")}
    }
    // Some multichannel AAC streams appear in FFmpeg but are invisible to QuickTime.
    static func playableMP4(_ file:URL,expected:Double=0)async->Bool {
        let asset=AVURLAsset(url:file)
        do {
            guard try await asset.load(.isPlayable),
                  let video=try await asset.loadTracks(withMediaType:.video).first,
                  let audio=try await asset.loadTracks(withMediaType:.audio).first,
                  let format=try await video.load(.formatDescriptions).first else{return false}
            let duration=try await asset.load(.duration).seconds
            let sound=try await audio.load(.timeRange).duration.seconds
            let codec=CMFormatDescriptionGetMediaSubType(format)
            guard duration.isFinite,duration>0,duration+2>=expected,sound.isFinite,sound>0,
                  codec==kCMVideoCodecType_H264 || codec==kCMVideoCodecType_HEVC else{return false}
            let pictures=AVAssetImageGenerator(asset:asset)
            pictures.maximumSize=CGSize(width:160,height:100)
            _ = try await pictures.image(at:CMTime(seconds:min(2,duration*0.25),preferredTimescale:600))
            let reader=try AVAssetReader(asset:asset)
            let output=AVAssetReaderTrackOutput(track:audio,outputSettings:[AVFormatIDKey:kAudioFormatLinearPCM])
            let provider=reader.outputProvider(for:output)
            try reader.start()
            defer{reader.cancelReading()}
            return try await provider.next() != nil
        } catch {return false}
    }
    func save(){
        var name=title.components(separatedBy:CharacterSet(charactersIn:"/:\\").union(.controlCharacters)).joined(separator:"-").trimmingCharacters(in:CharacterSet(charactersIn:". "))
        while name.utf8.count>210{name.removeLast()}
        if name.lowercased().hasSuffix(".mp4"){name=String(name.dropLast(4))}
        if name.isEmpty{name="Video"}
        var n=1
        while true{
            let dest=folder.appendingPathComponent(name+(n==1 ? "" : " (\(n))")+".mp4")
            if FileManager.default.fileExists(atPath:dest.path){n+=1;continue}
            do {try FileManager.default.moveItem(at:output,to:dest);finished=dest;finish("Saved");return}
            catch{finish("Could not save the MP4 in Downloads.");return}
        }
    }
}

// Completed downloads are promoted out of hidden work folders atomically.
// Only native code resolves the opaque identifiers sent to the library.
struct OfflineLibrary {
    private(set) var files=[String:URL]()
    static func available(_ file:URL)->Bool {
        guard file.pathExtension.lowercased()=="mp4",
              let info=try? file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
              info.isRegularFile==true,info.isSymbolicLink==false,(info.fileSize ?? 0)>0 else{return false}
        return FileManager.default.isReadableFile(atPath:file.path)
    }
    mutating func scan(_ folder:URL)throws {
        files.removeAll()
        guard FileManager.default.fileExists(atPath:folder.path) else{return}
        let entries=try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey],options:.skipsHiddenFiles)
        for file in entries where Self.available(file) {files[UUID().uuidString]=file}
    }
    func rows(_ history:WatchHistory)->[[String:Any]] {
        let progress=history.offlineProgress()
        return files.sorted { $0.value.lastPathComponent.localizedStandardCompare($1.value.lastPathComponent) == .orderedAscending }.map { id,file in
            let title=file.deletingPathExtension().lastPathComponent
            let saved=progress[title]
            return ["id":id,"title":title,"position":saved?.position ?? 0,"duration":saved?.duration ?? 0] as [String:Any]
        }
    }
}
