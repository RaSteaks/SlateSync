# SlateSync 片场与驻场 DIT 工作流审查

2026-11-26 · Swift 原生分支 `swift-rewrite` · 检查版本 `a9f60c797ddccfc9158cf336f98bca48294365b7`

**我会用这一版做有人值守的场记整理和 Resolve 回填。跨拍摄日汇总、换源后继续作业、把回填文件直接交给剪辑，这三步需要独立复核。** 在隔离样例里，软件能把一条场记写进两个拍摄日的同号素材，能将上一天的拍摄日期写进今天的新表，也能在实际改动零个单元格时报告更新一行。

检查沿着接收场记与已卸载素材、建项目和任务、识别、校对、扫描、合并、剪辑交付、换班恢复展开。SlateSync 处理的是场记和媒体元数据。相机卡的复制、校验和、多副本验收和放卡由上游卸卡流程负责。软件里的「已完成」表示识别任务状态，不足以支持放卡或交片决定。[产品工作流](../README.md#工作流)

下文标为 **复现** 的项目在此版本的真实工作流、存储或导出代码上用临时数据运行过；**实现** 表示已追到产品入口和处理逻辑；**现场缺口** 表示功能能按设计执行，但操作员缺少完成某项工作所需的反馈或操作。高优先级涉及错交、漏交、人工成果丢失或正在运行的任务被中断；中优先级涉及常见返工和效率；低优先级涉及局部恢复或特定环境。第 01–06 项和第 29 项应优先联动修复。

## 一、最先处理的交付风险

**远端真实窗口另发现一项交付阻断（第 29 项）。** 旧库项目先收到导出错误，随后把 Scene 从 `87A` 改为 `087B` 并回车；Debug 和打包 Release 都立即读回旧值 `87A`。两次功能验收分别为 28/29、17/18 通过。这条作业链应与下面六项一起优先处理。[Debug 与打包版验收](https://github.com/RaSteaks/SlateSync/actions/runs/45833941863)

| 编号 | 触发与实际结果 | 对片场或驻场的影响 | 建议与验收依据 |
| --- | --- | --- | --- |
| 01 · 高 · 复现 | 已完成的 A 任务里选入 B.pdf。保存并从真实项目库重读，文件名是 B.pdf，状态仍是 completed，识别标题仍是 A.csv，人工结果中场号仍是 7。只有未选择任务时，媒体导入才自动新建。 | 助理连续拖入两天的场记，窗口显示第二份原稿，交给剪辑的可以是第一份结果。 | 对已有结果的任务，默认新建，或明确让人选替换。替换后将旧结果标为旧版本，并停止用它合并或导出，直至重新确认。[导入入口](../Sources/SlateSyncUI/Views/WorkspaceView.swift#L943) · [任务快照](../Sources/SlateSyncUI/Workspace/WorkspaceModel.swift#L481) |
| 02 · 高 · 复现 | 打开含有效原稿的任务，再打开含损坏持久化预览的任务。第二次恢复报错，但媒体模型仍返回前一任务的文件名及页面。识别按钮判定只检查有文档、准备已结束和模型可用。 | 旧图仍能出现在新任务，服务商可用时存在将错误原稿送去识别并写入当前任务的路径。实测复现到旧文档残留。 | 为文档绑定任务 ID，切任务即撤下旧图；新任务准备成功前禁止识别。验证恢复失败和恢复被取消两条路径。[恢复与失败分支](../Sources/SlateSyncUI/Workspace/MediaInputModel.swift#L35) · [开始识别](../Sources/SlateSyncUI/Views/WorkspaceView.swift#L882) |
| 03 · 高 · 复现 | 放入 `/Day1/A001C001.mov` 和 `/Day2/A001C001.mov` 两行，只有一条 A001/C001 场记。两行都写入 007／02／01，待复核数为 0。 | 连续拍摄重置卷号、两个组沿用相同命名时会串片。同一素材有多行或代理本身也是正常情况，直接禁止重复键会误伤。 | 同键多行时，对照拍摄日、卷目录、时码或媒体标识；证据有冲突时列出各行，请人确认这是一条素材的多个表示，再写入。[身份索引](../Sources/SlateSyncWorkflow/ResolveCSVMerger.swift#L317) · [写入匹配行](../Sources/SlateSyncWorkflow/ResolveCSVMerger.swift#L181) |
| 04 · 高 · 复现 | 扫描 Day1，再在同一任务导入 Day2.csv。复用同号素材时，Day2 的导出得到 Day1 的 96 fps 和 26-11-20，待复核数为 0。 | 跨日复用模板时，剪辑收到格式正确、来源错误的升格帧率和拍摄日。 | 给扫描结果保存源表身份、目录和拍摄日；替换源表或更改身份列后将扫描标为待复核。验收时要用卷号重置的两天素材。[导入 CSV](../Sources/SlateSyncUI/CSV/ResolveCSVModel.swift#L73) · [保留扫描结果](../Sources/SlateSyncUI/Workspace/WorkspaceModel.swift#L533) · [导出取数](../Sources/SlateSyncUI/Views/ResolveCSVView.swift#L389) |
| 05 · 高 · 复现 | 源 CSV 的 Comments 分别有「收同期声」「独立补拍」。匹配场记含自由备注、条次状态为空，导出后两条 Comments 均为空。覆盖进入普通报告，待复核数为 0。过条、保条可替换成配置标记，废条和未标记都可写成空串。 | 声音、表演和补拍备注可能从交付文件消失。操作员在结果表里填写的「备注」也不能据此推断会进入 Resolve Comments。 | 将条次标记与自由备注分别映射，默认保留现有非空备注。凡清空非空值，保存前显示旧值、新值和影响行数。[备注映射](../Sources/SlateSyncWorkflow/ResolveCSVNormalization.swift#L237) · [生成覆盖告警](../Sources/SlateSyncWorkflow/ResolveCSVMerger.swift#L184) · [导出确认条件](../Sources/SlateSyncDomain/SM05WorkflowModels.swift#L135) |
| 06 · 高 · 复现 | 源模板只有 File Name，场记完整且匹配。返回「更新 1 行」、改动 0 个单元格、4 条缺列提示、0 个待复核项；文件与输入逐字节相同，仍可走「场记已回填」导出。 | 在收工前会把原表当成回填成品交出去。模板原本就已正确，与模板根本无处可写，需要给出不同结果。 | 分列「匹配」「有可写字段」「实际变更」三项。无目标列时提供补列指引或显式原样导出；验收覆盖缺所有列、缺一列和原值已相同。[保留模板](../Sources/SlateSyncWorkflow/ResolveCSVMerger.swift#L53) · [行数统计](../Sources/SlateSyncWorkflow/ResolveCSVMerger.swift#L194) · [导出准入](../Sources/SlateSyncDomain/SM05WorkflowModels.swift#L144) |

## 二、逐模块的流程和交互

| 编号／模块 | 发现与现场后果 | 产品调整与源码依据 |
| --- | --- | --- |
| 07 · 中 · 项目库和任务检索 | **现场缺口**。项目行显示名称、描述和任务数。任务搜索匹配文件名、ID；侧栏显示文件名，草稿和已完成通常没有可视状态标记。几天都叫「场记单.pdf」时，值班员得逐条打开，才能辨认机组、拍摄日和交付进度。 | 让任务可命名、保留来源文件名，为拍摄日、机组、待复核和已交付提供列表字段或筛选。项目摘要优先给出最后操作和未交事项。[项目行](../Sources/SlateSyncUI/Views/ProjectLibraryView.swift#L200) · [任务搜索](../Sources/SlateSyncUI/Workspace/WorkspaceModel.swift#L80) · [任务状态](../Sources/SlateSyncUI/Views/SidebarView.swift#L264) |
| 08 · 中 · 批量接收和文件选择 | **实现**。一次只接收一个拖入的 URL。选文件允许系统通用图像类型，解码接受 JPEG、PNG、WebP。HEIC 或 TIFF 可走到解码失败。PDF 单份最多 20 页，默认输入上限 20 MiB，长日报和一组手机照片需手工拆分或转换。 | 选文件时列明实际格式、页数和体积；多选照片提供排序与建任务预览，超限 PDF 提供按页拆分。保留每份原件与任务的对应关系。[拖入](../Sources/SlateSyncUI/Views/WorkspaceView.swift#L263) · [图像格式](../Sources/SlateSyncMedia/ImageRasterizer.swift#L9) · [PDF 页数](../Sources/SlateSyncMedia/PDFRasterizer.swift#L21) · [默认输入预算](../Sources/SlateSyncDomain/MediaModels.swift#L13) |
| 09 · 高 · 大文件导入与任务所有权 | **实现，竞争窗口未做桌面复现**。场记 CSV、Resolve CSV 在打开文件面板后异步读整份文件，读完才取当前项目或开始向当前模型导入；这一段没有像目录扫描那样核对最初的任务和表格 ID。 | 慢盘读 A 的 CSV 时切到 B，有把文件附到 B 的路径。打开面板时捕获任务身份，读完核对并提供返回原任务操作；用可控延迟验证。[文件回调](../Sources/SlateSyncUI/Views/WorkspaceView.swift#L240) · [已有目录身份校验](../Sources/SlateSyncUI/Views/WorkspaceView.swift#L954) |
| 10 · 高 · 本地场记 CSV | **实现／部分复现**。只接受 UTF-8、逗号和逐物理行解析。只写废条标记、场镜次全空的素材会被略过；自由备注只尝试识别为状态。输入里的 Camera FPS、Shoot Day 虽能解析，「生成本地结果」投影时没有携带。只载入还未生成的场记 CSV，切任务后也会被清空。 | 离线手工表需要与 Resolve 表同等的 CSV 解析能力。给出读入、跳过、疑似错行的数量和原始行，保留自由备注、帧率与日期，载入即保存草稿。[解析与投影](../Sources/SlateSyncWorkflow/SlateCSVWorkflow.swift#L16) · [重开任务](../Sources/SlateSyncUI/Recognition/RecognitionModel.swift#L336) |
| 11 · 高 · 识别中切任务、窗口与断网恢复 | **实现**。留在同一任务看日志可以继续识别，点另一任务会排空并取消当前识别。同一项目不能在第二个窗口并行编辑。失败后部分成功页可在内存中复用，重启后无逐页检查点。 | 操作员替 B 机登记时，A 机的识别可能被取消；换班重启后，已成功请求的页也可能要重做。切任务时提供「继续后台／取消」，在项目中保存可核验的逐页检查点。[切换任务](../Sources/SlateSyncUI/Workspace/WorkspaceModel.swift#L161) · [窗口绑定](../SlateSyncApp/App/SlateSyncApp.swift#L277) · [识别排空](../Sources/SlateSyncUI/Recognition/RecognitionModel.swift#L326) · [恢复缓存](../Sources/SlateSyncWorkflow/RecognitionRecoveryCache.swift#L4) |
| 12 · 中 · OCR、Provider 与现场开工检查 | **现场缺口**。Vision 或 Paddle 能本地提供 OCR；PDF／图像的桌面「开始识别」仍要求已配置可用的 Provider／模型。本地场记 CSV 有单独生成入口。Paddle 环境检测明确只检查依赖，实际模型和设备是否工作还需运行任务。备用链在全局配置，任务页显示主模型；页级回退时任务摘要与主要诊断仍记录主模型。 | 开工前用一页夹具验证完整路径，标明本地准备、模型去向和离线可用动作；完成时显示每页实际使用的模型、回退和警告。弱网现场要能从失败页继续。[识别准入](../Sources/SlateSyncUI/Views/WorkspaceView.swift#L783) · [环境检测](../Sources/SlateSyncUI/Views/SettingsRootView.swift#L736) · [逐页回退](../Sources/SlateSyncWorkflow/RecognitionPagePipeline.swift#L159) · [持久化诊断](../Sources/SlateSyncWorkflow/RecognitionCoordinator.swift#L314) |
| 13 · 中 · 原稿与识别结果对照 | **实现**。记录已有来源页和置信度，八列结果表不显示这些字段。放大弹窗仍以整页适配显示，取每页首个视图；选中结果不能定位到来源页、手写格或局部细节。结果表可改单元格，缺少补行或剔除伪行的直接操作。 | 多页日报要靠人翻找；漏识别的一条无法在同一张结果表补齐。优先做选行跳原页、局部缩放、补行和排除行；有坐标证据时再框出原格。[结果投影](../Sources/SlateSyncUI/Recognition/RecognitionModel.swift#L349) · [原稿弹窗](../Sources/SlateSyncUI/Workspace/MediaPreviewView.swift#L31) · [结果表挂载](../Sources/SlateSyncUI/Views/WorkspaceView.swift#L1049) |
| 14 · 高 · 人工复核和重新识别 | **实现**。自动修正的字段要通过编辑该字段来解除复核。打开单元格直接确认原值不会产生提交；状态是自由文本，无法识别的状态持久化为 nil。重新识别成功后，新的记录同时写入 result 和 editedRecords，覆盖原人工修订。 | 看过且正确的值缺少「确认」动作；已校好的表重跑后缺少差异和回退版本。加入显式逐格确认、有限状态选择，以及重新识别前的版本快照和差异合并。[字段确认](../Sources/SlateSyncUI/Recognition/RecognitionModel.swift#L382) · [同值提交](../Sources/SlateSyncUI/CSV/EditableCSVTableRepresentable.swift#L591) · [重跑写入](../Sources/SlateSyncWorkflow/RecognitionCoordinator.swift#L329) |
| 15 · 中 · 版式学习与项目设置 | **现场缺口**。候选版式可查看表头和样本数再确认。对于表头相同、机位或列分布不同的纸单，确认界面没有相应的原页对照。项目可修改场镜次格式和好条标记；旧任务重新导出取当时的项目设置，尽管任务已存配置快照。 | 接班员可能归错模板，或用新口径重发旧日交付。增加候选来源页、列对应预览；重发时显示原交付格式与当前格式的差异。[候选确认](../Sources/SlateSyncUI/Settings/ScenarioCandidatesSection.swift#L94) · [格式配置](../Sources/SlateSyncUI/Views/ProjectSettingsView.swift#L79) · [导出取当前配置](../Sources/SlateSyncUI/Views/ResolveCSVView.swift#L389) |
| 16 · 中 · 素材目录与 sidecar | **实现**。必须先有可识别的 Resolve 素材键才能扫描；默认解析器是 Kinefinity slate 文本，默认深度 4。非根目录一旦被判为匹配的素材叶目录，即使里面没有直接 sidecar，也不会再查其子目录。新任务恢复时空扫描数据被投影成「已读取 0／缺少 0／警告 0」；长扫描只显示旋转指示。 | 未扫描、机型不支持、目录层级意外和确实完整，在现场含义不同。显示扫描来源、支持格式、已走访数、跳过原因和预计素材数，明确标出「未扫描」。[扫描条件与剪枝](../Sources/SlateSyncWorkflow/SlateMetadataScanner.swift#L53) · [默认解析器](../Sources/SlateSyncWorkflow/SlateMetadataParser.swift#L28) · [恢复显示](../Sources/SlateSyncUI/Workspace/MetadataScanModel.swift#L73) |
| 17 · 中 · Resolve 工作表和离线手填 | **复现／实现**。可导入并手工编辑 Resolve 表，导出入口可点；即使人工已填写，有效识别记录为零时工作区导出仍报 CSV_NO_EXPORT。重新导入同一表也会清空原有稀疏编辑，没有重载前后的比较。 | 临时拿到剪辑部 CSV、只修一个镜号或输出 JSON 也被识别前置条件拦住。分别提供「导出当前工作表」与「识别回填后导出」，重载前说明会替换多少人工修改。[工作区导出](../Sources/SlateSyncUI/Views/ResolveCSVView.swift#L382) · [准入](../Sources/SlateSyncDomain/SM05WorkflowModels.swift#L144) · [重导入](../Sources/SlateSyncUI/CSV/ResolveCSVModel.swift#L80) |
| 18 · 高 · 诊断、定位与交班 | **实现**。合并报告能查看全部消息，支持选择复制；部分无 CSV 行号的问题只能跳到结果页。CSV 单格修改不会刷新上次合并诊断，重开任务则清掉该诊断；导出会重新算。保存成功记录在界面状态，任务没有保存本次交付文件、时间、格式、遗留告警及确认人。 | 下一班难以回答「哪份交给了剪辑、哪些问题已经看过」。把告警关联到素材和来源记录，区分待重新检查、已确认和已解决。为每次交付生成可导出的清单及版本号。[问题跳转](../Sources/SlateSyncUI/Views/ResolveCSVView.swift#L290) · [诊断生命周期](../Sources/SlateSyncUI/CSV/ResolveCSVModel.swift#L310) · [成功回调](../Sources/SlateSyncUI/Views/ResolveCSVView.swift#L168) · [任务字段](../Sources/SlateSyncDomain/ExtendedContracts.swift#L647) |
| 19 · 中 · 剪辑系统交付 | **复现／实现**。Resolve／Premiere XML 和 FCPXML 能写出不可访问的绝对媒体路径；本次对不存在的路径生成了 FCPXML。相对路径可选根目录，但绝对旧卷名不会触发重定位。ALE 遇到第二种播放帧率或视频制式会逐行停下，整张表不可分批导出。 | 文件保存成功后仍可能在剪辑机全部离线。提供「本机可验证／供异机重联」两种状态及卷根映射；ALE 预检先汇总不兼容组，允许分组交付。JSON 保留整表数据，另需交付回执。[路径处理](../Sources/SlateSyncWorkflow/MetadataDelivery.swift#L316) · [ALE 条件](../Sources/SlateSyncWorkflow/MetadataDelivery.swift#L79) · [格式入口](../Sources/SlateSyncUI/Views/ResolveCSVView.swift#L503) |
| 20 · 中 · 项目包、备份和换机 | **实现／现场缺口**。项目包已采用临时目录、校验和原子移动。项目库页导出到固定包名，目标已存在就拒绝；同目录第二次备份要先移走旧包或另建目录。便携包解除内部加密并包含任务中保存的场记图和表格，目标选择器缺少内容和保护方式摘要；全局设置、凭据、OCR 环境不随包交接。 | 用移动盘交班时容易把「项目可打开」当成「新机器已能继续识别」。提供带时间或班次的包名、内容与保护说明、目标位置回执、接收机开工检查。保留拒绝覆盖已有备份的保护。[导出命名](../Sources/SlateSyncUI/Views/ProjectLibraryView.swift#L107) · [传输与校验](../Sources/SlateSyncPersistence/ProjectLibraryTransfer.swift#L255) · [便携边界](../Sources/SlateSyncPersistence/ProjectLibraryTransfer.swift#L629) |
| 21 · 中 · MCP 自动化 | **实现**。桌面保留 Resolve 模板，缺列就跳过；MCP 预览／导出调用共享合并器时使用默认的自动增列策略。同一输入交给值班员和自动化，表头及交付内容可以不同。首次自动构建可能依赖开发工具和网络，新目录授权需重启服务。 | 统一两端可显式选择的模板策略，在预览回报所用策略；给驻场机提供可离线检查的启动路径和当前授权目录。[桌面策略](../Sources/SlateSyncWorkflow/SlateSyncWorkflowFacade.swift#L274) · [MCP 策略](../MCP/Sources/SlateSyncMCP/MCPToolService.swift#L110) · [服务设置](../Sources/SlateSyncUI/Views/MCPServiceSettingsSection.swift#L28) |
| 22 · 低 · 帮助、日志和故障恢复 | **实现／现场缺口**。应用内帮助可离线搜索，但交付章节只给出通用 CSV 操作。README 已有 ALE、FCPXML、XMEML 的源字段和接收端入口。项目库通用错误横幅的「重试」实际解锁并重读项目库；导出失败后它不会重做导出。识别错误横幅统一引向全局设置。 | 让交班人员在出错处直接获得相关动作，如重选目的盘、重试失败页、定位问题行；把各剪辑系统的交付速查放进离线帮助。[内置帮助](../Sources/SlateSyncUI/Resources/help-sections.json#L135) · [项目库重试](../Sources/SlateSyncUI/Models/ProjectLibraryModel.swift#L49) · [识别错误入口](../Sources/SlateSyncUI/Views/AppRootView.swift#L163) |
| 23 · 中 · 工作台切页、扫表和连续校对 | **实现／离屏观察**。常规动态模式切换功能页时，内容区在 2 秒过渡期间屏蔽输入；系统「减弱动态效果」跳过这一过程。结果页上方四种条次计数是静态图例，点「待定」不能筛选。CSV 固定素材栏截断文件名尾部；样例中一列素材都只露出类似 `A002C014_0812…` 的前缀。 | 让目的页尽快接受操作，给「待定／废条」加筛选，让长文件名可当场展开或复制。保留侧栏与系统减弱动态效果支持。[切页时间与输入屏蔽](../Sources/SlateSyncUI/Components/ContentMotion.swift#L252) · [状态图例](../Sources/SlateSyncUI/Views/WorkspaceView.swift#L699) · [固定素材栏](../Sources/SlateSyncUI/CSV/CSVWorksheet.swift#L43) |
| 24 · 中 · Avid、Resolve 和 Premiere 的字段预检 | **复现**。ALE 的非空 Tracks 原样输出，填 `???` 仍生成文件；XMEML 有 Reel Name、缺 Start TC 时可以导出，但卷名节点随时码一起被省略。 | 现场若有错误轨道内容或缺源时码，交付前应列出影响行、缺少的身份字段和接收端可用性。两项都已核对输出字节，接收软件实际如何处理需做导入验证。[ALE 轨道](../Sources/SlateSyncWorkflow/MetadataDelivery.swift#L305) · [XMEML 卷名](../Sources/SlateSyncWorkflow/MetadataDelivery.swift#L227) |
| 25 · 中 · 全局与高级设置 | **实现**。识别、OCR 和高级页各有「保存」，实际提交并验证整份全局草稿。若助理在高级页留着无效设置，随后在识别页只想改超时，会被另一页的草稿阻塞；若两处均有效，会一并生效。默认模型和备用链另行立即保存。 | 明示本次要保存的变更及所在页，或让分区保存只提交本页；错误应定位回对应控件。开工前能清楚区分「当前生效」和「尚未应用」。[识别页](../Sources/SlateSyncUI/Views/SettingsRootView.swift#L639) · [全局保存](../Sources/SlateSyncUI/Settings/GlobalSettingsModel.swift#L234) |
| 26 · 高 · 跨项目备份 | **实现**。从项目库页导出项目也进入共享变更流程，开始操作前会排空所有已登记窗口，其中包含取消识别。给 A 项目做一份交班包，另一窗口里 B 项目的作业也可能中断。 | 导出单一项目时只等待该项目的一致性写入；确需影响其他项目时，事先列出受影响任务。用「A 导出、B 正在识别」验证两个结果。[项目导出](../Sources/SlateSyncUI/Models/ProjectLibraryModel.swift#L144) · [应用级排空](../Sources/SlateSyncUI/App/TerminationCoordinator.swift#L154) · [窗口排空动作](../Sources/SlateSyncUI/App/TerminationCoordinator.swift#L100) |
| 27 · 低 · 新库路径恢复 | **特定路径复现**。在本机 macOS 15.8.2，用新的隔离目录建立库，库根经 Foundation 规范化显示为 `/tmp/…`，尚未创建的 Projects 子目录仍显示为 `/private/tmp/…`。首次启动因此报「项目库内存在指向外部的链接」。受控用例里，两者确实在同一目录树；子目录存在后相同检查通过。 | 这是一次合法新目录被拒绝的复现，影响其他盘符或卷别名的范围待测。保留路径边界检查，先统一现存父目录的规范形式，再判断待建子目录。[路径比较](../Sources/SlateSyncPersistence/LibraryBoundary.swift#L15) · [项目库启动](../Sources/SlateSyncPersistence/ProjectLibraryStore.swift#L162) |
| 28 · 中 · 非标准命名素材 | **实现／现场缺口**。默认识别与 Resolve 匹配依赖可解析的卷号和片号；举例，只有 `INTERVIEW_0001.mov` 和自定义卷名时，无法靠相同文件名或源时码完成场记关联。表格能指出缺少身份，但没有把某条场记直接指给某条素材的操作。 | 多种摄影机、无人机和外部补拍混用时，应保留现有保守匹配，并提供人工指定对应行、保存映射来源与撤销的入口；避免靠改写原始文件名来凑键。[匹配所需字段](../Sources/SlateSyncWorkflow/ResolveCSVMerger.swift#L133) · [行身份](../Sources/SlateSyncWorkflow/ResolveCSVMerger.swift#L327) |
| 29 · 高 · 导出报错后编辑 Scene | **远端真实窗口复现两次**。打开迁移旧库，在 Resolve 页导入 CSV，首次导出返回没有完整匹配记录。双击首行 Scene，全选输入 `087B` 并回车，验收从该单元格立即读回 `87A`。Debug 和交付 ZIP 中的 Release 结果一致。 | 现场操作员无法在这一时点确认人工更正已生效。测试在断言失败时停止，后续 FCPXML、CSV 的实际字节和重开均未在这条链上验证。需要区分编辑焦点、原生表格刷新、辅助功能读值时序与实际落盘值，再验收回车后显示、保存文件和重开三处一致；现有证据不足以断言磁盘上的修改已丢失。[场号编辑及后续文件断言](../SlateSyncUITests/SlateSyncUITests.swift#L920) · [双版本原始验收记录](https://github.com/RaSteaks/SlateSync/actions/runs/45833941863) |

**本地 CSV 的实际例子。** 一份合成表有三条素材。第一条的带引号备注跨两行，第二条只标记 NG，第三条有完整场镜次和「收同期」备注。生产解析器和本地结果投影最终仅留下第三条，其备注为空。现场应在「已载入 N 条」旁显示输入行、保留行、跳过行及原因；这样的输入尤其需要交给场记或 DIT 复查。[本地场记解析](../Sources/SlateSyncWorkflow/SlateCSVWorkflow.swift#L20)

**界面快照。** 离屏夹具覆盖项目库、输入、识别中、识别结果、Resolve CSV、通用设置和模型服务，保留 14 张图。CSV 示例在同一窗口显示「已更新 36 行」「待核对 5 项」及素材扫描「缺少素材 0」；三个数字分别描述表格写入、合并问题、扫描状态。交班时宜显示一句明确的待办，例如「尚有 5 项待复核，素材目录尚未扫描」。离屏窗口未激活，不能据此评价室外反光、活动窗口对比度或真实按键手感。[快照夹具](../Tests/SlateSyncUIUnitTests/DesignSnapshotTests.swift#L18)

## 三、性能检查

**同一提交在显示环境合格的 GitHub macOS runner 上，5 项 Release 性能检查有 4 项通过。唯一失败的是万行 CSV 前台滚动。** 作业配置为非阻塞，Actions 外层为绿色；下载的报告明确为 `passed: false`，没有漏跑或跳过性能用例。runner 为 macOS 26.7.2，显示器上限 60 FPS。本机离线数据取自 arm64、64 GiB、macOS 15.8.2、Swift 6.2.4。[本次远端原始作业与产物](https://github.com/RaSteaks/SlateSync/actions/runs/45833863840) · [项目预算](../Tests/SlateSyncUIUnitTests/Fixtures/SM08/performance-budget.json)

| 项目 | 结果与证据 | 现场判断 |
| --- | --- | --- |
| 万行 CSV 滚动 | **远端未达标**。空闲 57.84 FPS；连续 120 次在表格首尾跳转、每次间隔 10 ms 并请求重绘时，实测 34.72 FPS，要求至少 45。测试窗口约 3.02 秒，105 帧。计数为 19,740 次绑定、13,602 次文本写入、新建 21 个格子。 | 这项远距离寻条压力未达标；普通触控板滚动的帧率仍需单独测量。已有单元格复用；下一轮应量化滚动时的单元格更新、固定栏绘制和 AppKit 布局各自耗时，再跑同一夹具。现有计数无法判断单一根因。 |
| 表格加载和编辑 | **远端通过**。万行表五次快照 104.94–148.66 ms，远端行编辑 4.03–9.37 ms，可见单元格 161，关闭后该夹具记录的保留常驻内存增量为 0。 | 可以把点击编辑和滚动分开优化。此夹具的内存释放结果只代表该场景。 |
| 万行 CSV 计算 | **本机和远端通过数值预算**。仓库固定语料为 10,000 行、8,000 条识别、100 处手工覆盖并含 sidecar。Release 预热后各五次，本机解码＋合并＋编码中位数 0.315 秒，5,000 行为 0.155 秒；远端分别为 0.558 秒和 0.271 秒。两端均在 2 秒预算内，本机逐次核对输出 SHA-256。 | 目前这份负载下，优先级应放在前台滚动、重复工作和数据正确性。纯合并数字没有包含自动保存、原稿恢复、导出对话框或 NLE 导入。[固定语料和预算](../Tests/SlateSyncWorkflowTests/ResolveCSVMergerTests.swift#L236) |
| 项目库和任务列表 | **远端通过**。500 项目 SQLite 读取五次为 669–926 ms，1,000 任务为 16–20 ms。原生列表选中任务五次为 61–94 ms。 | 大库列表的已测规模可用；单任务中大量场记图的写盘成本需单独核算。 |
| 七天日志 | **本机复现**。七个合成日志文件，每天一万条有效记录，每次只请求最近 500 条。Release 首次读取 10.07 秒，随后三次为 10.29、10.26、10.24 秒。同配置缩小到七天总计 700／7,000 条，预热后三次中位数分别为 0.107／1.068 秒。打开日志页后，每次读取结束再等 3 秒发起下一次，输入分类也会触发读取。 | 长期驻场时，打开日志查一个故障就可能持续重复解码、筛选和排序；读取在后台 actor，不能把读耗时直接计为 UI 冻结时长。优先做增量游标或有界索引，保留日期乱序与筛选正确性。[读取与排序](../Sources/SlateSyncPersistence/LocalLogStore.swift#L95) · [轮询](../Sources/SlateSyncUI/Logs/LogsModel.swift#L51) |
| 加密项目的自动保存 | **本机复现**。只改一个小任务的文本。隔离加密库的数据库约为 0.07／5.42／16.11 MiB 时，五次保存中位数分别为 3.46／10.35／23.56 ms。增量来自同项目中其他合成任务，测试密钥只存内存。写操作会序列化全库、加密、解密校验、原子写盘。 | 修改量不变，保存成本仍随库体积增长。现场大项目和慢盘应测编辑、切页与关闭的长尾。优化方向是拆分大附件与可变行，并保留现有加密、校验和原子提交保证。[快照写入](../Sources/SlateSyncPersistence/EncryptedSQLiteSnapshot.swift#L46) · [写入边界](../Sources/SlateSyncPersistence/SQLiteDatabase.swift#L570) |
| 识别结果表 | **本机测到主线程开销**。把 1,000／4,000／10,000 行从编辑模型映射为 Resolve 记录，预热后五次中位数为 1.25／4.84／11.92 ms。万行结果表八列投影另需约 0.79 ms。摘要先做记录转换，再按四种条次状态扫描；合并按钮只判断是否为空也会取整份转换结果。 | 一次万行投影就占去 60 Hz 一帧约 16.7 ms 的大半。缓存状态计数，判空直接用记录数，把完整转换留给导出边界。这里测的是模型函数；它与远端 CSV 滚动属于不同页面。[记录转换](../Sources/SlateSyncUI/Recognition/RecognitionModel.swift#L371) · [摘要](../Sources/SlateSyncUI/Views/WorkspaceView.swift#L699) · [按钮判空](../Sources/SlateSyncUI/Views/ResolveCSVView.swift#L457) |
| 多页原稿、OCR 及内存 | **实测资源用例＋实现**。本机 Debug 测试进程内，20 页、60 个视图、三轮准备和测试 OCR 子进程处理约 7.26／5.88／5.88 秒。测试进程峰值 RSS 约 481 MiB；轮后文件描述符 4→4，活动及待处理工作、子进程均归零。桌面输入准备完所有页才发布，持久化把各视图转为 Base64；重开任务要恢复每个视图才能显示完整文档。 | 数据支持优化首屏等待和峰值占用；没有证明内存泄漏，也没有给出真实 Paddle 或云端识别耗时。建议首屏先出预览，后台补充细节，并实测现场尺寸的长日报。[资源夹具](../Tests/SlateSyncMediaTests/MediaResourceTests.swift#L12) · [输入准备](../Sources/SlateSyncMedia/MediaPreparationService.swift#L21) · [恢复](../Sources/SlateSyncMedia/PreparedDocumentRestore.swift#L32) |
| 导出与扫描重复计算 | **实现／部分计时**。本机简化的万行、六列样表，已合并表转 FCPXML 五次约 0.32 秒，输出约 6.05 MB。桌面其他格式先完成一次 CSV 合并和编码，再用同一表转目的格式；XML 会构建整个文档树。MCP 扫描素材键会先做一次无识别记录的完整预合并。 | 宽表、重复导多种格式和网络卷会放大额外工作。按源表、编辑和识别版本复用冻结结果；按需编码，收集素材键复用专门的索引接口。[桌面编码](../Sources/SlateSyncUI/CSV/ResolveCSVModel.swift#L164) · [XML 文档树](../Sources/SlateSyncWorkflow/MetadataDelivery.swift#L147) · [MCP 扫描](../MCP/Sources/SlateSyncMCP/MCPToolService.swift#L80) |

**现场输入准备有一处可量化的浪费。** 桌面导入使用默认准备选项，会先生成整页和局部视图。本机 Release 对同一份 20 页 PDF 做交替顺序对照，去掉首轮后，默认路径生成 60 个视图，JPEG 合计 19.42 MB，准备中位数 2.021 秒；调用生产代码现有的「只准备整页」选项得到 20 个视图、2.34 MB、0.106 秒。这个实验只测准备。后续高精度识别需要局部细节，可以先开放整页预览，再按需准备细节，并保留重新生成所需的源文件。[桌面调用](../Sources/SlateSyncWorkflow/SlateSyncWorkflowFacade.swift#L238) · [准备选项](../Sources/SlateSyncDomain/MediaModels.swift#L13)

**当前版本的真实本地 OCR。** 同一张仓库合成场记图，用系统 Vision、Release、每次新建服务，交替测试标准与高精度。首轮标准为 0.695 秒，去掉首轮后的三次中位数为标准 0.199 秒（1 个视图）和高精度 0.755 秒（3 个视图）。分别得到 13 和 30 个文字块，局部视图可重复识别同一内容，块数不能作为精度评分。[Vision 样例](../Tests/SlateSyncMediaTests/OCRContractTests.swift#L79)

**OCR 质量另有一项值得 DIT 留意的历史证据。** 仓库保存的真实样本对照中，3 份文档、共 16 页，优化后三份本地首次处理合计中位数 9.539 秒，紧接重跑合计 1.433 秒。三个首页抽查的 156 个场镜次格子里，原始 OCR 按固定格严格匹配人工值的只有 40 个。这个指标衡量「单元格能否直接取到正确文字」，云端结构化和人工校对后的最终准确率仍缺独立测量。它说明下一步应把手写、跨格和漏行的原页定位做好，便于人尽快发现错条。[样本与评分方法](recognition-optimization-progress.md#2026-10-27-实际优化前后-ocr-对照)

## 四、现版值班操作与整改验收

**如果明天就要上片场，我会先约定三条操作。**

- 每份新场记原件新建任务，任务资料按拍摄日和机组分开；加载另一日的 Resolve 表后重新扫描该日目录。A 在识别时，等它完成再切到 B 任务或从项目库导出交班包。
- 留一份未改的 Resolve 导出表。交片前按素材标识逐项比对旧、新 Scene／Shot／Take／Comments／Camera FPS／Shoot Day；对同卷同号、非空备注被清空和有匹配却无单元格变化单独核对。同步核对纸单或人工表上实际的条数。
- 在交接记录里写明本次文件名和版本、源卷、未解决素材、已人工确认的例外和接收人。换工作站时用真实接收软件抽查首尾素材及同号样例，核对媒体在线状态、源时码和场镜次。

**产品整改建议按以下顺序验收。**

1. **先修错交。** 使用两天各一条同卷号、同片号但不同路径、帧率和备注的素材，依次执行换 PDF、换 CSV、扫描、重开、合并和导出。应能追到每个值来自哪天哪份文件；旧输入不能自动替新任务背书。单独覆盖损坏原稿、缺所有写入列及保留现场备注。旧库还应覆盖首次导出报错后改 Scene，核对回车后的显示、导出字节和重开后的值。
2. **再修漏行和人工返工。** 用含引号内换行、仅 NG 行、手工改镜号的一份场记表，验证每条素材均有去向；能确认原值、补行、退回问题行，重新识别后可选择保留人工版本。
3. **恢复连续工作。** 让 A 机执行识别时登记 B 机，模拟断网和重启。已完成页、待办项、尚未扫描的卷和已交付文件都应能交给下一班。复发旧任务时应能复现上次收到的字段格式。
4. **按两种负载验证性能。** 持续以同一远端万行滚动负载验收 ≥45 FPS；以七天日志、带图加密项目测排错、保存和关闭。流畅度、磁盘耗时、模型精度各自记录。
5. **收件端回读。** 拷到第二台工作站，用变更过卷名的目录、代理／原片混合、混合播放帧率，实际导入 Resolve、Premiere、Final Cut、Avid。核对卷名、时码、镜次、备注、链接状态和条数。此次编码器检查覆盖了生成文件，真实片场盘、NAS、云端准确率及四款剪辑软件导入仍属验证边界。

## 五、检查依据和适用范围

- **本机复现**使用临时项目库、仓库合成场记图／PDF 和显式构造的 CSV。换源、保存再读、跨日匹配、备注覆盖、纯手填和零字段交付走实际模型、持久化与编码器。加密写入使用测试用内存钥匙串，所有模型网络调用均关闭。
- **本机验证**包括 Release 构建、仓库离线预检、SwiftPM 各功能套件、MCP 独立套件和 7 个界面的离屏快照。根包最终整轮 605 项、4 项条件跳过、0 失败；MCP 独立复测 14 项、0 失败。根包的 4 个条件项是设计快照、前台滚动、真实 Paddle、专项加密建任务计时。前两项随后分别在离屏快照和远端性能作业中单独执行。真实 Paddle 未在本轮运行。首次沙箱中失败的 Vision、布局、子进程和本机套接字用例在允许对应系统能力后均通过功能复测。
- **远端证据**使用同一提交的快速 CI、独立前台性能作业和全功能验收。性能原始报告含各项结果、样本数、测量值和断言。本机采样与 GitHub runner 分列，真实人员值班体验、网络存储、目标剪辑机和私有模型账号不在合成夹具覆盖范围内。[快速 CI](https://github.com/RaSteaks/SlateSync/actions/runs/45810978515) · [前台性能](https://github.com/RaSteaks/SlateSync/actions/runs/45833863840) · [全功能验收](https://github.com/RaSteaks/SlateSync/actions/runs/45833941863)

**功能验收结论为 FAIL。** 当前提交的 Debug 共享测试计划共 29 项，28 通过、1 失败；打包 Release UI 共 18 项，17 通过、1 失败。两处均为第 29 项，零跳过。Release 构建、Universal Archive 与 ZIP/DMG 产物检查通过。依赖失败用例的后续覆盖检查未执行，不能给整版作功能放行结论。[功能验收摘要](https://github.com/RaSteaks/SlateSync/actions/runs/45833941863)
