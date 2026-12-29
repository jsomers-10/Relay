package local.relay.iptv.tv

import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import okio.source
import okio.buffer
import org.json.JSONObject
import java.security.KeyStore
import java.util.concurrent.TimeUnit
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

enum class Source(val label: String) { Playlist("M3U / HLS"), Xtream("Xtream Codes"), Direct("Direct stream") }

val http = OkHttpClient.Builder().connectTimeout(10, TimeUnit.SECONDS)
    .readTimeout(15, TimeUnit.SECONDS).followSslRedirects(false).build()

fun streamClient(channel: Channel): OkHttpClient {
    if (channel.transport.isNotEmpty()) throw ImportError("This operation requires HTTP video.")
    return http.newBuilder().addNetworkInterceptor { chain ->
        val request=chain.request().newBuilder()
        channel.headersFor(chain.request().url).forEach { (name,value) -> request.header(name,value) }
        chain.proceed(request.build())
    }.build()
}

private fun wrappingKey(): SecretKey {
    val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
    return store.getKey("catalog", null) as? SecretKey
        ?: KeyGenerator.getInstance("AES", "AndroidKeyStore").apply {
            init(KeyGenParameterSpec.Builder("catalog", KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
        }.generateKey()
}

private fun encrypt(key: SecretKey, data: ByteArray): ByteArray {
    val cipher = Cipher.getInstance("AES/GCM/NoPadding")
    cipher.init(Cipher.ENCRYPT_MODE, key)
    return cipher.iv + cipher.doFinal(data)
}

private fun decrypt(key: SecretKey, data: ByteArray): ByteArray {
    val cipher = Cipher.getInstance("AES/GCM/NoPadding")
    cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, data, 0, 12))
    return cipher.doFinal(data, 12, data.size - 12)
}

data class Shelf(val kind: String = "live", val source: Long = 0, val group: String = "",
    val query: String = "", val collection: String = "", val show: String = "", val folder: Long = 0, val filters: Map<String,String> = emptyMap())
data class Item(val id: Long, val name: String, val group: String, val kind: String, val show: String,
    val season: Int, val episode: Int, val favorite: Boolean, val saved: Boolean, val resume: Long,
    val source: Long, val station: String, val now: String)
data class Listing(val items: List<Item>, val count: Int)
data class Provider(val id: Long, val name: String, val count: Int, val refreshable: Boolean)
data class Programme(val start: Long, val stop: Long, val title: String, val summary: String)

private fun SQLiteDatabase.key(): SecretKey = rawQuery("SELECT data FROM keys", null).use {
    if (it.moveToFirst()) SecretKeySpec(decrypt(wrappingKey(), it.getBlob(0)), "AES")
    else KeyGenerator.getInstance("AES").apply { init(256) }.generateKey().also { key ->
        execSQL("INSERT INTO keys VALUES(?)", arrayOf(encrypt(wrappingKey(), key.encoded)))
    }
}
private fun decode(key: SecretKey, data: ByteArray) = JSONObject(String(decrypt(key,data),Charsets.UTF_8))
private fun encode(key: SecretKey, value: JSONObject) = encrypt(key,value.toString().toByteArray())
private fun JSONObject.channel(id: Long, resume: Long): Channel {
    val headers = getJSONObject("headers")
    val url = address(getString("url"))
    val title = getString("name")
    val group = getString("group")
    val info = if (has("kind")) Info(getString("kind"),optString("station"),optString("show"),
        optInt("season"),optInt("episode"),optString("description"),optString("logo"))
        else classify(title,group,url.encodedPath,emptyMap(),0.0)
    return Channel(title, group, url, headers.keys().asSequence().associateWith { headers.getString(it) },
        getBoolean("hls"),info,id,resume,optString("transport"))
}

internal inline fun <T> SQLiteDatabase.atomic(block: () -> T): T {
    beginTransaction()
    try { return block().also { setTransactionSuccessful() } } finally { endTransaction() }
}

class Catalog(val context: Context) {
    val settings = context.getSharedPreferences("preferences",Context.MODE_PRIVATE)
    private val path = context.noBackupFilesDir.resolve("channels.db")
    internal suspend fun <T> read(block: (SQLiteDatabase) -> T) = withContext(Dispatchers.IO) {
        SQLiteDatabase.openOrCreateDatabase(path,null).use(block)
    }

