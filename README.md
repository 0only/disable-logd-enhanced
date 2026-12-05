# Disable Logd Enhanced

一个面向 **KernelSU / BakaSU / Magisk** 的日志抑制模块。目标是在**不影响 Scene 等性能工具、不引入反检测风险**的前提下，把 `logd` 及若干纯日志/诊断守护进程的 CPU 占用压到接近 0，并提供随时可切换的 WebUI 与日志来源统计。

基于 [uwuclxdy/disable-logd-magisk](https://github.com/uwuclxdy/disable-logd-magisk) 二次开发。

## 核心机制

### 为什么不用 `stop logd` / 空文件替换

早期方案（`stop logd`、0 字节替换 `/system/bin/logd`、`logd.rc`）会删除 logd 的 socket。LSPosed 的 watchdog 检测不到 socket 会判定 "Logd crashed"，反复下发 `ctl.restart logd`；同时 Scene 的 `scene-daemon` 在读 logcat 时会卡在已冻结但仍有 socket 的连接上，导致 daemon 堆积、Scene 登录报"无法获取设备标识"。

### 本模块的方案：cgroup v2 freezer

- 把目标进程放进独立的 `/sys/fs/cgroup/logd_frozen`，写入 `cgroup.freeze=1` 冻结。
- **进程和 socket 都保留**——LSPosed 不会误判崩溃，Scene daemon 的 logcat 调用能正常返回（不会永久阻塞）。
- 冻结后 CPU 占用为 0，但模块**随时可通过 WebUI 解冻恢复**。

### Scene 兼容（v4.1+）

- 开机时先等 `sys.boot_completed`，若检测到 Scene 安装，再等 `scene-daemon` 就绪后才冻结——避免 daemon 初始化阶段读 logcat 卡死。
- 前台常驻守护（由 `service.sh` exec 启动，不会被 KernelSU 回收）低频检查 daemon 存活；异常时先解冻 → 用 Scene 自己的 `up.sh` 重启 daemon → 再重新冻结。
- 检测周期默认 10 分钟（不是高频轮询），且开启日志记录时守护自动休眠。

### 多目标冻结（v4.2+）

除 `logd` 外，可冻结**纯日志/诊断类**守护进程。白名单在 [`targets.conf`](targets.conf)，运行时只冻结**实际存在**的进程，自动适配不同机型/ROM。

默认白名单：`miteelog tombstoned traced diag-router ipacm-diag qseelogd cnss_diag`

- **明确排除 `statsd`**——Scene 的耗电统计依赖它，冻结会破坏你看 Scene 的目的。
- 想增删目标，直接编辑 `targets.conf`，一行一个进程名。

### 反检测

- 不用 `resetprop`，不留下属性区空洞。
- `persist.logd.size*` 用 `setprop` 清空为空串（避免 "Found property"）。
- 不开机注入 `system.prop`（避免触发 "Miscellaneous Check"）。
- 开启时设 `kernel.dmesg_restrict=1` 限制普通 app 读 dmesg，关闭/卸载时自动还原。
- 所有改动可完全恢复。

## 功能

- **WebUI 开关**（KernelSU/BakaSU 原生 WebUI，Magisk 可用 MMRL/KsuWebUI）：
  - 日志记录 开/关（即时生效）
  - Scene 自愈守护 开/关
  - 状态显示：logd PID、scene-daemon 数量、额外冻结目标、Scene 守护状态
  - 日志来源统计：从开启时刻起累计，显示各 tag 的条数/占比/进度条，点 tag 名可复制
- **模块 action**：`action.sh` 提供快捷切换
- **可逆卸载**：`uninstall.sh` 解冻进程、还原属性/sysctl、清理临时文件与 `modules_update` 待生效副本

## 构建 / 下载

- **直接下载**：仓库根目录的 `DisableLogd_Enhanced_v4.2.zip` 是成品模块，直接刷入即可。（GitHub 二进制文件以 `.base64` 文本形式随源码存放以保证可通过纯文本推送，使用 `base64 -d DisableLogd_Enhanced_v4.2.zip.base64 > DisableLogd_Enhanced_v4.2.zip` 还原。）
- **从源码构建**：在仓库根目录运行 `python build.py`，会按 [`build.py`](build.py) 中的文件清单重新打包出同名 zip。

## 安装

1. 下载上面得到的 `DisableLogd_Enhanced_v4.2.zip`。
2. KernelSU / BakaSU / Magisk → 模块 → 从本地安装 → 选择 zip。
3. 重启。默认状态为**禁用日志（冻结）**。
4. 在管理器中打开模块 WebUI 即可切换与查看统计。

## 目录结构

```
META-INF/com/google/android/   刷入脚本
module.prop                    模块元数据
customize.sh                   安装时权限/备份
common.sh                      核心函数（冻结/解冻、属性、守护、原子锁）
post-fs-data.sh                早期初始化
service.sh                     开机等 Scene 就绪后冻结 + 前台守护
guard.sh                       daemon 自愈守护（低频）
webui.sh                       WebUI 后端命令
webroot/index.html             WebUI 前端
targets.conf                   多目标冻结白名单
action.sh                      模块动作快捷切换
uninstall.sh                   卸载还原
```

## 已知取舍

- 冻结 logd 后 `logcat` 无法读到新日志——需要调试时请在 WebUI 打开日志记录开关，或暂时禁用模块。
- 与同样冻结日志进程的其它模块（如某些 `frozenlogd`）不要同时启用，会互相打架。
- Scene 的开机自启到前台是 **Scene 自身行为**（注册了 `BOOT_COMPLETED`），与本模块无关；如需关闭请在 Scene 内设置。

## 致谢

- [uwuclxdy/disable-logd-magisk](https://github.com/uwuclxdy/disable-logd-magisk) — 原始基础
- 酷安 `frozenlogd` 模块 — "等 daemon 就绪再冻结 + 崩溃自愈" 思路参考

## License

MIT（基于 uwuclxdy 项目的开源精神）
