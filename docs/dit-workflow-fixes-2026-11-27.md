# SlateSync 片场与驻场修复验收

基线为 `a9f60c7`，修复分支为 `dev/dit-workflow-repairs`。已验收的提交为 `dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d`。用户选择本地大项目使用 v2 分块加密，降级时使用应用导出的 v1 包。[验证分支](https://github.com/RaSteaks/SlateSync/tree/dev/dit-workflow-repairs) · [候选提交](https://github.com/RaSteaks/SlateSync/commit/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d)

## 与原审查逐项对应

| 原编号 | 修复后的可观察行为 | 验证依据 | 实现或断言 |
| --- | --- | --- | --- |
| 01 | 在有原稿或结果的任务接入第二份原稿会建新任务。保存层还会拒绝把新原稿写进已有结果的任务。 | 工作区真实持久化回归 | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/Sources/SlateSyncUI/Views/WorkspaceView.swift#L1070) |
| 02 | 切换时立即撤下旧图和原始字节。恢复新任务失败，预览为空。 | 先成功恢复、再用损坏输入失败的 Release 探针 | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/Sources/SlateSyncUI/Workspace/MediaInputModel.swift#L54) |
| 03 | 同号行在目录、完整路径、起始时码或拍摄日上冲突时停止自动写入。显式指定 Day2 时仅更新该行。 | 同号两日、完整路径与独立 Clip Directory 两种源表 | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/Sources/SlateSyncWorkflow/ResolveCSVMerger.swift#L89) |
| 04 | 重新导入源表或更改身份列会撤销先前的扫描，作废正在返回的旧扫描，持久化时清掉旧日期、帧率和目录。 | 用两份内容相同、来源不同的 Day1／Day2 文件保存再读 | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/Sources/SlateSyncUI/Workspace/WorkspaceModel.swift#L342) |
| 05 | 保留非空现场备注，将新备注与条次标记合并；废条可交付 NG。显式清空有旧值的字段列入导出确认。 | 混合备注回归、字节基准和跨日探针 | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/Sources/SlateSyncWorkflow/ResolveCSVMerger.swift#L251) |
| 06 | 分别显示匹配数、更新行数、修改单元格数。没有可写目标列时阻止「已回填」导出，允许显式导出当前工作表。 | 仅 File Name 的模板返回 0 个变更与 CSV_NO_EXPORT | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/Sources/SlateSyncWorkflow/ResolveCSVMerger.swift#L274) |
| 07 | 任务可命名并保留源文件名，可按拍摄日、机组、任务状态和交付状态检索。侧栏可筛待交付任务；库列表展示最近任务日期。 | 任务摘要的 SQLite 投影、离屏侧栏 | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/Sources/SlateSyncUI/Workspace/WorkspaceModel.swift#L83) |
| 08 | 可批量接收并调整建任务顺序。真实文件格式在接收前检查；长 PDF 在 20 页／20 MiB 的单任务限额内分段。 | 21 页夹具产生 1–20、21–21 两个任务分段 | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/Sources/SlateSyncMedia/MediaPreparationService.swift#L112) |
| 09 | 打开面板时绑定项目、任务及工作表。异步读完后复核，过期结果不会发往新任务。 | 文件回调、数据所有权测试 | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/Sources/SlateSyncUI/Views/WorkspaceView.swift#L287) |
| 10 | 本地场记与 Resolve 共用引号、跨行、分隔符、编码解析。保留仅 NG 的素材、自由备注、拍摄日和帧率；载入本地场记即保存到任务。 | 原来只产出 1 条的 3 条夹具，现在产出 3 条，保留跨行备注与 NG | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/Sources/SlateSyncWorkflow/SlateCSVWorkflow.swift#L8) |
| 11 | 同项目切任务可让原识别继续，独立登记下一任务。本地识别成功页按输入、路由及配置指纹保存在项目中；重试复用，完整结果提交后撤销检查点。 | 受控 A／B 换班演练、全新内存缓存读取先前磁盘检查点的回归 | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/Sources/SlateSyncWorkflow/RecognitionPagePipeline.swift#L74) |
| 12 | 工作站可用合成图实测当前本地 OCR。模型服务有单独的验证入口；任务保存实际逐页模型和识别警告。 | OCR 准入、Provider 回退与逐页路由回归；未调用私人云端模型 | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/Sources/SlateSyncWorkflow/SlateSyncWorkflowFacade.swift#L359) |
| 13 | 选中记录可定位来源页，放大窗口可局部缩放，能补行、移除伪行和查看该行置信度。 | 原生模型、工作台入口及离屏结果页 | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/Sources/SlateSyncUI/Views/WorkspaceView.swift#L1185) |
| 14 | 正确原值可以直接确认。状态有有限选项，输入未知标记会给出错误。重新识别先保存当前校对版本，可恢复全表或匹配到的单条旧记录。 | 字段确认路径、任务可选版本字段及原生编辑器回归 | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/Sources/SlateSyncUI/Recognition/RecognitionModel.swift#L159) |
| 15 | 新版式候选记录来源任务及原页，确认时可查看。旧任务重发默认取保存的格式，项目格式变更时可明确切换。 | 版式持久化与工作区导出。旧候选缺失的原页来源无法追溯 | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/Sources/SlateSyncUI/Settings/ScenarioCandidatesSection.swift#L105) |
| 16 | 扫描可继续进入素材目录下的元数据子目录。面板区分未扫描和零结果，标明支持的格式、走访目录数和来源目录。 | 扫描器、取消与恢复测试 | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/Sources/SlateSyncWorkflow/SlateMetadataScanner.swift#L45) |
| 17 | 人工编辑可独立导出，菜单提供当前工作表 CSV／JSON。替换有人工修改的表格前说明修改数并确认。 | 手填 087B 直接导出、本机回归及远端真实窗口场景 | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/Sources/SlateSyncUI/Views/ResolveCSVView.swift#L419) |
| 18 | 改动会使旧诊断待复核。重开曾合并的表会提示重新核对；可从问题定位结果记录。成功交付保存文件名、时间、源表、格式、行数、SHA-256、告警及填写的交付人，并可分享清单。 | 界面、保存回调、任务序列化及真实导出 | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/Sources/SlateSyncUI/Views/ResolveCSVView.swift#L191) |
| 19 | XML 保存前说明本机不可读路径，可重新选择素材根目录，或明确交给异机重联。混合播放帧率／制式可分组输出 ALE 和摘要清单。 | FCPXML、XMEML 各验证一条重定位和一条离线引用；24／25 fps 生成两个 ALE | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/Sources/SlateSyncWorkflow/MetadataDelivery.swift#L81) |
| 20 | 班次备份文件名带时间与唯一后缀，导出前说明便携包内容、保护方式和接收机配置。项目和项目库包继续通过原子操作、完整性校验及 v1 可移植输出。 | v2 实际导出，由旧版 a9f60c7 读取器导入并核对原始载荷 SHA-256 | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/Sources/SlateSyncUI/Views/ProjectLibraryView.swift#L115) |
| 21 | MCP 和桌面默认保留源模板，均支持显式补列。MCP 的素材扫描直接建立身份索引，设置显示现有离线可执行文件状态和授权目录。 | MCP 独立套件、工具 schema 与共享合并器 | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/MCP/Sources/SlateSyncMCP/MCPToolService.swift#L112) |
| 22 | 离线帮助增加各剪辑系统的字段和导入入口。传输失败可以再次选择位置；识别错误提供返回输入页，模型或凭据错误另有设置入口。 | 帮助资源、本地化、库面板和错误状态 | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/Sources/SlateSyncUI/Resources/help-sections.json#L134) |
| 23 | 高频切页缩短至 160 ms；条次图例可筛选；固定栏可通过菜单查看并复制完整素材名。快速滚动时按行绘制实际值，停止或输入时用原生编辑器。 | 任意行跳转离屏绘制、辅助功能读值、远端显示器实测 | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/Sources/SlateSyncUI/CSV/EditableCSVTableRepresentable.swift#L155) |
| 24 | ALE 拒绝无效的轨道字符串；XMEML 在有卷名但缺起始时码时仍保留卷名。 | 无效 Tracks 被拒；解析 XML 得到卷名 A001 | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/Sources/SlateSyncWorkflow/MetadataDelivery.swift#L356) |
| 25 | 识别、OCR、高级设置的保存只提交当前分区的字段，保留其他页未提交草稿。 | 设置模型与配置回归 | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/Sources/SlateSyncUI/Settings/GlobalSettingsModel.swift#L237) |
| 26 | 单项目备份只等待该项目的写入，其他窗口的识别继续；整库变更仍使用全库一致性保护。 | 受控并发演练中备份另一项目，识别取消次数为 0 | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/Sources/SlateSyncUI/App/TerminationCoordinator.swift#L171) |
| 27 | 新建路径通过已有父目录解析规范路径，避免 /tmp 与 /private/tmp 对同一新目录产生误拒。 | 项目路径边界及旧库兼容回归 | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/Sources/SlateSyncPersistence/LibraryBoundary.swift#L15) |
| 28 | 可用确切文件名或路径指定素材，包括拆成目录和文件名的 Resolve 表。单纯同号、存在证据冲突的行保持阻断。 | 两种文件路径表示的实际合并结果 | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/Sources/SlateSyncWorkflow/ResolveCSVMerger.swift#L377) |
| 29 | 双击明确聚焦单元格，回车时同步原生编辑值和工作区数据；XML 重定位与工作区复用一个文件面板。 | 真实窗口用例检查场号、文件字节、FCPXML 引用和重开。新增原稿的翻页用例先确认没有继承旧行，再补建本任务记录，保留选中行穿越翻页的原断言 | [源码](https://github.com/RaSteaks/SlateSync/blob/dd5078fd7ec6cb7f01e916a5cc2dff179cbc081d/SlateSyncUITests/SlateSyncUITests.swift#L922) |

原审查失败的两条路径还保留独立真实窗口证据。旧版项目修改 Scene 后，验证实际 CSV 字节及重新打开；新的双页 PDF 明确没有继承旧记录，添加本任务的场记行后，原稿翻页保持选择。两项均通过。[双场景真实窗口记录](https://github.com/RaSteaks/SlateSync/actions/runs/45862283085)

## 性能与存储

| 指标 | 审查基线 | 修复结果 |
| --- | --- | --- |
| 万行 CSV 首尾寻条 120 次 | 34.72 FPS | 最终候选 59.12 FPS，门槛 45 FPS |
| Release 万行解码、合并和编码 | 远端中位数 0.558 秒 | 最终候选远端中位数 0.400 秒 |
| 500 项目真实 SQLite 列表 | 调整前远端五次为 750、2,189、813、776、795 ms | 最终候选五次为 218、218、231、214、213 ms，全部低于 1,500 ms |
| 七天七万条日志，显示最近 500 条 | 热读约 10.26 秒 | 首次 0.439 秒，后三次 0.00222、0.000175、0.000164 秒 |
| 20 页 PDF 新任务预览 | 60 个视图，准备约 2.02 秒 | 生产导入生成 20 个整页视图，最终候选隔离实测 0.117 秒；保留原始输入以备高精度识别 |
| 小任务保存，另有 4／12 个素材任务 | 10.35／23.56 ms | 最终候选 6.53／7.11 ms；数据集原 v1 SQLite 约 5.42／16.11 MiB，v2 只替换变更的加密块和清单 |

本地 v2 对达到 1 MiB 的加密项目数据库使用 256 KiB 独立认证块。保留的内存内容仍须逐块比较，写入时不会重新加密未改变的全部素材。单个块损坏、目录未复制完整时，读取失败。两次真实子进程中断分别发生在新块已写但清单尚未替换时、以及看见新清单后。重新启动独立进程，前者完整恢复 A 版本、后者完整恢复 B 版本，分别逐字节核对 8 MiB，且都可以继续保存。该试验使用隔离数据，未拔除物理存储。降级演练从旧代码编译独立读取器，核对 1,500,000 字节合成载荷和场号 `087B`。操作真实项目之前先导出独立备份；降级请使用应用生成的 v1 包。

万行结果表在首次转换后复用相同数据版本的投影，未修改数据的后五次调用均低于该探针 0.01 ms 的显示分辨率。原路径每次转换的中位数约 11.92 ms。本机 Vision 合成图开工检查实际返回 1 个文字块、448 ms。

项目列表随后另做了针对尾延迟的调整。前一集成候选的一次远端五样本检测中，500 项目的 SQLite 读取有一个样本为 2,189 ms，超过 1,500 ms。现按有界并发读取独立项目，并在 v2 清单中认证任务数和最近活动，浏览大项目列表无需恢复全部媒体块。无统计的旧库继续走 SQLite 实时查询。

## 证据范围

- GitHub macOS runner 使用项目原有用例和阈值。性能作业的最终结论取自下载的 `result.json`。[最终性能验收](https://github.com/RaSteaks/SlateSync/actions/runs/45915488216) · [最终功能与打包验收](https://github.com/RaSteaks/SlateSync/actions/runs/45915487310)
- 实际编码输出使用 XML 解析、ALE 分组、原始 CSV 字节及摘要核对。四款商业剪辑软件在真实收件机上的导入、物理 NAS 断连、实际拔盘断电及私人云端模型识别准确率不属于本次自动验收。
- 浏览器端静态设计扫描另报告 77 项，全部来自与基线相同的历史 HTML 原型、支持页和隐私页。用旧版本文档复跑，逐项结果相同；原生 macOS 界面的结果以离屏和真实窗口验收为准。

## 最终验收结论

同一提交的 SM-09 功能 Gate 为 PASS。Debug 共享测试计划 29/29、打包 Release UI 18/18，均零失败、零跳过；Universal Archive、ZIP/DMG 和必需用例覆盖检查均通过。独立 Release 性能报告 5/5 通过。SwiftPM 本机严格套件 608 项、4 项条件跳过、0 失败，MCP 14/14。离屏快照独立生成 14 张。

该结论属于修复验证分支的功能与性能验收，正式发布由单独的发布流程决定。升级前请先导出独立 v1 备份。
