package me.starrydream.rucgo

import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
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
    }
}
