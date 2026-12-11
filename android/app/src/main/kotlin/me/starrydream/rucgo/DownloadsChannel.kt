package me.starrydream.rucgo

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ContentValues
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.webkit.MimeTypeMap
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File

// 浏览器里下载的文件放进系统的「下载」目录，见 lib/systems/public_downloads.dart。
//
// 安卓 10 起往「下载」里写自己的文件走 MediaStore，不需要任何存储权限。更早的系统
// 要写外部存储得申请权限，为这点小事不值得弹窗，那边返回 null，Dart 侧把文件留在
// 应用自己的目录里照样能打开。
object DownloadsChannel {
    fun register(activity: Activity, messenger: BinaryMessenger) {
        MethodChannel(messenger, "rucgo/downloads").setMethodCallHandler { call, result ->
            when (call.method) {
                // 把一个已下载好的文件复制进「下载」。返回 {uri, name}：重名时系统会改成
                // 「名字 (1).pdf」这样，界面上显示的要是改过以后的名字。
                "save" -> {
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                        result.success(null)
                        return@setMethodCallHandler
                    }
                    val path = call.argument<String>("path")!!
                    val name = call.argument<String>("name")!!
                    val mime = call.argument<String>("mime")
                    try {
                        result.success(save(activity, File(path), name, mime))
                    } catch (e: Exception) {
                        result.error("save_failed", e.message, null)
                    }
                }
                // 用别的应用打开「下载」里的文件。没有能打开的应用时返回 false。
                "open" -> {
                    val uri = Uri.parse(call.argument<String>("uri")!!)
                    val mime = call.argument<String>("mime")
                        ?: activity.contentResolver.getType(uri)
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

    private fun save(activity: Activity, source: File, name: String, mime: String?): Map<String, String> {
        val resolver = activity.contentResolver
        val type = mime?.takeIf { it.isNotBlank() && it != "application/octet-stream" }
            ?: MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substringAfterLast('.', "").lowercase())
            ?: "application/octet-stream"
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
