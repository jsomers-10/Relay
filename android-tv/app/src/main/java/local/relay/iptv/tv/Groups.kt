package local.relay.iptv.tv

import androidx.compose.runtime.*
import androidx.tv.material3.Text
import kotlinx.coroutines.launch

val filterFields = mapOf("year" to "Year","genre" to "Genre","language" to "Language",
    "rating" to "Minimum rating","quality" to "Resolution")

private suspend fun Catalog.folders() = read { db ->
    db.rawQuery("SELECT id,name FROM personal ORDER BY name COLLATE NOCASE",null).use {
        buildList { while(it.moveToNext()) add(it.getLong(0) to it.getString(1)) }
    }
}

private suspend fun Catalog.membership(item: Item,folder: Long,move: Int = 0) = read { db ->
    db.atomic {
        val where="folder=? AND src=? AND name=? AND station=?"
        val key=arrayOf(folder.toString(),item.source.toString(),item.name,item.station)
        val rank=db.rawQuery("SELECT rank FROM members WHERE $where",key).use { if(it.moveToFirst()) it.getLong(0) else null }
        if (rank==null) {
            db.execSQL("INSERT INTO members SELECT ?,?,?,?,coalesce(max(rank),0)+1 FROM members WHERE folder=?",
                arrayOf<Any>(folder,item.source,item.name,item.station,folder))
        } else if (move==0) db.delete("members",where,key)
        else {
            val order=if(move<0) "< ? ORDER BY rank DESC" else "> ? ORDER BY rank"
            val next=db.rawQuery("SELECT rank FROM members WHERE folder=? AND rank $order LIMIT 1",
                arrayOf(folder.toString(),rank.toString())).use { if(it.moveToFirst()) it.getLong(0) else null }
            if (next!=null) db.execSQL("UPDATE members SET rank=CASE rank WHEN ? THEN ? ELSE ? END WHERE folder=? AND rank IN (?,?)",
                arrayOf(rank,next,rank,folder,rank,next))
        }
    }
}

@Composable
fun Groups(catalog: Catalog,shelf: Shelf,item: Item?,back: () -> Unit,select: (Shelf) -> Unit) {
    val scope=rememberCoroutineScope()
    var folders by remember { mutableStateOf(emptyList<Pair<Long,String>>()) }
    var groups by remember { mutableStateOf(emptyList<String>()) }
    var values by remember { mutableStateOf(emptyList<String>()) }
    var field by remember { mutableStateOf("") }
    var name by remember { mutableStateOf("") }
    var create by remember { mutableStateOf(false) }
    var filters by remember { mutableStateOf(shelf.filters) }
    var confirm by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf("") }
    fun change(task: suspend () -> Unit) {
        scope.launch {
            try { task() } catch (_: android.database.sqlite.SQLiteException) { message="Could not update group" }
        }
    }
    LaunchedEffect(Unit) {
        folders=catalog.folders()
        if(item==null) groups=catalog.groups(shelf.source)
    }
    fun personal(id: Long,label: String) {
        change {
            if(item!=null) catalog.membership(item,id)
            select(Shelf(kind="",folder=id,collection=label))
        }
    }
    if(create) {
        Panel("New group",{ create=false }) { first ->
            Entry("Group name",name,first) { name=it.take(70) }
            Action("Create") {
                val title=name.trim()
                if(title.isNotEmpty()) change {
                    val id=catalog.read { db ->
                        db.compileStatement("INSERT OR IGNORE INTO personal(name) VALUES(?)").use {
                            it.bindString(1,title)
                            it.executeInsert()
                        }
                    }
                    if(id>0) personal(id,title) else message="Name already used"
                }
            }
            Text(message,color=accent)
        }
    } else if(field.isNotBlank()) {
        key(field) {
            Choices(filterFields.getValue(field),listOf("Any")+values,{field=""}) { i ->
                filters=if(i==0) filters-field else filters+(field to values[i-1])
                field=""
            }
        }
    } else if(item!=null) {
        Panel("Add to or remove from group",back) { first ->
            Action("New group",first) { create=true }
            if(shelf.folder>0) for(delta in listOf(-1,1)) {
                Action(if(delta<0) "Move up" else "Move down") {
                    change { catalog.membership(item,shelf.folder,delta); select(shelf) }
                }
            }
            folders.forEach { (id,title) -> Action(title) { personal(id,title) } }
            Text(message,color=accent)
        }
    } else {
        val custom=folders.map { "My group · "+it.second }
        val filterNames=filterFields.map { (key,label) -> label+" · "+(filters[key]?:"Any") }
        val entries=listOf("Apply filters","All groups · Clear filters","New group")+
            (if(shelf.folder>0) listOf(if(confirm) "Confirm deletion" else "Delete this group") else emptyList())
        Choices("Groups and filters",entries+filterNames+custom+groups,back) { index ->
            val fi=index-entries.size
            val gi=fi-filterNames.size
            when {
                index==0 -> select(shelf.copy(filters=filters))
                index==1 -> select(Shelf(kind=shelf.kind,source=shelf.source))
                index==2 -> create=true
                fi<0 -> if(!confirm) confirm=true else change {
                    catalog.read { db -> db.atomic {
                        db.delete("members","folder=?",arrayOf(shelf.folder.toString()))
                        db.delete("personal","id=?",arrayOf(shelf.folder.toString()))
                    } }
                    select(Shelf(kind=""))
                }
                gi<0 -> change {
                    val key=filterFields.keys.elementAt(fi)
                    values=if(key=="rating") (1..10).map { it.toString() } else catalog.read { db ->
                        db.rawQuery("SELECT DISTINCT $key FROM media WHERE $key<>'' AND $key<>0 ORDER BY $key",null).use {
                            buildList { while(it.moveToNext()) add(it.getString(0)) }
                        }
                    }
                    field=key
                }
                gi<custom.size -> personal(folders[gi].first,folders[gi].second)
                else -> select(Shelf(kind=shelf.kind,source=shelf.source,group=groups[gi-custom.size],filters=filters))
            }
        }
    }
}
