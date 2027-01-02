package com.example.veilvault

import android.Manifest
import android.app.*
import android.content.*
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import androidx.work.Worker
import androidx.work.WorkerParameters
import androidx.work.WorkManager
import androidx.work.PeriodicWorkRequest
import androidx.work.ExistingPeriodicWorkPolicy
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.TimeUnit

private const val REMINDER = "vault-check-in"
private const val PROGRESS = "vault-progress"
private const val SILENT = "vault-quiet"
private const val ALERT = "vault-alert"
private const val IMPORT = 7201
private const val RESTORE = 7203
private const val QUEUE = 7205
private const val CHECK = 7206
private const val DAY = 86400000L
private val kinds = mapOf("snapshot" to "Backup preparation", "share" to "Encrypted export", "import" to "Import", "export" to "Export",
    "backup" to "Backup", "restore" to "Restore", "security" to "Password change",
    "queue" to "Background backup", "check" to "Reminder")

private fun Context.options() = getSharedPreferences("notification-options", Context.MODE_PRIVATE)
private fun Context.allowed() = (Build.VERSION.SDK_INT < 33 ||
    ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) ==
        PackageManager.PERMISSION_GRANTED) && NotificationManagerCompat.from(this).areNotificationsEnabled()

// Only fixed labels and numbers cross the notification boundary.
object VaultNotices {
    private val ids = mapOf("snapshot" to 7207, "share" to 7208, "import" to IMPORT, "export" to IMPORT, "backup" to 7202,
        "restore" to RESTORE, "security" to 7204, "queue" to QUEUE, "check" to CHECK)
    private val running = mutableMapOf<Int, String>()
    // Unpredictable, process-local action. A cold start already uses the unlock screen.
    val openAction = "com.example.veilvault.OPEN." + java.util.UUID.randomUUID()
    var dispatch: ((String, String) -> Unit)? = null
    var foregroundId = IMPORT
        private set
    var foreground: Notification? = null
        private set

    fun channels(ctx: Context) {
        if (Build.VERSION.SDK_INT < 26) return
        val manager = ctx.getSystemService(NotificationManager::class.java)
        for ((id, label) in listOf(PROGRESS to "Transfer progress", SILENT to "Silent updates",
            ALERT to "Transfer results and reminders")) {
            val loud = id == ALERT
            val channel = NotificationChannel(id, label,
                if (loud) NotificationManager.IMPORTANCE_DEFAULT else NotificationManager.IMPORTANCE_LOW)
            channel.lockscreenVisibility = Notification.VISIBILITY_SECRET
            if (!loud) channel.setSound(null, null)
            manager.createNotificationChannel(channel)
        }
    }

    private fun action(ctx: Context, token: String, command: String): NotificationCompat.Action {
        val intent = Intent(ctx, TransferCommand::class.java).apply {
            action = command
            data = Uri.Builder().scheme("veilvault").authority("transfer").appendPath(token).build()
        }
        val pending = PendingIntent.getBroadcast(ctx, 0, intent, PendingIntent.FLAG_IMMUTABLE)
        return NotificationCompat.Action.Builder(0, command, pending)
            .setAuthenticationRequired(true).build()
    }

    fun command(token: String, command: String) {
        if (token in running.values && command in listOf("Pause", "Resume", "Cancel")) {
            dispatch?.invoke(token, command)
        }
    }

    fun clear(ctx: Context, all: Boolean = false, keepDrive: Boolean = false) {
        val preserve = keepDrive && running.containsKey(RESTORE)
        val restore = if (preserve) running[RESTORE] else null
        running.clear()
        if (restore != null) running[RESTORE] = restore
        if (!preserve || foregroundId != RESTORE) {
            foreground = null
            ctx.stopService(Intent(ctx, TransferService::class.java))
        }
        for (id in ids.values.distinct()) {
            if (id != QUEUE && id != CHECK && !(preserve && id == RESTORE)) cancel(ctx, id)
        }
        if (all) {
            cancel(ctx, QUEUE)
            cancel(ctx, CHECK)
            for (id in ids.values.distinct()) cancel(ctx, id + 100)
        }
    }

