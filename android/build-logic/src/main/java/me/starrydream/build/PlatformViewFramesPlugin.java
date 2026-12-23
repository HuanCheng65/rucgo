package me.starrydream.build;

import com.android.build.api.instrumentation.AsmClassVisitorFactory;
import com.android.build.api.instrumentation.ClassContext;
import com.android.build.api.instrumentation.ClassData;
import com.android.build.api.instrumentation.FramesComputationMode;
import com.android.build.api.instrumentation.InstrumentationParameters;
import com.android.build.api.instrumentation.InstrumentationScope;
import com.android.build.api.variant.ApplicationAndroidComponentsExtension;
import kotlin.Unit;
import org.gradle.api.Plugin;
import org.gradle.api.Project;
import org.objectweb.asm.ClassVisitor;

/**
 * 打包时改 Flutter 引擎里的 PlatformViewWrapper，让滑动网页时主线程不等画面交出去。改了什么见
 * {@link PlatformViewFramesVisitor}，为什么见 App 里的 PlatformViewFrames。
 */
public class PlatformViewFramesPlugin implements Plugin<Project> {
    @Override
    public void apply(Project project) {
        project.getPlugins().withId("com.android.application", plugin -> {
            ApplicationAndroidComponentsExtension components =
                    project.getExtensions().getByType(ApplicationAndroidComponentsExtension.class);
            components.onVariants(components.selector().all(), variant -> {
                variant.getInstrumentation().transformClassesWith(
                        Factory.class, InstrumentationScope.ALL, parameters -> Unit.INSTANCE);
                variant.getInstrumentation().setAsmFramesComputationMode(FramesComputationMode.COPY_FRAMES);
            });
        });
    }

    public abstract static class Factory implements AsmClassVisitorFactory<InstrumentationParameters.None> {
        @Override
        public ClassVisitor createClassVisitor(ClassContext context, ClassVisitor next) {
            return new PlatformViewFramesVisitor(getInstrumentationContext().getApiVersion().get(), next);
        }

        @Override
        public boolean isInstrumentable(ClassData data) {
            return data.getClassName().equals("io.flutter.plugin.platform.PlatformViewWrapper");
        }
    }
}
