#!/usr/bin/env bash
# Windows 三个应用：Limon（control）、Limon Worker（托盘）、Limon Server（托盘），docs/release.md。
#
#   scripts/build-windows.sh                 正式打包（CI 的 Windows runner，Git Bash；MSVC 编 Rust）
#   scripts/build-windows.sh --check         只做编译检查（macOS / Linux / Windows 都行）：本机编内核读 uniffi 元数据生成 C# 绑定，
#                                            dotnet 编三个工程（EnableWindowsTargeting）并跑单元测试，不打包
#   scripts/build-windows.sh --cross         在 macOS 上用 llvm-mingw 交叉编译（x86_64-pc-windows-gnullvm）并打包，本机试跑用；正式包以 CI 的 MSVC 版为准
#   --skip-rust                              不编 Rust（target 里已有产物时加快迭代）
#   --skip-tests                             不跑单元测试
#
# 产物（target/windows/）：
#   limon-control-<v>-windows-x86_64.zip   Limon\  Limon.exe、limon_client.dll、Resources\renderer\renderer.html、WebView2 与 WebView2 库
#   Limon-Worker-App-<v>-windows-x86_64.zip    Limon Worker\  LimonWorker.exe、limon-worker.exe
#   Limon-Server-App-<v>-windows-x86_64.zip    Limon Server\  LimonServer.exe、limon-server.exe
#
# 环境变量：
#   LIMON_VERSION                版本（默认取 Cargo.toml 的 workspace 版本）
#   TARGET                       Rust 目标（默认 x86_64-pc-windows-msvc；--cross 时 x86_64-pc-windows-gnullvm）
#   RUSTFLAGS                    CI 设为 -C target-feature=+crt-static（不依赖 VC++ 运行库）
#   LIMON_WINDOWS_CERT_PFX       代码签名证书（PFX 的 base64）；与 LIMON_WINDOWS_CERT_PASSWORD 都有时用 signtool 签名，没有时跳过
#   LIMON_WINDOWS_CERT_PASSWORD
#   SIGNTOOL                     signtool.exe 路径（默认在 Windows SDK 目录里找最新的）
#   DOTNET                       dotnet 路径（默认 PATH 里的，或 ~/.dotnet/dotnet）
#   LLVM_MINGW                   --cross 用的 llvm-mingw 目录（默认 ~/.cache/lemon-galaxy/build-tools/llvm-mingw-*）
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

MODE=package
SKIP_RUST=0
SKIP_TESTS=0
for a in "$@"; do
  case "$a" in
    --check) MODE=check ;;
    --cross) MODE=cross ;;
    --skip-rust) SKIP_RUST=1 ;;
    --skip-tests) SKIP_TESTS=1 ;;
    *) echo "未知参数：$a" >&2; exit 2 ;;
  esac
done

VERSION="${LIMON_VERSION:-$(sed -n '/^\[workspace.package\]/,/^\[/s/^version = "\(.*\)"/\1/p' Cargo.toml | head -1)}"
VERSION="${VERSION#v}"
[ -n "$VERSION" ] || { echo "取不到版本号" >&2; exit 1; }
CONTROL="$ROOT/control/windows"
WORKER="$ROOT/worker/windows"
SERVER="$ROOT/server-gui/windows"
GEN="$CONTROL/Limon/Core/Generated"
OUT="$ROOT/target/windows"

if [ -n "${DOTNET:-}" ]; then :
elif command -v dotnet >/dev/null 2>&1; then DOTNET=dotnet
elif [ -x "$HOME/.dotnet/dotnet" ]; then DOTNET="$HOME/.dotnet/dotnet"
else echo "找不到 dotnet（macOS：brew install --cask dotnet-sdk）" >&2; exit 1
fi
winpath() { if command -v cygpath >/dev/null 2>&1; then cygpath -w "$1"; else echo "$1"; fi; }

echo "Limon Windows ${VERSION}（${MODE}）"

