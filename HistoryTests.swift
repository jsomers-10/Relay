import Foundation
let root=URL(fileURLWithPath:FileManager.default.currentDirectoryPath+"/history-test-"+UUID().uuidString)
@main enum Unit {
 static func main()throws{
  let h=WatchHistory.shared
  let local=MediaItem(title:"Saved film",kind:"movie")
  let download=WatchTicket(WatchHistory.offlineSource,local)
  download.observe(36,duration:180,seekable:true,closing:true){_ in fatalError()}
  let reopened=WatchHistory(folder:root)
  assert(reopened.rows.isEmpty && reopened.offlineProgress()[local.title]?.position==36)
  var offset=0.0
  WatchTicket(WatchHistory.offlineSource,local).observe(0,duration:180,seekable:true){offset=$0}
  assert(offset==36)
  download.finish()
  assert(h.offlineProgress().isEmpty)
  let live=MediaItem(title:"Test",channelID:"1",kind:"live")
  let ep=MediaItem(title:"First",kind:"series",show:"Example",season:4,episode:1)
  var next=ep;next.episode=2
  let channel=WatchTicket("src",live)
  channel.observe(0,duration:0,seekable:false){_ in fatalError()}
  channel.finish()
  let session=WatchTicket("src",ep)
  session.observe(16,duration:180,seekable:true){_ in fatalError()}
  session.observe(17,duration:180,seekable:true,closing:true){_ in fatalError()}
  var fresh=ep;fresh.id=UUID().uuidString
  var seek=0.0
  WatchTicket("src",fresh).observe(0,duration:180,seekable:true){seek=$0}
  assert(seek==17)
  WatchTicket("src",next).observe(40,duration:190,seekable:true){_ in fatalError()}
  assert(h.rows.count==3)
  assert(h.rows[0]["continueWatching"] as? Bool == true)
  assert(h.rows[1]["continueWatching"] as? Bool == false)
  assert(h.item(h.rows[1]["id"] as! String,source:"src")==ep)
  WatchTicket("src",ep,restart:true).observe(2,duration:180,seekable:true){_ in fatalError()}
  assert(h.rows[0]["position"] as? Double==2)
  let reloaded=WatchHistory(folder:root)
  assert(reloaded.rows[0]["episode"] as? Int == 1)
  assert(reloaded.rows[0]["continueWatching"] as? Bool == true)
  assert(reloaded.rows[1]["continueWatching"] as? Bool == false)
  session.finish()
  assert(WatchHistory(folder:root).rows[0]["continueWatching"] as? Bool == false)
  var earlier=0.0
  WatchTicket("src",next).observe(0,duration:190,seekable:true){earlier=$0}
  assert(earlier==40)
  var premiere=ep
  premiere.season=5
  premiere.title="Next season"
  h.recommend(premiere,after:WatchTicket("src",next))
  let saved=WatchHistory(folder:root).rows[0]
  assert(saved["season"] as? Int == 5)
  assert(saved["recommended"] as? Bool == true)
  assert(saved["continueWatching"] as? Bool == true)
  h.removeSource("src")
  session.observe(45,duration:180,seekable:true){_ in fatalError()}
  assert(WatchHistory(folder:root).rows.isEmpty)
  print("Passed live, episode identity across catalog rebuilds, restart, and deletion")
 }
}
