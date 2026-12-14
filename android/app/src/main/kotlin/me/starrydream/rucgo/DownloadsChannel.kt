package me.starrydream.rucgo

import android.Manifest
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.webkit.MimeTypeMap
import androidx.annotation.RequiresApi
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

// 下载的文件（浏览器里的下载、通知附件）放进系统的「下载」目录，见
// lib/systems/public_downloads.dart。
//
// 安卓 10 起往「下载」里写自己的文件走 MediaStore，不需要任何存储权限。更早的系统
// 直接写外部存储的 Download 文件夹，要先申请存储权限；用户拒绝时返回 null，Dart 侧
// 把文件留在应用自己的目录里，照样能打开。
object DownloadsChannel {
    const val PERMISSION_REQUEST = 4701

    private val ioExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    // 安卓 9 及以下申请存储权限期间挂着的那次保存，等权限结果回来再做。
    private var pending: (() -> Unit)? = null
    private var denied: (() -> Unit)? = null

    /// MainActivity 收到权限结果时转给这里。
    fun onPermissionResult(requestCode: Int, grantResults: IntArray): Boolean {
        if (requestCode != PERMISSION_REQUEST) return false
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        val run = if (granted) pending else denied
        pending = null
        denied = null
        run?.invoke()
        return true
    }

    /// Activity 销毁时清理未返回的权限回调，避免单例间接持有已销毁的 Activity。
    fun clearPending() {
        pending = null
        denied = null
    }

    fun register(activity: Activity, messenger: BinaryMessenger) {
        val appContext = activity.applicationContext
        MethodChannel(messenger, "rucgo/downloads").setMethodCallHandler { call, result ->
            when (call.method) {
                // 把一个已下载好的文件复制进「下载」。返回 {uri, name}：重名时系统会改成
                // 「名字 (1).pdf」这样，界面上显示的要是改过以后的名字。
                "save" -> {
                    val path = call.argument<String>("path")!!
                    val name = call.argument<String>("name")!!
                    val mime = call.argument<String>("mime")
                    val run = {
                        // 大文件拷贝移出主线程，避免写入 MediaStore 时掉帧或触发 ANR。
                        ioExecutor.execute {
                            try {
                                val saved =
                                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) save(appContext, File(path), name, mime)
                                    else saveLegacy(appContext, File(path), name, mime)
                                mainHandler.post { result.success(saved) }
                            } catch (e: Exception) {
                                mainHandler.post { result.error("save_failed", e.message, null) }
                            }
                        }
                    }
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q || hasLegacyPermission(appContext)) {
                        run()
                    } else {
                        // 上一次申请还没回来就又来一次，上一次按拒绝处理，不让它一直挂着。
                        denied?.invoke()
                        pending = run
                        denied = { result.success(null) }
                        ActivityCompat.requestPermissions(
                            activity,
                            arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE),
                            PERMISSION_REQUEST,
                        )
                    }
                }
                // 用别的应用打开「下载」里的文件。没有能打开的应用时返回 false。
                "open" -> {
                    val uri = Uri.parse(call.argument<String>("uri")!!)
                    val mime = call.argument<String>("mime")
                        ?: appContext.contentResolver.getType(uri)
                        ?: "*/*"
                    val intent = Intent(Intent.ACTION_VIEW)
                        .setDataAndType(uri, mime)
                        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    try {
                        activity.startActivity(intent)
                        result.success(true)
                    } catch (e: ActivityNotFoundException) {
                        result.success(false)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun hasLegacyPermission(context: Context) =
        ContextCompat.checkSelfPermission(context, Manifest.permission.WRITE_EXTERNAL_STORAGE) ==
            PackageManager.PERMISSION_GRANTED

    private fun mimeOf(name: String, mime: String?) =
        mime?.takeIf { it.isNotBlank() && it != "application/octet-stream" }
            ?: MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substringAfterLast('.', "").lowercase())
            ?: "application/octet-stream"

    // 安卓 9 及以下：直接写进外部存储的 Download 文件夹，重名时照安卓 10 起的样子加
    // 「 (1)」，再通知媒体库，文件管理器和「下载」应用里才看得到。返回路径，打开时由
    // open_filex 的 FileProvider 递给别的应用。
    @Suppress("DEPRECATION")
    private fun saveLegacy(context: Context, source: File, name: String, mime: String?): Map<String, String> {
        val type = mimeOf(name, mime)
        val dir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
        dir.mkdirs()
        val dot = name.lastIndexOf('.').takeIf { it > 0 } ?: name.length
        val stem = name.substring(0, dot)
        val ext = name.substring(dot)
        var target = File(dir, name)
        var n = 1
        while (target.exists()) target = File(dir, "$stem ($n)$ext").also { n++ }
        source.copyTo(target)
        MediaScannerConnection.scanFile(context, arrayOf(target.path), arrayOf(type), null)
        return mapOf("path" to target.path, "name" to target.name, "mime" to type)
    }

    @RequiresApi(Build.VERSION_CODES.Q)
    private fun save(context: Context, source: File, name: String, mime: String?): Map<String, String> {
        val resolver = context.contentResolver
        val type = mimeOf(name, mime)
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, name)
            put(MediaStore.Downloads.MIME_TYPE, type)
            put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
            // 写完之前别的应用看不到，免得文件管理器里出现半截文件。
            put(MediaStore.Downloads.IS_PENDING, 1)
        }
        val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
            ?: throw IllegalStateException("MediaStore 没有建出文件")
        try {
            resolver.openOutputStream(uri)!!.use { out ->
                source.inputStream().use { it.copyTo(out) }
            }
            resolver.update(uri, ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) }, null, null)
        } catch (e: Exception) {
            resolver.delete(uri, null, null)
            throw e
        }
        var saved = name
        resolver.query(uri, arrayOf(MediaStore.Downloads.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) saved = it.getString(0) ?: name
        }
        return mapOf("uri" to uri.toString(), "name" to saved, "mime" to type)
    }
}
