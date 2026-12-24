package me.starrydream.rucgo

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.IOException
import kotlin.concurrent.thread

/**
 * 从别的应用分享文字、截图过来：整理成待办的面板盖在那个应用上面，用完就关，人不离开
 * 群聊。
 *
 * 单独一个透明的 Activity，不用 MainActivity：后者是不透明的，会把那个应用整个盖住。界面
 * 由自己的 Flutter 引擎画，从 Dart 的 `shareMain` 进（lib/main.dart），与 App 是否开着
 * 无关；存下的待办在同一份文件里，App 回到前台时重读。
 */
class ShareActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        ShaderCache.restore(applicationContext)
        super.onCreate(savedInstanceState)
    }

    override fun onStop() {
        super.onStop()
        ShaderCache.save(applicationContext)
    }

    override fun getDartEntrypointFunctionName() = "shareMain"

    override fun getBackgroundMode() = BackgroundMode.transparent

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "rucgo/share")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "read" -> read(result)
                    // 打开 App 去某一页，地址与桌面小组件的相同。
                    "open" -> {
                        startActivity(
                            Intent(this, MainActivity::class.java)
                                .setAction(HomeWidgetLaunchIntent.HOME_WIDGET_LAUNCH_ACTION)
                                .setData(Uri.parse(call.arguments as String))
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        )
                        result.success(null)
                        finish()
                    }
                    "close" -> {
                        result.success(null)
                        finish()
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /** 分享来的内容。图片在别的线程读：对方可能要现取，几兆的图也不该卡住界面。 */
    private fun read(result: MethodChannel.Result) {
        val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
        val uris = streams()
        val main = Handler(Looper.getMainLooper())
        thread(name = "share-read") {
            try {
                val images = uris.take(MAX_IMAGES).map(::bytesOf)
                main.post { result.success(mapOf("text" to text, "images" to images)) }
            } catch (e: IOException) {
                main.post { result.error("unreadable", e.message, null) }
            } catch (e: SecurityException) {
                main.post { result.error("unreadable", e.message, null) }
            }
        }
    }

    private fun streams(): List<Uri> = when (intent.action) {
        Intent.ACTION_SEND_MULTIPLE ->
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                @Suppress("DEPRECATION") intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM)
            }.orEmpty()
        else ->
            listOfNotNull(
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION") intent.getParcelableExtra(Intent.EXTRA_STREAM)
                }
            )
    }
        // 只收别的应用经内容提供者给的；`file:` 地址可能指向本应用自己的私有文件。
        .filter { it.scheme == "content" && it.authority?.startsWith(packageName) != true }

    private fun bytesOf(uri: Uri): ByteArray {
        val input = contentResolver.openInputStream(uri) ?: throw IOException("打不开分享来的图片")
        return input.use {
            val out = ByteArrayOutputStream()
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val n = it.read(buffer)
                if (n < 0) break
                out.write(buffer, 0, n)
                if (out.size() > MAX_BYTES) throw IOException("图片超过 20 MB")
            }
            out.toByteArray()
        }
    }

    override fun finish() {
        super.finish()
        // 面板自己已经收起来了，窗口不再放一遍系统的退场。
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            overrideActivityTransition(OVERRIDE_TRANSITION_CLOSE, 0, 0)
        } else {
            @Suppress("DEPRECATION") overridePendingTransition(0, 0)
        }
    }

    private companion object {
        const val MAX_IMAGES = 4
        const val MAX_BYTES = 20 * 1024 * 1024
    }
}
