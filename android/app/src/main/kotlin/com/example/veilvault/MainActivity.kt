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

class MainActivity : FlutterFragmentActivity() {
    private val CHANNEL = "com.example.veilvault/security"
    private val DELETE_REQUEST_CODE = 999
    private var deleteResult: MethodChannel.Result? = null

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

    private fun requestGalleryDeletion(contentUriStr: String?, fileName: String?, fileSize: Long?): Boolean {
        try {
            var targetUri: Uri? = null

            // 1. Android 16 / SAF Document URI resolution from Photo Picker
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

            // 2. Fallback: Search MediaStore by DISPLAY_NAME if URI resolution failed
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

            // Execute system delete request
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
        }
    }
}
