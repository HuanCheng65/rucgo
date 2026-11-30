package me.starrydream.rucgo

import android.content.Intent
import android.provider.Settings
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// local_auth 弹系统的验证框（BiometricPrompt）要求宿主是 FragmentActivity。
class MainActivity : FlutterFragmentActivity() {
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
                    else -> result.notImplemented()
                }
            }
        // 「安全与隐私」里设备没设锁屏密码时，一步带人去系统的安全设置。只是发一个
        // 系统自带的 Intent，不为此引入插件。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "rucgo/system")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "openSecuritySettings" -> {
                        startActivity(Intent(Settings.ACTION_SECURITY_SETTINGS))
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        InstallChannel.register(this, flutterEngine.dartExecutor.binaryMessenger)
    }
}