    suspend fun initialize() = read { db ->
        if (db.version == 0) db.atomic {
            db.execSQL("CREATE TABLE IF NOT EXISTS keys(data BLOB NOT NULL)")
            db.execSQL("CREATE TABLE sources(id INTEGER PRIMARY KEY AUTOINCREMENT,name TEXT,config BLOB)")
            db.execSQL("CREATE TABLE media(id INTEGER PRIMARY KEY AUTOINCREMENT,src INTEGER,name TEXT,category TEXT,kind TEXT,station TEXT,series TEXT,season INTEGER,episode INTEGER,search TEXT,data BLOB,fav INTEGER DEFAULT 0,saved INTEGER DEFAULT 0,seen INTEGER DEFAULT 0,resume INTEGER DEFAULT 0,hidden INTEGER DEFAULT 0)")
            db.execSQL("CREATE INDEX library ON media(kind,src)")
            db.execSQL("CREATE TABLE guide(src INTEGER,station TEXT,start INTEGER,stop INTEGER,title TEXT,summary TEXT)")
            db.execSQL("CREATE INDEX schedule ON guide(src,station,stop)")
            db.execSQL("CREATE TABLE secrets(name TEXT PRIMARY KEY,data BLOB)")
            if (db.rawQuery("SELECT 1 FROM sqlite_master WHERE type='table' AND name='channels'",null).use { it.moveToFirst() }) {
                db.rawQuery("SELECT data FROM channels ORDER BY id",null).use { old ->
                    if (old.count > 0) {
                        db.execSQL("INSERT INTO sources(id,name) VALUES(1,'Imported playlist')")
                        val key = db.key()
                        db.compileStatement(insertSql).use { stmt ->
                            while (old.moveToNext()) insert(stmt,1,key,decode(key,old.getBlob(0)).channel(0,0))
                        }
                    }
                }
                db.execSQL("DROP TABLE channels")
            }
            db.version = 1
        }
        if (db.version == 1) db.atomic {
            db.execSQL("CREATE TABLE jobs(id INTEGER PRIMARY KEY AUTOINCREMENT,src INTEGER,station TEXT,title TEXT,start INTEGER,stop INTEGER,data BLOB,state TEXT,rule INTEGER,UNIQUE(src,station,title,start))")
            db.execSQL("CREATE TABLE rules(id INTEGER PRIMARY KEY AUTOINCREMENT,src INTEGER,station TEXT,title TEXT,UNIQUE(src,station,title))")
            db.execSQL("CREATE TABLE personal(id INTEGER PRIMARY KEY AUTOINCREMENT,name TEXT UNIQUE)")
            db.execSQL("CREATE TABLE members(folder INTEGER,src INTEGER,name TEXT,station TEXT,rank INTEGER,PRIMARY KEY(folder,src,name,station))")
            db.execSQL("ALTER TABLE media ADD COLUMN year INTEGER DEFAULT 0")
            db.execSQL("ALTER TABLE media ADD COLUMN genre TEXT DEFAULT ''")
            db.execSQL("ALTER TABLE media ADD COLUMN language TEXT DEFAULT ''")
            db.execSQL("ALTER TABLE media ADD COLUMN rating REAL DEFAULT 0")
            db.execSQL("ALTER TABLE media ADD COLUMN quality TEXT DEFAULT ''")
            db.version = 2
        }
        db.compileStatement("SELECT count(*) FROM media").use { it.simpleQueryForLong().toInt() }
    }

