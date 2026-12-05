# CTG30 自动编译 CI

Workflow：`.github/workflows/build-ctg30.yml`

## 默认编译目标

- 源码分支：`android_12_kernel_RK3588S`
- 配置：`arch/arm64/configs/rockchip_defconfig`
  （该配置包含 `CONFIG_CTG30=y`）
- 默认设备树：`rk3588s-tablet-ctg30-ssd-v10.dtb`
- 可选设备树：`rk3588s-tablet-ctg30-ssd-v11.dtb`
- 工具链：AOSP `clang-r416183b`（Clang 12），
  固定到提交 `3f17560d9bd078537f29294c2bcf80b591821a09`
- Runner：`ubuntu-22.04` / x86_64

V10 与 V11 的差异涉及触摸、接近光、I²C 与 PCIe 参数，**不能仅凭商品名称选择**。
请按原机设备树或硬件版本选择板型。

## 触发与下载

1. 推送代码到上述分支、向上述分支发起 PR 时，自动编译 CTG30 V10 和模块。
2. 手动运行：仓库 → **Actions → Build CTG30 kernel → Run workflow**。
3. 选择分支 `android_12_kernel_RK3588S`，选择 `board` 为 `v10` 或 `v11`。
4. `build_modules` 默认开启。成功后在 **Artifacts** 下载内核产物，
   `ctg30-v10-logs-*` 中保存构建日志和诊断信息。
5. 工具链和 ccache 使用独立缓存；CTG30 与 SU30PRO 的输出、缓存和产物互不混用。

## 产物

`ctg30-<版本>-<提交>.tar.xz` 包含：

- `Image`、`Image.lz4`
- 对应 CTG30 DTB
- `resource.img`
- 参考 `boot.img`、`zboot.img`
- `kernel.config`、`rockchip_defconfig`、`System.map`
- 可加载模块和 `modules.tar.xz`（模块编译开启时）
- `build-info.txt`、`READ-ME-FIRST.txt`、`SHA256SUMS`

## 参考 boot.img 不是已验证可刷机镜像

构建不注入原机 Android ramdisk，不生成或附加 AVB 签名。设备树、boot 分区布局、
回滚策略、模块 ABI、bootloader 状态和真机启动均未由 CI 验证。请使用匹配原机
boot 镜像、分区布局和签名流程重新打包；确认恢复方案后再考虑刷写。

## 本地复现（x86_64 Linux）

```bash
export TOOLCHAIN_DIR="$HOME/toolchains/clang-r416183b"
bash scripts/ci/setup-clang.sh
BOARD=ctg30-v10 BUILD_MODULES=true bash scripts/ci/build-ctg30.sh
```

`BOARD` 只接受 `ctg30-v10` 或 `ctg30-v11`；可用 `JOBS=4` 控制并行数，
`USE_CCACHE=true` 启用 ccache。输出位于 `out/ctg30-<版本>/`，下载包位于 `out/ci-artifacts/ctg30/`，日志位于 `out/ci-logs/ctg30/`。

## 故障排查

- 下载工具链失败：查看 `toolchain.log`，检查 googlesource 连通性后重跑。
- 编译失败：下载日志 artifact，搜索首个 `error:` 或 `Error`。
- 模块加载失败：检查 kernel release 和符号 CRC，不要混用原厂 vendor 模块。
- 构建成功但设备不能启动：检查硬件版本、设备树、原机 ramdisk、AVB 和镜像布局。
