package com.example.veilvault

import android.app.Activity
import android.content.ContentUris
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.view.WindowManager
import androidx.documentfile.provider.DocumentFile
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterFragmentActivity() {
    private val CHANNEL = "com.example.veilvault/security"
    private val DELETE_REQUEST_CODE = 999
    private val FOLDER_PICK_CODE = 888
    private var deleteResult: MethodChannel.Result? = null
    private var folderPickResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "enableFlagSecure" -> {
                    window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    result.success(true)
                }
                "disableFlagSecure" -> {
                    window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    result.success(true)
                }
                "pickFolderAndListFiles" -> {
                    folderPickResult = result
                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                    intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                    startActivityForResult(intent, FOLDER_PICK_CODE)
                }
                "listFilesInFolder" -> {
                    val folderPath = call.argument<String>("folderPath")
                    if (!folderPath.isNullOrEmpty()) {
                        val realPath = resolveToRealPath(folderPath)
                        var folderName = File(realPath).name
                        if (folderName.isEmpty() || folderName == "/") {
                            folderName = "Imported Folder"
                        }
                        val files = listFilesInFolder(folderPath)
                        result.success(mapOf("folderName" to folderName, "files" to files))
                    } else {
                        result.success(emptyMap<String, Any>())
                    }
                }
                "copyContentUriToTemp" -> {
                    val uriStr = call.argument<String>("uri")
                    val destPath = call.argument<String>("destPath")
                    if (uriStr != null && destPath != null) {
                        val success = copyUriToDest(uriStr, destPath)
                        result.success(success)
                    } else {
                        result.success(false)
                    }
                }
                "deleteOriginalFile" -> {
                    val pathOrUri = call.argument<String>("pathOrUri")
                    val fileName = call.argument<String>("fileName")
                    val fileSize = call.argument<Number>("fileSize")?.toLong()

                    if (!pathOrUri.isNullOrEmpty()) {
                        val success = deleteFileOrUri(pathOrUri, fileName, fileSize)
                        result.success(success)
                    } else {
                        result.success(false)
                    }
                }
                "deleteFromGallery" -> {
                    val contentUriStr = call.argument<String>("contentUri")
                    val fileName = call.argument<String>("fileName")
                    val fileSize = call.argument<Number>("fileSize")?.toLong()

                    deleteResult = result
                    val handled = requestGalleryDeletion(contentUriStr, fileName, fileSize)
                    if (!handled) {
                        deleteResult = null
                        result.success(false)
                    }
                }
                else -> {
                    result.notImplemented()
                }
            }
        }
    }

    private fun deleteFileOrUri(pathOrUri: String, fileName: String?, fileSize: Long?): Boolean {
        try {
            if (pathOrUri.startsWith("content://")) {
                val uri = Uri.parse(pathOrUri)
                val docFile = DocumentFile.fromSingleUri(this, uri)
                if (docFile != null && docFile.exists()) {
                    val deleted = docFile.delete()
                    if (deleted) return true
                }
                if (DocumentsContract.isDocumentUri(this, uri)) {
                    val deleted = DocumentsContract.deleteDocument(contentResolver, uri)
                    if (deleted) return true
                }
            }

            val file = File(pathOrUri)
            if (file.exists() && file.isFile) {
                val deleted = file.delete()
                if (deleted) return true
            }

            return requestGalleryDeletion(pathOrUri, fileName, fileSize)
        } catch (e: Exception) {
            e.printStackTrace()
        }
        return false
    }

    private fun copyUriToDest(uriStr: String, destPath: String): Boolean {
        try {
            val uri = Uri.parse(uriStr)
            contentResolver.openInputStream(uri)?.use { input ->
                File(destPath).outputStream().use { output ->
                    input.copyTo(output)
                }
            }
            return true
        } catch (e: Exception) {
            e.printStackTrace()
        }
        return false
    }

    private fun resolveToRealPath(pathOrUri: String): String {
        var p = pathOrUri
        try {
            if (p.startsWith("content://")) {
                val uri = Uri.parse(p)
                if (DocumentsContract.isTreeUri(uri)) {
                    val treeId = DocumentsContract.getTreeDocumentId(uri)
                    if (treeId.startsWith("primary:")) {
                        return "/storage/emulated/0/" + treeId.substringAfter("primary:")
                    }
                } else if (DocumentsContract.isDocumentUri(this, uri)) {
                    val docId = DocumentsContract.getDocumentId(uri)
                    if (docId.startsWith("primary:")) {
                        return "/storage/emulated/0/" + docId.substringAfter("primary:")
                    }
                }
            }
            if (p.contains("/tree/primary:")) {
                return "/storage/emulated/0/" + p.substringAfter("/tree/primary:")
            }
            if (p.contains("primary:")) {
                return "/storage/emulated/0/" + p.substringAfter("primary:")
            }
        } catch (e: Exception) {
            e.printStackTrace()
        }
        return p
    }

    private fun listFilesInFolder(folderPathOrUri: String): List<Map<String, Any>> {
        val fileList = mutableListOf<Map<String, Any>>()
        val seenPaths = mutableSetOf<String>()

        try {
            val realPath = resolveToRealPath(folderPathOrUri)
            var cleanPath = realPath
            if (!cleanPath.endsWith("/")) {
                cleanPath += "/"
            }

            // 1. Query MediaStore Files by realPath DATA LIKE '/storage/emulated/0/...%'
            val queryUri = MediaStore.Files.getContentUri("external")
            val projection = arrayOf(
                MediaStore.MediaColumns._ID,
                MediaStore.MediaColumns.DATA,
                MediaStore.MediaColumns.DISPLAY_NAME,
                MediaStore.MediaColumns.SIZE
            )
            val selection = "${MediaStore.MediaColumns.DATA} LIKE ?"
            val selectionArgs = arrayOf("$cleanPath%")

            contentResolver.query(queryUri, projection, selection, selectionArgs, null)?.use { cursor ->
                val dataIdx = cursor.getColumnIndex(MediaStore.MediaColumns.DATA)
                val nameIdx = cursor.getColumnIndex(MediaStore.MediaColumns.DISPLAY_NAME)
                val sizeIdx = cursor.getColumnIndex(MediaStore.MediaColumns.SIZE)
                val idIdx = cursor.getColumnIndex(MediaStore.MediaColumns._ID)

                while (cursor.moveToNext()) {
                    val path = if (dataIdx != -1) cursor.getString(dataIdx) else null
                    val name = if (nameIdx != -1) cursor.getString(nameIdx) else null
                    val size = if (sizeIdx != -1) cursor.getLong(sizeIdx) else 0L
                    val id = if (idIdx != -1) cursor.getLong(idIdx) else -1L

                    if (!path.isNullOrEmpty()) {
                        val file = File(path)
                        if (file.exists() && file.isFile && !seenPaths.contains(path)) {
                            val fileName = name ?: file.name
                            if (!fileName.startsWith(".")) {
                                seenPaths.add(path)
                                val mediaContentUri = ContentUris.withAppendedId(queryUri, id)
                                val item = mapOf<String, Any>(
                                    "path" to path,
                                    "name" to fileName,
                                    "size" to size,
                                    "contentUri" to mediaContentUri.toString()
                                )
                                fileList.add(item)
                            }
                        }
                    }
                }
            }

            // 2. Direct File walkTopDown on realPath
            val folder = File(realPath)
            if (folder.exists() && folder.isDirectory) {
                folder.walkTopDown().forEach { f ->
                    if (f.isFile && !f.name.startsWith(".") && !seenPaths.contains(f.absolutePath)) {
                        seenPaths.add(f.absolutePath)
                        val item = mapOf<String, Any>(
                            "path" to f.absolutePath,
                            "name" to f.name,
                            "size" to f.length()
                        )
                        fileList.add(item)
                    }
                }
            }

            // 3. SAF Tree DocumentFile fallback
            if (fileList.isEmpty() && folderPathOrUri.startsWith("content://")) {
                val uri = Uri.parse(folderPathOrUri)
                try {
                    val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                    contentResolver.takePersistableUriPermission(uri, flags)
                } catch (_: Exception) {}

                val docDir = DocumentFile.fromTreeUri(this, uri)
                if (docDir != null && docDir.exists()) {
                    scanDocumentDir(docDir, fileList)
                }

                if (fileList.isEmpty()) {
                    val treeDocId = if (DocumentsContract.isTreeUri(uri)) {
                        DocumentsContract.getTreeDocumentId(uri)
                    } else {
                        uri.lastPathSegment ?: ""
                    }
                    if (treeDocId.isNotEmpty()) {
                        scanTreeDocuments(uri, treeDocId, fileList)
                    }
                }
            }
        } catch (e: Exception) {
            e.printStackTrace()
        }
        return fileList
    }

    private fun scanTreeDocuments(treeUri: Uri, docId: String, fileList: MutableList<Map<String, Any>>) {
        try {
            val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, docId)
            val projection = arrayOf(
                DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                DocumentsContract.Document.COLUMN_SIZE,
                DocumentsContract.Document.COLUMN_MIME_TYPE
            )

            contentResolver.query(childrenUri, projection, null, null, null)?.use { cursor ->
                val idIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
                val nameIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                val sizeIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_SIZE)
                val mimeIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE)

                while (cursor.moveToNext()) {
                    val childDocId = if (idIdx != -1) cursor.getString(idIdx) else null
                    val name = if (nameIdx != -1) cursor.getString(nameIdx) else null
                    val size = if (sizeIdx != -1) cursor.getLong(sizeIdx) else 0L
                    val mime = if (mimeIdx != -1) cursor.getString(mimeIdx) else null

                    if (!childDocId.isNullOrEmpty() && !name.isNullOrEmpty() && !name.startsWith(".")) {
                        if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                            scanTreeDocuments(treeUri, childDocId, fileList)
                        } else {
                            val childUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, childDocId)
                            val item = mapOf<String, Any>(
                                "path" to childUri.toString(),
                                "name" to name,
                                "size" to size,
                                "contentUri" to childUri.toString()
                            )
                            fileList.add(item)
                        }
                    }
                }
            }
        } catch (e: Exception) {
            e.printStackTrace()
        }
    }

    private fun scanDocumentDir(dir: DocumentFile, fileList: MutableList<Map<String, Any>>) {
        try {
            val files = dir.listFiles()
            for (f in files) {
                if (f.isDirectory) {
                    scanDocumentDir(f, fileList)
                } else if (f.isFile && f.name?.startsWith(".") == false) {
                    val item = mapOf<String, Any>(
                        "path" to f.uri.toString(),
                        "name" to (f.name ?: "file"),
                        "size" to f.length(),
                        "contentUri" to f.uri.toString()
                    )
                    fileList.add(item)
                }
            }
        } catch (e: Exception) {
            e.printStackTrace()
        }
    }

    private fun requestGalleryDeletion(contentUriStr: String?, fileName: String?, fileSize: Long?): Boolean {
        try {
            var targetUri: Uri? = null

            if (!contentUriStr.isNullOrEmpty()) {
                val parsed = Uri.parse(contentUriStr)
                if (parsed.scheme == "content") {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && DocumentsContract.isDocumentUri(this, parsed)) {
                        val docId = DocumentsContract.getDocumentId(parsed)
                        if (docId.startsWith("image:")) {
                            val id = docId.split(":")[1]
                            targetUri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id.toLong())
                        } else if (docId.startsWith("video:")) {
                            val id = docId.split(":")[1]
                            targetUri = ContentUris.withAppendedId(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, id.toLong())
                        } else {
                            targetUri = MediaStore.getMediaUri(this, parsed) ?: parsed
                        }
                    } else {
                        targetUri = parsed
                    }
                }
            }

            if (targetUri == null && fileName != null) {
                val projection = arrayOf(MediaStore.MediaColumns._ID)
                val selection = "${MediaStore.MediaColumns.DISPLAY_NAME} = ?"
                val selectionArgs = arrayOf(fileName)

                val imageUri = MediaStore.Images.Media.EXTERNAL_CONTENT_URI
                contentResolver.query(imageUri, projection, selection, selectionArgs, null)?.use { c ->
                    if (c.moveToFirst()) {
                        val id = c.getLong(c.getColumnIndexOrThrow(MediaStore.MediaColumns._ID))
                        targetUri = ContentUris.withAppendedId(imageUri, id)
                    }
                }

                if (targetUri == null) {
                    val videoUri = MediaStore.Video.Media.EXTERNAL_CONTENT_URI
                    contentResolver.query(videoUri, projection, selection, selectionArgs, null)?.use { c ->
                        if (c.moveToFirst()) {
                            val id = c.getLong(c.getColumnIndexOrThrow(MediaStore.MediaColumns._ID))
                            targetUri = ContentUris.withAppendedId(videoUri, id)
                        }
                    }
                }
            }

            if (targetUri != null) {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    val pendingIntent = MediaStore.createDeleteRequest(contentResolver, listOf(targetUri!!))
                    startIntentSenderForResult(pendingIntent.intentSender, DELETE_REQUEST_CODE, null, 0, 0, 0)
                    return true
                } else {
                    val rows = contentResolver.delete(targetUri!!, null, null)
                    deleteResult?.success(rows > 0)
                    deleteResult = null
                    return true
                }
            }
        } catch (e: Exception) {
            e.printStackTrace()
        }
        return false
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == DELETE_REQUEST_CODE) {
            deleteResult?.success(resultCode == Activity.RESULT_OK)
            deleteResult = null
        } else if (requestCode == FOLDER_PICK_CODE) {
            if (resultCode == Activity.RESULT_OK && data != null && data.data != null) {
                val treeUri = data.data!!
                try {
                    val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                    contentResolver.takePersistableUriPermission(treeUri, flags)
                } catch (_: Exception) {}

                val fileList = mutableListOf<Map<String, Any>>()
                val docDir = DocumentFile.fromTreeUri(this, treeUri)
                var folderName = docDir?.name ?: ""

                if (folderName.isEmpty() || folderName == "document") {
                    val realPath = resolveToRealPath(treeUri.toString())
                    folderName = File(realPath).name
                }
                if (folderName.isEmpty() || folderName == "/") {
                    folderName = "Imported Folder"
                }

                if (docDir != null && docDir.exists()) {
                    scanDocumentDir(docDir, fileList)
                }

                if (fileList.isEmpty()) {
                    val treeDocId = if (DocumentsContract.isTreeUri(treeUri)) {
                        DocumentsContract.getTreeDocumentId(treeUri)
                    } else {
                        treeUri.lastPathSegment ?: ""
                    }
                    if (treeDocId.isNotEmpty()) {
                        scanTreeDocuments(treeUri, treeDocId, fileList)
                    }
                }

                folderPickResult?.success(mapOf("folderName" to folderName, "files" to fileList))
                folderPickResult = null
            } else {
                folderPickResult?.success(emptyMap<String, Any>())
                folderPickResult = null
            }
        }
    }
}
