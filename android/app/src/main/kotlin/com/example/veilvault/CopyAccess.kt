package com.example.veilvault

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.util.Base64
import java.security.MessageDigest
import java.util.concurrent.Executors

/** One short-lived, read-only picker grant per vault. Only hashes go into preferences. */
internal class CopyAccess(context: Context) {
    private val resolver = context.applicationContext.contentResolver
    private val prefs = context.getSharedPreferences("folder_copy_access", Context.MODE_PRIVATE)
    private val read = Intent.FLAG_GRANT_READ_URI_PERMISSION

    companion object {
        val executor = Executors.newSingleThreadExecutor()
        private const val DAY = 86_400_000L
    }

    private fun hash(value: String) = Base64.encodeToString(
        MessageDigest.getInstance("SHA-256").digest(value.toByteArray()), Base64.NO_WRAP)
    private fun slot(prefix: String) = hash(prefix.substringBefore('/'))
    private fun find(id: String): Uri? = resolver.persistedUriPermissions
        .firstOrNull { it.isReadPermission && hash(it.uri.toString()) == id }?.uri

    private fun release(key: String, data: String) {
        val uri = find(data.substringAfterLast(':'))
        if (uri != null) resolver.releasePersistableUriPermission(uri, read)
        prefs.edit().remove(key).commit()
    }

    fun expire() {
        for ((key, value) in prefs.all) {
            val data = value as? String ?: continue
            val time = data.substringBefore(':').toLongOrNull() ?: 0L
            if (System.currentTimeMillis() - time !in 0L until DAY) {
                runCatching { release(key, data) }
            }
        }
    }

    fun forget(prefix: String) {
        val key = slot(prefix)
        val data = prefs.getString(key, null) ?: return
        if (data.split(':').getOrNull(1) == hash(prefix)) release(key, data)
    }

    fun lookup(prefix: String): Uri? {
        expire()
        val data = prefs.getString(slot(prefix), null) ?: return null
        if (data.split(':').getOrNull(1) != hash(prefix)) return null
        return find(data.substringAfterLast(':'))
    }

    fun replace(prefix: String, uri: Uri?): Boolean {
        val key = slot(prefix)
        prefs.getString(key, null)?.let { release(key, it) }
        if (uri == null || resolver.persistedUriPermissions.any { it.uri == uri }) return false
        val data = "${System.currentTimeMillis()}:${hash(prefix)}:${hash(uri.toString())}"
        if (!prefs.edit().putString(key, data).commit()) return false
        return try {
            resolver.takePersistableUriPermission(uri, read)
            true
        } catch (_: SecurityException) {
            prefs.edit().remove(key).commit()
            false
        }
    }
}
