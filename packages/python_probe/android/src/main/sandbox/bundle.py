"""打包时在电脑上运行：把标准库与各个库做成一份 marshal，动态库另放。

用法：python3.13 bundle.py <标准库 zip> <库所在的文件夹> <扩展所在的文件夹> <输出的 bundle> <输出的动态库文件夹>
运行它的 Python 要与手机上的同一个次版本，字节码才通用。
"""

import io
import marshal
import pathlib
import re
import shutil
import sys
import zipfile

ROOT = "/python"
# 隔离进程里用不上，或离开了界面、网络就没有意义的。
SKIP = re.compile(r"^(test|tests|idlelib|tkinter|turtledemo|ensurepip|lib2to3|venv|turtle.py|_pyrepl|pydoc_data|chaquopy|bin)(/|$)|/tests?/|\.dist-info/")
SKIP_NATIVE = {"_ssl", "_hashlib", "_sqlite3", "_xxtestfuzz", "xxlimited", "xxlimited_35", "xxsubtype"}


def collect(files):
    modules, data = {}, {}
    for name, content in files:
        if SKIP.search(name) or name.endswith((".pyc", ".pyi", ".pyx", ".pxd", ".pxi", ".h", ".c", ".so")) or ".so." in name:
            continue
        path = f"{ROOT}/{name}"
        if not name.endswith(".py"):
            data[path] = content
            continue
        package = name.endswith("/__init__.py")
        module = name.removesuffix("/__init__.py" if package else ".py").replace("/", ".")
        try:
            code = compile(content, path, "exec", dont_inherit=True, optimize=0)
        except SyntaxError:
            continue
        modules[module] = (package, path, marshal.dumps(code))
    return modules, data


def main(stdlib, site, dynload, bundle, native_out):
    site, dynload, native_out = map(pathlib.Path, (site, dynload, native_out))
    native_out.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(stdlib) as archive:
        modules, data = collect((n, archive.read(n)) for n in archive.namelist() if not n.endswith("/"))
    more, more_data = collect(
        (p.relative_to(site).as_posix(), p.read_bytes()) for p in sorted(site.rglob("*")) if p.is_file()
    )
    modules |= more
    data |= more_data
    native = {}
    for base in (dynload, site):
        for path in sorted(base.rglob("*.so*")):
            relative = path.relative_to(base)
            if base == dynload:
                relative = pathlib.Path(path.name)
            if relative.parts[0] == "chaquopy":
                # 别的扩展要连接的普通动态库，名字不能变。
                shutil.copy(path, native_out / path.name)
                continue
            module = ".".join((*relative.parts[:-1], path.name.split(".")[0]))
            if module in SKIP_NATIVE:
                continue
            native[module] = f"libpy.{module}.so"
            shutil.copy(path, native_out / native[module])
    here = pathlib.Path(__file__).parent
    for name in ("files", "rucgo_probe"):
        source = here / f"{name}.py"
        if not source.exists():
            source = here.parent / "python" / f"{name}.py"
        path = f"{ROOT}/rucgo/{name}.py"
        modules[f"rucgo_{name}" if name == "files" else name] = (
            False, path, marshal.dumps(compile(source.read_bytes(), path, "exec", dont_inherit=True)))
    out = io.BytesIO()
    marshal.dump({"modules": modules, "native": native, "data": data}, out)
    pathlib.Path(bundle).write_bytes(out.getvalue())
    print(f"{len(modules)} 个模块，{len(native)} 个扩展，{len(data)} 个数据文件，{len(out.getvalue())} 字节")


if __name__ == "__main__":
    main(*sys.argv[1:])
