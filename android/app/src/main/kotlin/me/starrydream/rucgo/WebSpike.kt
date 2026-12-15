package me.starrydream.rucgo

import android.app.Activity
import android.content.Context
import android.content.MutableContextWrapper
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.Image
import android.media.ImageReader
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.view.ViewGroup
import android.view.WindowManager
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import io.flutter.view.TextureRegistry
import java.io.ByteArrayOutputStream
import java.util.concurrent.atomic.AtomicLong

// 网页调试试验第四轮（lib/miniapp_spike/webview_cdp_spike.dart）：WebView 不放在 App 的界面
// 里，放在 App 自己建的一块看不见的屏幕（私有虚拟屏幕）上，App 切到后台它也照样出帧。
// - 虚拟屏幕的画面平时进一个只管收帧的 ImageReader（收下、留最后一帧、其余丢掉）；
//   小窗露出来时改进 Flutter 的纹理，小窗显示的就是它的实时画面。
// - 要点、要打字时，把 WebView 从虚拟屏幕的窗口挪进 Flutter 的原生视图（面板），用完挪回去。
// 只是试验，验证这三件事能不能成，不是正式实现。
class WebSpike private constructor(private val activity: Activity, engine: FlutterEngine) {
    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "rucgo/web_spike")
    private val textures = engine.renderer
    private val main = Handler(Looper.getMainLooper())

    private var thread: HandlerThread? = null
    private var sinkHandler: Handler? = null
    private var sink: ImageReader? = null
    private var last: Image? = null
    private val sinkFrames = AtomicLong()

    private var display: VirtualDisplay? = null
    private var producer: TextureRegistry.SurfaceProducer? = null
    private var windows: WindowManager? = null
    private var root: FrameLayout? = null
    private var windowContext: Context? = null
    private var web: WebView? = null
    private var showing = false

    init {
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "start" -> result.success(start(
                        call.argument<String>("url")!!,
                        call.argument<Int>("width")!!,
                        call.argument<Int>("height")!!,
                        call.argument<Int>("dpi")!!,
                    ))
                    "show" -> {
                        show(call.arguments as Boolean)
                        result.success(null)
                    }
                    "eval" -> {
                        val view = web ?: return@setMethodCallHandler result.error("none", "还没开始", null)
                        view.evaluateJavascript(call.arguments as String) { result.success(it) }
                    }
                    "state" -> result.success(mapOf(
                        "sinkFrames" to sinkFrames.get(),
                        "displayState" to (display?.display?.state ?: -1),
                        "showing" to showing,
                        "where" to when (web?.parent) {
                            null -> "none"
                            root -> "virtual"
                            else -> "panel"
                        },
                    ))
                    "displayShot" -> displayShot { result.success(it) }
                    "drawShot" -> result.success(drawShot())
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
        engine.platformViewsController.registry.registerViewFactory(PANEL, object : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
            override fun create(context: Context, viewId: Int, args: Any?): PlatformView = Panel(context)
        })
    }

    /** 建虚拟屏幕、在上面开窗口、放 WebView、载入网页。返回小窗用的纹理编号。 */
    private fun start(url: String, width: Int, height: Int, dpi: Int): Map<String, Any> {
        stop()
        WebView.setWebContentsDebuggingEnabled(true)
        val t = HandlerThread("web-spike-sink").also { it.start() }
        thread = t
        val handler = Handler(t.looper)
        sinkHandler = handler
        val reader = ImageReader.newInstance(width, height, PixelFormat.RGBA_8888, 3)
        reader.setOnImageAvailableListener({ r ->
            val image = r.acquireLatestImage() ?: return@setOnImageAvailableListener
            sinkFrames.incrementAndGet()
            last?.close()
            last = image
        }, handler)
        sink = reader

        val p = textures.createSurfaceProducer(TextureRegistry.SurfaceLifecycle.manual)
        p.setSize(width, height)
        producer = p

        val manager = activity.getSystemService(DisplayManager::class.java)
        // 不带 PUBLIC 标志就是私有的：只有本应用能往上放窗口，不需要任何权限。
        val vd = manager.createVirtualDisplay(
            "rucgo-web", width, height, dpi, reader.surface,
            DisplayManager.VIRTUAL_DISPLAY_FLAG_OWN_CONTENT_ONLY,
        )
        display = vd

        // 窗口挂在应用自己的上下文上，不挂在 Activity 上：Activity 退到后台时它不跟着藏起来。
        val displayContext = activity.applicationContext.createDisplayContext(vd.display)
        val winContext = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            displayContext.createWindowContext(WindowManager.LayoutParams.TYPE_PRIVATE_PRESENTATION, null)
        } else {
            displayContext
        }
        windowContext = winContext
        val wm = winContext.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        windows = wm
        val box = FrameLayout(winContext)
        root = box
        wm.addView(box, WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.TYPE_PRIVATE_PRESENTATION,
            // 不抢焦点、不收触摸：输入只在面板里给。
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED,
            PixelFormat.OPAQUE,
        ))

        // 换宿主时改它的底层上下文：在虚拟屏幕上用窗口上下文，在面板里用 Activity。
        val view = WebView(MutableContextWrapper(winContext))
        view.settings.javaScriptEnabled = true
        view.settings.domStorageEnabled = true
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            view.setRendererPriorityPolicy(WebView.RENDERER_PRIORITY_IMPORTANT, false)
        }
        view.webViewClient = object : WebViewClient() {
            override fun onPageFinished(v: WebView, u: String) {
                channel.invokeMethod("loaded", u)
            }
        }
        web = view
        box.addView(view, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        view.loadUrl(url)
        return mapOf(
            "texture" to p.id(),
            "windowContext" to (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R),
            "displayState" to vd.display.state,
        )
    }

    /** 小窗露出来时画面进 Flutter 纹理，否则进收帧的那个。 */
    private fun show(on: Boolean) {
        val vd = display ?: return
        val surface = if (on) producer?.surface else sink?.surface
        vd.surface = surface
        showing = on
    }

    /** 虚拟屏幕上最近的一帧（只有画面进收帧那个的时候才是新的）。 */
    private fun displayShot(done: (ByteArray?) -> Unit) {
        val handler = sinkHandler ?: return done(null)
        handler.post {
            val image = last
            val bytes = image?.let {
                val plane = it.planes[0]
                val rowPixels = plane.rowStride / plane.pixelStride
                val full = Bitmap.createBitmap(rowPixels, it.height, Bitmap.Config.ARGB_8888)
                full.copyPixelsFromBuffer(plane.buffer.rewind())
                val cropped = Bitmap.createBitmap(full, 0, 0, it.width, it.height)
                jpeg(cropped)
            }
            main.post { done(bytes) }
        }
    }

    /** 让 WebView 自己画到一张图上，和上一轮 takeScreenshot 一样。 */
    private fun drawShot(): ByteArray? {
        val view = web ?: return null
        if (view.width == 0 || view.height == 0) return null
        val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
        view.draw(Canvas(bitmap))
        return jpeg(bitmap)
    }

    private fun jpeg(bitmap: Bitmap): ByteArray {
        val half = Bitmap.createScaledBitmap(bitmap, bitmap.width / 2, bitmap.height / 2, true)
        return ByteArrayOutputStream().use {
            half.compress(Bitmap.CompressFormat.JPEG, 60, it)
            it.toByteArray()
        }
    }

    private fun moveTo(parent: ViewGroup, base: Context) {
        val view = web ?: return
        (view.parent as? ViewGroup)?.removeView(view)
        (view.context as MutableContextWrapper).baseContext = base
        parent.addView(view, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
    }

    /** 面板：Flutter 里的原生视图。建出来时把 WebView 挪进来，撤掉时挪回虚拟屏幕。 */
    private inner class Panel(context: Context) : PlatformView {
        private val box = FrameLayout(context)

        init {
            moveTo(box, activity)
            channel.invokeMethod("moved", "panel")
        }

        override fun getView() = box

        override fun dispose() {
            val back = root ?: return
            val ctx = windowContext ?: return
            if (web?.parent === box) {
                moveTo(back, ctx)
                channel.invokeMethod("moved", "virtual")
            }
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
        windowContext = null
        display?.release()
        display = null
        producer?.release()
        producer = null
        val handler = sinkHandler
        val reader = sink
        handler?.post {
            last?.close()
            last = null
            reader?.close()
        }
        thread?.quitSafely()
        thread = null
        sinkHandler = null
        sink = null
        showing = false
        sinkFrames.set(0)
        WebView.setWebContentsDebuggingEnabled(false)
    }

    companion object {
        private const val PANEL = "rucgo/web_spike_panel"

        fun register(activity: Activity, engine: FlutterEngine) {
            WebSpike(activity, engine)
        }
    }
}
