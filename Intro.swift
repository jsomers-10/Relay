import Foundation
import Accelerate

// Four fingerprints per second. Normalize log energy across 16 frequency
// bands so differences in mastering level don't prevent a match.
enum IntroMatch {
    typealias Frame = SIMD16<Float>
    static func frames(_ data: Data) -> [Frame] {
        guard let fft = vDSP_create_fftsetup(8, FFTRadix(kFFTRadix2)) else { return [] }
        defer { vDSP_destroy_fftsetup(fft) }
        var real = [Float](repeating:0,count:256), imag = real
        var result = [Frame]()
        data.withUnsafeBytes { bytes in
            let pcm = bytes.bindMemory(to:Int16.self)
            for base in stride(from:0,to:pcm.count-999,by:1000) {
                var bands = Frame.zero
                for offset in stride(from:0,to:960,by:240) {
                    for i in 0..<256 {
                        real[i] = i < 240 ? Float(pcm[base+offset+i]) : 0
                        imag[i] = 0
                    }
                    real.withUnsafeMutableBufferPointer { r in
                        imag.withUnsafeMutableBufferPointer { i in
                            var samples = DSPSplitComplex(realp:r.baseAddress!,imagp:i.baseAddress!)
                            vDSP_fft_zip(fft,&samples,1,8,FFTDirection(FFT_FORWARD))
                        }
                    }
                    for i in 0..<128 { bands[i/8] += sqrt(real[i]*real[i]+imag[i]*imag[i]) }
                }
                for i in 0..<16 { bands[i] = log1p(bands[i]/32) }
                bands -= bands.sum()/16
                result.append(bands/max(1,sqrt((bands*bands).sum())))
            }
        }
        return result
    }

    static func range(_ a:[Frame], _ b:[Frame]) -> Range<Double>? {
        // Compare aligned 12-second windows, then extend across short
        // variations such as changing opening credits.
        let width = 48
        guard min(a.count,b.count) >= width else { return nil }
        var best:Range<Int>?
        for shift in (width-a.count)...(b.count-width) {
            let start = max(0,-shift), end = min(a.count,b.count-shift)
            var scores = [Float](), sum:Float = 0
            var first:Int?, last = 0
            for index in start..<end {
                let score = (a[index]*b[index+shift]).sum()
                scores.append(score)
                sum += score
                if scores.count > width { sum -= scores[scores.count-width-1] }
                guard scores.count >= width else { continue }
                if sum >= 0.875 * Float(width) {
                    if first == nil || index-last > width+8 { first = index+1-width }
                    last = index
                    if let first, index+1-first > (best?.count ?? 0) { best = first..<(index+1) }
                }
            }
        }
        guard let best, best.upperBound < a.count-2 else {return nil}
        // A steady tone or constant background hiss is not a theme.
        let average = a[best].reduce(Frame.zero,+) / Float(best.count)
        guard (average*average).sum() < 0.85 else {return nil}
        return Double(best.lowerBound)/4..<Double(best.upperBound-3)/4
    }
}

// Keep only a small in-memory cache. No audio or playlist links are written to disk.
final class IntroScan {
    private final class Fingerprint {
        let frames:[IntroMatch.Frame]
        init(_ frames:[IntroMatch.Frame]) { self.frames = frames }
    }
    private static let cache = NSCache<NSString, Fingerprint>()
    private var process:Process?
    private var cancelled = false
    func cancel() {
        cancelled = true
        if let process, process.isRunning { process.terminate() }
    }

    func compare(_ item:MediaItem, with other:MediaItem, completion:@escaping (Range<Double>?) -> Void) {
        read(item) { [weak self] a in
            guard let self, !self.cancelled, !a.isEmpty else{return}
            self.read(other) { [weak self] b in
                DispatchQueue.global(qos:.utility).async {
                    let range = IntroMatch.range(a,b)
                    DispatchQueue.main.async { [weak self] in
                        if self?.cancelled == false { completion(range) }
                    }
                }
            }
        }
    }
    private func read(_ item:MediaItem, completion:@escaping ([IntroMatch.Frame])->Void) {
        guard !cancelled, let url = URL(string:item.url) else{return}
        let key = item.url as NSString
        if let cached = Self.cache.object(forKey:key) { completion(cached.frames); return }
        let tool = MovieDownload(item,url,FileManager.default.temporaryDirectory)
        guard let ffmpeg = tool.ffmpeg else{return}
        let task = Process(), pipe = Pipe()
        var args = ["-nostdin","-loglevel","error","-xerror"]
        if !url.isFileURL {
            guard ["http","https"].contains(url.scheme?.lowercased() ?? "") else{return}
            args += ["-protocol_whitelist","http,https,tcp,tls,crypto,httpproxy","-rw_timeout","8000000","-user_agent",tool.agent]
            if let ref = tool.referrer { args += ["-referer",ref] }
        }
        task.executableURL = ffmpeg
        task.arguments = args + ["-i",url.isFileURL ? url.path : url.absoluteString,"-t","150","-map","0:a:0","-ac","1","-ar","4000","-f","s16le","-"]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        process = task
        do {try task.run()} catch {return}
        DispatchQueue.main.asyncAfter(deadline:.now()+45) { [weak task] in
            if let task, task.isRunning { task.terminate() }
        }
        DispatchQueue.global(qos:.utility).async { [weak self] in
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            guard task.terminationStatus == 0, data.count >= 96000 else{return}
            let frames = IntroMatch.frames(data)
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.cancelled else{return}
                self.process = nil
                Self.cache.countLimit = 16
                Self.cache.setObject(Fingerprint(frames), forKey:key)
                completion(frames)
            }
        }
    }
}
