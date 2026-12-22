import Foundation

// All state transitions occur on the main queue. Only verified ranges are committed.
final class MovieTransfer {
    struct Part {
        let start:Int64
        let end:Int64
        let task:URLSessionDownloadTask
    }
    let request:URLRequest
    let file:URL
    let session=URLSession(configuration:.ephemeral)
    let complete:(Bool)->Void
    private var tasks=[Int64:Part]()
    private var total:Int64=0,committed:Int64=0,next:Int64=0
    private var closed=false,validator:String?
    private var width=1
    private let chunk:Int64=16*1024*1024
    private var retry=Set<Int64>()
    private var history=[(Date,Int64)]()
    private var initialTime=Date()
    var connections:Int {tasks.count}
    var fraction:Double {
        let length=expected
        guard length>0 else{return -1}
        return min(0.999,max(0,Double(received)/Double(length)))
    }
    var received:Int64 {committed+tasks.values.reduce(0){$0+max(0,$1.task.countOfBytesReceived)}}
    var expected:Int64 {
        if total>0{return total}
        if let r=tasks[0]?.task.response as? HTTPURLResponse {
            if r.statusCode==206{return parse(r)?.2 ?? 0}
            if r.statusCode==200{return max(0,r.expectedContentLength)}
        }
        return 0
    }
    init(_ request:URLRequest,to file:URL,complete:@escaping(Bool)->Void){
        self.request=request;self.file=file;self.complete=complete
    }
    func start(){initialTime=Date();history=[(initialTime,0)];begin(0,chunk-1)}
    func progress()->String{
        let now=Date(),bytes=received,size=expected
        history.append((now,bytes))
        while history.count>2 && now.timeIntervalSince(history[1].0)>30{history.removeFirst()}
        let rate=Double(bytes-history[0].1)/max(0.1,now.timeIntervalSince(history[0].0))
        let fmt={ (n:Int64) in ByteCountFormatter.string(fromByteCount:n,countStyle:.file) }
        var parts=["Downloading",fmt(bytes)]
        if size>0 && size>=bytes {
            parts[1]+=" of "+fmt(size)
            parts.append(String(format:"%.1f%%",min(99.9,100*Double(bytes)/Double(size))))
        }
        if rate>0 && now.timeIntervalSince(initialTime)>2 {
            parts.append(fmt(Int64(rate))+"/s")
            if size>bytes && now.timeIntervalSince(initialTime)>8 {
                let secs=Int(Double(size-bytes)/rate)
                if secs>0 {parts.append(secs>=60 ? "≈ \((secs+30)/60) min left" : "≈ \(secs) s left")}
            }
        }
        return parts.joined(separator:" · ")
    }
    func cancel(){finish(false)}
    private func finish(_ success:Bool){
        guard !closed else{return}
        closed=true;session.invalidateAndCancel();tasks.removeAll();complete(success)
    }
    private func parse(_ response:HTTPURLResponse)->(Int64,Int64,Int64)?{
        guard let field=response.value(forHTTPHeaderField:"Content-Range"),field.lowercased().hasPrefix("bytes ") else{return nil}
        let a=field.dropFirst(6).split(whereSeparator:{$0=="-" || $0=="/"})
        guard a.count==3,let lo=Int64(a[0]),let hi=Int64(a[1]),let n=Int64(a[2]),lo>=0,hi>=lo,n>hi else{return nil}
        return (lo,hi,n)
    }
    private func begin(_ start:Int64,_ end:Int64,whole:Bool=false){
        var req=request
        req.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        if !whole{req.setValue("bytes=\(start)-\(end)",forHTTPHeaderField:"Range")}
        if start>0,let validator {req.setValue(validator,forHTTPHeaderField:"If-Range")}
        let temp=file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        let task=session.downloadTask(with:req){ [weak self] location,response,error in
            let r=response as? HTTPURLResponse
            var moved=false
            if let location,error==nil,let r,[200,206].contains(r.statusCode) {
                do{try FileManager.default.moveItem(at:location,to:temp);moved=true}catch{}
            }
            let success=moved
            DispatchQueue.main.async {
                defer{try? FileManager.default.removeItem(at:temp)}
                self?.accept(start,temp,r,success,whole)
            }
        }
        tasks[start]=Part(start:start,end:end,task:task)
        task.resume()
    }
    private func accept(_ start:Int64,_ temp:URL,_ response:HTTPURLResponse?,_ ok:Bool,_ whole:Bool){
        guard !closed,let part=tasks.removeValue(forKey:start) else{return}
        let code=response?.statusCode ?? 0
        if !ok || response==nil {
            if start==0 && !whole && [400,416,501].contains(code){begin(0,chunk-1,whole:true);return}
            if (code==0 || code>=500 || code==206) && retry.insert(start).inserted {
                width=1
                history=[(Date(),received)]
                begin(start,part.end,whole:whole);return
            }
            finish(false);return
        }
        guard let response else{finish(false);return}
        do{
            let bytes=Int64(try temp.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0)
            if code==200 && start==0 {
                guard bytes>0 else{finish(false);return}
                try FileManager.default.moveItem(at:temp,to:file)
                finish(true);return
            }
            guard code==206,let (lo,hi,n)=parse(response),lo==start,hi==min(n-1,part.end),hi-lo+1==bytes,
                  (start==0 || n==total) else{
                if start==0 && !whole {begin(0,chunk-1,whole:true)}
                else {finish(false)}
                return
            }
            let tag=response.value(forHTTPHeaderField:"ETag").flatMap{$0.hasPrefix("W/") ? nil:$0} ?? response.value(forHTTPHeaderField:"Last-Modified")
            if start==0 {
                total=n;validator=tag;next=hi+1
                try FileManager.default.moveItem(at:temp,to:file)
                if total>chunk*3{width=2}
            } else {
                if let validator,let tag,tag != validator {finish(false);return}
                let h=try FileHandle(forWritingTo:file)
                defer{try? h.close()}
                try h.seek(toOffset:UInt64(start))
                try h.write(contentsOf:Data(contentsOf:temp,options:.mappedIfSafe))
            }
            committed+=bytes
            while tasks.count<width && next<total {
                let end=next+min(total-next,chunk)-1
                begin(next,end);next=end+1
            }
            if tasks.isEmpty {finish(committed==total)}
        }catch{finish(false)}
    }
}