    private val insertSql = "INSERT INTO media(src,name,category,kind,station,series,season,episode,search,data,year,genre,language,rating,quality) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)"
    private fun insert(stmt: android.database.sqlite.SQLiteStatement, source: Long, key: SecretKey, channel: Channel): Long {
        val info = channel.info
        val row = JSONObject().put("name",channel.name).put("group",channel.group)
            .put("transport",channel.transport).put("url",channel.url.toString()).put("hls",channel.hls).put("headers",JSONObject(channel.headers))
            .put("kind",info.kind).put("station",info.station).put("show",info.show)
            .put("season",info.season).put("episode",info.number).put("description",info.description).put("logo",info.logo)
        stmt.bindLong(1,source)
        val labels = listOf(channel.name,channel.group,info.kind,info.station.lowercase(),info.show)
        labels.forEachIndexed { i,label -> stmt.bindString(i+2, label) }
        stmt.bindLong(7,info.season.toLong())
        stmt.bindLong(8,info.number.toLong())
        stmt.bindString(9,labels.joinToString(" ").lowercase())
        stmt.bindBlob(10,encode(key,row))
        stmt.bindLong(11,info.year.toLong())
        stmt.bindString(12,info.genre)
        stmt.bindString(13,info.language)
        stmt.bindDouble(14,info.rating)
        stmt.bindString(15,info.quality)
        return stmt.executeInsert()
    }

    suspend fun sources() = read { db ->
        db.rawQuery("SELECT s.id,s.name,count(m.id),s.config IS NOT NULL FROM sources s LEFT JOIN media m ON m.src=s.id GROUP BY s.id",null).use {
            buildList { while (it.moveToNext()) add(Provider(it.getLong(0),it.getString(1),it.getInt(2),it.getInt(3)!=0)) }
        }
    }
    private fun offlineIds(db: SQLiteDatabase,id: Long): Set<Long> {
        val files = context.noBackupFilesDir.list().orEmpty().filter { it.endsWith(".mp4") || it.endsWith(".mp4.part") }
            .mapNotNull { it.removePrefix("video-").removeSuffix(".part").removeSuffix(".mp4").toLongOrNull() }
        if(files.isEmpty()) return emptySet()
        return db.rawQuery("SELECT id FROM media WHERE src=? AND id IN ("+files.joinToString()+")",arrayOf(id.toString())).use {
            buildSet { while(it.moveToNext()) add(it.getLong(0)) }
        }
    }
    suspend fun remove(id: Long) = read { db ->
        db.atomic {
            if (offlineIds(db,id).isNotEmpty()) throw ImportError("Remove this playlist’s offline copies first.")
            db.delete("guide","src=?",arrayOf(id.toString()))
            db.delete("media","src=?",arrayOf(id.toString()))
            db.delete("members","src=?",arrayOf(id.toString()))
            db.delete("rules","src=?",arrayOf(id.toString()))
            db.delete("sources","id=?",arrayOf(id.toString()))
        }
    }
    suspend fun rename(id: Long,name: String) = read { db ->
        db.execSQL("UPDATE sources SET name=? WHERE id=?",arrayOf<Any>(name.take(80),id))
    }

