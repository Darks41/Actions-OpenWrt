**English** | [中文](https://p3terx.com/archives/build-openwrt-with-github-actions.html)

# Actions-OpenWrt

[![LICENSE](https://img.shields.io/github/license/mashape/apistatus.svg?style=flat-square&label=LICENSE)](https://github.com/P3TERX/Actions-OpenWrt/blob/master/LICENSE)
![GitHub Stars](https://img.shields.io/github/stars/P3TERX/Actions-OpenWrt.svg?style=flat-square&label=Stars&logo=github)
![GitHub Forks](https://img.shields.io/github/forks/P3TERX/Actions-OpenWrt.svg?style=flat-square&label=Forks&logo=github)

A template for building OpenWrt with GitHub Actions

## Usage

- Click the [Use this template](https://github.com/P3TERX/Actions-OpenWrt/generate) button to create a new repository.
- Generate `.config` files using [Lean's OpenWrt](https://github.com/coolsnowwolf/lede) source code. ( You can change it through environment variables in the workflow file. )
- Push `.config` file to the GitHub repository.
- Select `Build OpenWrt` on the Actions page.
- Click the `Run workflow` button.
- When the build is complete, click the `Artifacts` button in the upper right corner of the Actions page to download the binaries.

## Tips

- It may take a long time to create a `.config` file and build the OpenWrt firmware. Thus, before create repository to build your own firmware, you may check out if others have already built it which meet your needs by simply [search `Actions-Openwrt` in GitHub](https://github.com/search?q=Actions-openwrt).
- Add some meta info of your built firmware (such as firmware architecture and installed packages) to your repository introduction, this will save others' time.

## Build cache

To shorten the next compilation, each build stores its caches **in this repository
itself**, so no third-party cache service is involved. Every branch has its own
pair of **draft** Releases -- `dl-cache` / `ccache-cache` for `snapshot`, the same
names with a `-lede` / `-ac5s-6.18` suffix for the other branches -- and their
titles carry the branch and the update time (Beijing time).

- Both caches are split into 1800M parts (below GitHub's 2 GiB/asset limit) and
  guarded by a manifest asset (`dl.manifest` / `ccache.manifest`). Parts are
  uploaded first and the manifest last, and the parts of the previous revision are
  deleted right afterwards: **exactly one revision of each cache is ever kept.**
- `dl/` is re-uploaded only when its contents change: `dl.manifest` holds a hash of
  the file list, and an unchanged `dl/` skips the upload entirely.
- Compiler caching is enabled by `CONFIG_DEVEL=y` and `CONFIG_CCACHE=y` in the
  branch's `.config` file, with `CCACHE_MAX_SIZE` (14G) applied by `ccache -M` just
  before the build.
- `ccache.manifest` also records a **platform fingerprint** -- target architecture,
  GCC version and C library. A cache built for a different architecture or
  toolchain is refused and the build starts cold, instead of restoring objects it
  could never use. Changing the device while staying on the same architecture
  keeps the cache.
- Both caches are switched by the `CACHE_DL` / `CACHE_CCACHE` variables at the top
  of the workflow.

> Releases are used instead of `actions/cache` on purpose. The free-tier Actions
> cache is capped at 10 GB per repository and **expires 7 days after last access**,
> which a firmware repository that is built only occasionally would constantly hit.

**Clearing the cache:** delete that branch's `dl-cache*` and `ccache-cache*`
Releases. To disable caching, set `CACHE_DL: false` and `CACHE_CCACHE: false`.

## 上游包 / 自建包切换（`diy-part2.sh`）

> [!RULE]
> 工作流只执行精确名为 `diy-part2.sh` 的文件；`.ups` / `.sel` 后缀的副本不会被执行。

每个分支在仓库根目录保留两个互斥版本：当前执行的 `diy-part2.sh` 和一个未启用的后缀文件：
`.ups` 表示 upstream 版本，`.sel` 表示 self 版本。两版内容相同，仅
`VENDOR_HASH_MODE` 一行不同：

- `VENDOR_HASH_MODE=upstream`：保留 feed 的官方 `PKG_HASH`，使用上游 `*-vendor.tar.zst`。
- `VENDOR_HASH_MODE=self`：使用本构建生成的 vendor 哈希，当前只覆盖 `rust-bindgen`
  0.72.1。版本变化后脚本会保留 feed 的 `PKG_HASH`，需要同步更新 `diy-part2.sh` 中的版本判断和哈希。

当前各分支状态（active / 未启用的后缀文件）：

| Branch | active `diy-part2.sh` | 未启用文件 |
| --- | --- | --- |
| `snapshot` | `self` | `diy-part2.sh.ups`（`upstream`） |
| `r4pro` | `self` | `diy-part2.sh.ups`（`upstream`） |
| `beeconmini-ac5s-6.18` | `self` | `diy-part2.sh.ups`（`upstream`） |

切换方法：

- upstream → self：

  ```sh
  mv diy-part2.sh diy-part2.sh.ups
  mv diy-part2.sh.sel diy-part2.sh
  ```

- self → upstream：

  ```sh
  mv diy-part2.sh diy-part2.sh.sel
  mv diy-part2.sh.ups diy-part2.sh
  ```

切换后需要提交并推送，远程 CI 才会使用对应版本；只改本地文件名不会影响 GitHub Actions。

> [!FACT]
> 当前三分支的 `.config` 已关闭 Shadowsocks、ShadowsocksR、Simple-Obfs 和
> V2ray-Plugin；diy 也不再修补 `shadowsocks-rust`。

两版共享相同的 feed/Rust 包补丁和全部 hash 修正函数定义；`upstream` 仅不调用 hash 修正。
CI 下载修复（镜像优先级、断点续传、限速）位于 `.github/scripts/download-packages.sh` 和
workflow，由两个 diy 版本共享使用，不随 diy 文件切换变化。

### 本次修复记录（2027-01-01）

> [!FACT]
> 当前修复版本已刷机实测通过。

长期修复：

- `Download package`：`prefer_fast_mirrors` 优先使用快镜像（KERNEL CDN、ImmortalWrt/OpenWrt 快源），其余镜像保留为回退；`enable_resume` 为 `scripts/download.pl` 打续传补丁，重试从 `.dl` 继续；curl/git 低速阈值为 32768 B/s × 30 s。
- Rust：启用 `CONFIG_USE_RUST_PREBUILT`；`diy-part2.sh` 改写所选 feed 的 `rust/host` 依赖、`RUST_ARCH_DEPENDS` 和 `rust-package.mk` include，并处理 `PKG_BUILD_DEPENDS+=` 与 `include $(RUST_MK_DIR)/rust-package.mk`。使用 passwall smartdns 的分支还会处理带引号的 `CC="$(TARGET_CC)"` 和警告文本展开。
- 仅保留 Xray：`.config` 和 diy 已移除 Shadowsocks、ShadowsocksR、Simple-Obfs、V2ray-Plugin；passwall 仍启用 `INCLUDE_Xray` 和 `xray-core`。
- 两个 diy 版本、切换命令与当前状态见上一节。

### 临时自建包与上游恢复

> [!OPEN]
> `rust-bindgen-0.72.1-vendor.tar.zst` 尚未在上游发布；`self` 使用的哈希 `272d2cb43e29ba1a8b8a506e849f72063e9bcf703b09fe6d44f05d9bbce22b00` 是当前构建自建包，仅为临时方案。上游发布后按上面的 self → upstream 步骤切回，并把切换提交、推送。

检查上游包：

- 浏览器或 `curl -IL`：`https://sources.openwrt.org/sources/rust-bindgen-0.72.1-vendor.tar.zst`、`https://sources.cdn.openwrt.org/sources/rust-bindgen-0.72.1-vendor.tar.zst`；HTTP 200 即已发布。
- 校验：`curl -fsSL <url> | sha256sum` 应等于官方 `PKG_HASH` `1ef001604bbca1bad7455df179c470239c944392fe44c3f172baf7981938606e`。
- 本地 `self` 临时包哈希：`272d2cb43e29ba1a8b8a506e849f72063e9bcf703b09fe6d44f05d9bbce22b00`。
- Shadowsocks Rust 已从配置和 diy 删除，不需要其 vendor 包。
- 除上述 `rust-bindgen` 临时哈希外，下载、预编译 Rust、feed 补丁、移除 Shadowsocks、双 diy 版本切换都是长期修复。

**AC5S Rust toolchain:** the AC5S config enables `CONFIG_RUST_TOOLCHAIN_PREBUILT`
so the source tree downloads a prebuilt `rustc`/`cargo` instead of compiling
`rust/host` from source. `diy-part2.sh` rewrites the selected feed Rust packages
(`smartdns`) to use `libstd-rust` rather than `rust/host`.

## Credits

- [Microsoft Azure](https://azure.microsoft.com)
- [GitHub Actions](https://github.com/features/actions)
- [OpenWrt](https://github.com/openwrt/openwrt)
- [coolsnowwolf/lede](https://github.com/coolsnowwolf/lede)
- [Mikubill/transfer](https://github.com/Mikubill/transfer)
- [softprops/action-gh-release](https://github.com/softprops/action-gh-release)
- [Mattraks/delete-workflow-runs](https://github.com/Mattraks/delete-workflow-runs)
- [dev-drprasad/delete-older-releases](https://github.com/dev-drprasad/delete-older-releases)
- [peter-evans/repository-dispatch](https://github.com/peter-evans/repository-dispatch)

## License

[MIT](https://github.com/P3TERX/Actions-OpenWrt/blob/main/LICENSE) © [**P3TERX**](https://p3terx.com)
