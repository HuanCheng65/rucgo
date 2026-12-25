package me.starrydream.rucgo_device

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.graphics.drawable.Icon
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat

// 写应用、单独办事、Remi 回答时的「进行中」通知，以及撑着它的前台服务（黑屏后进程不被冻、网络不断）。
//
// 安卓 16 起这条通知按 Live Updates 的要求发：ProgressStyle 分段进度（一段一个步骤）、状态栏上
// 的短字（setShortCriticalText）、请求提升（android.requestPromotedOngoing）。系统允许时它
// 出现在状态栏胶囊、锁屏与通知栏顶上；不允许或更早的系统，就是一条普通的进行中通知。
//
// 一条通知对应 Dart 那边的一个键（一个制作、单独办的一件事、一段 Remi 对话）。有进行中的就开着前台服务，
// 挂在其中一条上；都结束了服务就停。结束时可以换成一条普通通知（做完了、出错了）。

/** 一条通知长什么样，Dart 那边给的。 */
data class LiveSpec(
    val key: Int,
    val title: String,
    val text: String,
    /** 状态栏胶囊上的短字，如「2/4」「待回答」。 */
    val chip: String?,
    val ongoing: Boolean,
    /** 分段进度：几段、做完几段。segments 为 0 时不画进度；indeterminate 时画不定进度。 */
    val segments: Int,
    val done: Int,
    val indeterminate: Boolean,
    /** 进度暗下去（等回答、网络断了）。 */
    val paused: Boolean,
    /** 要不要响一下（等回答、做完了）。 */
    val alert: Boolean,
    /** 点通知本身去哪（Dart 的 ReminderTarget 编码）。 */
    val target: String,
    val actions: List<LiveAction>,
) {
    companion object {
        @Suppress("UNCHECKED_CAST")
        fun from(m: Map<String, Any?>) = LiveSpec(
            key = (m["key"] as Number).toInt(),
            title = m["title"] as String,
            text = m["text"] as? String ?: "",
            chip = m["chip"] as? String,
            ongoing = m["ongoing"] as? Boolean ?: false,
            segments = (m["segments"] as? Number)?.toInt() ?: 0,
            done = (m["done"] as? Number)?.toInt() ?: 0,
            indeterminate = m["indeterminate"] as? Boolean ?: false,
            paused = m["paused"] as? Boolean ?: false,
            alert = m["alert"] as? Boolean ?: false,
            target = m["target"] as String,
            actions = (m["actions"] as? List<Map<String, Any?>> ?: emptyList()).map {
                LiveAction(it["id"] as String, it["label"] as String, it["open"] as? Boolean ?: false)
            },
        )
    }
}

/** 通知上的按钮。open：点了打开 App（并把按钮编号交给 Dart），否则在后台交给 Dart。 */
data class LiveAction(val id: String, val label: String, val open: Boolean)

object LiveNotes {
    const val CHANNEL_PROGRESS = "agent.progress"
    const val CHANNEL_RESULT = "agent.result"
    const val EXTRA_TARGET = "me.starrydream.rucgo_device.liveTarget"
    const val EXTRA_KEY = "me.starrydream.rucgo_device.liveKey"
    const val EXTRA_ACTION = "me.starrydream.rucgo_device.liveAction"
    private const val ID_BASE = 700000

    /** 正在进行的那几条（键 → 通知）。前台服务挂在其中一条上。 */
    private val ongoing = linkedMapOf<Int, Notification>()

    /** 服务现在挂在哪一条上。 */
    @Volatile
    var anchored: Int? = null
        private set

    /** 按钮按下、点开通知时交给 Dart；Dart 那边没起来时为空。 */
    var onAction: ((key: Int, action: String) -> Unit)? = null

    fun notificationId(key: Int) = ID_BASE + key