    suspend fun groups(source: Long) = read { db ->
        db.rawQuery("SELECT DISTINCT category FROM media WHERE category<>'' AND (?='0' OR src=?) ORDER BY category COLLATE NOCASE",
            arrayOf(source.toString(),source.toString())).use { buildList { while (it.moveToNext()) add(it.getString(0)) } }
    }
    suspend fun list(shelf: Shelf, offset: Int, limit: Int = 50) = read { db ->
        val conditions = mutableListOf(when (shelf.collection) { "Hidden" -> "hidden=1"; "Downloads" -> "1"; else -> "hidden=0" })
        val args = mutableListOf<String>()
        fun match(sql: String, value: String) {
            if (value.isNotEmpty()) { conditions.add(sql); args.add(value) }
        }
        val now = System.currentTimeMillis()
        if (shelf.source > 0) match("src=?",shelf.source.toString())
        match("category=?",shelf.group)
        match("series=?",shelf.show)
        shelf.filters.forEach { (key,value) ->
            require(key in filterFields)
            match(if(key=="rating") "rating>=?" else "$key=?",value)
        }
        val member = "SELECT rank FROM members t WHERE t.folder=${shelf.folder} AND t.src=m.src AND t.name=m.name AND t.station=m.station"
        if(shelf.folder>0) conditions.add("EXISTS ($member)")
        if (shelf.query.isNotBlank()) {
            val search = shelf.query.trim().lowercase()
            conditions.add("(instr(search,?)>0 OR EXISTS (SELECT 1 FROM guide g WHERE g.src=m.src AND g.station=m.station AND g.stop>$now AND instr(lower(g.title),?)>0))")
            args.add(search); args.add(search)
        }
        val order = if(shelf.folder>0) "($member),id" else when (shelf.collection) {
            "Favorites" -> { conditions.add("fav=1"); "id" }
            "Watchlist" -> { conditions.add("saved=1"); "id DESC" }
            "Recent" -> { conditions.add("seen>0"); "seen DESC" }
            "Continue" -> { conditions.add("resume>0"); "seen DESC" }
            "Downloads" -> {
                val ids = context.noBackupFilesDir.list().orEmpty().filter { it.endsWith(".mp4") || it.endsWith(".mp4.part") }
                    .mapNotNull { it.removePrefix("video-").removeSuffix(".part").removeSuffix(".mp4").toLongOrNull() }
                conditions.add("id IN ("+ids.ifEmpty { listOf(-1L) }.joinToString()+")")
                "id"
            }
            "Hidden","Search" -> "id"
            else -> {
                match("kind=?",if (shelf.kind=="guide") "live" else shelf.kind)
                if (shelf.kind == "series") "series COLLATE NOCASE,season,episode,id" else "id"
            }
        }
        val where = conditions.joinToString(" AND ")
        val count = db.rawQuery("SELECT count(*) FROM media m WHERE $where",args.toTypedArray()).use { it.moveToFirst(); it.getInt(0) }
        val programme = if (shelf.query.isBlank()) "start<=$now" else "instr(lower(g.title),?)>0"
        val sqlArgs = if (shelf.query.isBlank()) args else listOf(shelf.query.trim().lowercase())+args
        val sql = """SELECT id,name,category,kind,series,season,episode,fav,saved,resume,src,station,
            (SELECT title FROM guide g WHERE g.src=m.src AND g.station=m.station AND $programme AND stop>$now ORDER BY start LIMIT 1)
            FROM media m WHERE $where ORDER BY $order LIMIT $limit OFFSET $offset"""
        db.rawQuery(sql,sqlArgs.toTypedArray()).use {
            val rows = buildList {
                while (it.moveToNext()) add(Item(it.getLong(0),it.getString(1),it.getString(2),it.getString(3),
                    it.getString(4),it.getInt(5),it.getInt(6),it.getInt(7)==1,it.getInt(8)==1,it.getLong(9),
                    it.getLong(10),it.getString(11),it.getString(12).orEmpty()))
            }
            Listing(rows,count)
        }
    }

    suspend fun channel(id: Long) = read { db ->
        db.rawQuery("SELECT data,resume FROM media WHERE id=?",arrayOf(id.toString())).use {
            check(it.moveToFirst())
            decode(db.key(),it.getBlob(0)).channel(id,it.getLong(1))
        }
    }

    suspend fun toggle(id: Long, field: String) = read { db ->
        require(field in setOf("fav","saved","hidden"))
        db.execSQL("UPDATE media SET $field=1-$field WHERE id=?",arrayOf(id))
    }
    suspend fun progress(id: Long, position: Long) = read { db ->
        db.execSQL("UPDATE media SET seen=?,resume=? WHERE id=?",arrayOf(System.currentTimeMillis(),position,id))
    }
    suspend fun clearHistory() = read { it.execSQL("UPDATE media SET seen=0,resume=0") }

    suspend fun schedule(item: Item) = read { db ->
        db.rawQuery("SELECT start,stop,title,summary FROM guide WHERE src=? AND station=? AND stop>? ORDER BY start LIMIT 200",
            arrayOf(item.source.toString(),item.station,System.currentTimeMillis().toString())).use {
            buildList { while (it.moveToNext()) add(Programme(it.getLong(0),it.getLong(1),it.getString(2),it.getString(3))) }
        }
    }

    private fun config(db: SQLiteDatabase,id: Long): JSONObject = db.rawQuery("SELECT config FROM sources WHERE id=?",arrayOf(id.toString())).use {
        check(it.moveToFirst())
        if (it.isNull(0)) JSONObject() else decode(db.key(),it.getBlob(0))
    }

