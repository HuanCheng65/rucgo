"""内存里的文件：隔离进程不能打开任何文件，`open`、`os`、`pathlib`、`tempfile` 都改到这里。

只管 Python 这一层。C 写的库自己去打开路径的（如 `lxml.etree.parse("a.xml")`）打不开，要先读成字节。
"""

import builtins
import errno
import importlib.util
import io
import os
import pathlib
import shutil
import stat
import sys
import tempfile
import time
from importlib.abc import SourceLoader
from importlib.metadata import DistributionFinder, PathDistribution

_files = {}
_folders = {"/": 0.0}
_times = {}


def _path(path):
    return os.path.normpath(os.path.join(_here[0], os.fsdecode(path)))


_here = ["/work"]


def _missing(path):
    return FileNotFoundError(errno.ENOENT, os.strerror(errno.ENOENT), path)


def add(path, content):
    """放进一个文件，上面的文件夹一起建好。"""
    path = _path(path)
    folder(os.path.dirname(path))
    _files[path] = bytes(content)
    _times[path] = time.time()


def folder(path):
    path = _path(path)
    while path not in _folders:
        _folders[path] = time.time()
        path = os.path.dirname(path)


def under(path):
    """这个文件夹下的全部文件。"""
    return {name: content for name, content in _files.items() if name.startswith(path + "/")}


class _File(io.BytesIO):
    def __init__(self, path, mode, readable, writable):
        super().__init__(b"" if "w" in mode or "x" in mode else _files.get(path, b""))
        self.name, self.mode = path, mode
        self._path, self._can = path, (readable, writable)
        self._append = "a" in mode
        if writable:
            self._save()

    def _save(self):
        _files[self._path] = self.getvalue()
        _times[self._path] = time.time()

    def readable(self):
        return self._can[0]

    def writable(self):
        return self._can[1]

    def read(self, *args):
        if not self._can[0]:
            raise io.UnsupportedOperation("not readable")
        return super().read(*args)

    def write(self, data):
        if not self._can[1]:
            raise io.UnsupportedOperation("not writable")
        if self._append:
            self.seek(0, io.SEEK_END)
        return super().write(data)

    def flush(self):
        super().flush()
        if self._can[1]:
            self._save()

    def close(self):
        if not self.closed and self._can[1] and self._path in _files:
            self._save()
        super().close()


def _open(file, mode="r", buffering=-1, encoding=None, errors=None, newline=None, closefd=True, opener=None):
    if isinstance(file, int):
        return _real_open(file, mode, buffering, encoding, errors, newline, closefd, opener)
    path = _path(file)
    if path in _folders:
        raise IsADirectoryError(errno.EISDIR, os.strerror(errno.EISDIR), path)
    exists = path in _files
    if "r" in mode and not exists:
        raise _missing(path)
    if "x" in mode and exists:
        raise FileExistsError(errno.EEXIST, os.strerror(errno.EEXIST), path)
    if not exists and os.path.dirname(path) not in _folders:
        raise _missing(path)
    update = "+" in mode
    raw = _File(path, mode, "r" in mode or update, "r" not in mode or update)
    if "b" in mode:
        return raw
    text = io.TextIOWrapper(raw, encoding or "utf-8", errors, newline)
    text.mode = mode
    return text


def _stat(path, *, dir_fd=None, follow_symlinks=True):
    if isinstance(path, int):
        return _real_stat(path)
    path = _path(path)
    if path in _files:
        return os.stat_result((stat.S_IFREG | 0o644, 0, 0, 1, 0, 0, len(_files[path]), *[_times[path]] * 3))
    if path in _folders:
        return os.stat_result((stat.S_IFDIR | 0o755, 0, 0, 1, 0, 0, 0, *[_folders[path]] * 3))
    raise _missing(path)


def _listdir(path="."):
    path = _path(path)
    if path not in _folders:
        raise _missing(path)
    start = path.rstrip("/") + "/"
    return sorted({name[len(start):].split("/")[0] for name in (*_files, *_folders) if name.startswith(start) and name != start})


class _Entry:
    def __init__(self, parent, name):
        self.name, self.path = name, os.path.join(parent, name)

    def __fspath__(self):
        return self.path

    def stat(self, *, follow_symlinks=True):
        return _stat(self.path)

    def is_dir(self, *, follow_symlinks=True):
        return _path(self.path) in _folders

    def is_file(self, *, follow_symlinks=True):
        return _path(self.path) in _files

    def is_symlink(self):
        return False

    def is_junction(self):
        return False


class _Scan:
    def __init__(self, entries):
        self._entries = iter(entries)

    def __iter__(self):
        return self._entries

    def __next__(self):
        return next(self._entries)

    def __enter__(self):
        return self

    def __exit__(self, *_):
        pass

    def close(self):
        pass


def _scandir(path="."):
    return _Scan([_Entry(os.fspath(path), name) for name in _listdir(path)])


def _mkdir(path, mode=0o777, *, dir_fd=None):
    path = _path(path)
    if path in _folders or path in _files:
        raise FileExistsError(errno.EEXIST, os.strerror(errno.EEXIST), path)
    if os.path.dirname(path) not in _folders:
        raise _missing(path)
    _folders[path] = time.time()


