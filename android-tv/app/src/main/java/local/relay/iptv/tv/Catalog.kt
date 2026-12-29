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

class Catalog(private val context: Context) {
    private fun open() = SQLiteDatabase.openOrCreateDatabase(context.noBackupFilesDir.resolve("channels.db"), null)
        .apply {
            execSQL("CREATE TABLE IF NOT EXISTS channels(id INTEGER PRIMARY KEY, data BLOB NOT NULL)")
            execSQL("CREATE TABLE IF NOT EXISTS keys(data BLOB NOT NULL)")
        }

    suspend fun size() = withContext(Dispatchers.IO) {
        open().use { db -> db.compileStatement("SELECT count(*) FROM channels").use { it.simpleQueryForLong().toInt() } }
    }

    suspend fun page(start: Int, limit: Int) = withContext(Dispatchers.IO) {
        open().use { db ->
            val key = db.rawQuery("SELECT data FROM keys", null).use {
                check(it.moveToFirst())
                SecretKeySpec(decrypt(wrappingKey(), it.getBlob(0)), "AES")
            }
            db.rawQuery("SELECT data FROM channels WHERE id > ? ORDER BY id LIMIT ?",
                arrayOf(start.toString(), limit.toString())).use { cursor ->
                buildList {
                    while (cursor.moveToNext()) {
                        val row = JSONObject(String(decrypt(key, cursor.getBlob(0)), Charsets.UTF_8))
                        val headers = row.getJSONObject("headers")
                        add(Channel(row.getString("name"), row.getString("group"), address(row.getString("url")),
                            headers.keys().asSequence().associateWith { headers.getString(it) }, row.getBoolean("hls")))
                    }
                }
            }
        }
    }

    suspend fun replace(type: Source, url: HttpUrl, allowHttp: Boolean) = withContext(Dispatchers.IO) {
        val job = currentCoroutineContext()
        fun checkProtocol(link: HttpUrl) {
            if (!link.isHttps && !allowHttp) throw ImportError("This source uses HTTP. Allow HTTP only for trusted providers.")
        }
        checkProtocol(url)
        val key = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
        var count = 0
        open().use { db ->
            db.beginTransaction()
            try {
                db.delete("channels", null, null)
                db.delete("keys", null, null)
                db.execSQL("INSERT INTO keys VALUES(?)", arrayOf(encrypt(wrappingKey(), key.encoded)))
                db.compileStatement("INSERT INTO channels(data) VALUES(?)").use { insert ->
                    fun save(channel: Channel) {
                        job.ensureActive()
                        checkProtocol(channel.url)
                        val row = JSONObject().put("name", channel.name).put("group", channel.group)
                            .put("url", channel.url.toString()).put("hls", channel.hls)
                            .put("headers", JSONObject(channel.headers))
                        insert.bindBlob(1, encrypt(key, row.toString().toByteArray()))
                        insert.executeInsert()
                        count++
                    }
                    if (type == Source.Direct) save(Channel("Direct stream", "", url))
                    else {
                        val call = http.newCall(Request.Builder().url(url).build())
                        call.timeout().timeout(90, TimeUnit.SECONDS)
                        call.execute().use { response ->
                            if (!response.isSuccessful) throw ImportError("Provider returned HTTP " + response.code + ". Check your source.")
                            response.body!!.source().unpacked().use {
                                parsePlaylist(it, response.request.url, ::save)
                            }
                        }
                    }
                }
                job.ensureActive()
                db.setTransactionSuccessful()
            } finally {
                db.endTransaction()
            }
        }
        count
    }
}
