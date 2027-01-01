#!/bin/bash
#
# https://github.com/P3TERX/Actions-OpenWrt
# File name: diy-part2.sh
# Description: OpenWrt DIY script part 2 (After Update feeds)
#
# Copyright (c) 2019-2024 P3TERX <https://p3terx.com>
#
# This is free software, licensed under the MIT License.
# See /LICENSE for more information.
#
# ===========================================================================
# 两个互斥版本（同目录，切换方法见 README.md「上游包 / 自建包切换」）：
#   diy-part2.sh       工作流执行的文件
#   diy-part2.sh.new   备用版本（.new 后缀不会被执行）
# 两版共享全部 feed/Rust 包补丁和 hash 修正函数；仅 VENDOR_HASH_MODE 不同：
#   upstream  保留 feed 的官方 PKG_HASH，使用上游 vendor tarball
#   self      使用本构建生成并验证的 vendor 哈希
# CI 下载修复（镜像、断点续传、限速）在 .github/scripts/download-packages.sh，
# 与 diy 版本切换无关。
# ===========================================================================
VENDOR_HASH_MODE=upstream

case "$VENDOR_HASH_MODE" in
	upstream|self) ;;
	*)
		echo "[diy2] ERROR: VENDOR_HASH_MODE must be upstream or self: $VENDOR_HASH_MODE" >&2
		exit 1
		;;
esac

# Modify default IP
#sed -i 's/192.168.1.1/192.168.50.5/g' package/base-files/files/bin/config_generate

# Modify default theme
#sed -i 's/luci-theme-bootstrap/luci-theme-argon/g' feeds/luci/collections/luci/Makefile

# Modify hostname
#sed -i 's/OpenWrt/P3TERX-Router/g' package/base-files/files/bin/config_generate

# 移除旧版本 netdata
#rm -rf feeds/packages/admin/netdata
# 临时克隆官方最新 packages 仓库，并提取最新版 netdata
#git clone --depth=1 https://github.com/openwrt/packages.git temp_packages
#cp -r temp_packages/admin/netdata feeds/packages/admin/netdata
#rm -rf temp_packages

# 移除自带的PW库
#rm -rf feeds/luci/applications/luci-app-passwall

# ===========================================================================
# snapshot: use the source tree's prebuilt Rust toolchain for Rust packages.
#
# The branch config enables RUST_TOOLCHAINOPTS + RUST_TOOLCHAIN_PREBUILT, but
# the feeds' rust-package.mk still binds selected packages to rust/host from
# feeds/packages/lang/rust (built from source) and its RUST_ARCH_DEPENDS
# carries "@!USE_RUST_TOOLCHAIN".  With USE_RUST_TOOLCHAIN=y those packages
# become unselectable (smartdns-ui is dropped by defconfig) or still trigger
# the multi-hour rust/host build.  Switch the selected packages to
# $(INCLUDE_DIR)/rust-package.mk, which downloads the prebuilt rustc/cargo and
# builds only the target rust-std.
#
# snapshot builds smartdns-ui from feeds/packages/net/smartdns, which also
# host-builds rust-bindgen.  Drop rust-bindgen's rust/host dependency so it
# reuses the same prebuilt host cargo.
# ===========================================================================
rust_patch_file() {
	mk="$1"
	label="$2"
	if [ ! -f "$mk" ]; then
		echo "[diy2] ERROR: $mk not found ($label)" >&2
		exit 1
	fi
	if grep -qF 'PKG_BUILD_DEPENDS:=rust/host' "$mk"; then
		sed -i 's|^PKG_BUILD_DEPENDS:=rust/host$|PKG_BUILD_DEPENDS:=|' "$mk"
	fi
	if grep -qF '$(TOPDIR)/feeds/packages/lang/rust/rust-package.mk' "$mk"; then
		sed -i 's|include $(TOPDIR)/feeds/packages/lang/rust/rust-package.mk|include $(INCLUDE_DIR)/rust-package.mk|' "$mk"
	elif grep -qF 'include ../../lang/rust/rust-package.mk' "$mk"; then
		sed -i 's|include ../../lang/rust/rust-package.mk|include $(INCLUDE_DIR)/rust-package.mk|' "$mk"
	elif grep -qF 'include $(RUST_MK_DIR)/rust-package.mk' "$mk"; then
		sed -i 's|include $(RUST_MK_DIR)/rust-package.mk|include $(INCLUDE_DIR)/rust-package.mk|' "$mk"
	fi
	sed -i 's|$(RUST_ARCH_DEPENDS)|$(RUST_PKG_DEPENDS)|g' "$mk"
	if [ "$label" = smartdns ]; then
		# Upstream smartdns sets RUST_PKG_LOCKED:=0 and uses the feed helper's
		# non-offline cargo args.  Override the new helper's --offline default.
		if ! grep -qF 'CARGO_PKG_ARGS:=' "$mk"; then
			sed -i '/rust-package\.mk/a CARGO_PKG_ARGS:=' "$mk"
		fi
	else
		if ! grep -qF 'CARGO_PKG_ARGS:=--locked' "$mk"; then
			sed -i '/rust-package\.mk/a CARGO_PKG_ARGS:=--locked' "$mk"
		fi
	fi
	if grep -qF 'rust/host' "$mk" || \
	   ! grep -qF '$(INCLUDE_DIR)/rust-package.mk' "$mk" || \
	   grep -qF '$(RUST_ARCH_DEPENDS)' "$mk"; then
		echo "[diy2] ERROR: Rust patch incomplete in $mk ($label)" >&2
		exit 1
	fi
	echo "[diy2] patched Rust package $mk"
}