    fun canPromote(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < 36) return false
        return try {
            context.getSystemService(NotificationManager::class.java).canPostPromotedNotifications()
        } catch (_: Throwable) {
            false
        }
    }

    fun ensureChannels(context: Context, progressName: String, resultName: String) {
        if (Build.VERSION.SDK_INT < 26) return
        val manager = context.getSystemService(NotificationManager::class.java)
        // 进行中的那条不响不振：一步一更新。Live Updates 要求渠道不能是最低一档，所以用默认档、关掉声音。
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL_PROGRESS, progressName, NotificationManager.IMPORTANCE_DEFAULT).apply {
                setSound(null, null)
                enableVibration(false)
                setShowBadge(false)
            }
        )
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL_RESULT, resultName, NotificationManager.IMPORTANCE_HIGH)
        )
    }

    fun show(context: Context, spec: LiveSpec) {
        val notification = build(context, spec)
        val id = notificationId(spec.key)
        if (spec.ongoing) {
            ongoing[spec.key] = notification
            if (anchored == null) {
                // 第一条进行中的：起前台服务，挂在它上面。
                anchored = spec.key
                try {
                    ContextCompat.startForegroundService(context, Intent(context, LiveService::class.java))
                } catch (_: IllegalStateException) {
                    // 安卓 12 起后台不许起前台服务。通知照发，下次更新时再起。
                    anchored = null
                }
            }
        } else {
            ongoing.remove(spec.key)
        }
        post(context, id, notification)
        if (!spec.ongoing) reanchor(context)
    }

    /** 结束一条：撤掉通知。 */
    fun end(context: Context, key: Int) {
        ongoing.remove(key)
        NotificationManagerCompat.from(context).cancel(notificationId(key))
        reanchor(context)
    }

    /** 服务起来时拿它要挂的那条。 */
    internal fun anchorNotification(): Pair<Int, Notification>? {
        val key = anchored ?: return null
        val n = ongoing[key] ?: return null
        return notificationId(key) to n
    }

    /** 挂着的那条不再进行了：换挂到别的进行中那条，没有就停服务。 */
    private fun reanchor(context: Context) {
        val current = anchored
        if (current != null && ongoing.containsKey(current)) return
        val next = ongoing.keys.firstOrNull()
        anchored = next
        if (next == null) {
            context.stopService(Intent(context, LiveService::class.java))
        } else {
            LiveService.instance?.anchor()
        }
    }

    private fun post(context: Context, id: Int, n: Notification) {
        if (Build.VERSION.SDK_INT >= 33 &&
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) return
        NotificationManagerCompat.from(context).notify(id, n)
    }

    private fun smallIcon(context: Context): Int {
        val id = context.resources.getIdentifier("ic_notification", "drawable", context.packageName)
        return if (id != 0) id else context.applicationInfo.icon
    }

    private fun launch(context: Context, key: Int, target: String, action: String?, request: Int): PendingIntent {
        val intent = (context.packageManager.getLaunchIntentForPackage(context.packageName) ?: Intent())
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .putExtra(EXTRA_TARGET, target)
            .putExtra(EXTRA_KEY, key)
            .putExtra(EXTRA_ACTION, action)
        return PendingIntent.getActivity(
            context, request, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    private fun broadcast(context: Context, key: Int, target: String, action: String, request: Int): PendingIntent {
        val intent = Intent(context, LiveActionReceiver::class.java)
            .putExtra(EXTRA_KEY, key)
            .putExtra(EXTRA_ACTION, action)
            .putExtra(EXTRA_TARGET, target)
        return PendingIntent.getBroadcast(
            context, request, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    private const val ACCENT = 0xFFC2414A.toInt()
    private const val ACCENT_PAUSED = 0xFF8A7F7A.toInt()

    fun build(context: Context, spec: LiveSpec): Notification {
        val channel = if (spec.alert) CHANNEL_RESULT else CHANNEL_PROGRESS
        val content = launch(context, spec.key, spec.target, null, spec.key * 8)
        if (Build.VERSION.SDK_INT >= 36) return buildLive(context, spec, channel, content)
        val b = NotificationCompat.Builder(context, channel)
            .setSmallIcon(smallIcon(context))
            .setContentTitle(spec.title)
            .setContentText(spec.text)
            .setStyle(NotificationCompat.BigTextStyle().bigText(spec.text))
            .setContentIntent(content)
            .setOngoing(spec.ongoing)
            .setAutoCancel(!spec.ongoing)
            .setOnlyAlertOnce(!spec.alert)
            .setSilent(!spec.alert)
            .setShowWhen(!spec.ongoing)
            .setCategory(if (spec.ongoing) NotificationCompat.CATEGORY_PROGRESS else NotificationCompat.CATEGORY_STATUS)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
        if (spec.indeterminate) b.setProgress(0, 0, true)
        else if (spec.segments > 0) b.setProgress(spec.segments, spec.done.coerceIn(0, spec.segments), false)
        spec.actions.forEachIndexed { i, a ->
            val pi = if (a.open) launch(context, spec.key, spec.target, a.id, spec.key * 8 + 1 + i)
            else broadcast(context, spec.key, spec.target, a.id, spec.key * 8 + 1 + i)
            b.addAction(0, a.label, pi)
        }
        return b.build()
    }

    @androidx.annotation.RequiresApi(36)
    private fun buildLive(context: Context, spec: LiveSpec, channel: String, content: PendingIntent): Notification {
        val b = Notification.Builder(context, channel)
            .setSmallIcon(smallIcon(context))
            .setContentTitle(spec.title)
            .setContentText(spec.text)
            .setContentIntent(content)
            .setOngoing(spec.ongoing)
            .setAutoCancel(!spec.ongoing)
            .setOnlyAlertOnce(!spec.alert)
            .setShowWhen(!spec.ongoing)
            .setCategory(if (spec.ongoing) Notification.CATEGORY_PROGRESS else Notification.CATEGORY_STATUS)
            .setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        if (spec.ongoing) {
            spec.chip?.let { b.setShortCriticalText(it) }
            b.extras.putBoolean("android.requestPromotedOngoing", true)
        }
        val color = if (spec.paused) ACCENT_PAUSED else ACCENT
        if (spec.indeterminate) {
            b.setStyle(Notification.ProgressStyle().setProgressIndeterminate(true))
        } else if (spec.segments > 0) {
            val style = Notification.ProgressStyle()
                .setStyledByProgress(true)
                .setProgressSegments(List(spec.segments) { Notification.ProgressStyle.Segment(1).setColor(color) })
                .setProgress(spec.done.coerceIn(0, spec.segments))
                .setProgressTrackerIcon(Icon.createWithResource(context, smallIcon(context)))
            b.setStyle(style)
        } else {
            b.setStyle(Notification.BigTextStyle().bigText(spec.text))
        }
        spec.actions.forEachIndexed { i, a ->
            val pi = if (a.open) launch(context, spec.key, spec.target, a.id, spec.key * 8 + 1 + i)
            else broadcast(context, spec.key, spec.target, a.id, spec.key * 8 + 1 + i)
            b.addAction(Notification.Action.Builder(null as Icon?, a.label, pi).build())
        }
        return b.build()
    }
}

/** 撑着进行中通知的前台服务。自己不做事，活都在 Dart 那边。 */
class LiveService : Service() {
    companion object {
        @Volatile
        var instance: LiveService? = null
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (!anchor()) stopSelf()
        // 进程被杀后不要自己重起：Dart 那边的制作已经没了，重起只会留一条空通知。
        return START_NOT_STICKY
    }

    /** 挂到 LiveNotes 指定的那条上。没有可挂的返回 false。 */
    fun anchor(): Boolean {
        val (id, n) = LiveNotes.anchorNotification() ?: return false
        return try {
            if (Build.VERSION.SDK_INT >= 29) {
                startForeground(id, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            } else {
                startForeground(id, n)
            }
            true
        } catch (_: Exception) {
            // 安卓 12 起后台不许起前台服务（极少见：刚开始就切走了）。通知照发，只是没有服务撑着。
            false
        }
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        // dataSync 一天累计 6 小时的上限到了：停掉服务，通知留着。
        stopSelf()
    }

    override fun onDestroy() {
        instance = null
        if (Build.VERSION.SDK_INT >= 24) stopForeground(STOP_FOREGROUND_DETACH)
        super.onDestroy()
    }
}

/** 通知上不打开 App 的按钮（停止、回答选项）：交给 Dart。Dart 不在（进程刚被杀）时打开 App。 */
class LiveActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val key = intent.getIntExtra(LiveNotes.EXTRA_KEY, -1)
        val action = intent.getStringExtra(LiveNotes.EXTRA_ACTION) ?: return
        if (key == DueService.KEY) {
            DueService.stopHandler?.invoke()
            return
        }
        val handler = LiveNotes.onAction
        if (handler != null) {
            handler(key, action)
            return
        }
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName) ?: return
        launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            .putExtra(LiveNotes.EXTRA_TARGET, intent.getStringExtra(LiveNotes.EXTRA_TARGET))
            .putExtra(LiveNotes.EXTRA_KEY, key)
        context.startActivity(launch)
    }
}
