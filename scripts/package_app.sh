#!/bin/zsh

set -euo pipefail

# 0. 始终从仓库根目录执行，允许在任意工作目录调用本脚本。
script_dir="$(cd "$(dirname "$0")" && pwd)"
cd "${script_dir}/.."

# 可选安装必须由调用方显式启用；默认只生成 dist 产物。
install_after_packaging=0
if (( $# > 1 )); then
  echo "用法：$0 [--install]" >&2
  exit 2
fi
case "${1:-}" in
  "")
    ;;
  --install)
    install_after_packaging=1
    ;;
  *)
    echo "未知参数：${1}" >&2
    echo "用法：$0 [--install]" >&2
    exit 2
    ;;
esac

# 全局清理：无论成功失败都回收临时目录；安装未完全通过校验时恢复原版本。
stage_root=""
verify_dir=""
install_stage_dir=""
install_backup_dir=""
installed_app_dir="/Applications/GitLite.app"
install_backup_created=0
install_new_app_placed=0
install_committed=0
cleanup() {
  [[ -n "${stage_root}" ]] && rm -rf "${stage_root}"
  [[ -n "${verify_dir}" ]] && rm -rf "${verify_dir}"
  [[ -n "${install_stage_dir}" ]] && rm -rf "${install_stage_dir}"
  if (( install_after_packaging && !install_committed )); then
    if (( install_new_app_placed )) && [[ -d "${installed_app_dir}" ]]; then
      rm -rf "${installed_app_dir}"
    fi
    if (( install_backup_created )) && [[ -d "${install_backup_dir}" ]]; then
      mv "${install_backup_dir}" "${installed_app_dir}"
      echo "安装未完成，已恢复原版本到 ${installed_app_dir}。" >&2
    fi
  fi
}
trap cleanup EXIT

# 1. 构建 release 可执行文件；CI 可通过环境变量生成 Intel 与 Apple Silicon 通用包。
swift_build_arguments=(-c release)
if [[ "${GITLITE_UNIVERSAL:-0}" == "1" ]]; then
  swift_build_arguments+=(--arch arm64 --arch x86_64)
fi
swift build "${swift_build_arguments[@]}"
release_bin_dir="$(swift build "${swift_build_arguments[@]}" --show-bin-path)"

# 2. 在系统临时目录创建标准 App Bundle，避免 FileProvider 干扰签名。
stage_root="$(mktemp -d)"
app_dir="${stage_root}/GitLite.app"
dist_app_dir="dist/GitLite.app"
contents_dir="${app_dir}/Contents"
macos_dir="${contents_dir}/MacOS"
resources_dir="${contents_dir}/Resources"
bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' Resources/Info.plist 2>/dev/null || echo 'cn.gitlite.desktop')"
app_executable_path="${PWD}/${dist_app_dir}/Contents/MacOS/GitLite"
installed_executable_path="${installed_app_dir}/Contents/MacOS/GitLite"
is_executable_running() {
  ps -axo command= | awk -v executable="$1" 'index($0, executable) == 1 { found = 1 } END { exit !found }'
}
if is_executable_running "${app_executable_path}"; then
  echo "dist 中的 GitLite 正在运行，请先退出应用再重新打包：${app_executable_path}" >&2
  exit 1
fi
mkdir -p "${macos_dir}" "${resources_dir}" dist

# 3. 复制可执行文件与应用元数据。
cp "${release_bin_dir}/GitLite" "${macos_dir}/GitLite"
cp "Resources/Info.plist" "${contents_dir}/Info.plist"

# 4. 清理扩展属性并进行本地签名，便于直接运行。
xattr -cr "${app_dir}"
xattr -d com.apple.FinderInfo "${app_dir}" 2>/dev/null || true
codesign --force --deep --sign - "${app_dir}"

# 5. 严格校验应用签名，避免扩展属性破坏分发包。
codesign --verify --deep --strict --verbose=2 "${app_dir}"

# 6. 生成不携带 Finder 扩展属性的分发压缩包；架构跟随本机构建产物。
build_arch="$(uname -m)"
binary_architectures="$(lipo -archs "${macos_dir}/GitLite")"
if [[ "${binary_architectures}" == *"arm64"* && "${binary_architectures}" == *"x86_64"* ]]; then
  build_arch="universal"
fi
archive_path="dist/GitLite-macOS-${build_arch}.zip"
rm -f "${archive_path}"
/usr/bin/ditto -c -k --norsrc --keepParent "${app_dir}" "${archive_path}"

# 7. 校验压缩包完整性与解压后的严格签名。
unzip -t "${archive_path}" >/dev/null
verify_dir="$(mktemp -d)"
unzip -q "${archive_path}" -d "${verify_dir}"
codesign --verify --deep --strict --verbose=2 "${verify_dir}/GitLite.app"
rm -rf "${verify_dir}"
verify_dir=""

# 8. 最后复制本地可运行 App；分发 ZIP 始终以已验证的临时包为准。
if [[ -d "${dist_app_dir}" ]]; then
  rm -rf "${dist_app_dir}"
fi
/usr/bin/ditto --norsrc "${app_dir}" "${dist_app_dir}"
xattr -cr "${dist_app_dir}"
xattr -d com.apple.FinderInfo "${dist_app_dir}" 2>/dev/null || true
codesign --force --deep --sign - "${dist_app_dir}"
xattr -d com.apple.FinderInfo "${dist_app_dir}" 2>/dev/null || true
if ! codesign --verify --deep --strict --verbose=2 "${dist_app_dir}"; then
  echo "警告：FileProvider 再次写入本地 App 扩展属性；分发 ZIP 已通过严格签名校验。" >&2
fi

# 9. 仅在显式传入 --install 时原子更新“应用程序”目录。
if (( install_after_packaging )); then
  if is_executable_running "${installed_executable_path}"; then
    echo "检测到已安装的 GitLite 正在运行，正在正常退出应用。"
    osascript -e "tell application id \"${bundle_id}\" to quit"
    for _ in {1..50}; do
      if ! is_executable_running "${installed_executable_path}"; then
        break
      fi
      sleep 0.1
    done
    if is_executable_running "${installed_executable_path}"; then
      echo "GitLite 未能正常退出，请保存当前输入后手动退出应用。" >&2
      exit 1
    fi
  fi
  install_stage_dir="/Applications/.GitLite.installing.$$.app"
  install_backup_dir="/Applications/.GitLite.backup.$$.app"
  rm -rf "${install_stage_dir}" "${install_backup_dir}"
  /usr/bin/ditto --norsrc "${app_dir}" "${install_stage_dir}"
  xattr -cr "${install_stage_dir}"
  codesign --force --deep --sign - "${install_stage_dir}"
  codesign --verify --deep --strict --verbose=2 "${install_stage_dir}"
  if [[ -d "${installed_app_dir}" ]]; then
    mv "${installed_app_dir}" "${install_backup_dir}"
    install_backup_created=1
  fi
  if mv "${install_stage_dir}" "${installed_app_dir}"; then
    install_new_app_placed=1
  else
    echo "无法更新 ${installed_app_dir}，正在恢复原版本。" >&2
    exit 1
  fi
  install_stage_dir=""
  touch "${installed_app_dir}"
  codesign --verify --deep --strict --verbose=2 "${installed_app_dir}"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
    -f "${installed_app_dir}"
  if (( install_backup_created )); then
    rm -rf "${install_backup_dir}"
    install_backup_created=0
  fi
  install_backup_dir=""
  install_committed=1
fi

echo "${dist_app_dir}"
echo "${archive_path}"
if (( install_after_packaging )); then
  echo "${installed_app_dir}"
fi