    fun cancel(ctx: Context, id: Int = QUEUE) {
        NotificationManagerCompat.from(ctx).cancel(id)
    }

    fun show(ctx: Context, kind: String, token: String, state: String,
             done: Int = 0, total: Int = 0, controls: Boolean = false,
             drive: Boolean = false, locked: Boolean = false) {
        // A disabled channel or unavailable foreground service must not fail a transfer.
        runCatching {
            val id = ids[kind] ?: return
            val prefs = ctx.options()
            val ongoing = state == "active" || state == "paused"
            val queue = kind == "queue"
            if (queue && ongoing) cancel(ctx, QUEUE + 100)
            if (!ongoing && kind != "check") {
                if (!queue && running[id] != token) return
                if (!queue) running.remove(id)
                if (id == foregroundId && foreground != null) {
                    foreground = null
                    ctx.stopService(Intent(ctx, TransferService::class.java))
                }
                cancel(ctx, id)
            }
            if (state == "cancelled") return
            val category = when (kind) {
                "security" -> "security"
                "check" -> "reminders"
                "queue", "backup", "restore", "snapshot" -> "backups"
                else -> "transfers"
            }
            // A user-confirmed Drive restore needs a dataSync service even
            // when optional transfer alerts are off. Keep its notification generic.
            val restoring = drive && id == RESTORE && ongoing
            val alerts = prefs.getBoolean("enabled", false) && prefs.getBoolean(category, true) && ctx.allowed()
            if (!alerts && !restoring) return
            val quiet = prefs.getBoolean("silent", true)
            val hidden = locked || !alerts || prefs.getBoolean("private", true)
            val channel = if (ongoing) PROGRESS else if (quiet) SILENT else ALERT
            val title = if (hidden) "VeilVault" else kinds.getValue(kind)
            val label = when (state) {
                "paused" -> "Paused"
                "done" -> "Completed"
                "retry" -> "Waiting to retry"
                "failed" -> "Needs attention"
                "reminder" -> "Open the app to review reminders"
                else -> "In progress"
            }
            val message = if (!hidden && ongoing && total > 0) "$label · $done of $total" else label
            val open = Intent(ctx, MainActivity::class.java)
                .setAction(openAction)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            val builder = NotificationCompat.Builder(ctx, channel)
                .setSmallIcon(R.drawable.ic_vault_notice).setContentTitle(title)
                .setContentText(message).setVisibility(NotificationCompat.VISIBILITY_SECRET)
                .setContentIntent(PendingIntent.getActivity(ctx, 0, open, PendingIntent.FLAG_IMMUTABLE))
                .setOnlyAlertOnce(ongoing).setSilent(ongoing || quiet)
                .setOngoing(ongoing).setAutoCancel(!ongoing)
                .setTimeoutAfter(if (ongoing) 30 * 60_000L else DAY)
            if (ongoing) {
                val percent = if (total > 0) (100L * done / total).coerceIn(0, 100).toInt() else 0
                builder.setProgress(100, percent, total <= 0)
                if (controls && alerts && !locked) {
                    builder.addAction(action(ctx, token, if (state == "paused") "Resume" else "Pause"))
                    builder.addAction(action(ctx, token, "Cancel"))
                }
            } else if (!quiet) {
                builder.setDefaults(Notification.DEFAULT_SOUND or Notification.DEFAULT_VIBRATE)
            }
            val note = builder.build()
            val manager = NotificationManagerCompat.from(ctx)
            if (ongoing) {
                if (!queue && running[id] != token) manager.cancel(id + 100)
                if (!queue) running[id] = token
                if (restoring || (id == IMPORT && prefs.getBoolean("background", false))) {
                    val start = foreground == null || foregroundId != id
                    foregroundId = id
                    foreground = note
                    if (start) {
                        runCatching { ContextCompat.startForegroundService(ctx, Intent(ctx, TransferService::class.java)) }
                            .onFailure { foreground = null }
                    }
                }
            }
            if (alerts || (restoring && ctx.allowed())) manager.notify(if (ongoing) id else id + 100, note)
        }
    }

