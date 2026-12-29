package local.relay.iptv.tv

import android.util.Xml
import okhttp3.HttpUrl
import okio.BufferedSource
import org.xmlpull.v1.XmlPullParser

fun BufferedSource.readUtf8LinePrefix(): String {
    request(128)
    return readUtf8(minOf(buffer.size,128)).removePrefix("\uFEFF").trimStart()
}

private fun xml(source: BufferedSource) = Xml.newPullParser().apply {
    setFeature(XmlPullParser.FEATURE_PROCESS_DOCDECL,false)
    setInput(source.inputStream(),null)
    nextTag()
}

fun readXspf(source: BufferedSource,base: HttpUrl,save: (Channel) -> Unit) {
    val parser = xml(source)
    if (parser.name != "playlist") throw ImportError("Expected XSPF, M3U or HLS.")
    var title = ""
    var group = ""
    var link = ""
    while (parser.next() != XmlPullParser.END_DOCUMENT) {
        if (parser.eventType == XmlPullParser.START_TAG) when (parser.name) {
            "track" -> { title = ""; group = ""; link = "" }
            "title" -> title = parser.nextText().take(160)
            "creator" -> group = parser.nextText().take(100)
            "location" -> link = parser.nextText().trim()
        } else if (parser.eventType == XmlPullParser.END_TAG && parser.name == "track" && link.isNotBlank()) {
            val url = base.resolve(link) ?: throw ImportError("Unsupported XSPF address.")
            save(Channel(title.ifBlank { "Stream" },group,address(url.toString()),info = classify(title,group,url.encodedPath,emptyMap(),0.0)))
        }
    }
}

fun readXmltv(source: BufferedSource,stations: Set<String>,save: (String,Programme) -> Unit) {
    val parser = xml(source)
    if (parser.name != "tv") throw ImportError("Expected an XMLTV guide.")
    val clock = GuideClock()
    val now = System.currentTimeMillis()
    var station = ""
    var start = 0L
    var stop = 0L
    var title = ""
    var description = ""
    while (parser.next() != XmlPullParser.END_DOCUMENT) {
        if (parser.eventType == XmlPullParser.START_TAG) when (parser.name) {
            "programme" -> {
                station = parser.getAttributeValue(null,"channel").orEmpty().lowercase()
                if (station !in stations) { station = ""; continue }
                start = clock.parse(parser.getAttributeValue(null,"start").orEmpty()) ?: 0
                stop = clock.parse(parser.getAttributeValue(null,"stop").orEmpty()) ?: 0
                if (start <= 0 || stop <= now || stop <= start) station = ""
                title = ""
                description = ""
            }
            "title" -> if (station.isNotEmpty() && title.isEmpty()) title = parser.nextText().take(240)
            "desc" -> if (station.isNotEmpty() && description.isEmpty()) description = parser.nextText().take(1200)
        } else if (parser.eventType == XmlPullParser.END_TAG && parser.name == "programme") {
            if (station.isNotBlank() && title.isNotBlank()) save(station,Programme(start,stop,title,description))
            station = ""
        }
    }
}
