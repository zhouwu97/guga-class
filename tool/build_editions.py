"""一次打出两个发行版的 Android 安装包，并逐个审计。

Usage: python tool/build_editions.py [--all-abi]

- 应用商店版：不传内置 AI，只有「复制提示词」，不检查 GitHub 更新。
- GitHub 完整版：传入 GUGA_EDITION=full，带 AI 直接识别（用户自己填 API Key），可检查 GitHub 更新。

默认只打 arm64（手机够用、体积小）；--all-abi 打含全部架构的通用包。
产物复制到 build/editions/，文件名带版本号和发行版，两份互不覆盖。
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys

app = Path(__file__).resolve().parents[1]
all_abi = "--all-abi" in sys.argv[1:]
flutter = shutil.which("flutter")
if flutter is None:
    raise SystemExit("找不到 flutter 命令")

version = re.search(r"^version:\s*(\S+)", (app / "pubspec.yaml").read_text(encoding="utf-8"), re.M)[1]
name = version.replace("+", "-")
abi = "universal" if all_abi else "arm64"
built = app / "build/app/outputs/flutter-apk" / ("app-release.apk" if all_abi else "app-arm64-v8a-release.apk")
out = app / "build/editions"
out.mkdir(parents=True, exist_ok=True)


def run(*cmd):
    print("$", *cmd, flush=True)
    subprocess.run(cmd, cwd=app, check=True)


results = []
for edition, defines, audit in (
    ("store", [], []),
    ("full", ["--dart-define=GUGA_EDITION=full"], ["--full"]),
):
    target = [] if all_abi else ["--split-per-abi", "--target-platform", "android-arm64"]
    run(flutter, "build", "apk", "--release", *target, *defines)
    run(sys.executable, str(app / "tool/audit_apk.py"), str(built), *audit)
    dest = out / f"guga-{name}-{edition}-{abi}.apk"
    shutil.copyfile(built, dest)
    results.append(dest)

print()
for dest in results:
    print(f"{dest.relative_to(app)}  {dest.stat().st_size / 1e6:.1f} MB")
