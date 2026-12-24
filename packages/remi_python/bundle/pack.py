"""打包时在电脑上运行：把手机上用的整个 Python 做成一个 zip，装好后就是 /python。

由 build.py 调用：<Chaquopy 的标准库 zip> <解开的运行时> <装好的库> <证书> <输出的 zip>。
运行它的 Python 要与手机上的同一个次版本，字节码才通用。
"""

import compileall
import pathlib
import py_compile
import re
import shutil
import sys
import tempfile
import zipfile

VERSION = "python3.13"
# 界面、测试、编译用的，手机上用不到。
SKIP = re.compile(r"(^|/)(tests?|idlelib|tkinter|turtledemo|ensurepip|pydoc_data|config-3[^/]*|__pycache__|bin)/|\.(pyi|pyx|pxd|pxi|h|c)$")
SKIP_NATIVE = ("_xxtestfuzz", "xxlimited", "xxsubtype")


def main(stdlib, runtime, site, certificates, output):
    runtime, site = pathlib.Path(runtime), pathlib.Path(site)
    with tempfile.TemporaryDirectory() as folder:
        root = pathlib.Path(folder)
        library = root / "lib" / VERSION
        packages = library / "site-packages"
        with zipfile.ZipFile(stdlib) as archive:
            archive.extractall(library, [name for name in archive.namelist() if not SKIP.search(name)])
        dynload = library / "lib-dynload"
        dynload.mkdir()
        for path in (runtime / "lib-dynload").rglob("*.so"):
            if not path.name.startswith(SKIP_NATIVE):
                shutil.copy(path, dynload)
        for path in (runtime / "jniLibs").rglob("*_python.so"):
            shutil.copy(path, root / "lib")
        shutil.copy(next((runtime / "jniLibs").rglob(f"lib{VERSION}.so")), root / "lib")
        for path in site.rglob("*"):
            relative = path.relative_to(site).as_posix()
            if not path.is_file() or SKIP.search(relative):
                continue
            # chaquopy/lib 是几个库公用的动态库。
            target = root / "lib" / path.name if relative.startswith("chaquopy/lib/") else packages / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(path, target)
        # pip 装带命令的库时要找到解释器；真正运行的是 App 里的 sandbox.c。
        (root / "bin").mkdir()
        (root / "bin" / "python3").touch()
        shutil.copy(certificates, root / "lib" / "cacert.pem")
        # 按内容而不按修改时间认：解压之后时间会变。
        compileall.compile_dir(
            root / "lib", quiet=2, workers=0, stripdir=folder, prependdir="/python",
            invalidation_mode=py_compile.PycInvalidationMode.UNCHECKED_HASH)
        with zipfile.ZipFile(output, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
            for path in sorted(root.rglob("*")):
                if path.is_file():
                    # 时间写死：内容没变时做出来的文件也一样，不用重新上传和下载。
                    entry = zipfile.ZipInfo(path.relative_to(root).as_posix())
                    entry.compress_type = zipfile.ZIP_DEFLATED
                    archive.writestr(entry, path.read_bytes(), compresslevel=9)
            print(f"{len(archive.namelist())} 个文件，{pathlib.Path(output).stat().st_size / 1e6:.1f} MB")


if __name__ == "__main__":
    main(*sys.argv[1:])
