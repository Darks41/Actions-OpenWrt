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

**AC5S Rust toolchain:** the AC5S config enables `CONFIG_RUST_TOOLCHAIN_PREBUILT`
so the source tree downloads a prebuilt `rustc`/`cargo` instead of compiling
`rust/host` from source. `diy-part2.sh` rewrites the selected feed Rust packages
(`shadowsocks-rust`, `smartdns`) to use `libstd-rust` rather than `rust/host`.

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
