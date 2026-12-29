package com.example.veilvault

import android.content.Context
import androidx.work.*
import com.google.android.gms.auth.GoogleAuthUtil
import com.google.android.gms.auth.api.signin.GoogleSignIn
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.net.URL
import javax.net.ssl.HttpsURLConnection

/** Durable, account-bound upload of ciphertext prepared by an unlocked session. */
class BackupWorker(context: Context, params: WorkerParameters) : Worker(context, params) {
    companion object {
        private const val JOB = "veilvault-encrypted-upload"
        private const val INDEX = "vault.index.v2"
        private const val AUTH = "oauth2:https://www.googleapis.com/auth/drive.appdata"
        private const val UPLOAD = "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&fields=id,size,sha256Checksum"
        private fun state(ctx: Context) = ctx.getSharedPreferences(JOB, Context.MODE_PRIVATE)
        private fun folder(ctx: Context, id: String) = File(ctx.noBackupFilesDir, "queue-$id")

        fun status(ctx: Context): String = state(ctx).getString("message", "") ?: ""

        @Synchronized
        fun cancel(ctx: Context) {
            val prefs = state(ctx)
            val id = prefs.getString("active", null)
            prefs.edit().clear().commit()
            WorkManager.getInstance(ctx).cancelUniqueWork(JOB)
            if (id != null) folder(ctx, id).deleteRecursively()
        }

        @Synchronized
        fun enqueue(ctx: Context, account: String, descriptor: String, path: String,
                    wifi: Boolean, charging: Boolean) {
            require(account.isNotBlank())
            val source = File(path).canonicalFile
            require(source.path.startsWith(ctx.cacheDir.canonicalPath + "/vault_temp/") && source.name == INDEX)
            val prefs = state(ctx)
            check(!prefs.contains("active")) { "Cancel the existing queue first" }
            val token = java.util.UUID.randomUUID().toString()
            val dir = folder(ctx, token)
            check(dir.mkdirs())
            try {
                source.copyTo(File(dir, INDEX))
                File(dir, "entries").writeText(descriptor)
                val constraints = Constraints.Builder()
                    .setRequiredNetworkType(if (wifi) NetworkType.UNMETERED else NetworkType.CONNECTED)
                    .setRequiresCharging(charging).build()
                val task = OneTimeWorkRequest.Builder(BackupWorker::class.java)
                    .setInputData(Data.Builder().putString("id", token).putString("account", account).putBoolean("wifi", wifi).build())
                    .setConstraints(constraints).build()
                check(prefs.edit().putString("active", token).putString("message", "Queued").commit())
                WorkManager.getInstance(ctx).enqueueUniqueWork(JOB, ExistingWorkPolicy.REPLACE, task).result.get()
            } catch (error: Exception) {
                prefs.edit().clear().commit()
                dir.deleteRecursively()
                throw error
            }
        }
    }

    private val prefs = state(applicationContext)
    private val ticket get() = inputData.getString("id")!!
    private fun current() = !isStopped && prefs.getString("active", null) == ticket &&
        GoogleSignIn.getLastSignedInAccount(applicationContext)?.id == inputData.getString("account")

    private fun checkNetwork() {
        check(current())
        if (inputData.getBoolean("wifi", false)) {
            val manager = applicationContext.getSystemService(android.net.ConnectivityManager::class.java)
            if (manager.getNetworkCapabilities(manager.activeNetwork)
                    ?.hasTransport(android.net.NetworkCapabilities.TRANSPORT_WIFI) != true) {
                throw IOException("Waiting for Wi-Fi")
            }
        }
    }

    private fun connection(address: String, access: String, method: String): HttpsURLConnection {
        checkNetwork()
        val url = URL(address)
        require(url.protocol == "https" && url.host == "www.googleapis.com" && url.port == -1)
        return (url.openConnection() as HttpsURLConnection).apply {
            instanceFollowRedirects = false
            connectTimeout = 20000
            readTimeout = 60000
            requestMethod = method
            doOutput = true
            setRequestProperty("Authorization", "Bearer $access")
        }
    }

    private fun begin(name: String, size: Long, access: String): String {
        val c = connection(UPLOAD, access, "POST")
        try {
            c.setRequestProperty("Content-Type", "application/json; charset=UTF-8")
            c.setRequestProperty("X-Upload-Content-Type", "application/octet-stream")
            c.setRequestProperty("X-Upload-Content-Length", size.toString())
            val body = JSONObject().put("name", name).put("parents", JSONArray().put("appDataFolder"))
            c.outputStream.use { it.write(body.toString().toByteArray()) }
            if (c.responseCode !in 200..299) throw IOException("Session rejected")
            return requireNotNull(c.getHeaderField("Location"))
        } finally { c.disconnect() }
    }

