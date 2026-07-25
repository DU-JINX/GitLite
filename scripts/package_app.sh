#!/bin/zsh

set -euo pipefail

# 1. 构建 release 可执行文件。
swift build -c release

# 2. 在系统临时目录创建标准 App Bundle，避免 FileProvider 干扰签名。
stage_root="$(mktemp -d)"
trap 'rm -rf "${stage_root}"' EXIT
app_dir="${stage_root}/GitLite.app"
dist_app_dir="dist/GitLite.app"
contents_dir="${app_dir}/Contents"
macos_dir="${contents_dir}/MacOS"
resources_dir="${contents_dir}/Resources"
app_executable_path="${PWD}/${dist_app_dir}/Contents/MacOS/GitLite"
if ps -axo command= | awk -v executable="${app_executable_path}" '$0 == executable { found = 1 } END { exit !found }'; then
  echo "GitLite 正在运行，请先退出应用再重新打包。" >&2
  exit 1
fi
mkdir -p "${macos_dir}" "${resources_dir}"

# 3. 复制可执行文件与应用元数据。
cp ".build/release/GitLite" "${macos_dir}/GitLite"
cp "Resources/Info.plist" "${contents_dir}/Info.plist"

# 4. 清理扩展属性并进行本地签名，便于直接运行。
xattr -cr "${app_dir}"
xattr -d com.apple.FinderInfo "${app_dir}" 2>/dev/null || true
codesign --force --deep --sign - "${app_dir}"

# 5. 严格校验应用签名，避免扩展属性破坏分发包。
codesign --verify --deep --strict --verbose=2 "${app_dir}"

# 6. 生成不携带 Finder 扩展属性的分发压缩包。
archive_path="dist/GitLite-macOS-arm64.zip"
rm -f "${archive_path}"
/usr/bin/ditto -c -k --norsrc --keepParent "${app_dir}" "${archive_path}"

# 7. 校验压缩包完整性与解压后的严格签名。
unzip -t "${archive_path}" >/dev/null
verify_dir="$(mktemp -d)"
unzip -q "${archive_path}" -d "${verify_dir}"
codesign --verify --deep --strict --verbose=2 "${verify_dir}/GitLite.app"
rm -rf "${verify_dir}"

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

echo "${dist_app_dir}"
echo "${archive_path}"
