package me.starrydream.rucgo

import android.annotation.SuppressLint
import android.content.Context
import android.content.MutableContextWrapper
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.ImageReader
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.view.ViewGroup
import android.view.WindowManager
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream

/**
 * 写应用时模型用的浏览器（lib/miniapp/browser/web_host.dart）。
 *
 * WebView 不放在 App 的界面里，放在 App 自己建的一块私有虚拟屏幕上：App 切到后台、
 * 用户去用别的 App 时它照样渲染、照样跑脚本。读页面、点、填都走 DevTools（CDP），
 * 所以这里只管建和拆、截图。调试开关只在浏览器开着时打开。
 */
object WebHost {
    private var channel: MethodChannel? = null

    private var thread: HandlerThread? = null
    private var sink: ImageReader? = null
    private var display: VirtualDisplay? = null
    private var windows: WindowManager? = null
    private var root: FrameLayout? = null
    private var web: WebView? = null

    fun register(context: Context, engine: FlutterEngine) {
        val app = context.applicationContext
        val ch = MethodChannel(engine.dartExecutor.binaryMessenger, "rucgo/web")
        channel = ch
        ch.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "start" -> {
                        start(
                            app,
                            call.argument<Int>("width")!!,
                            call.argument<Int>("height")!!,
                            call.argument<Int>("dpi")!!,
                            call.argument<String>("marker")!!,
                        )
                        result.success(null)
                    }
                    "shot" -> result.success(shot(call.argument<Int>("maxWidth")!!, call.argument<Int>("quality")!!))
                    "stop" -> {
                        stop()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Throwable) {
                result.error("failed", e.toString(), null)
            }
        }
    }

    /** 建虚拟屏幕、在上面开窗口、放 WebView，载入一页标题是 [marker] 的空页，好让 CDP 认出它。 */
    @SuppressLint("SetJavaScriptEnabled")
    private fun start(app: Context, width: Int, height: Int, dpi: Int, marker: String) {
        stop()
        WebView.setWebContentsDebuggingEnabled(true)
        // 虚拟屏幕总得有个地方出画面。截图不从这里取（页面不动时这里没有新帧），收到就扔。
        val t = HandlerThread("rucgo-web-sink").also { it.start() }
        thread = t
        val reader = ImageReader.newInstance(width, height, PixelFormat.RGBA_8888, 2)
        reader.setOnImageAvailableListener({ r -> r.acquireLatestImage()?.close() }, Handler(t.looper))
        sink = reader

        // 不带 PUBLIC 标志就是私有的：只有本应用能往上放窗口，不需要任何权限。
        val vd = app.getSystemService(DisplayManager::class.java).createVirtualDisplay(
            "rucgo-web", width, height, dpi, reader.surface,
            DisplayManager.VIRTUAL_DISPLAY_FLAG_OWN_CONTENT_ONLY,
        )
        display = vd

        // 窗口挂在应用的上下文上，不挂在 Activity 上：Activity 退到后台时它不跟着藏起来。
        val displayContext = app.createDisplayContext(vd.display)
        val winContext = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            displayContext.createWindowContext(WindowManager.LayoutParams.TYPE_PRIVATE_PRESENTATION, null)
        } else {
            displayContext
        }
        val wm = winContext.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        windows = wm
        val box = FrameLayout(winContext)
        root = box
        wm.addView(box, WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.TYPE_PRIVATE_PRESENTATION,
            // 不抢焦点、不收触摸：输入都从 CDP 来。
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED,
            PixelFormat.OPAQUE,
        ))

        // 以后挪进面板时要换底层上下文，所以包一层可换的。
        val view = WebView(MutableContextWrapper(winContext))
        view.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            // 只有一页：新窗口（target=_blank、window.open）都在这一页里打开。
            setSupportMultipleWindows(false)
            javaScriptCanOpenWindowsAutomatically = true
            mixedContentMode = WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
            useWideViewPort = true
            // 不缩小整页：点的坐标按页面原本的大小算，缩放了会点偏。
            loadWithOverviewMode = false
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            view.setRendererPriorityPolicy(WebView.RENDERER_PRIORITY_IMPORTANT, false)
        }
        view.webViewClient = object : WebViewClient() {
            // 网页想拉起别的 App（weixin://、intent:// 之类）一律不跟。
            override fun shouldOverrideUrlLoading(v: WebView, request: WebResourceRequest): Boolean =
                request.url.scheme !in WEB_SCHEMES

            // 网页渲染进程没了：别让整个 App 跟着崩，告诉 Dart 这一页没了。
            override fun onRenderProcessGone(v: WebView, detail: RenderProcessGoneDetail): Boolean {
                if (v === web) {
                    stop()
                    val crashed = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && detail.didCrash()
                    channel?.invokeMethod("gone", if (crashed) "crash" else "killed")
                }
                return true
            }
        }
        web = view
        box.addView(view, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        view.loadUrl("data:text/html;charset=utf-8," + Uri.encode("<title>$marker</title>"))
    }

    /** 让 WebView 自己画到一张图上，缩到不宽于 [maxWidth]，存成 JPEG。 */
    private fun shot(maxWidth: Int, quality: Int): ByteArray? {
        val view = web ?: return null
        if (view.width == 0 || view.height == 0) return null
        val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
        view.draw(Canvas(bitmap))
        val scaled = if (bitmap.width > maxWidth) {
            Bitmap.createScaledBitmap(bitmap, maxWidth, bitmap.height * maxWidth / bitmap.width, true)
        } else {
            bitmap
        }
        return ByteArrayOutputStream().use {
            scaled.compress(Bitmap.CompressFormat.JPEG, quality, it)
            it.toByteArray()
        }
    }

    private fun stop() {
        web?.let {
            (it.parent as? ViewGroup)?.removeView(it)
            it.destroy()
        }
        web = null
        root?.let { runCatching { windows?.removeView(it) } }
        root = null
        windows = null
        display?.release()
        display = null
        val reader = sink
        sink = null
        thread?.let { t ->
            Handler(t.looper).post { reader?.close() }
            t.quitSafely()
        }
        thread = null
        WebView.setWebContentsDebuggingEnabled(false)
    }

    private val WEB_SCHEMES = setOf("http", "https", "about", "data", "blob", "javascript")
}
