package local.relay.iptv.tv

import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okio.BufferedSource
import okio.GzipSource
import okio.buffer
import java.io.IOException
import java.net.URLDecoder

class ImportError(val reason: String) : IOException(reason)

class Channel(
    val name: String,
    val group: String,
    val url: HttpUrl,
    val headers: Map<String, String> = emptyMap(),
    val hls: Boolean = false,
    val info: Info = Info(),
    val id: Long = 0,
    val resume: Long = 0,
    val transport: String = ""
) {
    fun headersFor(target: HttpUrl): Map<String, String> {
        if (url.isHttps && !target.isHttps) throw IOException("Insecure stream redirect")
        return if (target.host == url.host && target.port == url.port && target.scheme == url.scheme)
            headers else emptyMap()
    }
}

fun transport(input: String): String {
    val scheme=input.substringBefore(':').lowercase()
    if (scheme !in setOf("rtsp","udp","rtmp","rtmps","rtp","srt","rtsps")) return ""
    val uri=try { java.net.URI(input) } catch (_: java.net.URISyntaxException) { throw ImportError("Invalid stream address.") }
    if (uri.host.isNullOrBlank() || uri.port>65535 || uri.port==0 ||
        (scheme in setOf("udp","rtp","srt") && uri.port<1)) throw ImportError("Invalid stream host or port.")
    return input
}

fun address(input: String): HttpUrl {
    val url = input.trim().toHttpUrlOrNull()
    if (url == null || url.username.isNotEmpty() || url.password.isNotEmpty())
        throw ImportError("Enter an HTTP or HTTPS address without embedded login details.")
    return url
}

fun xtream(server: String, username: String, password: String): HttpUrl {
    if (username.isBlank() || password.isEmpty() || server.any { it.isWhitespace() || it in "\\|" })
        throw ImportError("Check the server, username and password.")
    val url = address(if ("://" in server) server else "https://$server")
    if (url.query != null || url.fragment != null) throw ImportError("Enter only the server and port or path.")
    val path = url.encodedPath.trimEnd('/')
    return url.newBuilder().encodedPath(if (path.endsWith("/get.php")) path else "$path/get.php")
        .addQueryParameter("username", username).addQueryParameter("password", password)
        .addQueryParameter("type", "m3u_plus").addQueryParameter("output", "ts").build()
}

private val hlsTags = setOf("#EXT-X-STREAM-INF", "#EXT-X-TARGETDURATION", "#EXT-X-MEDIA-SEQUENCE",
    "#EXT-X-I-FRAME-STREAM-INF", "#EXT-X-PART-INF", "#EXT-X-PLAYLIST-TYPE")

private fun MutableMap<String, String>.header(pair: String) {
    val key = when (pair.substringBefore('=').lowercase()) {
        "user-agent", "http-user-agent" -> "User-Agent"
        "referer", "referrer", "http-referrer", "http-referer" -> "Referer"
        "origin" -> "Origin"
        "authorization" -> "Authorization"
        "cookie" -> "Cookie"
        else -> return
    }
    val value = pair.substringAfter('=', "")
    if (value.isBlank() || value.any { it.code !in 32..126 }) throw ImportError("Invalid stream header.")
    this[key] = value
}

fun BufferedSource.unpacked(): BufferedSource =
    if (request(2) && buffer[0] == 0x1f.toByte() && buffer[1] == 0x8b.toByte())
        GzipSource(this).buffer() else this

fun parsePlaylist(source: BufferedSource, base: HttpUrl, add: (Channel) -> Unit) =
    parsePlaylist(source, base, {}, add)

fun parsePlaylist(source: BufferedSource, base: HttpUrl, guide: (HttpUrl) -> Unit, add: (Channel) -> Unit) {
    var attrs = emptyMap<String, String>()
    var duration = 0.0
    var title = ""
    var group = ""
    var pending = false
    var extended = false
    var count = 0
    var headers = mutableMapOf<String, String>()
    while (!source.exhausted()) {
        val end = source.indexOf(10, 0, 65537)
        if (end < 0 && source.buffer.size > 65536) throw ImportError("Playlist line is too long.")
        val line = source.readUtf8Line()!!.trim().removePrefix("\uFEFF")
        if (line.isEmpty()) continue
        val tag = line.substringBefore(':').substringBefore(' ').uppercase()
        when {
            tag == "#EXTM3U" -> {
                extended = true
                val header = attributes(line)
                val link = header["x-tvg-url"] ?: header["url-tvg"] ?: header["tvg-url"]
                link?.substringBefore(',')?.takeIf { it.isNotBlank() }?.let { base.resolve(it)?.let(guide) }
            }
            tag in hlsTags && count == 0 -> {
                add(Channel("Live stream", "", base, hls = true))
                return
            }
            tag == "#EXTINF" -> {
                if (pending) throw ImportError("Missing channel address.")
                pending = true
                var quote: Char? = null
                val comma = line.indexOfFirst {
                    if (it == quote) quote = null else if (quote == null && (it == '"' || it == '\'')) quote = it
                    it == ',' && quote == null
                }
                if (comma < 0) throw ImportError("Invalid channel information.")
                title = line.substring(comma + 1).trim()
                attrs = attributes(line.take(comma))
                duration = line.substringAfter(':').substringBefore(' ').substringBefore(',').toDoubleOrNull() ?: 0.0
                group = attrs["group-title"].orEmpty()
            }
            tag == "#EXTGRP" -> group = line.substringAfter(':').trim()
            tag == "#EXTVLCOPT" -> headers.header(line.substringAfter(':'))
            line.startsWith('#') -> continue
            else -> {
                val path = line.substringBefore('|').removePrefix("vlc://").removePrefix("hls://")
                if (path.isBlank() || path.first() in "<{[" ||
                    ("://" !in path && (!extended && title.isEmpty() || path.contains(' ') && title.isEmpty())))
                    throw ImportError("Expected an M3U playlist or HLS manifest.")
                pending = false
                val special = transport(path)
                val url = if(special.isNotEmpty()) base else base.resolve(path) ?: throw ImportError("Unsupported stream address.")
                if (url.username.isNotEmpty() || url.password.isNotEmpty()) throw ImportError("Invalid stream login.")
                if ('|' in line) line.substringAfter('|').split('&').forEach {
                    headers.header(URLDecoder.decode(it, "UTF-8"))
                }
                count++
                add(Channel(title.ifBlank { "Channel $count" }.take(160), group.take(100), url, headers,
                    info = classify(title, group, url.encodedPath, attrs, duration), transport=special))
                attrs = emptyMap()
                duration = 0.0
                title = ""
                group = ""
                headers = mutableMapOf()
            }
        }
    }
    if (pending) throw ImportError("Missing channel address.")
    if (count == 0) throw ImportError("No playable channels found.")
}
