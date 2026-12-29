package local.relay.iptv.tv

import okio.Buffer
import org.junit.Assert.*
import org.junit.Test

class MetadataTest {
    @Test fun episodeParsing() {
        val row = classify("Cape S04E02 - Beach","Movies","/a.mkv",emptyMap(),0.0)
        assertEquals("series",row.kind)
        assertEquals("Cape",row.show)
        assertEquals(4,row.season)
        assertEquals(2,row.number)
        assertEquals(8,classify("Cape 1x08","","/",emptyMap(),0.0).number)
    }

    @Test fun explicitMetadataAndGuide() {
        val base = address("https://example.test/path/list")
        val data = Buffer().writeUtf8("""#EXTM3U x-tvg-url="guide.xml"
#EXTINF:-1 tvg-id="ABC" series-name="Cape" season="2" episode="4" description="Coast",Ice
/series/4
#EXTINF:-1 tvg-id="abc" group-title="Movies",Live Cinema
live.m3u8
#EXTINF:123,Film
film.ts""")
        val rows = mutableListOf<Channel>()
        var guide = ""
        parsePlaylist(data,base,{ guide = it.toString() },rows::add)
        assertEquals("https://example.test/path/guide.xml",guide)
        assertEquals(Info("series","ABC","Cape",2,4,"Coast"),rows.first().info)
        assertEquals("live",rows[1].info.kind)
        assertEquals("movie",rows[2].info.kind)
        assertEquals("",rows[2].info.station)
    }

    @Test fun guideTimeZones() {
        val clock = GuideClock()
        assertEquals(0L,clock.parse("19700101000000 +0000"))
        assertEquals(0L,clock.parse("196912311900 -0500"))
        assertEquals(0L,clock.parse("19700101053000 +0530"))
        assertNull(clock.parse("20260230000000 +0000"))
        assertNull(clock.parse("n/a"))
    }
}
