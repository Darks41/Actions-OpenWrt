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
