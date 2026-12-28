"""Verify the local Android artifact, asset inventory, plugin graph and the AI endpoint split.

Usage: audit_apk.py [apk] [--full --update-config <public.json>]. Without --full the APK must be the app-store build:
no code that calls a model may be compiled in. --full expects the GitHub full build
with the built-in AI (--play is kept as an alias).
"""
from pathlib import Path
from zipfile import ZipFile
from urllib.parse import urljoin, urlsplit
from urllib.request import url2pathname
import json
import sys
from update_config import read_update_config

app = Path(__file__).resolve().parents[1]
args = [a for a in sys.argv[1:] if a not in ("--full", "--play")]
update_config = None
if '--update-config' in args:
    position = args.index('--update-config')
    if position + 1 >= len(args):
        raise SystemExit('--update-config requires a file')
    update_config = args[position + 1]
    del args[position:position + 2]
full = "--full" in sys.argv[1:] or "--play" in sys.argv[1:]
if full:
    try:
        config = read_update_config(update_config)
        expected_keys = [config[name].encode('ascii') for name in
                         ('GUGA_ADAPTER_PUBLIC_KEY', 'GUGA_ADAPTER_CI_PUBLIC_KEY') if name in config]
    except ValueError as error:
        raise SystemExit(str(error))
apk = Path(args[0]) if args else app / "build/app/outputs/flutter-apk/app-release.apk"
forbidden = (
    b"jpush_flutter", b"cn/jpush", b"cn.jpush", b"libjcore", b"libjpush",
    b"tflite_flutter", b"libtensorflowlite", b"org/tensorflow/lite",
    b"mobile_scanner", b"dev/steenbakker/mobile_scanner", b"libbarhopper",
    b"graduate_captcha_digit", b"notosanscjksc-regular", b"jiaowu_dart_poc",
)
def check(content, name):
    data = content.lower()
    for word in forbidden:
        if word in data:
            raise SystemExit(f"Found {word!r} in {name}")

for path in [app / "pubspec.lock", app / ".flutter-plugins-dependencies",
             app / "android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java",
             app / "ios/Runner/GeneratedPluginRegistrant.m"]:
    check(path.read_bytes(), str(path))

