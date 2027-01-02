package com.example.veilvault

import android.app.Activity
import android.content.ContentUris
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterFragmentActivity() {
    private val notices = NoticeBridge(this)
    private val biometric by lazy { BiometricVault(this) }
    private val CHANNEL = "com.example.veilvault/security"
    private var exportRequest: Pair<File, MethodChannel.Result>? = null
    private val DELETE_REQUEST_CODE = 999
    private val FOLDER_PICK_CODE = 888
    private var deleteResult: MethodChannel.Result? = null
    private var folderPickResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        notices.attach(flutterEngine.dartExecutor.binaryMessenger)
        val access = CopyAccess(applicationContext)
        CopyAccess.executor.execute { runCatching { access.expire() } }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "readPdfPage" -> {
                    val path = call.argument<String>("path")
                    val pageNumber = call.argument<Int>("page") ?: 0
                    Thread {
                        try {
                            val source = File(requireNotNull(path)).canonicalFile
                            require(source.path.startsWith(cacheDir.canonicalPath + File.separator))
                            val pageData = android.os.ParcelFileDescriptor.open(source, android.os.ParcelFileDescriptor.MODE_READ_ONLY).use { descriptor ->
                                android.graphics.pdf.PdfRenderer(descriptor).use { reader ->
                                    reader.openPage(pageNumber).use { page ->
                                        val scale = 1800.0 / maxOf(page.width, page.height)
                                        val image = android.graphics.Bitmap.createBitmap(
                                            (page.width * scale).toInt().coerceAtLeast(1),
                                            (page.height * scale).toInt().coerceAtLeast(1),
                                            android.graphics.Bitmap.Config.ARGB_8888)
                                        try {
                                            image.eraseColor(android.graphics.Color.WHITE)
                                            page.render(image, null, null, android.graphics.pdf.PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                                            val bytes = java.io.ByteArrayOutputStream()
                                            image.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, bytes)
                                            mapOf("count" to reader.pageCount, "bytes" to bytes.toByteArray())
                                        } finally { image.recycle() }
                                    }
                                }
                            }
                            runOnUiThread { result.success(pageData) }
                        } catch (_: Exception) {
                            runOnUiThread { result.error("PDF", "Document unavailable", null) }
                        }
                    }.start()
                }
                "appVersion" -> result.success(packageManager.getPackageInfo(packageName, 0).versionName)
                "openReleases" -> {
                    try {
                        startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://github.com/0328-abdul/veilvault/releases")))
                        result.success(true)
                    } catch (_: android.content.ActivityNotFoundException) { result.success(false) }
                }
                "strongBiometrics" -> result.success(
                    androidx.biometric.BiometricManager.from(this).canAuthenticate(
                        androidx.biometric.BiometricManager.Authenticators.BIOMETRIC_STRONG
                    ) == androidx.biometric.BiometricManager.BIOMETRIC_SUCCESS
                )
                "wrap" -> biometric.prompt(call.argument<String>("password"), null, result)
                "unwrap" -> biometric.prompt(null, call.argument<String>("wrapped"), result)
                "forget" -> { biometric.clear(); result.success(true) }
                "backupConditions" -> {
                    val manager = getSystemService(android.net.ConnectivityManager::class.java)
                    val network = manager.getNetworkCapabilities(manager.activeNetwork)
                    val wifi = network?.hasTransport(android.net.NetworkCapabilities.TRANSPORT_WIFI) == true
                    val charging = getSystemService(android.os.BatteryManager::class.java).isCharging
                    result.success(mapOf("wifi" to wifi, "charging" to charging))
                }
                "queueStatus" -> result.success(BackupWorker.status(this))
                "cancelQueue" -> {
                    Thread {
                        try {
                            BackupWorker.cancel(this)
                            runOnUiThread { result.success(null) }
                        } catch (_: Exception) {
                            runOnUiThread { result.error("QUEUE", "Could not cancel backup", null) }
                        }
                    }.start()
                }
                "queueBackup" -> {
                    val owner = call.argument<String>("account").orEmpty()
                    val count = call.argument<Int>("count") ?: 0
                    val source = call.argument<String>("path").orEmpty()
                    val wifi = call.argument<Boolean>("wifi") == true
                    val charging = call.argument<Boolean>("charging") == true
                    Thread {
                        try {
                            BackupWorker.enqueue(this, owner, count, source, wifi, charging)
                            runOnUiThread { result.success(null) }
                        } catch (_: Exception) {
                            runOnUiThread { result.error("QUEUE", "Could not enqueue backup. Cancel any existing queue first.", null) }
                        }
                    }.start()
                }
                "saveBackup" -> {
                    val source = File(call.argument<String>("path") ?: "").canonicalFile
                    if (exportRequest != null || listOf("vault_temp", "vault_tempwork", "vault_tempdecoy").none {
                            source.path.startsWith(cacheDir.canonicalPath + "/$it/")
                        } ||
                        !source.isFile || source.name != "vault.vvpk") {
                        result.error("SAVE", "Backup unavailable", null)
                    } else {
                        exportRequest = source to result
                        try {
                            startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = "application/octet-stream"
                                putExtra(Intent.EXTRA_TITLE, "VeilVault-${System.currentTimeMillis()}.vvpk")
                            }, 847)
                        } catch (_: Exception) {
                            exportRequest = null
                            result.error("SAVE", "Document picker unavailable", null)
                        }
                    }
                }
                "keepTestScreenOn" -> {
                    if (packageName != "com.example.veilvault.integration") {
                        result.notImplemented()
                    } else {
                        val flag = WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                        if (call.arguments == true) window.addFlags(flag) else window.clearFlags(flag)
                        result.success(null)
                    }
                }
                "freeSpace" -> result.success(filesDir.usableSpace)
                "enableFlagSecure" -> {
                    window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    result.success(true)
                }
                "disableFlagSecure" -> {
                    window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    result.success(true)
                }
                "prepareCopyResume", "forgetCopyResume", "canResumeCopy", "resumeCopy" -> {
                    val prefix = call.argument<String>("prefix").orEmpty()
                    val tree = if (call.argument<Boolean>("remember") == true) source?.persistableTree() else null
                    val method = call.method
                    if (prefix.isBlank()) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    CopyAccess.executor.execute {
                        var uri: Uri? = null
                        val ok = runCatching {
                            when (method) {
                                "prepareCopyResume" -> access.replace(prefix, tree)
                                "forgetCopyResume" -> { access.forget(prefix); true }
                                else -> {
                                    uri = access.lookup(prefix)
                                    uri != null
                                }
                            }
                        }.getOrDefault(false)
                        runOnUiThread {
                            if (method == "forgetCopyResume" && pausedCopy?.first == prefix) pausedCopy = null
                            if (method == "prepareCopyResume") pausedCopy = null
                            if (method != "resumeCopy" && method != "canResumeCopy") {
                                result.success(ok)
                            } else {
                                val picked = uri ?: pausedCopy?.takeIf {
                                    it.first == prefix && android.os.SystemClock.elapsedRealtime() < it.third
                                }?.second
                                if (picked == null || source != null || folderPickResult != null || isDestroyed) {
                                    result.success(false)
                                } else {
                                    if (method == "resumeCopy") {
                                        pausedCopy = null
                                        source = ImportSource(contentResolver, Intent(Intent.ACTION_OPEN_DOCUMENT_TREE, picked))
                                    }
                                    result.success(true)
                                }
                            }
                        }
                    }
                }
                "pickImport" -> {
                    if (folderPickResult != null || source != null) {
                        result.error("BUSY", "Import already active", null)
                        return@setMethodCallHandler
                    }
                    val tree = call.argument<Boolean>("tree") == true
                    val intent = if (tree) Intent(Intent.ACTION_OPEN_DOCUMENT_TREE) else
                        Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            type = "*/*"
                            addCategory(Intent.CATEGORY_OPENABLE)
                            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                        }
                    intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    if (tree && call.argument<Boolean>("remember") == true) {
                        intent.addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                    }
                    folderPickResult = result
                    try { startActivityForResult(intent, FOLDER_PICK_CODE) }
                    catch (_: Exception) {
                        folderPickResult = null
                        result.error("PICKER", "File picker unavailable", null)
                    }
                }
                "scanImport", "stageImport" -> {
                    val current = source
                    if (current == null) {
                        result.error("IMPORT", "Selection expired", null)
                        return@setMethodCallHandler
                    }
                    Thread {
                        try {
                            val value: Any = if (call.method == "scanImport") {
                                val root = File(requireNotNull(call.argument<String>("directory"))).canonicalFile
                                require(root.path.startsWith(cacheDir.canonicalPath + File.separator) && root.name.startsWith("import-"))
                                current.scan(root, call.argument<Boolean>("tree") == true,
                                    call.argument<Boolean>("includeHidden") == true)
                            } else {
                                current.stage(Uri.parse(requireNotNull(call.argument<String>("uri"))),
                                    call.argument<Number>("size")?.toLong() ?: -1L, call.argument<Int>("slot") ?: 0)
                            }
                            runOnUiThread { result.success(value) }
                        } catch (e: Exception) {
                            val message = when {
                                e is android.os.OperationCanceledException -> "Import cancelled"
                                e.message?.contains("space", true) == true -> "Insufficient space"
                                else -> "Cannot read selected item"
                            }
                            runOnUiThread { result.error("IMPORT", message, null) }
                        }
                    }.start()
                }
                "importProgress" -> result.success(source?.progress())
                "cancelImport", "finishImport" -> {
                    cancelledDeletion = true
                    val current = source
                    if (call.method == "finishImport") {
                        val prefix = call.argument<String>("resumeCopy")
                        pausedCopy = if (prefix == null) null else current?.treeUri()?.let {
                            Triple(prefix, it, current.resumeDeadline)
                        }
                        source = null
                    }
                    if (current != null) Thread { current.cancel() }.start()
                    result.success(null)
                }
                "deleteVerified" -> requestDeletion(call.argument<List<Map<*, *>>>("entries").orEmpty(), false, result)
                "deleteFromGallery" -> requestDeletion(listOf(call.arguments as Map<*, *>), true, result)
                else -> {
                    result.notImplemented()
                }
            }
        }
    }


    // Scoped to this Activity and its temporary picker grant. Never persisted.
    private var pausedCopy: Triple<String, Uri, Long>? = null
    private var source: ImportSource? = null
    @Volatile private var cancelledDeletion = false
    private var deleteCount = 0
    private var singleDelete = false

    private fun completeDeletion(approved: Boolean) {
        val result = deleteResult ?: return
        deleteResult = null
        if (singleDelete) result.success(approved && deleteCount == 1)
        else result.success(if (approved) deleteCount else 0)
    }

    private fun checkedMediaUri(entry: Map<*, *>): Uri? {
        val original = Uri.parse(entry["contentUri"] as? String ?: return null)
        val size = (entry["fileSize"] as? Number)?.toLong() ?: return null
        if (original.scheme != "content" || size <= 0L) return null
        val uri = when {
            original.authority == MediaStore.AUTHORITY -> original
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && DocumentsContract.isDocumentUri(this, original) ->
                MediaStore.getMediaUri(this, original) ?: return null
            else -> return null
        }
        if (uri.authority != MediaStore.AUTHORITY || ContentUris.parseId(uri) < 0) return null
        val expected = android.util.Base64.decode(entry["digest"] as? String ?: return null, android.util.Base64.NO_WRAP)
        if (expected.size != 32) return null
        val sameSize = contentResolver.query(uri, arrayOf(MediaStore.MediaColumns.SIZE), null, null, null)?.use {
            it.count == 1 && it.moveToFirst() && it.getLong(0) == size
        }
        if (sameSize != true) return null
        // Verify the actual deletion target, including edits that preserve file size.
        val digest = java.security.MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(128 * 1024)
        var length = 0L
        val stream = contentResolver.openInputStream(uri) ?: return null
        stream.use {
            while (!cancelledDeletion) {
                val count = it.read(buffer)
                if (count < 0) break
                length += count
                if (length > size) return null
                digest.update(buffer, 0, count)
            }
        }
        return uri.takeIf { !cancelledDeletion && length == size &&
            java.security.MessageDigest.isEqual(expected, digest.digest()) }
    }

    private fun requestDeletion(entries: List<Map<*, *>>, single: Boolean, result: MethodChannel.Result) {
        if (deleteResult != null || entries.size !in 1..32) {
            if (single) result.success(false) else result.success(0)
            return
        }
        cancelledDeletion = false
        deleteResult = result
        singleDelete = single
        deleteCount = 0
        Thread {
            try {
                val uris = entries.mapNotNull {
                    if (cancelledDeletion) null else runCatching { checkedMediaUri(it) }.getOrNull()
                }.distinct()
                if (uris.isNotEmpty() && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    val request = MediaStore.createDeleteRequest(contentResolver, uris)
                    runOnUiThread {
                            if (isFinishing || isDestroyed || deleteResult !== result || cancelledDeletion) {
                            completeDeletion(false)
                        } else try {
                            deleteCount = uris.size
                            startIntentSenderForResult(request.intentSender, DELETE_REQUEST_CODE, null, 0, 0, 0)
                        } catch (_: Exception) { completeDeletion(false) }
                    }
                } else {
                    val removed = uris.count { !cancelledDeletion && runCatching { contentResolver.delete(it, null, null) == 1 }.getOrDefault(false) }
                    runOnUiThread { deleteCount = removed; completeDeletion(true) }
                }
            } catch (_: Exception) { runOnUiThread { completeDeletion(false) } }
        }.start()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.action == VaultNotices.openAction) notices.opened()
    }

    override fun onDestroy() {
        notices.close()
        cancelledDeletion = true
        source?.let { active -> Thread { active.cancel() }.start() }
        source = null
        super.onDestroy()
    }


    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == 847) {
            val pending = exportRequest ?: return
            exportRequest = null
            val uri = data?.data
            if (resultCode != Activity.RESULT_OK || uri == null || uri.scheme != "content") {
                pending.second.success(false)
                return
            }
            Thread {
                try {
                    requireNotNull(contentResolver.openOutputStream(uri, "w")).use { out ->
                        pending.first.inputStream().use { input ->
                            check(input.copyTo(out) == pending.first.length())
                        }
                    }
                    runOnUiThread { pending.second.success(true) }
                } catch (_: Exception) {
                    runOnUiThread { pending.second.error("SAVE", "Export failed. Discard partial file.", null) }
                }
            }.start()
            return
        }
        if (requestCode == DELETE_REQUEST_CODE) {
            completeDeletion(resultCode == Activity.RESULT_OK)
        } else if (requestCode == FOLDER_PICK_CODE) {
            val reply = folderPickResult ?: return
            folderPickResult = null
            if (resultCode != Activity.RESULT_OK || data == null) {
                reply.success(false)
            } else {
                source = ImportSource(contentResolver, data)
                reply.success(true)
            }
        }
    }
}
