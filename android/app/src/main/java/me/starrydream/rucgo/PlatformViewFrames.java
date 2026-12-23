package me.starrydream.rucgo;

import android.graphics.Canvas;
import android.os.Handler;
import android.os.Looper;
import android.util.Log;
import android.view.Surface;
import android.view.View;

import java.util.Map;
import java.util.WeakHashMap;

/**
 * 嵌在 Flutter 里的网页画好一帧以后，等 App 这一轮界面画完再交出去。
 *
 * <p>引擎原来在画的过程中就交，主线程要等渲染线程把它处理完，每帧堵几毫秒，在高刷屏上滑动网页就会掉帧。
 * 官方已在 flutter/flutter#195861 修好，但 3.50.4 及以前的正式版都没有带上，这里照它的做法补。引擎的
 * PlatformViewWrapper 在打包时改成调用这里，见 android/build-logic。升级到带这处修复的版本后打包会
 * 报错提醒，届时连同 build-logic 一起删掉。
 *
 * <p>只在主线程上用。
 */
public final class PlatformViewFrames {
    private static final Handler HANDLER = new Handler(Looper.getMainLooper());

    /** 每个网页最多一帧等着交。 */
    private static final Map<View, Pending> WAITING = new WeakHashMap<>();

    private PlatformViewFrames() {}

    /** 代替 {@link Surface#unlockCanvasAndPost}。 */
    public static void post(Surface surface, Canvas canvas, View wrapper) {
        flush(wrapper);
        Pending pending = new Pending(surface, canvas);
        WAITING.put(wrapper, pending);
        // 插到最前面：这一轮界面画完紧接着就交，不拖到下一帧。
        HANDLER.postAtFrontOfQueue(pending);
    }

    /** 把还没交的那一帧马上交掉。要再画、改大小、拆掉之前都得先交，画布同时只能借出一张。 */
    public static void flush(View wrapper) {
        Pending pending = WAITING.remove(wrapper);
        if (pending == null) return;
        HANDLER.removeCallbacks(pending);
        pending.run();
    }

    private static final class Pending implements Runnable {
        private final Surface surface;
        private final Canvas canvas;
        private boolean done;

        Pending(Surface surface, Canvas canvas) {
            this.surface = surface;
            this.canvas = canvas;
        }

        @Override
        public void run() {
            if (done) return;
            done = true;
            try {
                surface.unlockCanvasAndPost(canvas);
            } catch (IllegalStateException | IllegalArgumentException error) {
                // 画面已经被系统收走，这一帧本来也没有地方可放。
                Log.w("PlatformViewFrames", "这一帧没有交出去", error);
            }
        }
    }
}
