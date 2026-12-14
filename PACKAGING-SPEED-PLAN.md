# 出包耗时分析与提速规划（2026-12-14）

## 1. 结论与数字

**已验证**（GitHub Actions API 实测，样本 = 9.3.14.3 全链 + 9.3.34.1 本次）：

| 阶段 | 墙钟 | 备注 |
|---|---|---|
| package-racket release 作业 | 2.8 min | plan 0.6 + 源码包/Formula 2.1 |
| rpm-racket（关键路径） | **75.6 min**（9.3.14.3）；9.3.34.1 在 38 min 时 18 个构建全部完成，openEuler 22.03 transactions 仍在跑 | 18 构建 + 9 transactions + 发布 |
| homebrew bottles | 13–21 min | 每平台 test-bot 源码构建 8–9 min；macos-26 曾排队 10.1 min |
| deb-racket | 12–14 min | 12 个作业，Build DEB 5–11 min |
| win-racket | 19–25 min | 本版不出 |

发版墙钟 ≈ release 作业 + max(下游) ≈ **3 + 76 min**，几乎全部由 rpm 决定。另外，打包逻辑缺陷在正式 tag 之后才暴露，需要再走一次 `pkg-X.Y.Z.N`，整条链再跑一遍：9.3.34 就是这样，brew 风格检查和 deb 校验各出了一个缺陷。

**rpm 时间构成（9.3.14.3，已验证）**

1. **openEuler 装构建依赖**：16.9 / 36.6 / 22.0 / 29.9 / 20.3 / 8.3 / 7.2 / 3.7 min（8 个作业）；transactions 作业里同类步骤 15.6 / 9.2 / 15.9 min。Fedora/el9 同一步骤 < 2 min。9.3.34.1 为 25.9 / 9.2 / 8.9 / 8.3 / 8.2 / 6.1 / 5.0 / 2.3 min，波动大，**最大单项耗时**。
2. **排队**：18 个构建作业中后启动的等待 7.8–12.5 min（9.3.34.1：5.5–11.0 min）。同一时刻 deb 12 + rpm 18 + win + bottles 3 个作业同时提交。
3. **Build RPM**：5–13 min/作业。`cached` 与 `postinstall` 两个变体的 `%build` 完全相同（`./configure` + `make`，见 package-racket.rkt rpm-spec-content），只在 `%install` 与脚本段不同，**同一 system/arch 的源码被编译两次**。deb 的矩阵同样是 6 × 2。
4. **el9 "Rebuild concrete SRPM"**：6.2–10.0 min，串行附在 el9 两个构建作业之后。

## 2. 措施（按收益/成本排序）

### S1 rc 覆盖下游构建（不发布）
- 现状：`release-X.Y.Z-rcN` 只出源码包，tap/deb/rpm/win 不跑。打包逻辑缺陷只能在正式 tag 后发现，每次多一轮 `pkg-*`（rpm 关键路径 ≈ 76 min）。
- 做法：rc 时把生成物推到下游仓的 `rc` 分支，下游 workflow 在非 main 分支只构建与测试，跳过 publish/deploy；或者 release.yml 在 rc 时用 workflow_dispatch 带 `publish=false`。
- 配套本地预检：package-racket 测试里，若本机有 brew，对生成的 formula 跑 `brew style`；deb/rpm 校验脚本对夹具包做一次真实执行（docker）。本次两个缺陷都能在本地预检中发现（**推断**：brew style 已本地复现；deb 校验需 dpkg-deb 环境，未在本地跑过）。
- 收益：省掉事后的 `pkg-*` 轮次，每次一整条链（≥ 76 min）。

### S2 openEuler 构建/事务依赖预装镜像
- 做法：按 `(system, arch, setup_packages 的哈希)` 构建容器镜像推到 ghcr，矩阵的 `container` 指向它。setup_packages 变化时由 package-racket 重建镜像（单独 workflow，非发版路径）。Fedora/el9 也可同样处理，收益小。
- 预期：openEuler 构建作业从 11–44 min 降到 ≈ Build RPM 时长（6–10 min）；transactions 从 10–21 min 降到 ≈ 4–5 min。**推断**：镜像拉取时间未测；aarch64 runner 拉 ghcr 镜像的速度未知。
- 风险：镜像里的依赖版本会冻结，需要定期重建，否则错过发行版安全更新。

### S3 合并 cached/postinstall 为每 system/arch 一个作业
- 做法：一个作业里先 `rpmbuild -bb` cached spec，再用同一 BUILD 目录 `--noprep` 构建 postinstall spec（`make` 增量近空操作，**推断**，需实测）。deb 侧把 `make install` 的 staging 根复用于两个变体打包。
- 预期：rpm 作业 18 → 9、deb 12 → 6；每对省一次 Build（5–12 min CPU）和一次依赖安装。
- 风险：两个变体从此共享构建目录，需要逐字节比对新旧产物的 payload 列表，确认等价。

### S4 消除排队
- 已验证：作业等待 5.5–12.5 min。
- **推断**：原因是账号级并发作业上限。GitHub 免费计划公开仓为 20 个并发 Linux 作业，本账号的实际上限未核实。S3 之后同时提交的作业 = deb 6 + rpm 9 + bottles 3 = 18（win 恢复后另计），预计不再排队。
- 另一做法：transactions 只依赖同 system 的构建作业（`needs` 按矩阵项拆分），不等全部 18 个构建结束；GitHub 矩阵不支持按项依赖，需拆成多个 job 或 reusable workflow。

