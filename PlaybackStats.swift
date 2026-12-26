import AVFoundation
import Foundation

struct PlaybackStats {
    var width = 0, height = 0
    var bitrate = 0.0, fps = 0.0
    var video = "", audio = ""
    var dropped: Int?
    var values: [String] {
        var rate = "—"
        if bitrate.isFinite && bitrate > 0 {
            rate = bitrate >= 1_000_000 ? String(format:"%.2f Mb/s", bitrate/1_000_000) : String(format:"%.0f kb/s", bitrate/1000)
        }
        return [width > 0 && height > 0 ? "\(width) × \(height)" : "—", rate,
                video.isEmpty ? "—":video, audio.isEmpty ? "—":audio,
                fps.isFinite && fps > 0 ? String(format:"%.2f fps", fps) : "—",
                dropped.map(String.init) ?? "—"]
    }

    static func codec(_ tag:UInt32) -> String {
        let code = (0..<4).map { UInt8(truncatingIfNeeded:tag >> (8*(3-$0))) }
        guard code.allSatisfy({ (32...126).contains($0) }) else{return ""}
        let name = String(decoding:code,as:UTF8.self).trimmingCharacters(in:.whitespaces)
        switch name.lowercased() {
        case "avc1","avc3","h264": return "H.264"
        case "hev1","hvc1","hevc": return "HEVC"
        case "mp4a","aac","aach","aacl": return "AAC"
        case "a52","ac-3": return "AC-3"
        case "eac3","ec-3": return "E-AC-3"
        case "mpgv","mp2v": return "MPEG-2"
        case "vp09","vp90": return "VP9"
        case "av01": return "AV1"
        case "opus": return "Opus"
        default: return name.uppercased()
        }
    }

    // Consult the playing item. Never reconnect to the provider to inspect a stream.
    @MainActor static func native(_ item:AVPlayerItem) async -> PlaybackStats {
        var result = PlaybackStats()
        let size=item.presentationSize
        if size.width.isFinite && size.height.isFinite {
            result.width=Int(size.width); result.height=Int(size.height)
        }
        let log: AVPlayerItemAccessLog?
        if #available(macOS 27,*) {log=await item.accessLog}
        else {log=item.accessLog()}
        let events=log?.events ?? []
        let losses = events.map(\.numberOfDroppedVideoFrames).filter{$0>=0}
        if !losses.isEmpty {result.dropped=losses.reduce(0,+)}
        if let event=events.last {
            let video=event.averageVideoBitrate, audio=event.averageAudioBitrate
            result.bitrate=video > 0 ? video+max(0,audio) : max(0,event.indicatedBitrate)
        }
        var estimated = 0.0
        for track in item.tracks where track.isEnabled {
            guard let asset=track.assetTrack, asset.mediaType == .video || asset.mediaType == .audio else{continue}
            let formats=try? await asset.load(.formatDescriptions)
            let label=formats?.first.map{codec(CMFormatDescriptionGetMediaSubType($0))} ?? ""
            if asset.mediaType == .video {
                result.video=label
                result.fps=Double((try? await asset.load(.nominalFrameRate)) ?? 0)
                if result.fps <= 0 {result.fps=Double(track.currentVideoFrameRate)}
            } else {result.audio=label}
            estimated += Double((try? await asset.load(.estimatedDataRate)) ?? 0)
        }
        if result.bitrate <= 0 {result.bitrate=estimated}
        return result
    }
}

extension VLC {
    // These offsets are the VLC 3 64-bit libvlc_media_track_t ABI, including
    // its video/audio union pointer. The returned array belongs to libvlc.
    func statistics(_ player:Handle) -> PlaybackStats {
        var result=PlaybackStats()
        guard let media=currentMedia(player) else{return result}
        defer {releaseMedia(media)}
        var stats=[UInt32](repeating:0,count:15)
        if stats.withUnsafeMutableBytes({readStats(media,$0.baseAddress!)}) != 0 {
            result.dropped=Int(stats[9])
            // VLC reports bytes per microsecond, not bits per second.
            result.bitrate=Double(Float(bitPattern:stats[3]))*8_000_000
        }
        guard let getTracks, let freeTracks else{return result}
        var list:UnsafeMutablePointer<UnsafeRawPointer?>?
        let count=getTracks(media,&list)
        guard let list else{return result}
        defer{freeTracks(list,count)}
        var nominal = 0.0
        let selectedAudio = audioTrack?(player), selectedVideo = videoTrack?(player)
        for i in 0..<Int(count) {
            guard let track=list[i] else{continue}
            let id=track.load(fromByteOffset:8,as:Int32.self)
            let type=track.load(fromByteOffset:12,as:Int32.self)
            let label=PlaybackStats.codec(track.load(as:UInt32.self).byteSwapped)
            if type == 1 {
                if let selectedVideo,selectedVideo >= 0,id != selectedVideo {continue}
                guard result.video.isEmpty else{continue}
                result.video=label
                if let video=track.load(fromByteOffset:24,as:UnsafeRawPointer?.self) {
                    result.height=Int(video.load(as:UInt32.self))
                    result.width=Int(video.load(fromByteOffset:4,as:UInt32.self))
                    let denominator=video.load(fromByteOffset:20,as:UInt32.self)
                    if denominator>0 { result.fps=Double(video.load(fromByteOffset:16,as:UInt32.self))/Double(denominator) }
                }
            } else if type == 0 {
                if let selectedAudio,selectedAudio >= 0,id != selectedAudio {continue}
                guard result.audio.isEmpty else{continue}
                result.audio=label
            } else {continue}
            nominal += Double(track.load(fromByteOffset:32,as:UInt32.self))
        }
        if nominal > 0 {result.bitrate=nominal}
        return result
    }
}
