package com.example.veilvault

import android.content.ContentResolver
import android.content.Intent
import android.net.Uri
import android.os.CancellationSignal
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import org.json.JSONObject
import java.io.File
import java.util.ArrayDeque

/** One picker session. The private line index keeps large trees off the platform channel. */
internal class ImportSource(private val resolver: ContentResolver, private val selection: Intent) {
    val resumeDeadline = android.os.SystemClock.elapsedRealtime() + 86_400_000L
    private val stop = CancellationSignal()
    @Volatile private var found = 0
    @Volatile private var folders = 0
    @Volatile private var copied = 0L
    @Volatile private var unreadable = 0
    private var directory: File? = null

    fun progress() = mapOf("count" to found, "folders" to folders, "bytes" to copied, "unreadable" to unreadable)
    fun persistableTree() = treeUri()?.takeIf {
        selection.flags and Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION != 0 &&
            selection.flags and Intent.FLAG_GRANT_READ_URI_PERMISSION != 0
    }

    fun treeUri() = selection.data?.takeIf {
        it.scheme == "content" && DocumentsContract.isTreeUri(it)
    }

    fun cancel() = stop.cancel()

    fun scan(root: File, tree: Boolean, includeHidden: Boolean): Map<String, Any> {
        directory = root
        var title = "Imported Folder"
        var skippedHidden = 0
        var parent = 0
        var knownBytes = 0L
        var unknownSizes = false
        val selectionKey = java.security.MessageDigest.getInstance("SHA-256")
        if (tree) selectionKey.update(requireNotNull(selection.data).toString().toByteArray())
        val columns = arrayOf(Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME,
            Document.COLUMN_SIZE, Document.COLUMN_MIME_TYPE)
        File(root, "selection.jsonl").bufferedWriter().use { output ->
            fun emit(uri: Uri, name: String, size: Long) {
                require(uri.scheme == "content")
                output.write(JSONObject().put("uri", uri.toString()).put("name", name).put("size", size).put("parent", parent).toString())
                output.newLine()
                if (!tree) {
                    selectionKey.update(uri.toString().toByteArray())
                    selectionKey.update(0.toByte())
                }
                if (size < 0) unknownSizes = true else knownBytes += size
                found++
            }
            if (tree) {
                val base = requireNotNull(selection.data)
                val rootId = DocumentsContract.getTreeDocumentId(base)
                val doc = DocumentsContract.buildDocumentUriUsingTree(base, rootId)
                resolver.query(doc, arrayOf(Document.COLUMN_DISPLAY_NAME), null, null, null, stop)?.use {
                    if (it.moveToFirst()) title = it.getString(0)?.takeIf { name -> name.isNotBlank() } ?: title
                }
                val pending = ArrayDeque<Pair<String, Int>>()
                val seen = hashSetOf<String>()
                pending.add(rootId to 0)
                seen.add(rootId)
                while (pending.isNotEmpty()) {
                    stop.throwIfCanceled()
                    val (id, index) = pending.removeLast()
                    parent = index
                    folders++
                    val children = DocumentsContract.buildChildDocumentsUriUsingTree(base, id)
                    try {
                        val rows = resolver.query(children, columns, null, null, null, stop)
                        if (rows == null) { unreadable++; continue }
                        rows.use { cursor ->
                            while (cursor.moveToNext()) {
                                stop.throwIfCanceled()
                                val child = cursor.getString(0)
                                val name = cursor.getString(1)
                                if (child.isNullOrBlank() || name.isNullOrBlank()) { unreadable++; continue }
                                if (!includeHidden && name.startsWith(".")) { skippedHidden++; continue }
                                if (cursor.getString(3) == Document.MIME_TYPE_DIR) {
                                    if (!seen.add(child)) continue
                                    val folder = seen.size - 1
                                    output.write(JSONObject().put("folder", folder)
                                        .put("parent", parent).put("name", name).put("document", child).toString())
                                    output.newLine()
                                    pending.add(child to folder)
                                } else {
                                    emit(DocumentsContract.buildDocumentUriUsingTree(base, child), name,
                                        if (cursor.isNull(2)) -1L else cursor.getLong(2))
                                }
                            }
                            if (cursor.extras.getBoolean(DocumentsContract.EXTRA_LOADING)) unreadable++
                        }
                    } catch (_: SecurityException) { unreadable++ }
                }
            } else {
                val clip = selection.clipData
                for (i in 0 until (clip?.itemCount ?: 1)) {
                    stop.throwIfCanceled()
                    val uri = clip?.getItemAt(i)?.uri ?: selection.data
                    if (uri == null || uri.scheme != "content") { unreadable++; continue }
                    val details = try {
                        resolver.query(uri, arrayOf(Document.COLUMN_DISPLAY_NAME, Document.COLUMN_SIZE),
                            null, null, null, stop)?.use {
                            if (it.moveToFirst()) it.getString(0) to (if (it.isNull(1)) -1L else it.getLong(1)) else null
                        }
                    } catch (_: SecurityException) { null }
                    if (details?.first.isNullOrBlank()) { unreadable++; continue }
                    emit(uri, details!!.first, details.second)
                }
            }
        }
        return mapOf("selection" to android.util.Base64.encodeToString(selectionKey.digest(), android.util.Base64.NO_WRAP),
            "totalBytes" to if (unknownSizes) -1L else knownBytes, "name" to title, "skippedHidden" to skippedHidden, "count" to found, "unreadable" to unreadable)
    }

    fun stage(uri: Uri, expected: Long, slot: Int): Map<String, Any> {
        val digest = java.security.MessageDigest.getInstance("SHA-256")
        stop.throwIfCanceled()
        require(uri.scheme == "content")
        val root = requireNotNull(directory)
        require(slot in 0..1)
        val file = File(root, "input$slot")
        copied = 0L
        if (expected > 0 && expected > (root.usableSpace - 1048576) / 2) {
            throw java.io.IOException("Insufficient space")
        }
        requireNotNull(resolver.openInputStream(uri)).use { input ->
            file.outputStream().buffered().use { output ->
                val buffer = ByteArray(128 * 1024)
                while (true) {
                    stop.throwIfCanceled()
                    val n = input.read(buffer)
                    if (n < 0) break
                    digest.update(buffer, 0, n)
                    output.write(buffer, 0, n)
                    copied += n
                }
            }
        }
        check(copied > 0 && (expected < 0 || copied == expected)) { "Incomplete input" }
        return mapOf("length" to copied, "digest" to digest.digest())
    }
}
