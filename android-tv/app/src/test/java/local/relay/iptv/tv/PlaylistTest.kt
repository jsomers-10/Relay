package local.relay.iptv.tv

import okio.Buffer
import org.junit.Assert.*
import org.junit.Test
import java.util.zip.GZIPOutputStream

class PlaylistTest {
    private val base = address("https://example.test/path/list")
    private fun parse(text: String) = buildList { parsePlaylist(Buffer().writeUtf8(text), base, ::add) }

    @Test fun metadataAndRelativePaths() {
        val rows = parse("""#EXTM3U
#EXTINF:-1 group-title="Coast, West",News, West
#EXTVLCOPT:http-user-agent=Sample
../station|User-Agent=Test%20Player&Referer=https%3A%2F%2Fexample.test
#EXTINF:-1,Two
two.ts""")
        assertEquals("Coast, West", rows.first().group)
        assertEquals("News, West", rows.first().name)
        assertEquals("https://example.test/station", rows.first().url.toString())
        assertEquals("Test Player", rows.first().headers["User-Agent"])
        assertEquals("https://example.test", rows.first().headers["Referer"])
        assertTrue(rows.last().headers.isEmpty())
        assertEquals("https://example.test/path/two.ts", rows.last().url.toString())
    }

    @Test fun hlsIsOneChannel() {
        for (tag in listOf("#EXT-X-TARGETDURATION:10", "#EXT-X-STREAM-INF:BANDWIDTH=500000")) {
            val channel = parse("#EXTM3U\n$tag\nsegment.ts\nsegment2.ts").single()
            assertTrue(channel.hls)
            assertEquals(base, channel.url)
        }
    }

    @Test fun credentialsStayOnOrigin() {
        val channel = Channel("One", "", base, mapOf("Authorization" to "test"))
        assertEquals(channel.headers, channel.headersFor(address("https://example.test/segment")))
        assertTrue(channel.headersFor(address("https://cdn.example.test/segment")).isEmpty())
        assertTrue(channel.headersFor(address("https://example.test:444/segment")).isEmpty())
        assertThrows(java.io.IOException::class.java) { channel.headersFor(address("http://example.test/x")) }
    }

    @Test fun invalidSources() {
        for (bad in listOf("", "#EXTM3U", "#EXTM3U\none\n#EXTINF:-1,Missing", "<html>login</html>", "not a playlist", "file:///etc/test",
            "https://example.test|Cookie=a%0D%0Ab", "a".repeat(66000))) {
            assertThrows(ImportError::class.java) { parse(bad) }
        }
    }

    @Test fun compressed() {
        val bytes = Buffer()
        GZIPOutputStream(bytes.outputStream()).use { it.write("#EXTM3U\nstation".toByteArray()) }
        val rows = mutableListOf<Channel>()
        parsePlaylist(bytes.unpacked(), base, rows::add)
        assertEquals("station", rows.single().url.pathSegments.last())
    }

    @Test fun xtreamEncoding() {
        val link = xtream("example.test/sub/get.php/", "a+b", "x&y=?")
        assertEquals("/sub/get.php", link.encodedPath)
        assertEquals("a+b", link.queryParameter("username"))
        assertEquals("x&y=?", link.queryParameter("password"))
        assertEquals("m3u_plus", link.queryParameter("type"))
        assertEquals("ts", link.queryParameter("output"))
        assertThrows(ImportError::class.java) { xtream("https://example.test/?x", "user", "pass") }
    }
}
