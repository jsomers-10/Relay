import Foundation
@main struct Tests{
 static func main()async throws{
    let source="https://example.invalid/get.php?username=demo&password=demo"
    let demo="""
    #EXTM3U
    #EXTINF:-1 tvg-synopsis="Film plot",Film
    https://example.invalid/movie/demo/demo/1.mp4?src=f
    #EXTINF:-1 series-description="Show plot",Cape S04E01
    #EXTDESC:Episode story
    https://example.invalid/series/demo/demo/23.mkv
    """
    let entries=try parseM3U(Data(demo.utf8)).items
    assert(entries.count==2)
    let movie=entries[0],epi=entries[1],db=VODDescriptions.shared
    let film=await db.description(for:movie,source:source)
    assert(film=="Film plot")
    let episode=await db.description(for:epi,source:source)
    assert(episode=="Episode story")
    let series=await db.description(for:epi,source:source,show:true)
    assert(series=="Show plot")
    assert(VODDescriptions.streamID(movie)=="1")
    assert(VODDescriptions.streamID(epi)=="23")
    let base=SeriesPosters.endpoint(source)!
    let url=VODDescriptions.endpoint(base,"movie","23")!
    assert(url.query=="username=demo&password=demo&action=get_vod_info&vod_id=23")
    assert(VODDescriptions.endpoint(base,"series","invalid")==nil)
    let details=VODDescriptions.Details(["info":["plot":"Show description"],"episodes":["4":[["id":23,"episode_num":1,"info":["plot":"Episode plot"]]]]])
    assert(details.episode(epi)=="Episode plot")
    assert(details.overview=="Show description")
    var unlisted=epi
    unlisted.metadata=[:];unlisted.url="https://example.invalid/stream"
    assert(details.episode(unlisted)=="Episode plot")
    unlisted.episode=3
    assert(details.episode(unlisted).isEmpty)
    await db.indexSeries([["name":"Cape (2024)","series_id":134,"plot":"Series data"]],source:source)
    let plot=await db.description(for:unlisted,source:source,show:true)
    assert(plot=="Series data")
    let ambiguous=VODDescriptions.SeriesIndex([["name":"Cape (2019)","series_id":123],["name":"Cape (2024)","series_id":134]])
    assert(ambiguous.match(unlisted)==nil)
    unlisted.metadata=["year":"2019"]
    assert(ambiguous.match(unlisted)?.id=="123")
    let unavailable=await db.description(for:unlisted,source:"http://example.invalid/get.php?username=demo&password=demo",show:true)
    assert(unavailable.isEmpty)
    print("Passed local M3U, provider, ambiguity, show and episode descriptions")
 }
}