    fun backedUp(ctx: Context) {
        ctx.options().edit().putLong("lastBackup", System.currentTimeMillis())
            .putBoolean("pending", false).apply()
    }
}

class TransferCommand : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        VaultNotices.command(intent.data?.lastPathSegment ?: return, intent.action ?: return)
    }
}

// Keep user-initiated transfers running while Android backgrounds the UI.
// No paths or credentials are sent to the service. Never restart after process death.
class TransferService : Service() {
    override fun onBind(intent: Intent?) = null
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val note = VaultNotices.foreground
        if (note == null || runCatching { startForeground(VaultNotices.foregroundId, note) }.isFailure) stopSelf()
        return START_NOT_STICKY
    }
    override fun onTimeout(startId: Int, fgsType: Int) {
        stopSelf()
    }
}

class ReminderWorker(ctx: Context, params: WorkerParameters) : Worker(ctx, params) {
    override fun doWork(): Result {
        val ctx = applicationContext
        val p = ctx.options()
        if (!p.getBoolean("enabled", false) || !p.getBoolean("reminders", true)) return Result.success()
        val now = System.currentTimeMillis()
        val interval = p.getInt("days", 7) * DAY
        val due = p.getBoolean("files", false) && now - p.getLong("lastBackup", 0) >= interval
        val low = ctx.filesDir.usableSpace < 512L * 1024 * 1024
        val trash = p.getLong("trashDue", 0)
        if (due || low || p.getBoolean("pending", false) || p.getBoolean("interrupted", false) ||
            (trash > 0 && trash <= now + 3 * DAY)) {
            VaultNotices.show(ctx, "check", "", "reminder")
        }
        return Result.success()
    }
}

class NoticeBridge(private val activity: MainActivity) {
    private val keys = listOf("enabled", "transfers", "backups", "reminders", "security",
        "private", "silent", "background")
    private val prefs get() = activity.options()
    private var pending: MethodChannel.Result? = null
    private val launcher = activity.registerForActivityResult(ActivityResultContracts.RequestPermission()) {
        if (it) save("enabled", true)
        pending?.success(status() + ("settings" to (!it && Build.VERSION.SDK_INT >= 33 &&
            !activity.shouldShowRequestPermissionRationale(Manifest.permission.POST_NOTIFICATIONS))))
        pending = null
    }
    private fun status(): Map<String, Any> = keys.associateWith {
        prefs.getBoolean(it, it != "enabled" && it != "background")
    } + mapOf("allowed" to activity.allowed(), "days" to prefs.getInt("days", 7),
        "lastBackup" to prefs.getLong("lastBackup", 0),
        "queue" to BackupWorker.status(activity))

    private fun save(key: String, value: Boolean) {
        if (key !in keys) return
        prefs.edit().putBoolean(key, value).apply()
        if (key == "enabled" && !value) VaultNotices.clear(activity, true)
        if (key == "private" && value) VaultNotices.clear(activity, true)
        if (key == "backups" && !value) {
            VaultNotices.cancel(activity)
            VaultNotices.cancel(activity, QUEUE + 100)
        }
        if (key == "reminders" && !value) VaultNotices.cancel(activity, CHECK + 100)
        if (key == "enabled" || key == "reminders") schedule()
    }