    suspend fun refresh(id: Long) {
        val source = read { config(it,id) }
        if (!source.has("url")) throw ImportError("Reconnect the original playlist to refresh.")
        import(Source.valueOf(source.getString("type")),source.getString("url"),source.optBoolean("http"),id)
    }

    private fun fetch(link: HttpUrl, allowHttp: Boolean, use: (okio.BufferedSource,HttpUrl) -> Unit) {
        if (!link.isHttps && !allowHttp) throw ImportError("Enable HTTP only for trusted providers.")
        val call = http.newCall(Request.Builder().url(link).build())
        call.timeout().timeout(120,TimeUnit.SECONDS)
        call.execute().use { response ->
            if (!response.isSuccessful) throw ImportError("Provider returned HTTP " + response.code + ".")
            response.body!!.source().unpacked().use { use(it,response.request.url) }
        }
    }

    suspend fun import(type: Source, input: String, allowHttp: Boolean, id: Long = 0): Long {
        val job = currentCoroutineContext()
        return read { db -> db.atomic {
            val key = db.key()
            val source = if (id == 0L) db.compileStatement("INSERT INTO sources(name) VALUES('Playlist')").use { it.executeInsert() } else id
            val offline = if(id>0) offlineIds(db,id) else emptySet()
            val copies = mutableMapOf<HttpUrl,ArrayDeque<Long>>()
            if (offline.isNotEmpty()) {
                db.rawQuery("SELECT id,data FROM media WHERE id IN ("+offline.joinToString()+")",null).use {
                    while(it.moveToNext()) {
                        val url = address(decode(key,it.getBlob(1)).getString("url"))
                        copies.getOrPut(url) { ArrayDeque() }.add(it.getLong(0))
                    }
                }
            }
            val prior = if (id > 0) config(db,id) else JSONObject()
            val config = if (prior.optString("url") == input) prior else {
                db.delete("guide","src=?",arrayOf(source.toString()))
                JSONObject()
            }
            val special=if(type==Source.Direct) transport(input) else ""
            val link = when {
                input.startsWith("content://") -> null
                special.isNotEmpty() -> address("https://stream.invalid/")
                else -> address(input)
            }
            if (link != null && !link.isHttps && !allowHttp) throw ImportError("Enable HTTP only for trusted providers.")
            if (id == 0L) db.execSQL("UPDATE sources SET name=? WHERE id=?",arrayOf<Any>((special.substringBefore(':').uppercase().ifEmpty { link?.host ?: "Local playlist" })+" · "+source,source))
            config.put("url",input).put("http",allowHttp).put("type",type.name)
            if (type == Source.Xtream) config.put("guide",link!!.newBuilder()
                .encodedPath(link.encodedPath.removeSuffix("get.php")+"xmltv.php")
                .removeAllQueryParameters("type").removeAllQueryParameters("output").build().toString())
            db.execSQL("CREATE TEMP TABLE previous AS SELECT name,kind,station,series,season,episode,fav,saved,seen,resume,hidden FROM media WHERE src=? AND (fav+saved+hidden+seen)>0",arrayOf(source))
            db.execSQL("CREATE INDEX temp.matches ON previous(name,kind,station,series,season,episode)")
            db.delete("media","src=?",arrayOf(source.toString()))
            var count = 0
            db.compileStatement(insertSql).use { stmt ->
                fun save(channel: Channel) {
                    job.ensureActive()
                    if ((!channel.url.isHttps || channel.transport.isNotEmpty()) && !allowHttp) throw ImportError("This list contains HTTP streams. Enable HTTP only for trusted providers.")
                    if (channel.url.host == "local.invalid" && channel.transport.isEmpty()) throw ImportError("Local playlists require absolute network addresses.")
                    val row = insert(stmt,source,key,channel)
                    // Keep the offline file attached only to an exact stream URL match.
                    copies[channel.url]?.removeFirstOrNull()?.let { old ->
                        db.execSQL("UPDATE media SET id=? WHERE id=?",arrayOf(old,row))
                    }
                    count++
                }
                fun parse(data: okio.BufferedSource, base: HttpUrl) {
                    if (data.peek().readUtf8LinePrefix().startsWith("<")) readXspf(data,base,::save)
                    else parsePlaylist(data,base,{ if(!config.has("guide")) config.put("guide",it.toString()) },::save)
                }
                when {
                    link == null -> {
                        val stream = context.contentResolver.openInputStream(android.net.Uri.parse(input))
                            ?: throw ImportError("Select the file again.")
                        stream.source().buffer().unpacked().use { parse(it,address("https://local.invalid/")) }
                    }
                    type == Source.Direct -> save(Channel("Direct stream","",link,info=classify("Direct stream","",link.encodedPath,emptyMap(),0.0),transport=special))
                    else -> fetch(link,allowHttp,::parse)
                }
            }
            if (count == 0) throw ImportError("No playable entries.")
            val same = "p.name=media.name AND p.kind=media.kind AND p.station=media.station AND p.series=media.series AND p.season=media.season AND p.episode=media.episode"
            val updates = listOf("fav","saved","seen","resume","hidden").joinToString { "$it=(SELECT $it FROM previous p WHERE $same LIMIT 1)" }
            db.execSQL("UPDATE media SET $updates WHERE src=? AND EXISTS(SELECT 1 FROM previous p WHERE $same)",arrayOf(source))
            if (copies.values.any { it.isNotEmpty() })
                throw ImportError("Changed offline titles. Remove their downloads before replacing the playlist.")
            db.execSQL("UPDATE sources SET config=? WHERE id=?",arrayOf(encode(key,config),source))
            job.ensureActive()
            source
        } }
    }

