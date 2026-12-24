"""做出手机上用的 Python：取安卓版的运行时和 requirements.txt 里的库，打成一个 zip（见 pack.py）。

用法：python3.13 build.py <输出的文件夹>。在 .github/workflows/python.yml 里运行。
zip 以内容的 SHA-256 命名，上传后不再改；App 里认的是 lib/python/python.dart 写着的那一个。
"""

import hashlib
import pathlib
import subprocess
import sys
import tempfile
import urllib.request
import zipfile

import pack

HERE = pathlib.Path(__file__).parent
# Chaquopy 发布的 CPython 安卓版。
RUNTIME = "https://repo1.maven.org/maven2/com/chaquo/python/target/3.13.16-0/target-3.13.16-0-"
FILES = {
    "stdlib.zip": "68e3f71e6e2f2a2febb22f2d3575657787b3dd94f07d2c6f3780461babbcbf58",
    "arm64-v8a.zip": "fae8cfd4d3910b6f978b22279fe820c0c6ba49d0ea20f7b106aa6130f1c8f355",
}


def fetch(name, folder):
    with urllib.request.urlopen(RUNTIME + name) as response:
        content = response.read()
    got = hashlib.sha256(content).hexdigest()
    if got != FILES[name]:
        sys.exit(f"{name} 的内容与记下的不一致：{got}")
    path = folder / name
    path.write_bytes(content)
    return path


def main(output):
    output = pathlib.Path(output)
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as temporary:
        folder = pathlib.Path(temporary)
        stdlib = fetch("stdlib.zip", folder)
        with zipfile.ZipFile(fetch("arm64-v8a.zip", folder)) as archive:
            archive.extractall(folder / "target")
        site = folder / "site"
        subprocess.run([
            sys.executable, "-m", "pip", "install", "--target", site, "--only-binary=:all:", "--no-compile",
            "--platform", "android_24_arm64_v8a", "--platform", "android_21_arm64_v8a", "--python-version", "3.13",
            "--implementation", "cp", "--abi", "cp313", "--abi", "none",
            # lxml 和 Pillow 的安卓版在这里。
            "--extra-index-url", "https://chaquo.com/pypi-13.1", "-r", HERE / "requirements.txt",
        ], check=True)
        made = folder / "python.zip"
        pack.main(stdlib, folder / "target", site, site / "certifi" / "cacert.pem", made)
        content = made.read_bytes()
    name = hashlib.sha256(content).hexdigest() + ".zip"
    (output / name).write_bytes(content)
    print(f"{name}，{len(content)} 字节")


if __name__ == "__main__":
    main(*sys.argv[1:])