def _remove(path, *, dir_fd=None):
    path = _path(path)
    if path not in _files:
        raise _missing(path)
    del _files[path], _times[path]


def _rmdir(path, *, dir_fd=None):
    path = _path(path)
    if _listdir(path):
        raise OSError(errno.ENOTEMPTY, os.strerror(errno.ENOTEMPTY), path)
    del _folders[path]


def _rmtree(path, ignore_errors=False, onerror=None, *, onexc=None, dir_fd=None, **_):
    path = _path(path)
    if path not in _folders:
        if ignore_errors:
            return
        raise _missing(path)
    for known in (_files, _times, _folders):
        for name in [n for n in known if n == path or n.startswith(path + "/")]:
            del known[name]


def _rename(src, dst, *, src_dir_fd=None, dst_dir_fd=None):
    src, dst = _path(src), _path(dst)
    if src not in _files and src not in _folders:
        raise _missing(src)
    for known in (_files, _times, _folders):
        for name in [n for n in known if n == src or n.startswith(src + "/")]:
            known[dst + name[len(src):]] = known.pop(name)


def _chdir(path):
    path = _path(path)
    if path not in _folders:
        raise _missing(path)
    _here[0] = path


class _Temporary:
    """`NamedTemporaryFile`：关掉（或退出 with）时删除，`delete=False` 的留着。"""

    def __init__(self, mode="w+b", buffering=-1, encoding=None, newline=None, suffix=None, prefix=None, dir=None,
                 delete=True, *, errors=None, delete_on_close=True):
        self.name = tempfile.mktemp(suffix or "", prefix or "tmp", dir or "/tmp")
        self.file = _open(self.name, mode, buffering, encoding, errors, newline)
        self._delete = delete

    def __getattr__(self, name):
        return getattr(self.file, name)

    def __iter__(self):
        return iter(self.file)

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()

    def close(self):
        self.file.close()
        if self._delete and self.name in _files:
            _remove(self.name)


def _mkstemp(*_, **__):
    raise OSError("这里没有文件描述符，用 tempfile.NamedTemporaryFile")


_real_open, _real_stat = io.open, os.stat


class FileImporter:
    """从内存里的文件夹导入：Remi 写在 /work 的 .py，和装进来的库。自带的 PathFinder 只看磁盘。"""

    @classmethod
    def find_spec(cls, name, path=None, target=None):
        for base in sys.path if path is None else path:
            stem = _path(os.path.join(base or ".", name.rpartition(".")[2]))
            for file, package in ((f"{stem}/__init__.py", True), (f"{stem}.py", False)):
                if file in _files:
                    return importlib.util.spec_from_file_location(
                        name, file, loader=_FileLoader(name, file), submodule_search_locations=[stem] if package else None)
        return None

    @staticmethod
    def find_distributions(context=DistributionFinder.Context()):
        """`importlib.metadata.version()` 用。"""
        wanted = context.name and context.name.lower().replace("-", "_")
        for name in list(_files):
            folder_, _, file = name.rpartition("/")
            if file == "METADATA" and folder_.endswith(".dist-info"):
                if not wanted or os.path.basename(folder_).lower().rpartition(".dist-info")[0].rpartition("-")[0] == wanted:
                    yield PathDistribution(pathlib.Path(folder_))


class _FileLoader(SourceLoader):
    def __init__(self, name, path):
        self.name, self.path = name, path

    def get_filename(self, name):
        return self.path

    def get_data(self, path):
        with _open(path, "rb") as file:
            return file.read()

    def get_resource_reader(self, name):
        from importlib.readers import FileReader

        return FileReader(self)


def install(data):
    """换掉标准库里碰文件的函数。[data] 是各个库自带的数据文件。"""
    for path in ("/python", "/work", "/files", "/tmp", "/packages"):
        folder(path)
    for path, content in data.items():
        add(path, content)
    builtins.open = io.open = _open
    for name, function in {
        "stat": _stat, "lstat": _stat, "listdir": _listdir, "scandir": _scandir, "mkdir": _mkdir,
        "remove": _remove, "unlink": _remove, "rmdir": _rmdir, "rename": _rename, "replace": _rename,
        "getcwd": lambda: _here[0], "chdir": _chdir, "chmod": lambda *_, **__: None, "utime": lambda *_, **__: None,
        "access": lambda path, mode, **_: os.path.exists(path),
    }.items():
        setattr(os, name, function)
    shutil.rmtree = _rmtree
    tempfile.tempdir = "/tmp"
    tempfile.NamedTemporaryFile = tempfile.TemporaryFile = _Temporary
    tempfile.mkstemp = _mkstemp
    # openpyxl 写表格时用 lxml 会让 C 去打开临时文件，改用它自带的 Python 写法。
    os.environ["OPENPYXL_LXML"] = "False"
    # 临时文件用随机名，读 /dev/urandom 也不行时 Python 自己会用系统调用。
    sys.path[:] = ["/work", "/packages"]
    sys.meta_path.append(FileImporter)
