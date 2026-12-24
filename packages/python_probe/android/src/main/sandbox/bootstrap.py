"""隔离进程里没有能读写的目录，Python 要的一切都在内存里。

在解释器装好标准库以前执行（`_init_main = 0`），这时只有内置模块可用。全局变量由 C 那边给：
BUNDLE 是打包时做好的一份 marshal（见 bundle.py），NATIVE 是安装时解出来的动态库所在的目录。
"""

import _imp
import marshal
import sys
from _frozen_importlib import ModuleSpec

ROOT = "/python"
_bundle = marshal.loads(BUNDLE)
_modules = _bundle["modules"]
_native = _bundle["native"]


class BundleImporter:
    """模块来自 BUNDLE，编译好的扩展来自 NATIVE。"""

    @classmethod
    def find_spec(cls, name, path=None, target=None):
        if name in _native:
            origin = f"{NATIVE}/{_native[name]}"
            return ModuleSpec(name, cls, origin=origin)
        if name not in _modules:
            return None
        package, file, _ = _modules[name]
        spec = ModuleSpec(name, cls, origin=file, is_package=package)
        spec.has_location = True
        if package:
            spec.submodule_search_locations.append(file.rpartition("/")[0])
        return spec

    @staticmethod
    def create_module(spec):
        return _imp.create_dynamic(spec) if spec.name in _native else None

    @classmethod
    def exec_module(cls, module):
        name = module.__spec__.name
        if name in _native:
            _imp.exec_dynamic(module)
        else:
            exec(cls.get_code(name), module.__dict__)

    @staticmethod
    def get_code(name):
        return marshal.loads(_modules[name][2]) if name in _modules else None

    @staticmethod
    def get_source(name):
        return None

    @staticmethod
    def is_package(name):
        return name in _modules and _modules[name][0]

    @staticmethod
    def get_data(path):
        with open(path, "rb") as file:
            return file.read()

    @staticmethod
    def get_resource_reader(name):
        from importlib.readers import FileReader

        return FileReader(_Location(_modules[name][1]))


class _Location:
    def __init__(self, path):
        self.path = path


sys.meta_path.append(BundleImporter)
