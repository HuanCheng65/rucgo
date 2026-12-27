package me.starrydream.rucgo_device

import android.annotation.SuppressLint
import android.app.Activity
import android.app.AlarmManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import android.util.Log
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject

// 准时的任务：系统的精确闹钟到点，起一个前台服务，在里面跑 Dart（lib/background/due_jobs.dart 的
// dueMain），做完停掉。
//
// 安卓 12 起后台不许起前台服务，精确闹钟触发的在例外之列，所以要由闹钟直接起，经 WorkManager 转一道就
// 不行了；静置（Doze）时 WorkManager 也不跑。
//
// 只记一个闹钟：最早的那次。Dart 每做完一次算出下一次再来设。关机、更新 App 以后系统会清掉闹钟，
// 设的时候在本机存一份，开机后照着重设。

object DueAlarm {
    private const val PREFS = "rucgo.due"
    private const val AT = "at"
    private const val NOTE = "note"
    private const val TAG = "DueAlarm"

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun canSchedule(context: Context): Boolean =
        Build.VERSION.SDK_INT < 31 || context.getSystemService(AlarmManager::class.java).canScheduleExactAlarms()

    /** note 是通知上的几个字（JSON：title、stop、target）。 */
    fun set(context: Context, at: Long, note: String) {
        prefs(context).edit().putLong(AT, at).putString(NOTE, note).apply()
        arm(context, at)
    }

    fun cancel(context: Context) {
        prefs(context).edit().clear().apply()
        context.getSystemService(AlarmManager::class.java).cancel(pending(context))
    }

    /** 开机、更新、能设闹钟了：照存着的重设。错过了的立刻响。 */
    fun restore(context: Context) {
        val at = prefs(context).getLong(AT, 0)
        if (at > 0) arm(context, at)
    }

    /** 响过了就不再记着，免得下次开机又响一遍。 */
    internal fun take(context: Context): JSONObject? {
        val note = prefs(context).getString(NOTE, null)
        prefs(context).edit().clear().apply()
        return note?.let { JSONObject(it) }
    }

    @SuppressLint("MissingPermission")
    private fun arm(context: Context, at: Long) {
        // 设不了的由 Dart 另约的 WorkManager 垫后。
        if (!canSchedule(context)) return
        try {
            context.getSystemService(AlarmManager::class.java)
                .setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pending(context))
        } catch (e: SecurityException) {
            Log.w(TAG, "设不了精确闹钟", e)
        }
    }

    private fun pending(context: Context) = PendingIntent.getBroadcast(
        context, 0, Intent(context, DueReceiver::class.java).setAction(DueReceiver.FIRE),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
    )

    /** 方法通道 rucgo/due，见 lib/background/exact_alarm.dart。 */
    fun onCall(context: Context, activity: Activity?, call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "set" -> {
                    set(context, call.argument<Number>("at")!!.toLong(), call.argument<String>("note")!!)
                    result.success(null)
                }
                "cancel" -> {
                    cancel(context)
                    result.success(null)
                }
                "network" -> result.success(NetworkState.describe(context))
                "access" -> result.success(
                    mapOf(
                        "unrestricted" to context.getSystemService(PowerManager::class.java)
                            .isIgnoringBatteryOptimizations(context.packageName),
                        "alarms" to canSchedule(context),
                        "maker" to Build.MANUFACTURER,
                    )
                )
                "requestUnrestricted" -> {
                    open(
                        activity ?: context,
                        ownIntent(context, Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS),
                        Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS),
                        ownIntent(context, Settings.ACTION_APPLICATION_DETAILS_SETTINGS),
                    )
                    result.success(null)
                }
                "openAlarmSettings" -> {
                    if (Build.VERSION.SDK_INT >= 31) {
                        open(
                            activity ?: context,
                            ownIntent(context, Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM),
                            ownIntent(context, Settings.ACTION_APPLICATION_DETAILS_SETTINGS),
                        )
                    }
                    result.success(null)
                }
                "openAppSettings" -> {
                    open(activity ?: context, ownIntent(context, Settings.ACTION_APPLICATION_DETAILS_SETTINGS))
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("failed", e.message, null)
        }
    }

    private fun ownIntent(context: Context, action: String) =
        Intent(action, Uri.fromParts("package", context.packageName, null))

    /** 依次试，打开第一个有的：各家系统删掉的页面不一样。 */
    private fun open(context: Context, vararg intents: Intent) {
        for (intent in intents) {
            try {
                if (context !is Activity) intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                context.startActivity(intent)
                return
            } catch (_: android.content.ActivityNotFoundException) {
            } catch (_: SecurityException) {
            }
        }
        throw IllegalStateException("没有可以打开的设置页")
    }
}

class DueReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != FIRE) return DueAlarm.restore(context)
        try {
            ContextCompat.startForegroundService(context, Intent(context, DueService::class.java))
        } catch (e: IllegalStateException) {
            // 系统不许起。Dart 约了一次平常的叫醒垫后。
            Log.w("DueReceiver", "前台服务没起来", e)
        }
    }

    companion object {
        const val FIRE = "me.starrydream.rucgo_device.DUE"
    }
}

/** 办准时任务时的前台服务：自己起一个 Flutter 引擎跑 dueMain，它说做完了就停。 */
class DueService : Service() {
    private val main = Handler(Looper.getMainLooper())
    private var engine: FlutterEngine? = null
    private var channel: MethodChannel? = null
    private var awake: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val note = DueAlarm.take(this)
        val spec = LiveSpec(
            key = KEY,
            title = note?.optString("title").orEmpty(),
            text = "",
            chip = null,
            ongoing = true,
            segments = 0,
            done = 0,
            indeterminate = true,
            paused = false,
            alert = false,
            target = note?.optString("target").orEmpty(),
            actions = listOfNotNull(note?.optString("stop")?.takeIf { it.isNotEmpty() }?.let { LiveAction("stop", it, false) }),
        )
        // 由 startForegroundService 起的，不管做不做都要先挂上通知，否则系统会让 App 崩溃。
        val shown = LiveNotes.build(this, spec)
        val id = LiveNotes.notificationId(KEY)
        try {
            if (Build.VERSION.SDK_INT >= 29) startForeground(id, shown, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            else startForeground(id, shown)
        } catch (e: Exception) {
            Log.w(TAG, "挂不上前台通知", e)
            finish()
            return START_NOT_STICKY
        }
        if (engine == null) {
            stopHandler = { main.post { channel?.invokeMethod("stop", null) } }
            awake = getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "rucgo:due")
                .apply { acquire(LIMIT_MILLIS) }
            main.postDelayed(::finish, LIMIT_MILLIS)
            run()
        }
        return START_NOT_STICKY
    }

    private fun run() {
        val loader = FlutterInjector.instance().flutterLoader()
        if (!loader.initialized()) loader.startInitialization(applicationContext)
        loader.ensureInitializationCompleteAsync(applicationContext, null, main) {
            val engine = FlutterEngine(applicationContext)
            this.engine = engine
            channel = MethodChannel(engine.dartExecutor.binaryMessenger, "rucgo/due_service").also {
                it.setMethodCallHandler { call, result ->
                    if (call.method == "done") {
                        result.success(null)
                        main.post(::finish)
                    } else {
                        result.notImplemented()
                    }
                }
            }
            engine.dartExecutor.executeDartEntrypoint(
                DartExecutor.DartEntrypoint(
                    loader.findAppBundlePath(), "package:rucgo/background/due_jobs.dart", "dueMain"
                )
            )
        }
    }

    private fun finish() {
        if (Build.VERSION.SDK_INT >= 24) stopForeground(STOP_FOREGROUND_REMOVE)
        NotificationManagerCompat.from(this).cancel(LiveNotes.notificationId(KEY))
        stopSelf()
    }

    override fun onTimeout(startId: Int, fgsType: Int) = finish()

    override fun onDestroy() {
        stopHandler = null
        main.removeCallbacksAndMessages(null)
        channel?.setMethodCallHandler(null)
        engine?.destroy()
        engine = null
        awake?.takeIf { it.isHeld }?.release()
        super.onDestroy()
    }

    companion object {
        private const val TAG = "DueService"

        /** 与 LiveNotes 的各条错开：Remi 是 1，其余从 10 起。 */
        const val KEY = 5

        /** 最多开这么久。平常一件几分钟，做完就停。 */
        private const val LIMIT_MILLIS = 35 * 60 * 1000L

        /** 通知上的「停止」。 */
        @Volatile
        internal var stopHandler: (() -> Unit)? = null
    }
}
