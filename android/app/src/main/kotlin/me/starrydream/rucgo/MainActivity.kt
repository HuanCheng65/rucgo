package me.starrydream.rucgo

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.WindowManager
import android.window.SplashScreenView
import androidx.annotation.RequiresApi
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// local_auth 弹系统的验证框（BiometricPrompt）要求宿主是 FragmentActivity。
class MainActivity : FlutterFragmentActivity() {
    // 安卓 12 起，系统启动画面在 Flutter 第一帧画出时退场，默认把图标淡出。欢迎页的
    // 开场第一帧与启动画面重合，那一次要直接撤掉才接得上；别的启动照常淡出。哪一种由
    // Dart 侧定（`splashExit`），它和退场的回调谁先到都可能，两边各存一半。
    private var splash: SplashScreenView? = null
    private var splashCut: Boolean? = null
    private val splashHandler = Handler(Looper.getMainLooper())
    private val splashFallback = Runnable {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && splash != null) {
            if (splashCut == null) splashCut = false
            exitSplash()
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        ShaderCache.restore(applicationContext)
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            splashScreen.setOnExitAnimationListener { view ->
                splash = view
                exitSplash()
                if (splash != null) {
                    splashHandler.postDelayed(splashFallback, SPLASH_FALLBACK_MS)
                }
            }
        }
    }

    override fun onStop() {
        super.onStop()
        ShaderCache.save(applicationContext)
    }

    override fun onDestroy() {
        splashHandler.removeCallbacks(splashFallback)
        DownloadsChannel.clearPending()
        super.onDestroy()
    }

    @RequiresApi(Build.VERSION_CODES.S)
    private fun exitSplash() {
        val view = splash ?: return
        val cut = splashCut ?: return
        splash = null
        splashHandler.removeCallbacks(splashFallback)
        if (cut) {
            view.remove()
        } else {
            view.animate().alpha(0f).setDuration(SPLASH_FADE_MS).withEndAction { view.remove() }.start()
        }
    }

    // 付款码页面要的两件窗口级的事：禁止截屏录屏、把这块屏幕调到最亮。调亮在设置里
    // 可以关，所以是两个方法。都只作用于本应用的窗口，不碰系统设置，所以不需要任何
    // 权限，也不必为此引入插件。
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "rucgo/window")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "secure" -> {
                        if (call.arguments as Boolean) {
                            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        } else {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        }
                        result.success(null)
                    }
                    "brighten" -> {
                        val attrs = window.attributes
                        // -1 表示跟随系统亮度。
                        attrs.screenBrightness =
                            if (call.arguments as Boolean) WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_FULL
                            else WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                        window.attributes = attrs
                        result.success(null)
                    }
                    "splashExit" -> {
                        splashCut = call.arguments as Boolean
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) exitSplash()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        // 校园卡设置里设备没设锁屏密码时，一步带人去系统的安全设置；语音输入没有麦克风
        // 权限时去本应用的设置页。只是发一个系统自带的 Intent，不为此引入插件。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "rucgo/system")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "openSecuritySettings" -> {
                        try {
                            startActivity(Intent(Settings.ACTION_SECURITY_SETTINGS))
                            result.success(null)
                        } catch (e: ActivityNotFoundException) {
                            result.error("unavailable", e.message, null)
                        }
                    }
                    // 语音输入被拒了麦克风权限：直接到本应用的系统设置页，授权在里面。
                    "openAppSettings" -> {
                        try {
                            startActivity(
                                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null))
                            )
                            result.success(null)
                        } catch (e: ActivityNotFoundException) {
                            result.error("unavailable", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        InstallChannel.register(this, flutterEngine.dartExecutor.binaryMessenger)
        DownloadsChannel.register(this, flutterEngine.dartExecutor.binaryMessenger)
        // 写应用时模型用的浏览器。
        WebHost.register(this, flutterEngine)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        DownloadsChannel.onPermissionResult(requestCode, grantResults)
    }

    private companion object {
        // 别的启动里启动画面淡出的时长，与系统默认的退场差不多快。
        const val SPLASH_FADE_MS = 200L
        // 兜底时限：若 Dart 首帧前异常未能送达 splashExit，避免启动屏永久遮挡。
        const val SPLASH_FALLBACK_MS = 2500L
    }
}