rust_patch_file feeds/packages/net/shadowsocks-rust/Makefile shadowsocks-rust
rust_patch_file feeds/packages/net/smartdns/Makefile smartdns

rust_bindgen_mk=feeds/packages/devel/rust-bindgen/Makefile
if [ ! -f "$rust_bindgen_mk" ]; then
	echo "[diy2] ERROR: $rust_bindgen_mk not found (rust-bindgen)" >&2
	exit 1
fi
if grep -qF 'HOST_BUILD_DEPENDS:=rust/host' "$rust_bindgen_mk"; then
	sed -i 's|^HOST_BUILD_DEPENDS:=rust/host$|HOST_BUILD_DEPENDS:=|' "$rust_bindgen_mk"
fi
if grep -qF 'HOST_BUILD_DEPENDS:=rust/host' "$rust_bindgen_mk"; then
	echo "[diy2] ERROR: rust-bindgen still depends on rust/host" >&2
	exit 1
fi
echo "[diy2] patched Rust host package $rust_bindgen_mk"

# 两个 diy 版本共享以下 hash 修正函数；只有 self 模式会调用它们。
fix_shadowsocks_vendor_hash() {
	mk="$1"
	[ -f "$mk" ] || return 0
	local old_hash=27ab5b2afac5dbd037e08767efada6ca38a6a64e72ce05358f7ca7fe9e4ca895
	local new_hash=542396b6facd6af130920fe792a57df2c6d8be08e5eadcf5e87806ee4d6c30f9
	if ! grep -qE '^PKG_VERSION:=1\.24\.0[[:space:]]*$' "$mk"; then
		echo "[diy2] shadowsocks-rust is not 1.24.0; leaving PKG_HASH alone"
		return 0
	fi
	if grep -qF "PKG_HASH:=$old_hash" "$mk"; then
		sed -i "s|^PKG_HASH:=${old_hash}|PKG_HASH:=${new_hash}|" "$mk"
		echo "[diy2] updated shadowsocks-rust vendor hash to $new_hash"
	fi
	if ! grep -qF "PKG_HASH:=$new_hash" "$mk"; then
		echo "[diy2] ERROR: shadowsocks-rust 1.24.0 has unexpected PKG_HASH" >&2
		exit 1
	fi
}

fix_rust_bindgen_vendor_hash() {
	mk="$1"
	[ -f "$mk" ] || return 0
	local old_hash=1ef001604bbca1bad7455df179c470239c944392fe44c3f172baf7981938606e
	local new_hash=272d2cb43e29ba1a8b8a506e849f72063e9bcf703b09fe6d44f05d9bbce22b00
	if ! grep -qE '^PKG_VERSION:=0\.72\.1[[:space:]]*$' "$mk"; then
		echo "[diy2] rust-bindgen is not 0.72.1; leaving PKG_HASH alone"
		return 0
	fi
	if grep -qF "PKG_HASH:=$old_hash" "$mk"; then
		sed -i "s|^PKG_HASH:=${old_hash}|PKG_HASH:=${new_hash}|" "$mk"
		echo "[diy2] updated rust-bindgen vendor hash to $new_hash"
	fi
	if ! grep -qF "PKG_HASH:=$new_hash" "$mk"; then
		echo "[diy2] ERROR: rust-bindgen 0.72.1 has unexpected PKG_HASH" >&2
		exit 1
	fi
}

if [ "$VENDOR_HASH_MODE" = self ]; then
	fix_shadowsocks_vendor_hash feeds/packages/net/shadowsocks-rust/Makefile
	fix_rust_bindgen_vendor_hash "$rust_bindgen_mk"
else
	echo "[diy2] VENDOR_HASH_MODE=upstream: keep feed PKG_HASH values"
fi
