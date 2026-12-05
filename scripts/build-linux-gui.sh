#!/usr/bin/env bash
# Linux 三个 GTK 应用的构建与打包（docs/release.md）：
#   limon-control-<v>-linux-<arch>.deb / .tar.gz   Limon（control）
#   Limon-Worker-App-<v>-linux-<arch>.deb               Limon Worker 有头版（内含 limon-worker）
#   Limon-Server-App-<v>-linux-<arch>.deb               Limon Server 有头版（内含 limon-server）
# 产物放 out/。
#
# 在 CI 的 ubuntu-24.04 runner 上跑（WebKitGTK 6.0 / libadwaita 1.5 要 24.04 起）。需要的系统包：
#   sudo apt-get install -y libgtk-4-dev libadwaita-1-dev libwebkitgtk-6.0-dev pkg-config dpkg-dev
#   以及 Node 20+（构建对话渲染器）。
#
# 环境变量：
#   LIMON_VERSION       版本号（必填，如 0.1.42；编进程序并写进 deb）
#   LIMON_WORKER_BIN    已编好的 limon-worker（打进 Limon Worker 的 deb）
#   LIMON_SERVER_BIN    已编好的 limon-server（打进 Limon Server 的 deb）
#   OUT                 输出目录，默认 out
#   SKIP_RENDERER=1     跳过渲染器构建（已经有 control/shared/renderer/dist/renderer.html）
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

: "${LIMON_VERSION:?请设置 LIMON_VERSION}"
: "${LIMON_WORKER_BIN:?请设置 LIMON_WORKER_BIN（已编好的 limon-worker）}"
: "${LIMON_SERVER_BIN:?请设置 LIMON_SERVER_BIN（已编好的 limon-server）}"
export LIMON_VERSION
V="$LIMON_VERSION"
OUT="${OUT:-out}"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"

for b in "$LIMON_WORKER_BIN" "$LIMON_SERVER_BIN"; do
  [ -x "$b" ] || { echo "找不到可执行文件：$b" >&2; exit 1; }
done

DEB_ARCH="$(dpkg --print-architecture)"
case "$DEB_ARCH" in
  amd64) ARCH=x86_64 ;;
  arm64) ARCH=aarch64 ;;
  *) echo "不支持的架构：$DEB_ARCH" >&2; exit 1 ;;
esac

# ---------------- 构建 ----------------

if [ "${SKIP_RENDERER:-}" != "1" ]; then
  scripts/build-renderer.sh
fi
RENDERER="control/shared/renderer/dist/renderer.html"
[ -f "$RENDERER" ] || { echo "缺少 $RENDERER" >&2; exit 1; }

# Linux 图形应用自成一个工作区（control/linux/Cargo.toml），target 在 control/linux/target
cargo build --release --manifest-path control/linux/Cargo.toml --workspace
TARGET="${CARGO_TARGET_DIR:-control/linux/target}/release"

# ---------------- 打包工具 ----------------

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# 用 dpkg-shlibdeps 算出二进制依赖的系统库包
shlibdeps() {
  local d="$WORK/shlib"
  rm -rf "$d"
  mkdir -p "$d/debian"
  printf 'Source: limon\n\nPackage: limon\nArchitecture: any\n' > "$d/debian/control"
  local args=()
  for f in "$@"; do args+=("-e$(realpath "$f")"); done
  (cd "$d" && dpkg-shlibdeps -O "${args[@]}" 2>/dev/null | sed -n 's/^shlibs:Depends=//p')
}

# 图标：<前缀>-<尺寸>.png → hicolor/<尺寸>x<尺寸>/apps/<应用ID>.png，<前缀>.svg → scalable
install_icons() {
  local root="$1" prefix="$2" id="$3"
  for s in 16 32 48 64 128 256 512; do
    install -Dm644 "assets/brand/${prefix}-${s}.png" "$root/usr/share/icons/hicolor/${s}x${s}/apps/${id}.png"
  done
  install -Dm644 "assets/brand/${prefix}.svg" "$root/usr/share/icons/hicolor/scalable/apps/${id}.svg"
}

write_scripts() {
  local root="$1"
  cat > "$root/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
if [ "$1" = "configure" ]; then
  command -v gtk-update-icon-cache >/dev/null 2>&1 && gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor || true
  command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database -q /usr/share/applications || true
fi
exit 0
EOF
  cp "$root/DEBIAN/postinst" "$root/DEBIAN/postrm"
  sed -i 's/"\$1" = "configure"/"$1" = "remove" ] || [ "$1" = "purge"/' "$root/DEBIAN/postrm"
  chmod 755 "$root/DEBIAN/postinst" "$root/DEBIAN/postrm"
}