# ---------- 1. 内核与命令行程序 ----------
case "$MODE" in
  check)
    TARGET="${TARGET:-}"
    if [ "$SKIP_RUST" = 0 ]; then cargo build --release -p limon-client --lib; fi
    case "$(uname -s)" in
      Darwin) LIB="$ROOT/target/release/liblimon_client.dylib" ;;
      MINGW* | MSYS* | CYGWIN*) LIB="$ROOT/target/release/limon_client.dll" ;;
      *) LIB="$ROOT/target/release/liblimon_client.so" ;;
    esac
    ;;
  cross)
    TARGET="${TARGET:-x86_64-pc-windows-gnullvm}"
    LLVM_MINGW="${LLVM_MINGW:-$(ls -d "$HOME"/.cache/lemon-galaxy/build-tools/llvm-mingw-*/ 2>/dev/null | tail -1)}"
    [ -d "${LLVM_MINGW:-}/bin" ] || { echo "找不到 llvm-mingw（https://github.com/mstorsjo/llvm-mingw/releases 解压到 ~/.cache/lemon-galaxy/build-tools/）" >&2; exit 1; }
    export PATH="$LLVM_MINGW/bin:$PATH"
    export CARGO_TARGET_X86_64_PC_WINDOWS_GNULLVM_LINKER=x86_64-w64-mingw32-clang
    export CC_x86_64_pc_windows_gnullvm=x86_64-w64-mingw32-clang CXX_x86_64_pc_windows_gnullvm=x86_64-w64-mingw32-clang++ AR_x86_64_pc_windows_gnullvm=llvm-ar
    LIB="$ROOT/target/$TARGET/release/limon_client.dll"
    ;;
  package)
    TARGET="${TARGET:-x86_64-pc-windows-msvc}"
    LIB="$ROOT/target/$TARGET/release/limon_client.dll"
    ;;
esac
REL="$ROOT/target/${TARGET:-}/release"
if [ "$MODE" != check ] && [ "$SKIP_RUST" = 0 ]; then
  rustup target list --installed | grep -q "^$TARGET$" || rustup target add "$TARGET"
  echo "编译 limon_client.dll …"
  cargo build --release --target "$TARGET" -p limon-client --lib
  echo "编译 limon-worker.exe、limon-server.exe …"
  cargo build --release --target "$TARGET" -p limon-worker -p limon-server
fi
[ -f "$LIB" ] || { echo "缺少内核库 $LIB" >&2; exit 1; }
if [ "$MODE" != check ]; then
  for f in limon-worker.exe limon-server.exe; do [ -f "$REL/$f" ] || { echo "缺少 $REL/$f" >&2; exit 1; }; done
fi

# ---------- 2. C# 绑定（uniffi-bindgen-cs，与 uniffi 0.32 对应） ----------
cargo build --release --manifest-path tools/uniffi-bindgen-cs/Cargo.toml
BINDGEN="$ROOT/tools/uniffi-bindgen-cs/target/release/limon-uniffi-bindgen-cs"
[ -x "$BINDGEN" ] || BINDGEN="$BINDGEN.exe"
mkdir -p "$GEN"
"$BINDGEN" --library "$LIB" --no-format --config "$ROOT/crates/limon-client/uniffi.toml" -o "$GEN"
[ -f "$GEN/limon_client.cs" ] || { echo "没有生成 $GEN/limon_client.cs" >&2; exit 1; }

# ---------- 3. 对话渲染器 ----------
if [ "$MODE" != check ]; then
  bash "$ROOT/scripts/build-renderer.sh"
  mkdir -p "$CONTROL/Limon/Resources/renderer"
  cp "$ROOT/control/shared/renderer/dist/renderer.html" "$CONTROL/Limon/Resources/renderer/renderer.html"
fi

# ---------- 4. 单元测试与三个工程 ----------
if [ "$SKIP_TESTS" = 0 ]; then
  echo "单元测试 …"
  "$DOTNET" test "$(winpath "$CONTROL/Tests/Limon.Tests.csproj")" -nologo -v q
fi
PROPS=("-p:Version=$VERSION" "-p:InformationalVersion=$VERSION" "-p:ContinuousIntegrationBuild=true")
for proj in "$CONTROL/Limon/Limon.csproj" "$WORKER/LimonWorker/LimonWorker.csproj" "$SERVER/LimonServer/LimonServer.csproj"; do
  echo "dotnet build $(basename "$proj") …"
  "$DOTNET" build "$(winpath "$proj")" -c Release -nologo -v q "${PROPS[@]}"
done
if [ "$MODE" = check ]; then
  echo "编译检查通过（没有打包）"
  exit 0
fi

# ---------- 5. 组装发布目录 ----------
rm -rf "$OUT"
mkdir -p "$OUT"
assemble() { # $1 = 目录名，$2 = 工程 bin 目录，其余 = 额外文件
  local dir="$OUT/$1" bin="$2"
  shift 2
  mkdir -p "$dir"
  (cd "$bin" && find . -type f ! -name '*.pdb' ! -name '*.xml' ! -name '*.deps.json' -print0 | while IFS= read -r -d '' f; do mkdir -p "$dir/$(dirname "$f")"; cp "$f" "$dir/$f"; done)
  for f in "$@"; do cp "$f" "$dir/"; done
  cp "$ROOT/LICENSE" "$dir/LICENSE.txt"
}
assemble "Limon" "$CONTROL/Limon/bin/Release/net48" "$LIB"
assemble "Limon Worker" "$WORKER/LimonWorker/bin/Release/net48" "$REL/limon-worker.exe"
assemble "Limon Server" "$SERVER/LimonServer/bin/Release/net48" "$REL/limon-server.exe"
# gnullvm 产物依赖 llvm-mingw 的 libunwind.dll（MSVC 产物不需要）
if [ "$MODE" = cross ]; then
  for d in "Limon" "Limon Worker" "Limon Server"; do cp "$LLVM_MINGW/x86_64-w64-mingw32/bin/libunwind.dll" "$OUT/$d/"; done
