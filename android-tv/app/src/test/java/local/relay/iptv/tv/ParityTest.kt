package local.relay.iptv.tv

import okio.Buffer
import org.junit.Assert.*
import org.junit.Test
import java.io.File

class ParityTest {
    @Test fun rejectIncompleteOrMismatchedRanges() {
        assertTrue(rangeMatches("bytes 10-19/20",10,10))
        assertFalse(rangeMatches("bytes 9-19/20",10,10))
        assertFalse(rangeMatches("bytes 10-18/20",10,9))
        assertFalse(rangeMatches("bytes 10-19/20",10,11))
        assertFalse(rangeMatches(null,10,10))
    }

    @Test fun rollingWindowHasNoProviderAddress() {
        val parts=listOf(Piece(6,2500000,File("/private/6.ts"),false),Piece(8,1250000,File("/private/8.ts"),true))
        val live=manifest(parts,3,false)
        assertTrue(live.contains("#EXT-X-MEDIA-SEQUENCE:6"))
        assertTrue(live.contains("#EXTINF:2.5,\n6.ts\n#EXT-X-DISCONTINUITY"))
        assertFalse(live.contains("/private"))
        assertFalse(live.contains("ENDLIST"))
        assertTrue(manifest(parts.drop(1),3,true).endsWith("8.ts\n#EXT-X-ENDLIST\n"))
    }

    @Test fun supportedTransportsStaySeparate() {
        val channels=mutableListOf<Channel>()
        val raw="#EXTM3U\nrtsp://example.test/live\nudp://239.1.1.1:1234\nsecond.ts"
        parsePlaylist(Buffer().writeUtf8(raw),address("https://example.test/list"),channels::add)
        assertEquals("rtsp://example.test/live",channels.first().transport)
        assertEquals("udp://239.1.1.1:1234",channels[1].transport)
        assertTrue(channels.last().transport.isEmpty())
        assertThrows(ImportError::class.java) { transport("udp://example.test") }
        assertThrows(ImportError::class.java) { transport("rtsp://example.test:99999/x") }
    }

    @Test fun metadataForFilters() {
        val info=classify("North 1080p","Movies","/a",mapOf("year" to "2023","genre" to "Drama",
            "rating" to "8.4","language" to "French"),0.0)
        assertEquals(2023,info.year)
        assertEquals("1080P",info.quality)
        assertEquals("French",info.language)
        assertEquals("Drama",info.genre)
        assertEquals(8.4,info.rating,0.001)
        assertEquals(0.0,classify("X","","",mapOf("rating" to "NaN"),0.0).rating,0.001)
    }
}