    private fun schedule() {
        val work = WorkManager.getInstance(activity)
        if (!prefs.getBoolean("enabled", false) || !prefs.getBoolean("reminders", true)) {
            work.cancelUniqueWork(REMINDER)
            prefs.edit().remove("files").remove("trashDue").remove("pending").remove("interrupted").apply()
            return
        }
        val days = prefs.getInt("days", 7).toLong()
        val request = PeriodicWorkRequest.Builder(ReminderWorker::class.java, days, TimeUnit.DAYS)
            .setInitialDelay(days, TimeUnit.DAYS).build()
        work.enqueueUniquePeriodicWork(REMINDER, ExistingPeriodicWorkPolicy.CANCEL_AND_REENQUEUE, request)
    }

    fun attach(messenger: BinaryMessenger) {
        VaultNotices.clear(activity)
        val channel = MethodChannel(messenger, "com.example.veilvault/notices")
        VaultNotices.channels(activity)
        VaultNotices.dispatch = { token, action ->
            channel.invokeMethod("command", mapOf("token" to token, "action" to action))
        }
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "status" -> result.success(status())
                "enable" -> {
                    if (activity.allowed()) {
                        save("enabled", true)
                        result.success(status())
                    } else if (Build.VERSION.SDK_INT >= 33 &&
                        ContextCompat.checkSelfPermission(activity, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                        if (pending != null) {
                            result.success(status())
                        } else if (activity.shouldShowRequestPermissionRationale(Manifest.permission.POST_NOTIFICATIONS)
                            && call.argument<Boolean>("confirmed") != true) {
                            result.success(status() + ("rationale" to true))
                        } else {
                            pending = result
                            try { launcher.launch(Manifest.permission.POST_NOTIFICATIONS) }
                            catch (_: Exception) { pending = null; result.success(status()) }
                        }
                    } else result.success(status() + ("settings" to true))
                }
                "settings" -> {
                    val intent = if (Build.VERSION.SDK_INT >= 26 && activity.allowed()) {
                        Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                            .putExtra(Settings.EXTRA_APP_PACKAGE, activity.packageName)
                    } else Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:" + activity.packageName))
                    activity.startActivity(intent)
                    result.success(null)
                }
                "save" -> {
                    val key = call.argument<String>("key") ?: ""
                    if (key == "days") {
                        val days = call.argument<Int>("value")
                        if (days != null && days in listOf(1, 3, 7)) {
                            prefs.edit().putInt(key, days).apply()
                            schedule()
                        }
                    } else if (key != "enabled" || call.argument<Boolean>("value") == false) {
                        save(key, call.argument<Boolean>("value") == true)
                    }
                    result.success(status())
                }
                "snapshot" -> {
                    if (prefs.getBoolean("enabled", false) && prefs.getBoolean("reminders", true)) {
                        prefs.edit().putBoolean("files", call.argument<Boolean>("files") == true)
                            .putBoolean("pending", call.argument<Boolean>("pending") == true)
                            .putBoolean("interrupted", call.argument<Boolean>("interrupted") == true)
                            .putLong("trashDue", call.argument<Number>("trashDue")?.toLong() ?: 0L).apply()
                    }
                    result.success(null)
                }
                "show" -> {
                    val kind = call.argument<String>("kind") ?: ""
                    val state = call.argument<String>("state") ?: ""
                    if (kind == "backup" && state == "done") VaultNotices.backedUp(activity)
                    VaultNotices.show(activity, kind, call.argument<String>("token") ?: "", state,
                        call.argument<Int>("done") ?: 0, call.argument<Int>("total") ?: 0,
                        call.argument<Boolean>("controls") == true,
                        call.argument<Boolean>("drive") == true, call.argument<Boolean>("locked") == true)
                    result.success(null)
                }
                "lock" -> {
                    VaultNotices.clear(activity, keepDrive = call.argument<Boolean>("keepDrive") == true)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun opened() {
        // Locking would abort an active transfer. It already belongs to the
        // current unlocked session and follows the normal auto-lock deadline.
        if (VaultNotices.foreground == null) VaultNotices.dispatch?.invoke("", "Open")
    }

    fun close() {
        VaultNotices.dispatch = null
        VaultNotices.clear(activity)
    }
}