fi
[ -f "$OUT/Limon/Resources/renderer/renderer.html" ] || { echo "发布目录里缺少 renderer.html" >&2; exit 1; }
# 吉祥物柠檬宝宝的 PNG（assets/brand，由 csproj 链接复制进 Resources\），三个应用都用
for d in "Limon" "Limon Worker" "Limon Server"; do
  for px in 32 48 64 96 128 192 256 512; do
    [ -f "$OUT/$d/Resources/limon-mascot-$px.png" ] || { echo "发布目录 $d 里缺少 Resources/limon-mascot-$px.png" >&2; exit 1; }
  done
done
ls -l "$OUT/Limon" "$OUT/Limon Worker" "$OUT/Limon Server"
# Windows 上跑客户端自检：控件模板、全部图标路径、柠檬宝宝图片、内核加载（不开窗口）
if command -v powershell.exe >/dev/null 2>&1; then
  "$OUT/Limon/Limon.exe" --selftest
fi

# ---------- 6. 代码签名（有证书时） ----------
if [ -n "${LIMON_WINDOWS_CERT_PFX:-}" ] && [ -n "${LIMON_WINDOWS_CERT_PASSWORD:-}" ]; then
  if [ -z "${SIGNTOOL:-}" ]; then
    SIGNTOOL="$(ls -d "/c/Program Files (x86)/Windows Kits/10/bin/"10.*/x64/signtool.exe 2>/dev/null | sort -V | tail -1 || true)"
  fi
  [ -n "$SIGNTOOL" ] && [ -f "$SIGNTOOL" ] || { echo "设置了签名证书但找不到 signtool.exe（装 Windows SDK，或用 SIGNTOOL 指定）" >&2; exit 1; }
  PFX="$(mktemp -d)/limon-sign.pfx"
  trap 'rm -f "$PFX"' EXIT
  printf '%s' "$LIMON_WINDOWS_CERT_PFX" | base64 -d > "$PFX"
  # 只签还没有有效签名的文件（WebView2、BouncyCastle 等第三方库保留原厂签名）
  while IFS= read -r -d '' f; do
    # Git Bash 会把 /fd、/pa 这类参数当成路径改写，调用 signtool 时关掉路径转换
    if MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' "$SIGNTOOL" verify /pa /q "$(winpath "$f")" >/dev/null 2>&1; then
      echo "已有签名，跳过：${f#$OUT/}"
      continue
    fi
    echo "签名：${f#$OUT/}"
    MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' "$SIGNTOOL" sign /f "$(winpath "$PFX")" /p "$LIMON_WINDOWS_CERT_PASSWORD" /fd SHA256 /tr http://timestamp.digicert.com /td SHA256 /q "$(winpath "$f")" \
      || MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' "$SIGNTOOL" sign /f "$(winpath "$PFX")" /p "$LIMON_WINDOWS_CERT_PASSWORD" /fd SHA256 /q "$(winpath "$f")"
  done < <(find "$OUT" -type f \( -name '*.exe' -o -name '*.dll' \) -print0)
  rm -f "$PFX"
else
  echo "提示：没有设置 LIMON_WINDOWS_CERT_PFX / LIMON_WINDOWS_CERT_PASSWORD，跳过代码签名"
fi

# ---------- 7. 压缩包（压缩包里是同名文件夹） ----------
pack() { # $1 = 目录名，$2 = 压缩包名
  rm -f "$OUT/$2"
  if command -v powershell.exe >/dev/null 2>&1; then
    powershell.exe -NoProfile -NonInteractive -Command "Compress-Archive -Path '$(winpath "$OUT/$1")' -DestinationPath '$(winpath "$OUT/$2")' -Force"
  else
    (cd "$OUT" && zip -qr -X "$2" "$1")
  fi
  echo "已生成 target/windows/$2"
}
pack "Limon" "limon-control-$VERSION-windows-x86_64.zip"
pack "Limon Worker" "Limon-Worker-App-$VERSION-windows-x86_64.zip"
pack "Limon Server" "Limon-Server-App-$VERSION-windows-x86_64.zip"
if command -v sha256sum >/dev/null 2>&1; then (cd "$OUT" && sha256sum ./*.zip); else (cd "$OUT" && shasum -a 256 ./*.zip); fi
