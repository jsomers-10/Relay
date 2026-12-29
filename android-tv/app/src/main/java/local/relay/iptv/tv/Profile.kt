package local.relay.iptv.tv

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.*
import androidx.tv.material3.Text
import kotlinx.coroutines.*
import okio.buffer
import okio.source
import org.json.JSONArray
import org.json.JSONObject

private val switches = setOf("resume","next","history","captions","stats","directory","preview")
private val numbers = mapOf("dvr" to setOf(0,5,15,30,60,90,120),"accent" to (0..3).toSet(),"ratio" to (0..2).toSet())

private suspend fun Catalog.transfer(uri: Uri, importing: Boolean): String = read { db ->
    val resolver=context.contentResolver
    if(!importing) {
        val settingsJson=JSONObject()
        settings.all.forEach { (key,value) -> if (key in switches || key in numbers) settingsJson.put(key,value) }
        val rows=JSONArray()
        db.rawQuery("""SELECT s.name,m.name,m.station,kind,fav,saved,hidden,seen,resume
            FROM media m JOIN sources s ON s.id=m.src WHERE fav+saved+hidden+seen>0""",null).use {
            while(it.moveToNext()) {
                val row=JSONArray()
                for(i in 0..3) row.put(it.getString(i))
                for(i in 4..8) row.put(it.getLong(i))
                rows.put(row)
            }
        }
        val groups=JSONArray()
        db.rawQuery("""SELECT p.name,s.name,t.name,t.station,t.rank FROM members t JOIN personal p ON t.folder=p.id
            JOIN sources s ON s.id=t.src ORDER BY t.rank""",null).use {
            while(it.moveToNext()) {
                val group=JSONArray()
                for(i in 0..3) group.put(it.getString(i))
                groups.put(group.put(it.getLong(4)))
            }
        }
        val bytes=JSONObject().put("version",1).put("settings",settingsJson)
            .put("titles",rows).put("groups",groups).toString().toByteArray()
        require(bytes.size<8*1024*1024)
        requireNotNull(resolver.openOutputStream(uri)).use { it.write(bytes) }
        "Profile saved"
    } else {
        val root=requireNotNull(resolver.openInputStream(uri)).source().buffer().use {
            require(!it.request(8L*1024*1024))
            JSONObject(it.readUtf8())
        }
        require(root.getInt("version")==1)
        val prefs=root.getJSONObject("settings")
        val edit=settings.edit()
        for(key in switches) if(prefs.has(key)) edit.putBoolean(key,prefs.getBoolean(key))
        for((key,allowed) in numbers) if(prefs.has(key)) {
            val n=prefs.getInt(key)
            require(n in allowed)
            edit.putInt(key,n)
        }
        var matched=0
        db.atomic {
            val rows=root.getJSONArray("titles")
            db.compileStatement("""UPDATE media SET fav=?,saved=?,hidden=?,seen=?,resume=?
                WHERE src=(SELECT id FROM sources WHERE name=? LIMIT 1) AND name=? AND station=? AND kind=?""").use { stmt ->
                for(i in 0 until rows.length()) {
                    val row=rows.getJSONArray(i)
                    for(j in 0..4) {
                        val value=row.getLong(j+4)
                        require(value>=0 && (j>2 || value<=1))
                        stmt.bindLong(j+1,value)
                    }
                    for(j in 0..3) stmt.bindString(j+6,row.getString(j))
                    matched+=stmt.executeUpdateDelete()
                }
            }
            val groups=root.getJSONArray("groups")
            for(i in 0 until groups.length()) {
                val row=groups.getJSONArray(i)
                val name=row.getString(0)
                require(name.length in 1..70)
                db.execSQL("INSERT OR IGNORE INTO personal(name) VALUES(?)",arrayOf(name))
                db.execSQL("""INSERT OR REPLACE INTO members SELECT p.id,s.id,?,?,? FROM personal p,sources s
                    WHERE p.name=? AND s.name=?""", arrayOf<Any>(row.getString(2),row.getString(3),row.getLong(4),name,row.getString(1)))
            }
        }
        edit.apply()
        "Restored $matched titles. Reopen Settings to refresh preferences."
    }
}

@Composable
fun Profile(catalog: Catalog) {
    var message by remember { mutableStateOf("") }
    val scope=rememberCoroutineScope()
    fun handle(uri: Uri?, importing: Boolean) {
        if(uri!=null) scope.launch {
            message=try { catalog.transfer(uri,importing) }
            catch(e: CancellationException) { throw e }
            catch(_: Exception) { "Check the file, format and available space." }
        }
    }
    val save=rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/json")) { handle(it,false) }
    val load=rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { handle(it,true) }
    val folder=rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        if(uri!=null) try {
            catalog.context.contentResolver.takePersistableUriPermission(uri,Intent.FLAG_GRANT_READ_URI_PERMISSION)
            catalog.settings.edit().putString("logos",uri.toString()).apply()
            message="Logo folder selected"
        } catch(_: SecurityException) { message="Folder access denied" }
    }
    fun pick(block: () -> Unit) {
        try { block() } catch(_: ActivityNotFoundException) { message="No TV document picker installed." }
    }
    Action("Choose channel logo folder") { pick { folder.launch(null) } }
    Action("Export profile") { pick { save.launch("Relay-profile.json") } }
    Action("Merge profile from file") { pick { load.launch(arrayOf("application/json")) } }
    Text(message.ifEmpty { "Includes settings, groups and viewing history. Import your playlists first using matching names." },color=ink)
}

suspend fun Catalog.localArtwork(item: Item): Uri? = withContext(Dispatchers.IO) {
    settings.getString("logo-${item.source}-${item.name}",null)?.let { return@withContext Uri.parse(it) }
    val tree=Uri.parse(settings.getString("logos",null) ?: return@withContext null)
    val list=DocumentsContract.buildChildDocumentsUriUsingTree(tree,DocumentsContract.getTreeDocumentId(tree))
    val columns=arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID,DocumentsContract.Document.COLUMN_DISPLAY_NAME)
    context.contentResolver.query(list,columns,null,null,null)?.use {
        while(it.moveToNext()) {
            val name=it.getString(1).orEmpty().substringBeforeLast('.')
            if(name.equals(item.name,true) || (item.station.isNotEmpty() && name.equals(item.station,true)))
                return@withContext DocumentsContract.buildDocumentUriUsingTree(tree,it.getString(0))
        }
    }
    null
}