# build_deb <根目录> <包名> <描述一行> <依赖> <其他控制字段> <输出文件名>
build_deb() {
  local root="$1" pkg="$2" desc="$3" deps="$4" extra="$5" file="$6"
  local size
  size="$(du -sk --exclude=DEBIAN "$root" | cut -f1)"
  {
    echo "Package: $pkg"
    echo "Version: $V"
    echo "Section: net"
    echo "Priority: optional"
    echo "Architecture: $DEB_ARCH"
    echo "Maintainer: LemonITCN <lemonitcn@users.noreply.github.com>"
    echo "Installed-Size: $size"
    echo "Homepage: https://github.com/LemonITCN/limon"
    [ -n "$deps" ] && echo "Depends: $deps"
    [ -n "$extra" ] && printf '%s\n' "$extra"
    echo "Description: $desc"
  } > "$root/DEBIAN/control"
  write_scripts "$root"
  dpkg-deb --build --root-owner-group -Zxz "$root" "$OUT/$file" >/dev/null
  echo "$OUT/$file"
}

# ---------------- Limon（control） ----------------

R="$WORK/control"
mkdir -p "$R/DEBIAN"
install -Dm755 "$TARGET/limon" "$R/usr/bin/limon"
install -Dm644 "$RENDERER" "$R/usr/share/limon/renderer.html"
install -Dm644 control/linux/packaging/cn.lemonit.Limon.desktop "$R/usr/share/applications/cn.lemonit.Limon.desktop"
install -Dm644 control/linux/packaging/cn.lemonit.Limon.metainfo.xml "$R/usr/share/metainfo/cn.lemonit.Limon.metainfo.xml"
install -Dm644 LICENSE "$R/usr/share/doc/limon/copyright"
install_icons "$R" limon cn.lemonit.Limon
DEPS="$(shlibdeps "$R/usr/bin/limon")"
build_deb "$R" limon "Limon：可以私有部署的 AI 管家（客户端）" "${DEPS:-libgtk-4-1, libadwaita-1-0, libwebkitgtk-6.0-4}" \
  "Recommends: gnome-keyring | kwalletmanager | keepassxc" "limon-control-$V-linux-$ARCH.deb"
# 免安装的压缩包（解开后 usr/bin/limon 直接运行，渲染器在 ../share/limon）
tar -C "$R" -czf "$OUT/limon-control-$V-linux-$ARCH.tar.gz" --owner=0 --group=0 usr
echo "$OUT/limon-control-$V-linux-$ARCH.tar.gz"

# ---------------- Limon Worker ----------------

R="$WORK/worker"
mkdir -p "$R/DEBIAN"
install -Dm755 "$TARGET/limon-worker-gui" "$R/usr/bin/limon-worker-gui"
install -Dm755 "$LIMON_WORKER_BIN" "$R/usr/bin/limon-worker"
install -Dm644 worker/linux/packaging/cn.lemonit.LimonWorker.desktop "$R/usr/share/applications/cn.lemonit.LimonWorker.desktop"
install -Dm644 worker/linux/packaging/cn.lemonit.LimonWorker.metainfo.xml "$R/usr/share/metainfo/cn.lemonit.LimonWorker.metainfo.xml"
install -Dm644 LICENSE "$R/usr/share/doc/limon-worker/copyright"
install_icons "$R" limon-worker cn.lemonit.LimonWorker
DEPS="$(shlibdeps "$R/usr/bin/limon-worker-gui" "$R/usr/bin/limon-worker")"
build_deb "$R" limon-worker "Limon Worker：让 Limon 服务器指挥这台电脑干活（含托盘界面）" "${DEPS:-libgtk-4-1, libadwaita-1-0}" \
  "" "Limon-Worker-App-$V-linux-$ARCH.deb"

# ---------------- Limon Server ----------------

R="$WORK/server"
mkdir -p "$R/DEBIAN"
install -Dm755 "$TARGET/limon-server-gui" "$R/usr/bin/limon-server-gui"
install -Dm755 "$LIMON_SERVER_BIN" "$R/usr/bin/limon-server"
install -Dm644 server-gui/linux/packaging/cn.lemonit.LimonServer.desktop "$R/usr/share/applications/cn.lemonit.LimonServer.desktop"
install -Dm644 server-gui/linux/packaging/cn.lemonit.LimonServer.metainfo.xml "$R/usr/share/metainfo/cn.lemonit.LimonServer.metainfo.xml"
install -Dm644 LICENSE "$R/usr/share/doc/limon-server/copyright"
install_icons "$R" limon-server cn.lemonit.LimonServer
DEPS="$(shlibdeps "$R/usr/bin/limon-server-gui" "$R/usr/bin/limon-server")"
build_deb "$R" limon-server "Limon Server：Limon 服务器（含托盘界面）" "${DEPS:-libgtk-4-1, libadwaita-1-0}" \
  "Recommends: pkexec | policykit-1" "Limon-Server-App-$V-linux-$ARCH.deb"
