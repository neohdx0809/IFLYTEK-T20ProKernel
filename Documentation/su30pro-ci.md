# SU30PRO 自动编译 CI

Workflow：`.github/workflows/build-su30pro.yml`

## 默认编译目标

- 源码分支：`android_12_kernel_RK3588S`
- 配置：`arch/arm64/configs/rockchip_su30pro_defconfig`
- 默认设备树：`rk3588s-tablet-su30pro-ssd-v12.dtb`
- 可选设备树：`rk3588s-tablet-su30pro-ssd-v11.dtb`
- 工具链：与 `build.config.common` 一致的 AOSP `clang-r416183b`（Clang 12）。
  下载固定到 AOSP 提交 `3f17560d9bd078537f29294c2bcf80b591821a09`，不跟随移动分支。
- Runner：`ubuntu-22.04` / x86_64。

**SU30PRO 是本 CI 的编译目标；V11/V12 并非可任意互换的选项。源码没有证明某个
商品型号一定对应某个 PCB 版本，请根据原机设备树确认，不要仅根据商品名称选择。**

## 触发与下载

1. 推送代码到上述分支、向上述分支发起 PR 时，自动编译 V12 和可加载模块。
   仅 Markdown、Documentation、LICENSES 变更不触发编译。
2. 手动运行：仓库 → **Actions → Build SU30PRO kernel → Run workflow**。
3. 选择分支 `android_12_kernel_RK3588S`，选择 `board` 为 `v12` 或 `v11`。
4. `build_modules` 默认开启；不需要模块时可关闭以缩短构建时间。
5. 在运行页面底部 **Artifacts** 下载产物。产物与日志保留 14 天。

并发规则会取消同一 ref、同一板型的旧构建。首次运行需要下载工具链，后续使用
工具链缓存和 ccache 加速。CI 使用仓库自带的只读 `GITHUB_TOKEN`，**不需要设置
PAT、账号密码或其他仓库 Secret**。不会自动创建 Release，也不会刷写设备。

## 产物

`su30pro-<版本>-<提交>.tar.xz` 包含：

- `Image`、`Image.lz4`
- 对应 SU30PRO DTB
- `resource.img`
- 参考 `boot.img`、`zboot.img`
- `kernel.config`、原始 defconfig、`System.map`
- 构建生成的 `Module.symvers` 和模块元数据（存在时）
- `modules.tar.xz`（开启模块编译时，包含该次构建的全部可加载模块）
- `build-info.txt`、`READ-ME-FIRST.txt`、`SHA256SUMS`

压缩包旁有整包 SHA-256 文件。独立的 `*-logs-*` artifact 在构建失败时也会上传，
其中含构建日志、已生成的配置和 runner 资源信息。

## 重要：参考 boot.img 不是已验证可刷机镜像

当前仓库没有提供原机 boot ramdisk、AVB 签名材料或 boot 分区参数。CI 调用仓库的
`scripts/mkimg` 生成参考镜像，**不包含原机 ramdisk、不带 AVB 签名**。这些文件不
代表已经适配原机 boot header、分区大小、回滚策略或 vendor 模块 ABI。

请使用匹配原机版本的 boot 镜像和正确的打包/签名流程重新打包；在确认 bootloader
状态、恢复方案、设备树和 ABI 前，不要直接刷入。编译成功不等于真机启动验证通过。

## 本地复现（x86_64 Linux）

安装 workflow 中列出的依赖，进入源码根目录后运行：

```bash
export TOOLCHAIN_DIR="$HOME/toolchains/clang-r416183b"
bash scripts/ci/setup-clang.sh
BOARD=v12 BUILD_MODULES=true bash scripts/ci/build-su30pro.sh
```

可用 `JOBS=4` 控制并行数。输出位于 `out/su30pro-v12/`，下载用压缩包位于
`out/ci-artifacts/`，日志位于 `out/ci-logs/`。设置 `USE_CCACHE=true` 可启用 ccache。

使用独立 `O=` 输出目录，模块通过显式 `modules` 目标编译。原因是本 BSP 的
`arch/arm64/Makefile` 中 `%.img` 规则对 `O=` 构建并不会自动编译模块。

## 故障排查

- 下载 AOSP 工具链失败：查看 `toolchain.log`，检查 googlesource 连通性后重跑。
- 编译失败：下载日志 artifact，搜索首个 `error:` 或 `Error`，不要只看最后的 make 错误。
- 模块加载失败：检查 kernel release、`CONFIG_MODVERSIONS` 和符号 CRC，不要混用原厂
  vendor 模块与不同配置/工具链生成的模块。
- 运行成功但设备无法启动：检查 PCB 版本、设备树、原机 ramdisk、AVB 和镜像布局；CI
  无法替代串口日志和真机验证。