    private fun transfer(entry: JSONObject, source: File, access: String, dir: File) {
        val session = File(dir, "session")
        val size = entry.getLong("size")
        check(source.isFile && source.length() == size)
        val name = entry.getString("name")
        val previous = if (session.exists()) JSONObject(session.readText()) else null
        val resume = previous?.optString("name") == name
        val address = if (resume) previous!!.getString("url") else begin(name, size, access).also {
            val stage = File(dir, "session.tmp")
            stage.writeText(JSONObject().put("name", name).put("url", it).toString())
            check(stage.renameTo(session))
        }
        var offset = if (resume) -1L else 0L
        RandomAccessFile(source, "r").use { input ->
            while (true) {
                val probe = offset < 0
                val length = if (probe) 0 else minOf(4194304L, size - offset).toInt()
                val c = connection(address, access, "PUT")
                try {
                    c.setFixedLengthStreamingMode(length)
                    c.setRequestProperty("Content-Type", "application/octet-stream")
                    c.setRequestProperty("Content-Range", if (probe) "bytes */$size" else "bytes $offset-${offset + length - 1}/$size")
                    c.outputStream.use { out ->
                        if (!probe) {
                            input.seek(offset)
                            val bytes = ByteArray(length)
                            input.readFully(bytes)
                            out.write(bytes)
                        }
                    }
                    when (c.responseCode) {
                        200, 201 -> {
                            val reply = JSONObject(c.inputStream.bufferedReader().use { it.readText() })
                            check(reply.getString("sha256Checksum") == entry.getString("hash"))
                            return
                        }
                        308 -> {
                            val next = c.getHeaderField("Range")?.substringAfterLast('-')?.toLong()?.plus(1) ?: 0L
                            if (next <= offset || next >= size) throw IOException("No progress")
                            offset = next
                        }
                        404, 410 -> { session.delete(); throw IOException("Session expired") }
                        401 -> { GoogleAuthUtil.clearToken(applicationContext, access); throw IOException("Renew token") }
                        else -> throw IOException("Transfer interrupted")
                    }
                } finally { c.disconnect() }
            }
        }
    }

    // The worker has no Flutter engine. Record only the opaque file ID and
    // transfer time, using the same bounded history as the foreground sync.
    private fun recordUpload(name: String) {
        if (name == INDEX) return
        val file = applicationContext.getDatabasePath("vault.db")
        if (!file.isFile) return
        try {
            val date = java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", java.util.Locale.US)
            date.timeZone = java.util.TimeZone.getTimeZone("UTC")
            android.database.sqlite.SQLiteDatabase.openDatabase(
                file.absolutePath, null, android.database.sqlite.SQLiteDatabase.OPEN_READWRITE
            ).use { db ->
                db.execSQL("INSERT INTO sync_log(blob, action, at) VALUES (?, ?, ?)",
                    arrayOf(name, "Background upload verified", date.format(java.util.Date())))
                db.execSQL("DELETE FROM sync_log WHERE id <= (SELECT max(id) - 10000 FROM sync_log)")
            }
        } catch (_: android.database.sqlite.SQLiteException) {
            // A history write must not trigger another upload.
        }
    }

    override fun doWork(): Result {
        val dir = folder(applicationContext, ticket)
        return try {
            checkNetwork()
            val account = requireNotNull(GoogleSignIn.getLastSignedInAccount(applicationContext)?.account)
            val access = GoogleAuthUtil.getToken(applicationContext, account, AUTH)
            val items = JSONArray(File(dir, "entries").readText())
            val root = File(applicationContext.applicationInfo.dataDir, "app_flutter/encrypted_vault")
            for (i in prefs.getInt(ticket, 0) until items.length()) {
                checkNetwork()
                val item = items.getJSONObject(i)
                val name = item.getString("name")
                require(if (i == items.length() - 1) name == INDEX else name.matches(Regex("[a-zA-Z0-9_-]+[.]enc")))
                val file = if (name == INDEX) File(dir, name) else File(root, name)
                prefs.edit().putString("message", "Uploading ${i + 1} of ${items.length()}").apply()
                transfer(item, file, access, dir)
                check(current())
                check(prefs.edit().putInt(ticket, i + 1).commit())
                File(dir, "session").delete()
                recordUpload(name)
            }
            if (current()) {
                prefs.edit().remove("active").remove(ticket).putString("message", "Background upload verified").commit()
                dir.deleteRecursively()
            }
            Result.success()
        } catch (_: IOException) {
            if (current() && runAttemptCount < 12) {
                prefs.edit().putString("message", "Waiting to resume upload").apply()
                Result.retry()
            } else {
                if (prefs.getString("active", null) == ticket) {
                    prefs.edit().putString("message", "Upload interrupted. Clear the queue and retry.").apply()
                }
                Result.failure()
            }
        } catch (_: Exception) {
            if (prefs.getString("active", null) == ticket) {
                prefs.edit().putString("message", "Upload stopped. Cancel, reconnect and queue again.").apply()
            }
            Result.failure()
        }
    }
}
