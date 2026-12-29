package local.relay.iptv.tv

import java.text.SimpleDateFormat
import java.util.Locale

private val fields = Regex("""([\w-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s,]+))""")
fun attributes(line: String) = fields.findAll(line).associate {
    it.groupValues[1].lowercase() to it.groupValues.drop(2).joinToString("")
}
private val episode = Regex("""(?i)^(.*?)\s*[-. ]*\b(?:s(\d{1,3})[ ._-]*e|(\d{1,3})x)(\d{1,4})\b""")
private val series = Regex("""(?i)\b(series|tv[ ._-]*shows?|seasons?|episode)\b""")
private val movies = Regex("""(?i)\b(movies?|films?|vod|cinema)\b""")

data class Info(val kind: String = "live", val station: String = "", val show: String = "",
    val season: Int = 0, val number: Int = 0, val description: String = "", val logo: String = "",
    val year: Int = 0, val genre: String = "", val language: String = "", val rating: Double = 0.0,
    val quality: String = "")

private val yearPattern = Regex("""\b(?:19|20)\d{2}\b""")
private val qualityPattern = Regex("""(?i)\b(2160p|1080[pi]|720p|480p|4k|uhd|fhd|hd|sd)\b""")
fun classify(title: String, group: String, path: String, attrs: Map<String,String>, duration: Double): Info {
    fun field(vararg names: String) = names.firstNotNullOfOrNull { attrs[it]?.ifBlank { null } }.orEmpty()
    val type = field("type","tvg-type","content-type","media-type","stream-type").lowercase()
    val station = field("tvg-id","channel-id","epg-id")
    val show = field("series-name","series","tvg-series","show","show-title")
    val captured = episode.find(title)?.groupValues
    val season = field("season","season-num","season-number","tvg-season").toIntOrNull()
    val number = field("episode","episode-num","episode-number","tvg-episode").toIntOrNull()
    val episodic = captured != null || season != null || number != null || show.isNotEmpty()
    val location = path.lowercase()
    val ext = location.substringAfterLast('.')
    val kind = when {
        type in listOf("live","channel","radio","tv") || "/live/" in location -> "live"
        station.isNotBlank() && type.isEmpty() && !episodic && ext in listOf("m3u8","ts","mpd") &&
            "/movie/" !in location && "/series/" !in location -> "live"
        episodic || "/series/" in location || series.containsMatchIn("$type $group") -> "series"
        "/movie/" in location || movies.containsMatchIn("$type $group") ||
            ext in listOf("mp4","mkv","avi","mov","m4v","webm") || duration > 0 -> "movie"
        else -> "live"
    }
    return Info(kind, station.take(256),
        if (kind == "series") show.ifBlank { captured?.get(1)?.trim().orEmpty().ifBlank { title } }.take(160) else "",
        season ?: captured?.get(2)?.toIntOrNull() ?: captured?.get(3)?.toIntOrNull() ?: 1,
        number ?: captured?.get(4)?.toIntOrNull() ?: 0, field("description","tvg-description","plot","summary","overview").take(1500),
        field("tvg-logo","logo","poster","cover","tvg-cover"),
        yearPattern.find(field("year","tvg-year","release-date").ifEmpty { title })?.value?.toIntOrNull() ?: 0,
        field("genre","tvg-genre","genres").take(80), field("language","tvg-language","audio-language").take(50),
        field("rating","tvg-rating","imdb-rating").toDoubleOrNull()?.takeIf { it in 0.0..10.0 } ?: 0.0,
        qualityPattern.find(field("resolution","quality").ifBlank { "$title $group" })?.value?.uppercase().orEmpty())
}

class GuideClock {
    private val format = SimpleDateFormat("yyyyMMddHHmmss Z", Locale.US).apply { isLenient = false }
    fun parse(raw: String): Long? {
        val digits = raw.takeWhile { it.isDigit() }
        if (digits.length !in listOf(8,10,12,14)) return null
        val zone = raw.drop(digits.length).trim().ifEmpty { "+0000" }
        return try { format.parse(digits.padEnd(14,'0') + " " + zone)?.time }
        catch (_: java.text.ParseException) { null }
    }
}
