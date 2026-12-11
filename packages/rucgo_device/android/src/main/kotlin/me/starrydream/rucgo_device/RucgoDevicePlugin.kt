package me.starrydream.rucgo_device

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import android.provider.Telephony
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry

// 方法通道 rucgo/sms：能力层的 device.sms.list（lib/capabilities/device/sms.dart）。
//
// 做成插件而不是在 MainActivity 里登记：WorkManager、通知按钮在后台起的引擎只会自动注册
// 插件，后台跑迷你应用时也要读短信。后台没有界面，不能申请权限，只能看有没有。
//
// 只读收件箱，不发短信、不读别的。安卓 13 起侧载的应用要先在应用信息里「允许受限设置」
// 才能给短信权限，那时系统框会直接说明，这里照常返回 false。
class RucgoDevicePlugin : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler,
    PluginRegistry.RequestPermissionsResultListener {

    private lateinit var context: Context
    private lateinit var channel: MethodChannel
    private var activity: ActivityPluginBinding? = null
    private var waiting: MethodChannel.Result? = null
    private val main = Handler(Looper.getMainLooper())

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "rucgo/sms")
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding
        binding.addRequestPermissionsResultListener(this)
    }

    override fun onDetachedFromActivity() {
        activity?.removeRequestPermissionsResultListener(this)
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = onAttachedToActivity(binding)

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "ensurePermission" -> ensurePermission(activity?.activity, result)
            "list" -> {
                if (!granted(context)) {
                    result.error("denied", "没有短信权限", null)
                    return
                }
                val since = (call.argument<Number>("since") ?: 0).toLong()
                val limit = (call.argument<Number>("limit") ?: 50).toInt()
                // 查询放到后台线程：收件箱大时要几百毫秒。
                Thread {
                    try {
                        val rows = query(since, limit)
                        main.post { result.success(rows) }
                    } catch (e: Exception) {
                        main.post { result.error("failed", e.message, null) }
                    }
                }.start()
            }
            // 迷你应用关心的关键词：新短信含其中之一才叫醒后台。
            "watch" -> {
                SmsReceiver.setKeywords(context, call.argument<List<String>>("keywords") ?: emptyList())
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun ensurePermission(activity: Activity?, result: MethodChannel.Result) {
        if (granted(context) && receiveGranted(context)) return result.success(true)
        if (activity == null) return result.success(granted(context))
        if (waiting != null) return result.error("busy", "正在等上一次授权", null)
        waiting = result
        ActivityCompat.requestPermissions(
            activity, arrayOf(Manifest.permission.READ_SMS, Manifest.permission.RECEIVE_SMS), PERMISSION_REQUEST
        )
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray): Boolean {
        if (requestCode != PERMISSION_REQUEST) return false
        // 读得了就算成：收不到新短信广播时，打开应用回看也能补上。
        waiting?.success(granted(context))
        waiting = null
        return true
    }

    private fun query(since: Long, limit: Int): List<Map<String, Any?>> {
        val rows = mutableListOf<Map<String, Any?>>()
        context.contentResolver.query(
            Telephony.Sms.Inbox.CONTENT_URI,
            arrayOf(Telephony.Sms._ID, Telephony.Sms.ADDRESS, Telephony.Sms.BODY, Telephony.Sms.DATE),
            "${Telephony.Sms.DATE} > ?",
            arrayOf(since.toString()),
            "${Telephony.Sms.DATE} DESC",
        )?.use { c ->
            while (c.moveToNext() && rows.size < limit) {
                rows.add(
                    mapOf(
                        "id" to c.getLong(0).toString(),
                        "from" to c.getString(1),
                        "body" to c.getString(2),
                        "at" to c.getLong(3),
                    )
                )
            }
        }
        return rows
    }

    companion object {
        const val PERMISSION_REQUEST = 4702

        fun granted(context: Context) =
            ContextCompat.checkSelfPermission(context, Manifest.permission.READ_SMS) == PackageManager.PERMISSION_GRANTED

        fun receiveGranted(context: Context) =
            ContextCompat.checkSelfPermission(context, Manifest.permission.RECEIVE_SMS) == PackageManager.PERMISSION_GRANTED
    }
}