with ZipFile(apk) as z:
    names = z.namelist()
    marker = "assets/flutter_assets/"
    actual = {n.removeprefix(marker) for n in names
              if n.startswith(marker + "assets/") or n == marker + "LICENSE"}
    schools = json.loads((app / "assets/schools.json").read_text(encoding="utf-8"))
    source_counts = {
        source: (len(rows), len({s["script"] for s in rows}))
        for source in {s["source"] for s in schools}
        if (rows := [s for s in schools if s["source"] == source])
    }
    if (source_counts != {"warehouse": (310, 299), "nju": (13, 13), "local": (11, 9)}
            or len({s["id"] for s in schools}) != 334
            or len({s["script"] for s in schools}) != 320):
        raise SystemExit("Catalog or adapter coverage differs from pinned and local sources")
    for s in schools:
        if s.get("status") not in {"synthetic", "script", "unsupported"} or (s["status"] == "unsupported" and not s.get("reason")):
            raise SystemExit(f"Missing support state or reason: {s['id']}")
    expected = {
        "LICENSE",
        *(f"assets/mi_band_7/{name}" for name in ("agenda.js", "app.js", "app.json", "index.js")),
        *(f"assets/vela/{name}" for name in ("app.js", "app.ux", "index.js", "index.ux", "manifest.json")),
        "assets/schools.json", "assets/adapters/bridge.js", "assets/adapter-policy.json",
        "assets/licenses/nju-Apache-2.0.txt", "assets/licenses/warehouse-MIT.txt", "assets/licenses/adapter-sources.txt",
        "assets/licenses/AndroidLiquidGlass-Apache-2.0.txt", "assets/licenses/design-systems-MIT.txt", "assets/badges/sylu.png",
        "assets/branding/app-icon.jpg", "assets/branding/github-mark.png",
        *(f"assets/error_log/{name}.webp" for name in ("app", "update", "watch", "ok", "ai")),
        "assets/licenses/p2l-runtime-MIT.txt", *(f"assets/live2d/{name}" for name in (
            "rig.p2lrt", "motions.json", "tex.json", "tex0.webp", "tex1.webp", "tex2.webp", "tex3.webp")),
        "assets/licenses/fonts-OFL-1.1.txt", "assets/fonts/GugaKuaiLe.ttf", "assets/fonts/GugaPoppins.ttf",
        *("assets/adapters/" + s["script"] for s in schools if "script" in s),
    }
    if actual != expected:
        raise SystemExit(f"Asset mismatch: {actual ^ expected}")
    for resource in expected:
        if z.read(marker + resource) != (app / resource).read_bytes():
            raise SystemExit(f"Packed resource differs from current source: {resource}")
    engine_assets = {
        "AssetManifest.bin", "FontManifest.json", "NativeAssetsManifest.json", "NOTICES.Z",
        "fonts/MaterialIcons-Regular.otf", "shaders/ink_sparkle.frag", "shaders/stretch_effect.frag",
        "shaders/guga_glass.frag", "shaders/guga_switch.frag",
    }
    package_config = app / ".dart_tool/package_config.json"
    packages = json.loads(package_config.read_text(encoding="utf-8"))["packages"]
    math_package = next(package for package in packages if package["name"] == "flutter_math_fork")
    root_uri = urlsplit(urljoin(package_config.as_uri(), math_package["rootUri"]))
    package_root = Path(url2pathname(root_uri.path))
    math_fonts = package_root / "lib/katex_fonts/fonts"
    math_assets = {
        f"packages/flutter_math_fork/lib/katex_fonts/fonts/{path.name}": path
        for path in math_fonts.glob("KaTeX_*.ttf") if path.is_file()
    }
    if not math_assets:
        raise SystemExit("Missing flutter_math_fork fonts in package cache")
    for resource, path in math_assets.items():
        if marker + resource not in names or z.read(marker + resource) != path.read_bytes():
            raise SystemExit(f"Packed dependency resource differs from flutter_math_fork: {resource}")
    engine_assets.update(math_assets)
    unexpected = {n.removeprefix(marker) for n in names if n.startswith(marker)} - expected - engine_assets
    if unexpected:
        raise SystemExit(f"Unexpected Flutter assets: {sorted(unexpected)}")
    # 立绘小咕嘎的运行库只带 64 位安卓版，其他架构自动用像素版。
    library = "lib/arm64-v8a/libp2l_runtime.so"
    if any(n.startswith("lib/arm64-v8a/") for n in names) and (
            library not in names
            or z.read(library) != (app / "android/app/src/main/jniLibs/arm64-v8a/libp2l_runtime.so").read_bytes()):
        raise SystemExit("Packed Live2D runtime is missing or differs from current source")
    for n in names:
        check(n.encode(), n)
        if n.endswith((".dex", ".so", ".arsc", ".xml", ".json", ".bin")):
            check(z.read(n), n)
    # AI 直接识别只编进 GitHub 完整版（--dart-define=GUGA_EDITION=full）。
    endpoint = [n for n in names if n.endswith("/libapp.so") and b"chat/completions" in z.read(n)]
    if full and not endpoint:
        raise SystemExit("Full build lacks the AI endpoint (built without --dart-define=GUGA_EDITION=full?)")
    if not full and endpoint:
        raise SystemExit(f"App-store build contains the built-in AI: {endpoint}")
    memory_code = [
        n for n in names
        if n.endswith("/libapp.so") and (b"ai_memory" in z.read(n) or b"memory_candidates" in z.read(n))
    ]
    if full and not memory_code:
        raise SystemExit("Full build lacks the AI memory module")
    if not full and memory_code:
        raise SystemExit(f"App-store build contains AI memory code: {memory_code}")
    update_markers = (b"api.github.com/repos/zhouwu97/guga-class/releases?per_page=",
                      b"github.com/zhouwu97/guga-class/releases/download/adapter-stable-v1/",
                      b"gitee.com/chunhezi/guga-class/raw/adapter-dist/",
                      b"raw.githubusercontent.com/zhouwu97/guga-class/adapter-dist/",
                      b"gitee.com/api/v5/repos/",
                      b"runtime/notice.json")
    binaries = [z.read(n) for n in names if n.endswith("/libapp.so")]
    if full and (not binaries or any(key not in content for key in expected_keys for content in binaries)):
        raise SystemExit('Full build does not contain the configured adapter public key')
    for update_marker in update_markers:
        present = any(update_marker in content for content in binaries)
        if present != full:
            raise SystemExit(f"Update capability edition mismatch: {update_marker!r}")
    # 更新和 AI 选图、接收分享只进完整版。匹配字符串结束符，区分单图和多图分享。
    manifest = z.read("AndroidManifest.xml")
    for entry in (
        "android.permission.REQUEST_INSTALL_PACKAGES",
        "android.permission.READ_EXTERNAL_STORAGE",
        "android.permission.READ_MEDIA_IMAGES",
        "android.permission.READ_MEDIA_VISUAL_USER_SELECTED",
        "android.intent.action.SEND",
        "android.intent.action.SEND_MULTIPLE",
    ):
        present = any((entry + "\0").encode(enc) in manifest for enc in ("utf-16-le", "utf-8"))
        if present != full:
            raise SystemExit(f"Manifest edition mismatch: {entry}, present={present}")
    embedded = {n for n in names if n.startswith(marker)}
    print("APK", apk, apk.stat().st_size, "bytes")
    print("Build", "GitHub full (built-in AI compiled in)" if full else "app store (no AI endpoint code)")
    print("App-owned Flutter resources", len(actual), "files,", sum(z.getinfo(marker+n).file_size for n in actual), "bytes")
    print("Embedded Flutter resources", *sorted(embedded), sep="\n")
    print("Native libraries", *sorted(n for n in names if n.endswith(".so")), sep="\n")
    print("Blocked dependencies, registrants, DEX, native libraries, resources and app assets: 0 matches")
    print("Directory",len(schools),"entries;",len({s["script"] for s in schools}),"distinct bundled adapters")

