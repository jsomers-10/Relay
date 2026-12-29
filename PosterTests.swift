import Foundation
@main struct PosterTests {
 static func main(){
    let login=Xtream.playlist(server:"example.invalid:8443/iptv/",user:"a+b",password:"p&+?#=%")!
    let fields=Xtream.fields(login)!
    assert(fields.server=="https://example.invalid:8443/iptv" && fields.user=="a+b" && fields.password=="p&+?#=%")
    assert(login.contains("username=a%2Bb") && login.contains("type=m3u_plus&output=ts"))
    assert(SeriesPosters.endpoint(login,guide:true)!.absoluteString.contains("username=a%2Bb"))
    assert(Xtream.playlist(server:"http://example.invalid/get.php",user:"a",password:"b")!.hasPrefix("http://example.invalid/get.php?"))
    for invalid in ["","file:///tmp","https://user@example.invalid","https://example.invalid/?query","https://example.invalid:99999","bad host"] {
        assert(Xtream.playlist(server:invalid,user:"u",password:"p")==nil)
    }
    let base="https://example.invalid/iptv/get.php?username=sample&password=sample&type=m3u_plus"
    let epg=SeriesPosters.endpoint(base,guide:true)
    assert(epg?.path=="/iptv/xmltv.php" && epg?.query=="username=sample&password=sample")
    assert(SeriesPosters.endpoint(base)?.path=="/iptv/player_api.php")
    assert(SeriesPosters.endpoint("https://example.invalid/list.m3u")==nil)
    let index=PosterIndex([
        ["name":"Program (2018)","title":"Program","cover":"https://example.invalid/a.jpg"],
        ["name":"Program (2024)","title":"Program","cover":"https://example.invalid/b.jpg"],
        ["name":"Another Show (2025)","cover":"https://example.invalid/c.jpg"]
    ])
    assert(index.cover("Program")==nil)
    assert(index.cover(for:MediaItem(group:"2024",show:"Program"))=="https://example.invalid/b.jpg")
    assert(index.cover("Another Show")=="https://example.invalid/c.jpg")
    print("Provider endpoint and poster tests passed")
 }
}
