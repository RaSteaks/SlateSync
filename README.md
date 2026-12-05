<div align="center">

# SlateSync

**场记单识别 · 结构校对 · Resolve CSV 回填**

识别 PDF 或图片场记单，复核场、镜、次及条次状态，
再将确认后的结果写回 DaVinci Resolve CSV。

[![Swift](https://img.shields.io/badge/Swift-6.2.4-F05138?logo=swift&logoColor=white)](https://www.swift.org/)
[![Platform](https://img.shields.io/badge/Platform-macOS%2015%2B-111827?logo=apple&logoColor=white)](https://github.com/RaSteaks/SlateSync)
[![Xcode](https://img.shields.io/badge/Xcode-26.3-147EFB?logo=xcode&logoColor=white)](https://developer.apple.com/xcode/)
[![Universal](https://img.shields.io/badge/Build-arm64%20%2B%20x86__64-2563eb)](https://github.com/RaSteaks/SlateSync)
[![License](https://img.shields.io/badge/License-AGPL--3.0-2563eb)](./LICENSE)

<br />

[快速开始](#快速开始) · [项目包](#项目包导入与导出) · [工作流](#工作流) · [架构](#架构) · [开发与验证](#开发与验证)

</div>

---

## 一眼了解

| 输入 | 处理 | 输出 |
| --- | --- | --- |
| PDF、JPEG、PNG、WebP 场记单 | 本地逐页栅格化、OCR evidence、视觉模型识别、字段校验、版式 Profile 复用 | 保留原格式的 Resolve CSV |
| Resolve CSV、素材目录 | 条号对账、场镜次序检查、`slate.txt` 元数据读取 | 可预览、可校对、可导出的回填结果 |
| 项目库或项目包 | SQLite v1 校验、原子传输、导入导出与关闭重开回归 | 可迁移的项目与项目库数据 |



## 架构与分支基线

当前仓库保留两条有明确职责的架构基线：

| 分支 | 架构角色 | 开发规则 |
| --- | --- | --- |
| `main` | Electron 主架构 | 维护现有 Electron 产品与兼容行为 |
| `swift-rewrite` | Swift/SwiftUI 原生架构 | 当前项目开发、验证和新功能的基线 |

当前开发分支默认从 `swift-rewrite` 创建，并以 `swift-rewrite` 为合并目标。


## 核心能力

| 识别与理解 | 校对与回填 | 项目与安全 |
| --- | --- | --- |
| 支持 macOS Vision OCR、可选 PaddleOCR，以及已配置的 OpenAI/兼容视觉模型。 | 导入 Resolve CSV，校验条号、场镜次序和识别完整性，确认后再导出。 | Project Library 使用 SQLite 保存项目、任务、诊断和场记结构 Profile。 |
| 根据 OCR 表头、坐标和页面版式学习并复用场记结构 Profile。 | 读取素材目录中的 `slate.txt`，补充 `Camera FPS` 和 `Shoot Day`。 | 项目库和项目包执行路径边界、符号链接和版本校验；API Key 使用本地 AES-256-GCM 加密文件。 |
| PDF 先在本地逐页准备，模型请求使用页面图片与 OCR evidence。 | 保留原 CSV 的编码、换行和未匹配字段，仅更新匹配到的字段。 | 所有自动测试使用隔离临时数据，不触碰用户项目库、日志或 Keychain。 |

## 快速开始

### 1. 环境要求

- macOS 15.0 或更高版本。
- Xcode 26.3（17C529）。
- Swift 6.2.4、macOS 26.2 SDK。
- 当前 Release 目标为 arm64 与 x86_64 的 Universal app。

项目不需要安装 Node.js、npm 或 Electron 依赖。在仓库根目录执行：

```sh
./script/build_and_run.sh
```

常用启动选项：

```sh
./script/build_and_run.sh --release       # 构建并启动 Release
./script/build_and_run.sh --verify        # 启动后验证本次构建的进程
./script/build_and_run.sh --logs          # 启动并输出 SlateSync 日志
./script/build_and_run.sh --telemetry     # 启动并输出结构化遥测日志
./script/build_and_run.sh --background    # 后台启动
```

也可以用 Xcode 打开 `SlateSync.xcodeproj`，选择共享 `SlateSync` Scheme，然后使用 Run、Test、
Profile 或 Archive。开发脚本和 Xcode 使用相同的工程配置。

### 2. 隔离运行

手工验证时可以指定独立数据根，避免读写默认的 Application Support 和项目库：

```sh
SLATESYNC_TEST_ROOT=/private/tmp/slatesync-manual-test ./script/build_and_run.sh --verify
```

## 项目包导入与导出

在项目库或工作区的项目设置中，可以导入、导出独立项目包；项目库页面也支持整个 Project
Library 的导入、导出、改名和迁移。导入会创建新的项目 ID，原项目不会被覆盖；任务、诊断证据、
场记结构 Profile、设置、时间戳以及任务中保存的图片和 CSV 数据会随项目保留。

v1 项目包使用目录格式而不是 ZIP，结构固定为：

```text
<项目名>.slatesync-project/
├── slatesync-project.json
├── project.json
├── project.sqlite
├── tasks/*.json
└── diagnostics/*.json
```

项目库导入/导出不包含全局配置、API Key、OCR 环境与路径、日志或项目库索引。传输前会等待正在
进行的保存和项目写入；数据通过临时目录、SQLite online backup 和原子重命名完成。包校验会拒绝
符号链接、非法未来版本、同路径、嵌套路径和已存在目标。

**本地加密库与降级。** 本地加密项目的 SQLite 达到 1 MiB 后，首次写入会使用 v2：每块 256 KiB，独立加密、校验并落盘后才原子替换加密清单。未改变的块沿用原文件。`project.sqlite` 与同目录的 `.project.sqlite.chunks/` 共同组成数据库。迁移前请导出一份独立备份。降级或跨机交接请使用应用导出的项目包／项目库包，导出会重建自包含的 v1 SQLite；只拷贝本地清单无法还原项目。

备份优先使用应用的导出功能。手工复制 SQLite 数据库前应退出应用，避免遗漏 WAL 中尚未合并的
修改；升级或回退前请保存独立备份。

## 工作流

```text
导入场记单
    ↓
PDF 逐页栅格化 → Vision/PaddleOCR → OCR evidence + 页面图片 → 视觉模型 → 字段归一化与版式匹配
    ↓
载入 Resolve CSV + 可选扫描 slate.txt
    ↓
条号对账 / 场镜次序检查 / 完整性告警
    ↓
回填预览 → 人工校对 → 导出 Resolve CSV 或其他元数据交付文件
```

| 阶段 | SlateSync 会做什么 |
| --- | --- |
| 识别 | 本地准备 PDF 页面，提取文字、置信度和坐标，再由视觉模型抽取场、镜、次和条次状态。 |
| 学习 | 从 OCR 表头、坐标和版式生成场记结构 Profile，并在相似任务中复用。 |
| 对账 | 载入 Resolve CSV，检查条号缺失、场镜次序异常和识别完整性。 |
| 回填 | 桌面校对表可切换“回填字段 / 全部列”，按告警定位素材。Resolve CSV 导出使用导入模板的表头、列序、行序、编码与换行；模板缺少的字段跳过，并列入合并报告。 |

### 支持的识别方式

对于 A/B/C/D 机位在同一列上下重复排列的场记单，SlateSync 通过 OCR 标签定位物理子行。主识别读出场、镜、次后，布局清晰且识别有记录的页面额外发送一次短核验，只读取放大的页眉和视频码裁格。每个裁格保留原印机位，程序把格内条号绑定到该机登记的卷。多个卷或重号无法区分时，记录和场镜次会保留，卷号留待校对。在云端服务上，触发核验的页面可能产生额外用量。[纵向机位表实测](docs/vertical-camera-recognition.md)

| 方式 | 位置 | 适合场景 |
| --- | --- | --- |
| macOS Vision OCR | 本地 | 基础文字与坐标识别，无需额外 OCR 安装 |
| PaddleOCR | 本地，可选安装 | 需要额外 OCR 引擎或本地处理能力 |
| OpenAI / OpenAI 兼容视觉接口 | 按设置配置 | 复杂版式、中文或手写内容的视觉理解 |

### Resolve 字段回填

场、镜、次优先保留场记单的纸面读数。并列场号和一格内多条素材的 Take 都保留原意，交付前由校对员按项目约定审核、修改，再导出当前工作表。导入的场记系统记录可辅助定位和核对分歧。

| Resolve 字段 | 数据来源 |
| --- | --- |
| `Scene` | 场记单中的场次 |
| `Shot` | 场记单中的镜 |
| `Take` | 场记单中的次 |
| `Comments` | 按设置写入过条、保条标记；其他情况为空 |
| `Camera FPS` | 素材目录 `slate.txt` 的 `Sensor FPS` |
| `Shoot Day` | 素材目录 `slate.txt` 的 `Shot Date` |

同卷同片号指向不同目录、拍摄日或源时码时，自动回填会停止。只有文件名的模板也会检查素材键后以底线分隔的六位或八位拍摄日期。在 Resolve CSV 的待核对项点击“校对此项…”，可对照原页，按文件、路径、拍摄日和源时码选择素材。任务重开会按来源信息重新匹配。也可在结果表的“匹配文件名”填写精确名称或完整路径。

同一素材有多个 Take 读数时，校对面板保留各候选值，含 `1-2` 这样的子编号。确认后重新合并并定位剩余告警，其他字段的分歧或重复记录仍可单独检查；点“保留待核对”可暂缓处理。条次标记与自由备注合并，现场已有备注保留。字段无法确认时必须人工校对。合并导出不会因为单纯的位宽规范化而掩盖没有
匹配到完整素材记录的情况。

### 元数据交付格式

在桌面 **Resolve CSV** 页，点击工具栏 **导出 Resolve CSV…** 按原模板写回，点击右侧箭头可按接收软件和用途导出。窄窗口将按钮简写为 **导出 CSV…**，**合并识别结果** 也可在箭头菜单中找到。范围行显示源文件和总行数。每次交付整张表，包含手工编辑；选中单元格或切换显示列只影响校对。已有合并告警会在保存前显示。

| 交付给 | 格式和内容 | 源表需要提供 |
| --- | --- | --- |
| Avid Media Composer | **ALE**，每条素材一条日志，包含场、镜、次、备注、相机帧率和拍摄日。制表符及单元格内换行转为空格。 | 素材名、卷名、起止时码、播放帧率、视频格式或分辨率、轨道。也可从素材类型与音频通道数生成轨道。一个文件共用同一帧率和视频格式。 |
| Final Cut Pro | **FCPXML 1.9**，将素材组织为事件，写入场次、次号、备注和非空源字段。 | 可定位的素材路径。 |
| DaVinci Resolve / Adobe Premiere Pro | **FCP 7 XML（XMEML v5）**，导出项目素材列表、场镜次及备注，相机帧率和拍摄日写入主素材注释。Resolve 通过媒体池的“从 XML 导入媒体”读取，Premiere 通过“导入”读取。 | 素材路径、播放帧率、时长（帧数或时码）。有起始时码时一并交付。 |
| 制片、归档或脚本 | **JSON**，UTF-8，`columns` 保存原始列名，`rows` 按同一列序保存字符串，保留重名列和空值。 | 已合并的工作表。 |

XML 引用原始媒体。源表有绝对 `File Path` 或 `Clip Directory` 和 `File Name` 时可直接导出；只有相对路径或文件名时，导出会自动提示选择素材目录，选完继续本次保存。同一张表可复用所选目录，切换任务或重新导入会清除目录。保持接收端可访问这些路径。Premiere 的保存面板显示首条素材的 Scene / Shot 映射。ALE 保存前显示首条素材的卷名、起始时码和播放帧率；校验失败时可用“返回校对”定位问题行。时码使用素材播放帧率，升格拍摄的 `Camera FPS` 作为单独的元数据交付。

### 值班与交接

- 拖入多份照片或长 PDF 后可调整任务顺序。每个原稿或分段单独建任务，先显示整页，高精度识别从保存的原始输入准备细节。
- 可以在同项目识别另一份场记时登记新任务。逐页恢复点与输入及识别配置绑定，在任务写入完成后清除。结果页支持按条次筛选、选行查看原页、补行、确认原值以及恢复上次校对记录。
- “导出当前工作表”可直接交付手工 CSV／JSON。混合制式使用分组 ALE，得到逐组文件与摘要清单。XML 显示本机不可读的素材路径，并支持重选素材根目录。
- 在工作台“更多 → 任务与交班记录”设置任务名、拍摄日、机组与交付人，查看和分享导出文件的 SHA-256、时间与遗留告警。项目便携包不含模型凭据；接收机可在 OCR 设置用合成样张检查本地识别。

## 本机 MCP

可选 stdio 服务提供模型列表、场记识别、本地场记 CSV、元数据扫描、回填预览
和新文件导出。设置 → MCP 点击“一键启动 MCP”自动查找源码、增量构建并启动，
显示准备、启动、运行、停止及失败状态；首次构建需要 Xcode / Swift 和网络。
无需选择授权目录即可启动和连接；读取素材与导出前再添加目录授权，真实模型请求须单独允许。
“添加到 Codex / Claude Code”使用已安装的官方 CLI 添加用户级配置，也可复制托管配置。
可开启“随 SlateSync 自动启动 / 停止”；退出应用会停止服务及全部托管连接，关闭设置窗口不受影响。
自动查找失败时在高级设置选择源码目录或已有启动程序。手动构建与直连入口仍为
`./script/build_mcp.sh` 和 `script/run_mcp.sh`。
详见 [MCP 接入说明](docs/mcp.md) 和 [管线审查记录](docs/pipeline-review.md)。
它复用原生业务逻辑，不启动 GUI，也不修改桌面项目库。

## 架构

```text
SlateSyncApp（SwiftUI 应用入口）
  └─ SlateSyncUI
      └─ SlateSyncWorkflow
          ├─ SlateSyncMedia
          ├─ SlateSyncPersistence
          └─ SlateSyncDomain

SlateSyncApp/Resources/PaddleOCR
  └─ runner 源码与固定依赖清单
```

- `SlateSyncDomain`：领域类型、验证、设置、Provider、OCR、识别和错误合同。
- `SlateSyncPersistence`：SQLite v1、项目包、Project Library、设置、本地加密凭据和日志。
- `SlateSyncMedia`：PDF/图片准备、Vision/Paddle OCR、OCR 进程与资源生命周期。
- `SlateSyncWorkflow`：CSV、场景、Provider、识别、版式 Profile 和安装编排。
- `SlateSyncUI`：原生窗口、项目库、工作区、CSV、设置、帮助和日志界面。
- `SlateSyncApp/Resources/PaddleOCR`：唯一的 Paddle runner 与 requirements 来源。
- `Tests`、`SlateSyncTests`、`SlateSyncUITests`：SwiftPM 单元/合同测试与 Xcode UI 验收。

业务状态和文件/进程生命周期由 Swift concurrency、actor 和隔离的数据服务管理；应用不会
携带旧 Electron/Node 运行时。历史迁移材料保存在 `.codex/refactor/` 和
`.codex/swift-migration/`，不参与运行或打包。

## 测试与验证

测试按行为所属层维护。修复先复用现有用例或夹具，只有未覆盖的风险才增加独立用例；
不按问题数量增长测试文件，也不以测试数量作为质量指标。

| 范围 | 保留的主要覆盖 | 执行入口 |
| --- | --- | --- |
| `Tests/SlateSyncDomainTests` | 旧数据解码、配置边界、Provider wire ID、日志脱敏 | `swift test --filter SlateSyncDomainTests` |
| `Tests/SlateSyncPersistenceTests` | SQLite 事务、加密与凭据、删除恢复、项目包兼容、时间戳 | `swift test --filter SlateSyncPersistenceTests` |
| `Tests/SlateSyncMediaTests` | PDF/图像、OCR 策略、进程取消与资源释放 | `swift test --filter SlateSyncMediaTests` |
| `Tests/SlateSyncWorkflowTests` | CSV 合并导出、识别编排与回退、传输边界、场景匹配、MCP 服务生命周期 | `swift test --filter SlateSyncWorkflowTests` |
| `Tests/SlateSyncUIUnitTests` | 状态所有权、草稿保存、任务创建、设置、离屏原生视图与编辑器身份 | `swift test --filter SlateSyncUIUnitTests` |
| `MCP/Tests` | 工具授权与导出、串行传输、托管连接 | `swift test --package-path MCP` |
| `SlateSyncTests` / `SlateSyncUITests` | App 宿主、真实窗口与键盘流程、Debug / 打包 Release 验收 | GitHub macOS runner 的共享 `SlateSync.xctestplan` 和打包测试 |
| `script/tests` | Gate 准入、验收证据、CI 策略、版本、打包、失败诊断与 MCP stdio 烟测 | `./script/ci_preflight.sh`；MCP 烟测由 `.github/workflows/mcp.yml` 执行 |

日常修改先运行所属套件，跨层改动再运行根目录 `swift test`，并按项目要求执行
`./script/ci_preflight.sh`。本机保持默认离线模式，不设置前台 Gate 或性能测试开关；
完整 SM-09、XCUI 和打包验收留给远端 runner。清单／覆盖工具自身变更时另运行
`python3 -B script/tests/sm09_inventory_tests.py` 和
`python3 -B script/tests/sm09_coverage_tests.py`；它们不在日常预检链中。设计截图、真实 Paddle 运行时和前台性能
用例需要专用环境，默认跳过不等于通过。

### GitHub CI 的执行范围

推送到 `swift-rewrite` 或向它提交 PR 时，**Native macOS CI** 默认执行离线预检、SwiftPM 编译与测试，以及当前架构的 AppStore 配置编译（免签名）。同一 PR 或分支上的新提交会取消过时的快速检查。可选 MCP 服务继续使用独立的 `Local MCP server` 工作流。

需要真实窗口或交付包时，进入 **Actions → Native macOS CI → Run workflow**，选定分支和 `profile`：

| profile | 检查 | 用途 |
| --- | --- | --- |
| `quick` | 与普通 push / PR 相同 | 日常反馈 |
| `csv-ui` | 运行 Debug 旧项目 CSV 导入、编辑、导出与重开，以及新原稿翻页和结果选择两个场景，保存 `.xcresult` | 单独复现单元格编辑或导出失败 |
| `sm09` | 完整功能 Gate，含 Debug UI、Universal 归档、ZIP/DMG、打包 Release UI 及覆盖核验 | 按需验证候选提交 |
| `performance` | 独立的性能基准和报告 | 需要比较耗时或资源消耗时运行 |

也可以用 `gh workflow run ci.yml --ref swift-rewrite -f profile=csv-ui` 单独启动 CSV 调试。快速检查通过只表示该提交通过了日常检查。需要完整发布候选证据时，通过 `release.yml` 手动运行严格 Gate，见 [发布说明](RELEASE.md)。

2026-11-07 清理后，根包包含 90 个测试文件、599 个 XCTest 方法（此前为 99 / 611）。
MCP 的 14 项、App 宿主的 2 项、XCUI 的 27 项及脚本验收保持原有范围。
本轮归并关系如下，保留的数据安全与业务流程断言仍由对应套件执行：

| 原独立套件 | 当前所属套件 |
| --- | --- |
| `NumericBoundaryTests` | `DomainContractTests` 的配置校验 |
| `PersistenceTimestampsRegressionTests` | `ProjectStoresTests` |
| `WorkflowTimestampsRegressionTests` | `ModelCatalogIntegrationTests` |
| `TaskCreationIntegrationTests` | `TaskCreationFeedbackTests` |
| `BoundedProviderResponseTests` | `SM07TransportDiscoveryTests` |
| `RecognitionFallbackRegressionTests` | `SM07PagePipelineTests` |
| `RecognitionRuntimeLifecycleTests` | `SM07CoordinatorTests` |
| `MaterialIdentityConsistencyTests` | `ResolveCSVMergerTests` |

另删除 `IconTooltipContractTests` 的源码行扫描、全目录插值算法对照与固定动画参数测试，
合并 Provider ID、状态标识、时间戳等重复检查。工具提示的可用性由界面审查负责，
不再用 `.help` 是否出现在相邻八行来代替实际行为。SM-09 固定引用的旧测试保留，
未改写验收基线或降低远端门槛。

## 配置

### 全局设置

应用内的“全局设置”用于管理 Provider、Base URL、模型、请求并发/超时、Vision OCR、PaddleOCR
和模型缓存路径。自定义 OpenAI 兼容接口支持多个连接和手动模型 ID；API Key 使用 Apple CryptoKit AES-256-GCM 加密保存到本机 `Credentials/provider-keys.enc`，
随机主密钥保存在独立 `Credentials/master.key`（目录 0700、文件 0600）。无需钥匙串授权；
同时取得两文件的人仍可解密。旧密钥不迁移，请重新填写。凭据不写入项目包、项目库或 Git。

机器设置、非敏感配置和日志位于：

```text
~/Library/Application Support/SlateSync/
```

默认项目库位于：

```text
~/Library/Application Support/Local SlateSync Library/
```

也可以在应用中选择其他项目库位置。全局设置按机器用户保存，不随项目包导入/导出。

### 工作流配置

原生默认配置位于 `Sources/SlateSyncPersistence/Resources/slatesync.config.json`，随应用打包。
开发运行可显式设置 `SLATESYNC_CONFIG_PATH`；没有指定路径且工作目录不存在配置时，使用原生资源默认值。
打包应用使用包内配置。路径在启动时确定，内容在每次操作时重新校验；首次读取失败会停止相关操作，
后续无效编辑保留最后有效版本。

`slate.maxDirectoryDepth` 控制原生元数据扫描深度，`scenario.matching` 控制识别时的结构匹配。
`resolve` 为新建项目提供初始格式；现有项目与任务的显式设置优先，不被全局配置覆盖。


### PaddleOCR

PaddleOCR 是可选功能。App 只携带 runner 源码和固定依赖清单，不携带 Python、虚拟环境或模型缓存。
安装需要用户选择的 Python 环境和网络；当前固定版本为 `paddlepaddle==3.3.1` 与
`paddleocr==3.7.0`。自动 Gate 不执行联网安装。

真实离线模型推理需要显式提供隔离的 `SM06_PADDLE_RUNTIME_FILE`：

```sh
./script/paddle_offline_check.sh
```

## License

Copyright (c) 2026 RaSteaks

本项目采用 [GNU Affero General Public License v3.0](./LICENSE)（仅第 3 版，`AGPL-3.0-only`）。
