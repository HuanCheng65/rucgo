"""给编译好的安装包写目录页，pip 的 --find-links 认它。用法：python3 index.py <安装包所在的文件夹> <输出的文件夹>

安装包放在以内容命名的文件夹里：重新编译后文件名不变，换个位置才不会取到缓存里旧的。
"""

import hashlib
import pathlib
import shutil
import sys

source, output = map(pathlib.Path, sys.argv[1:])
links = []
for wheel in sorted(source.glob("*.whl")):
    digest = hashlib.sha256(wheel.read_bytes()).hexdigest()
    (output / digest[:12]).mkdir(parents=True)
    shutil.copy(wheel, output / digest[:12])
    links.append(f'<a href="{digest[:12]}/{wheel.name}#sha256={digest}">{wheel.name}</a><br>')
(output / "index.html").write_text("<!DOCTYPE html>\n<title>RUCGo</title>\n" + "\n".join(links) + "\n")
