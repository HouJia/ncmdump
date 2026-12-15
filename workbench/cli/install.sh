#!/usr/bin/env bash
set -euo pipefail

if [[ $# -gt 1 ]]; then
  printf '用法：bash install.sh [用户安装前缀，默认为 ~/.local]\n' >&2
  exit 2
fi
source_dir=$(cd -- "$(dirname -- "$0")" && pwd)
prefix=${1:-"$HOME/.local"}
python3 - "$source_dir" "$prefix" <<'PY'
from pathlib import Path
import os
import shutil
import subprocess
import sys
import tempfile

if sys.version_info < (3, 9):
    sys.exit("需要 Python 3.9 或更新版本。")
bundle, prefix = (Path(arg).expanduser().resolve() for arg in sys.argv[1:])
command = prefix / "bin" / "hjs-music"
target = prefix / "lib" / "hjs-music"
link = target / "bin" / "hjs-music"
if not (bundle / "lib/engines").is_dir() or not (bundle / "skills").is_dir():
    sys.exit("请从对应平台的完整 CLI 发行包运行安装。")
if os.path.lexists(command) and (not command.is_symlink() or command.resolve() != link):
    sys.exit(f"发现已有命令 {command}，请指定另一个安装前缀。")
if os.path.lexists(target) and (target.is_symlink() or not (target / "bin/hjs-music").is_file()):
    sys.exit(f"发现现有目录 {target}，请指定另一个安装前缀。")

command.parent.mkdir(parents=True, exist_ok=True)
target.parent.mkdir(parents=True, exist_ok=True)
with tempfile.TemporaryDirectory(dir=target.parent) as stage_dir:
    stage = Path(stage_dir)
    new = stage / "new"
    new.mkdir()
    for folder in ("bin", "lib", "licenses", "skills"):
        shutil.copytree(bundle / folder, new / folder)
    subprocess.run([sys.executable, str(new / "bin/hjs-music"), "doctor"], check=True)
    old = stage / "old"
    if target.exists():
        target.rename(old)
    try:
        new.rename(target)
        if not os.path.lexists(command):
            command.symlink_to(link)
    except OSError:
        if target.exists():
            target.rename(new)
        if old.exists():
            old.rename(target)
        raise
print(command)
print("Skill 目录：", target / "skills/hjs-music-convert-zh-cn")
PY