### S5 el9 SRPM 重建移出关键路径
- 做法：把 "Rebuild concrete SRPM" 拆成独立作业，与 transactions 并行；或只对 cached 变体做一次。
- 预期：el9 构建作业 14–21 min → 7–10 min。

### S6（远期）Racket 本体构建复用
- Build RPM/DEB 的主体是 Chez 从 pb 引导 + collects 编译。.zo 与机器码只依赖架构，不依赖发行版；理论上每个 arch 构建一次、各发行版只做链接和打包。
- **未知**：可行性（链接的系统库差异、`--enable-sharezo` 布局、启动包与缓存根路径是否含发行版特定路径）。需先做一次实验：比较 fc44 与 openeuler2403 x86_64 的 .zo 是否逐字节相同。

## 3. 目标

- S1 + S2 + S3 + S5 之后，rpm 关键路径 ≈ 最长构建作业（≈ 13 min）+ transactions（≈ 5 min）+ 发布（≈ 1 min）≈ **20 min**，发版墙钟 ≈ 25 min（**推断**，以 9.3.14.3 各步实测值为基础，S2 的镜像拉取时间未计入）。
- 每完成一项措施，用 `timing.rkt` 同口径复测：墙钟、每作业等待、每步骤时长。

## 4. 待决

1. S1 的 rc 下游形态：下游 `rc` 分支，还是 workflow_dispatch 参数。
2. S2 的镜像是否覆盖 Fedora/el9（收益 < 2 min/作业）。
3. 执行顺序。建议 S1 → S2 → S3 → S5 → S6。S1 不缩短单次运行，但直接消除了本次两轮返工这类代价。

## 5. 实施状态（2026-12-14，main 至 2a6aa82）

| 措施 | 状态 | 提交 |
|---|---|---|
| S1 | 已完成：rc tag 把生成物推到下游 `rc` 分支，只构建与测试 | 58fd466 |
| S2 | 已完成：openEuler 行跑在 `ghcr.io/cutiedeng/rpm-racket-deps:<system>-<arch>-<hash16>`；Fedora/el9 不做 | 159def2、b1ce52f |
| S3 | 已完成：每 system/arch 一个作业，postinstall 用 `--reuse-build`；rpm 作业 18 → 9、deb 12 → 6 | 1e70557、b1ce52f |
| S5 | 并入 S3：SRPM 重建仍在构建作业内，未单独拆分 | — |
| ghcr 作业拆分 | 已完成：镜像行在 `build-rpm-ghcr` / `test-rpm-transactions-ghcr`（带 credentials），其余行不带 credentials、不等镜像作业。原因：GitHub 拒绝空 credentials 值 | 2a6aa82 |
| S4、S6 | 未做 | — |

实测（`timing.rkt` 同口径，**已验证**）：

| 下游 | 基线 run | 墙钟 | 作业运行时间合计 | rc run | 墙钟 | 作业运行时间合计 |
|---|---|---|---|---|---|---|
| deb | 9.3.34.2 发版 | 14.1 min | 122.2 min | 49228469353 | 16.5 min | 82.4 min（−33%） |
| rpm | 49215344512 | 67.3 min | 364.5 min | 49242466767 | 78.4 min | 289.7 min（−21%） |

- rpm 排队等待从 8.2–12.3 min 降到 0–0.1 min（22 个作业）。
- rpm 墙钟变长 11.1 min。关键路径 = 最慢构建（openeuler2403 aarch64，33.2 min）+ 最慢 transactions（openeuler2403 x86_64，44.8 min）。后者 44.4 min 在 "Verify install upgrade downgrade reinstall and erase" 步骤内，其中约 41 min 是 dnf 刷新仓库元数据（`update` 91 MB @ 50 kB/s 用时 30:46，`everything` 16 MB @ 43 kB/s 用时 6:25）。同一步骤在基线中为 10.9 min。结论：镜像未缓存 dnf 元数据，transactions 时长取决于 openEuler 镜像站速度（**已验证**：日志时间戳；镜像站速度波动的原因**未知**）。
- 镜像首次构建 49–72 min（openEuler 镜像站在 GitHub runner 上 ≈ 82 kB/s），之后命中缓存 0.1 min。
- deb 墙钟 +2.4 min 未拆解（**未知**）。

S7（新增，已完成，c3cc0ec）：openEuler 的 smoke 与 transactions 安装本次构建的 RPM 时不再联网。镜像预装 spec 的显式 Requires（libedit）并写入包清单标记 `/etc/rpm-racket-deps-image`；`install_local_rpms` 在标记存在且清单内的包都已安装时用 `--disablerepo='*'` 安装，否则或离线解析失败时带 warning 注解回退到仓库。代价：镜像行只对照镜像构建时的仓库验证依赖可满足，不再对照当时的在线仓库；Fedora/el9 不变。

S7 实测（rc run 49276192683，**已验证**）：22 个作业全部成功，墙钟 53.8 min，其中包含 4 个新镜像的构建（10.0–35.4 min，标签随包清单变化）。openEuler 作业：构建 10.7–13.2 min（smoke 两步合计 1.6–1.8 min），transactions 3.5–4.7 min（上一轮 10.2–44.4 min）；8 个 openEuler 作业日志中无元数据下载、无回退 warning。

镜像已存在时的 rpm 关键路径 ≈ 最慢构建（el9 23.5 min）+ transactions（≈ 4 min）≈ 28 min（**推断**：按本次各作业时长相加，未实测一次镜像全命中的运行）。el9 作业时长的主因是 SRPM 重建（S5 未单独拆分），是下一个可做项。