    suspend fun loadGuide(id: Long, input: String, allowHttp: Boolean): Int {
        val job = currentCoroutineContext()
        return read { db -> db.atomic {
            val config = config(db,id)
            val url = input.ifBlank { config.optString("guide") }
            if (url.isBlank()) throw ImportError("Enter an XMLTV URL.")
            val permitted = allowHttp || (input.isBlank() && config.optBoolean("guideHttp",config.optBoolean("http")))
            val stations = mutableSetOf<String>()
            db.rawQuery("SELECT DISTINCT station FROM media WHERE src=? AND station<>''",arrayOf(id.toString())).use {
                while(it.moveToNext()) stations.add(it.getString(0).lowercase())
            }
            if (stations.isEmpty()) throw ImportError("This playlist has no TV guide IDs.")
            db.delete("guide","src=?",arrayOf(id.toString()))
            var count = 0
            db.compileStatement("INSERT INTO guide VALUES(?,?,?,?,?,?)").use { stmt ->
                fetch(address(url),permitted) { data,_ ->
                    readXmltv(data,stations) { station,program ->
                        job.ensureActive()
                        stmt.bindLong(1,id)
                        stmt.bindString(2,station)
                        stmt.bindLong(3,program.start)
                        stmt.bindLong(4,program.stop)
                        stmt.bindString(5,program.title)
                        stmt.bindString(6,program.summary)
                        stmt.executeInsert()
                        count++
                    }
                }
            }
            if (count == 0) throw ImportError("No current or upcoming programmes matched. Check channel IDs.")
            config.put("guide",url).put("guideHttp",permitted)
            db.execSQL("UPDATE sources SET config=? WHERE id=?",arrayOf(encode(db.key(),config),id))
            job.ensureActive()
            count
        } }.also { scheduleSeries(id) }
    }

    suspend fun recordingChannel(id: Long) = read { db ->
        db.rawQuery("SELECT data FROM jobs WHERE id=?",arrayOf(id.toString())).use {
            check(it.moveToFirst())
            decode(db.key(),it.getBlob(0)).channel(0,0)
        }
    }

    suspend fun credential(): String = read { db ->
        db.rawQuery("SELECT data FROM secrets WHERE name='tmdb'",null).use {
            if (it.moveToFirst()) String(decrypt(db.key(),it.getBlob(0)),Charsets.UTF_8) else ""
        }
    }
    suspend fun saveCredential(token: String) = read { db ->
        if (token.isBlank()) db.delete("secrets","name='tmdb'",null)
        else db.execSQL("INSERT OR REPLACE INTO secrets VALUES('tmdb',?)",arrayOf(encrypt(db.key(),token.toByteArray())))
        Unit
    }
}
