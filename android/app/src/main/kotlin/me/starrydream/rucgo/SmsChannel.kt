package me.starrydream.rucgo

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.provider.Telephony
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

// 能力层的 device.sms.list（lib/capabilities/device/sms.dart）：读收件箱。
//
// 只读 inbox，不发短信、不读别的。权限在第一次用时申请；安卓 13 起侧载的应用要先在
// 应用信息里「允许受限设置」才能给短信权限，那时系统框会直接说明，这里照常返回 false。
object SmsChannel {
    const val PERMISSION_REQUEST = 4702

    private var waiting: MethodChannel.Result? = null

    fun onPermissionResult(requestCode: Int, grantResults: IntArray): Boolean {
        if (requestCode != PERMISSION_REQUEST) return false
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        waiting?.success(granted)
        waiting = null
        return true
    }

    fun register(activity: Activity, messenger: BinaryMessenger) {
        MethodChannel(messenger, "rucgo/sms").setMethodCallHandler { call, result ->
            when (call.method) {
                "ensurePermission" -> {
                    if (granted(activity)) {
                        result.success(true)
                    } else if (waiting != null) {
                        result.error("busy", "正在等上一次授权", null)
                    } else {
                        waiting = result
                        ActivityCompat.requestPermissions(
                            activity, arrayOf(Manifest.permission.READ_SMS), PERMISSION_REQUEST
                        )
                    }
                }
                "list" -> {
                    if (!granted(activity)) {
                        result.error("denied", "没有短信权限", null)
                        return@setMethodCallHandler
                    }
                    val since = (call.argument<Number>("since") ?: 0).toLong()
                    val limit = (call.argument<Number>("limit") ?: 50).toInt()
                    // 查询放到后台线程：收件箱大时要几百毫秒。
                    Thread {
                        val rows = try {
                            query(activity, since, limit)
                        } catch (e: Exception) {
                            activity.runOnUiThread { result.error("failed", e.message, null) }
                            return@Thread
                        }
                        activity.runOnUiThread { result.success(rows) }
                    }.start()
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun granted(activity: Activity) =
        ContextCompat.checkSelfPermission(activity, Manifest.permission.READ_SMS) == PackageManager.PERMISSION_GRANTED

    private fun query(activity: Activity, since: Long, limit: Int): List<Map<String, Any?>> {
        val rows = mutableListOf<Map<String, Any?>>()
        activity.contentResolver.query(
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
}
