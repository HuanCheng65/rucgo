package me.starrydream.build;

import org.objectweb.asm.ClassVisitor;
import org.objectweb.asm.MethodVisitor;
import org.objectweb.asm.Opcodes;

/**
 * 改两处：draw() 里的 Surface.unlockCanvasAndPost 换成 PlatformViewFrames.post；draw()、
 * resizeRenderTarget()、release() 一开始先调 PlatformViewFrames.flush，把还没交出去的那一帧交掉。
 *
 * <p>引擎里的写法变了就让打包失败，不悄悄漏掉。
 */
public class PlatformViewFramesVisitor extends ClassVisitor {
    private static final String FRAMES = "me/starrydream/rucgo/PlatformViewFrames";

    private int flushes;
    private int posts;

    public PlatformViewFramesVisitor(int api, ClassVisitor next) {
        super(api, next);
    }

    @Override
    public MethodVisitor visitMethod(int access, String name, String descriptor, String signature, String[] exceptions) {
        MethodVisitor next = super.visitMethod(access, name, descriptor, signature, exceptions);
        boolean draw = name.equals("draw") && descriptor.equals("(Landroid/graphics/Canvas;)V");
        boolean resize = name.equals("resizeRenderTarget") && descriptor.equals("(II)V");
        boolean release = name.equals("release") && descriptor.equals("()V");
        if (!draw && !resize && !release) return next;
        return new MethodVisitor(api, next) {
            @Override
            public void visitCode() {
                super.visitCode();
                super.visitVarInsn(Opcodes.ALOAD, 0);
                super.visitMethodInsn(Opcodes.INVOKESTATIC, FRAMES, "flush", "(Landroid/view/View;)V", false);
                flushes++;
            }

            @Override
            public void visitMethodInsn(int opcode, String owner, String method, String type, boolean isInterface) {
                if (draw && owner.equals("android/view/Surface") && method.equals("unlockCanvasAndPost")) {
                    super.visitVarInsn(Opcodes.ALOAD, 0);
                    super.visitMethodInsn(Opcodes.INVOKESTATIC, FRAMES, "post",
                            "(Landroid/view/Surface;Landroid/graphics/Canvas;Landroid/view/View;)V", false);
                    posts++;
                    return;
                }
                super.visitMethodInsn(opcode, owner, method, type, isInterface);
            }

            @Override
            public void visitMaxs(int stack, int locals) {
                super.visitMaxs(stack + 1, locals);
            }
        };
    }

    @Override
    public void visitEnd() {
        // draw 里正常画完与出错时各有一处。
        if (flushes != 3 || posts != 2) {
            throw new IllegalStateException("Flutter 引擎的 PlatformViewWrapper 与预期不同（" + flushes + "、" + posts
                    + "）。多半是升级后引擎已自带延后交画面的修复（flutter/flutter#195861），"
                    + "那就删掉 android/build-logic 与 PlatformViewFrames.java");
        }
        super.visitEnd();
    }
}
