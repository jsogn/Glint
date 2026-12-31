# Glint Architecture

- 状态：现行
- 最近校准：2026-11-18
- 平台：macOS 15+，Apple Silicon
- 语言：Swift 6

## 1. 架构目标

Glint 是菜单栏工具、主窗口和单行 HUD 组成的 macOS App：

1. 使用原生 Accessibility、TIS 和 AppKit 集成；不截图、不执行 OCR。
2. 全局默认生效，但只读取当前输入法候选，不读取输入框正文。
3. 源语言固定为简体中文，目标语言全局单选为英语、日语、西班牙语、法语、德语或
   俄语。只有成功加载当前方向的词典时才启用词典路由。
4. CC-CEDICT 与 ECDICT 是只读内置词典能力；Apple Translation
   是默认翻译模型，OPUS-MT 是可安装、可卸载的在线模型数据。
5. 翻译运行时可以替换，但插件只能携带受支持的模型或词典数据。
6. 默认不保存候选文本、翻译结果或输入历史。
7. 模型评测与生产运行时分离，只接入经过验证的运行时类型。

## 2. 技术栈

| 层 | 选型 |
| --- | --- |
| App 生命周期 | AppKit `NSApplicationDelegate` |
| 主窗口 | AppKit `NSWindow` + SwiftUI `NSHostingController` |
| HUD | 单一 AppKit `NSPanel` + 持久 SwiftUI `NSHostingView` |
| 候选读取 | Accessibility 标准候选、显式 reader、结构 Profile |
| 输入状态 | Carbon TIS + Accessibility |
| 词典 | SQLite3、CC-CEDICT、ECDICT |
| 默认翻译 | Apple Translation |
| 轻量可选翻译 | 在线 OPUS-MT 数据 + App 内置 CTranslate2 int8 运行库 |
| 可选翻译 | MLX Swift，下载或本地导入 |
| 插件管理 | manifest、SHA256 校验和原子安装 |
| 日志 | OSLog，默认脱敏 |
| 分发 | GitHub Releases 无 Developer ID 签名 PKG/DMG；Developer ID 与公证属于可选升级 |

## 3. 仓库结构

```text
Glint/
├── App/                 # 组合根、生命周期、菜单栏和诊断入口
├── Packages/            # 领域、macOS、词典、推理、插件和 UI 模块
├── Bridges/             # CTranslate2 C ABI 桥接源码
├── Tools/               # 候选、词典和模型实验工具
├── Resources/           # 内置核心能力、模型清单和分发资源
├── docs/                # 现行架构、验证、发布和来源文档
└── scripts/             # 构建、测试、运行、打包和校验入口
```

`docs/` 只保留长期维护的现行事实、验证证据和发布门禁。已完成里程碑、重复实验
记录和已被现行文档覆盖的专项调研由 Git 历史保存。

## 4. 模块边界

| 模块 | 职责 |
| --- | --- |
| `GlintCore` | 纯 Swift 领域模型、词典/翻译协议、路由、停留判定和精确缓存 |
| `GlintRimeRelayCore` | Rime 候选协议、Socket Client 和本地 Socket Server |
| `GlintMac` | TIS、Accessibility、候选 reader、焦点、安全输入和监控编排 |
| `GlintDictionary` | SQLite 查询、词频排序和词典插件加载 |
| `GlintInference` | CTranslate2、MLX、模型加载、内存预算和推理取消 |
| `GlintPlugins` | manifest、下载、校验、原子安装和本地模型导入 |
| `GlintUI` | 主窗口、设置、HUD、权限页和展示状态 |
| `GlintApp` | 组合根、App 生命周期和跨模块协调 |

### GlintCore

- `Candidate`、`CandidateKind`、`TranslationTarget`、`TranslationDirection`、
  `TranslationResult` 和翻译模式。
- `DictionaryEngine`、`TranslationEngine`、`PartOfSpeechProviding` 和
  `SmartRouter`。
- `DictionaryRouter` 在表面清洗后保留单词语词性；一个选项拆成多个表面时不复制
  词性。
- `TranslationMemo`：精确结果 LRU、并发请求合并和容量限制。
- `TranslationSelectionStore`：全局目标语言、每语言模型选择与旧数据迁移。
- `TranslationLanguageCoordinator`：串行化语言/模型切换代次及监控恢复回调。
- `TranslationTarget` 的语言档案声明名称、语音 locale、词性、口音和汉字输出能力。
  `DictionaryRouter` 从已加载的路由提供可用方向，预取、多释义与设置页据此启用。
- `TypingActivityTracker`：候选停留、revision 和快速输入抑制。
- 不依赖 AppKit、SQLite 或任何推理运行时。

### GlintRimeRelayCore

- Rime 候选协议、经过校验的候选快照模型。
- Unix Domain Socket Client 和 Server。
- 只依赖 Foundation/Darwin，不依赖 AppKit、GlintMac 或业务模块。
- `RimeCandidateBridge` 只依赖该模块；无关 App 源码变化不得要求提升
  Rime 资产版本。

### GlintMac

- 当前输入源、焦点、文字选区、Secure Input 和辅助功能状态。
- `MonitoringController` actor：权限节流、候选轮询、停留、取消和事件发布。
- 候选轮询按权限/输入源、焦点目标、候选读取、活动判定和翻译触发分阶段执行；
  actor 仍集中持有会话状态，避免把并发状态分散到多个对象。
- `CandidateReaderRouter`：Apple、显式 reader 和未知输入法 Profile。
- Rime 候选 Socket、快照存储和鼠须管 Reader；在所有构建中注册。
- `RimeSupportPaths`：统一提供正式支持目录和 Socket 路径。
- `SquirrelIntegrationService`：启用 schema 解析、YAML 预检、事务安装、
  备份、哈希校验、重新部署和回滚；安装计划与事务执行分离，安装/卸载共用同一
  回滚路径，并在 App 组合根中构造。安装、卸载、事务、manifest、路径和 schema
  解析分别位于 `SquirrelIntegrationService+Install/Uninstall/Transactions/
  Manifest/Paths/Schemas`，主 actor 只保留状态查询和恢复入口。
- `MonitoringController` 只负责候选轮询、会话状态和翻译调度；候选事件、展示模型
  与轮询策略位于 `Monitoring/`。生命周期、候选观察和宿主 AX 增强分别位于
  `MonitoringController+Lifecycle/Observation/HostAccessibility`，会话失效、
  候选读取和翻译发布各有独立扩展。
- Apple Translation 系统会话协调器、系统翻译 Engine 和持久
  `translationTask` 宿主。系统翻译以保留模型 ID
  `system-apple-translation` 参与现有 `TranslationEngine` 路由。
- 系统翻译会话方向来自显式 `TranslationDirection`，切换方向会使旧会话和旧请求失效；
  旧配置保留并失效后再创建新配置，确保 `translationTask` 宿主重新挂载。
- 切换到非系统翻译模型时必须停用系统翻译会话并清除旧配置，避免空闲的
  `translationTask` 继续占用系统资源或触发无关的后台索引活动。
- 用户发起“安装语言包”时，同一方向、准备代次的并发请求合并，不得重建翻译会话；
  准备调用返回 supported 后立即公开 `available`，不得把系统下载窗口关闭推断为
  `.installing`。Apple 的 `supported` 同时覆盖未下载、下载中和取消后未完成，
  无法可靠区分，因此界面显示“语言包尚未准备完成”，保留“继续安装”重新进入 Apple
  准备流程，并以“下载管理”作为辅助入口。再次调用 `prepareTranslation()` 时，Apple
  会在已下载或下载中直接返回，不会重复下载。协调器继续低频读取
  `LanguageAvailability`，准备中只在用户正在系统准备流程或系统明确报告安装中时
  显示；完成时主动通知界面刷新，不伪造系统下载进度。系统设置入口通过
  `x-apple.systempreferences:com.apple.Localization?translation`
  打开系统翻译语言设置；下载进行中不得显示无效的安装重试按钮。
- 语言资源由 macOS 管理；Glint 只在用户主动安装或资源已安装时连接会话，
  不在候选翻译期间触发下载。选择系统翻译后释放 OPUS-MT/CTranslate2 容器；
  系统翻译失败时不自动加载其他翻译模型，由现有路由决定是否使用词典路径。
  等待 SwiftUI 宿主挂载会话有明确上限，避免登录启动或窗口重建时阻塞整个
  运行时；宿主晚于上限挂载时主动通知 App 层重试当前配置，并按原有启动或
  语言切换意图恢复监控。
- `AXReadSession`：消息超时、属性调用上限和总截止时间。
- 不包含 UI、插件下载、词典数据或推理实现。

### GlintDictionary

- 查询内置英语词典和可选的 [`sqlite-v1` 词典](DICTIONARY-SOURCES.md#sqlite-v1)。
  同一数据库可含多个目标语言，每次查询按源语言和请求的目标语言匹配。
- 生产数据库使用紧凑 schema：CC-CEDICT 将查询词项与义项归一化为
  `terms`/`senses`，ECDICT 使用 `(term, english)` 的 `WITHOUT ROWID`
  排名表，并在 schema-v4 增加独立词性表；不保留运行时未使用的拼音或重复排序
  索引。
- CC-CEDICT 精确命中时作为权威来源返回，并继续使用 ECDICT 词频信号提升
  CC-CEDICT 支持的英文头词；只有当权威结果少于三项时，才允许带考试标签的
  ECDICT 词作为低优先级补充。ECDICT 和用户词典默认按优先级依次
  作为回退，独立回退结果不追加到权威结果中。
- 各语言共用候选长度限制。英文冠词清理和解释性释义过滤只用于英语。
  其他语言保留原词组及标点，日语允许汉字。
- ECDICT schema-v4 使用独立的英文词性表保存释义行前缀；最终英文单词从词典或
  模型返回后统一查询该表。排名表与 `stopTerms` 过滤保持不变。
- 通过固定 runtime 接口加载词典插件，不执行插件代码。

### GlintInference

- `TranslationEngine` 的 CTranslate2 与 MLX 实现。
- CTranslate2 运行库只从签名 App bundle 加载；OPUS-MT 模型数据只从受控的
  `Application Support/Glint/plugins/mt-opus-zh-en` 目录加载。
- 可选模型接受 MLX 数据插件，以及固定 ID 的 OPUS-MT
  `ctranslate2-data` 数据包；不负责 UI 或候选读取。
- 负责模型生命周期、推理串行化和资源释放。

### GlintPlugins

- 解析 manifest，校验版本、文件类型和 SHA256。
- 下载、镜像回退、持久化断点续传、解压和原子安装。
- `PluginCatalogService` 只保留 catalog 获取和公开入口；安装、快照下载与内容
  校验分别位于 `PluginCatalogService+Install/Download/Validation`。
- 升级备份标记只在没有进行中事务时作为崩溃残留恢复；正常更新在校验完成前必须
  保持新版本可见，不得因刷新插件列表提前回滚。
- 管理可选词典与翻译模型；内置核心能力不参与安装或卸载。
- App 启动时检查已安装核心词典；旧 schema 或不兼容缓存使用 bundled 数据原子
  修复，失败时保留旧目录并继续回退 bundled 基线。
- 插件是数据包，不允许携带 dylib、脚本或其他可执行代码。

### GlintUI

- 主窗口侧栏、设置页、插件页、权限页和关于页。
- “输入法支持”页展示 Rime 正式支持状态、应用内手动设置向导和高级排错入口。
- 单一 HUD panel，不创建键盘监听、Toast 或运行时错误卡片。
- `MainWindowModel` 作为 `@MainActor` 展示状态和动作边界。
- `PluginInstallCoordinator` 承接插件安装任务、取消、模型市场预检、进度合并和
  失败回滚；翻译模型在提交前执行运行时预热校验，活动模型更新通过校验后再重载，
  非活动市场安装不替换当前模型；`MainWindowModel` 保留公开入口与可观察展示状态。
- `PluginUpdateCoordinator` 承接核心词典/翻译模型更新检查、冷却、缓存恢复和
  catalog 拉取；模型只保留展示状态与动作转发。
- `LocalModelImportCoordinator` 承接本地模型导入任务、进度、取消、运行时预热校验
  和失败恢复；`MainWindowModel` 只保留导入入口与展示状态。
- `TranslationCoordinator` 承接目标语言/模型切换、请求代次和系统翻译准备；
  `MainWindowModel` 只保留翻译配置的展示状态与公开入口。
- `MainWindowModel+Presentation` 承载插件、翻译与输入法页面的派生展示属性，
  `MainWindowModel+InputMethods/Permissions/Plugins` 承接输入法支持、权限/登录项
  和插件/模型动作，`MainWindowModel` 主文件只保留状态、生命周期和翻译动作转发。
- “语言与翻译”页拥有目标语言、当前模型、语言包和语音；“插件与模型”只负责资源管理。
- 不直接实现 Accessibility 读取或模型推理。

### GlintApp

- 创建 `AppEnvironment` 并注入具体实现。
- 管理菜单栏、主窗口、HUD、监控 session 和退出。
- 仅在当前方向翻译运行时准备完成后启动监控。
- App 组合 `TranslationLanguageCoordinator`，在语言切换时停止旧输出、准备新方向并按原运行状态恢复。
- App 启动和准备失败后的重试共用协调器配置路径，避免在生命周期层重复语言分支。
- `AppWindowActionContext` 与 `AppWindowPreferencesContext` 分离窗口动作和偏好/HUD
  回调接线，`AppDelegate` 只保留组合根与生命周期职责。
- `AppDelegate+Monitoring/StatusItem/Updates/Permissions` 分离监控事件处理、
  菜单栏、更新面板以及权限/输入法/系统设置回调；主文件只保留对象组装和 App
  生命周期入口。
- 所有构建都启动 Rime Socket 接收器并注入事务安装器。已安装候选读取支持使用
  独立的资源版本；App 更新后仅在资源或协议版本变化时自动迁移，未安装用户不会
  自动写入 Rime 配置。组合根让安装器和 Socket 使用同一正式目录。Release
  保留并签名中继 helper 和 Lua 资源。
- Rime 安装器在进程锁和跨进程锁内执行，只写发生变化的目标，并用事务日志、
  字节级原件备份、SHA256 和权限校验支持失败回滚与崩溃后恢复。用户自有的
  filter、注释、空键和受管文件改动不会被自动覆盖或删除。
- 安装器在 schema 补丁文件末尾追加可独立卸载的顶层 `__patch:` 块，通过
  `patch/+:` 合并 filter，不解析或改写用户原有配置字节。
- 保持单实例并提供 readiness 与诊断命令。

## 5. 依赖方向

```text
GlintApp
  → GlintUI / GlintMac / GlintDictionary / GlintInference / GlintPlugins

GlintUI
  → GlintCore / GlintPlugins

GlintMac / GlintDictionary / GlintInference / GlintPlugins
  → GlintCore

GlintMac
  → GlintRimeRelayCore

RimeCandidateBridge
  → GlintRimeRelayCore

GlintRimeRelayCore
  → 无 AppKit / SQLite / MLX 依赖

GlintCore
  → 无 AppKit / SQLite / MLX 依赖
```

- 禁止反向依赖，尤其禁止 `GlintCore` 引用平台、数据库或推理模块。
- `GlintMac` 不引用 `GlintUI`；`GlintInference` 不引用 `GlintPlugins`。
- UI 只依赖领域协议，不直接持有 CTranslate2 或 MLX 类型。
- `Bridges/CTranslate2Bridge` 只由 `GlintInference` 通过 C ABI 加载。

## 6. 生命周期与 UI

- App 默认使用 `NSApplicationActivationPolicy.accessory`，仅驻留菜单栏；关闭
  “隐藏 Dock 图标”后切换为 `.regular` 并在 Dock 中显示。
- 菜单栏开启和关闭状态共用 `16×16` 模板图标画布；关闭状态使用降透明度的
  暂停变体，不通过独立标题或额外圆点改变状态栏项宽度。
- “通用配置 > 基础”可隐藏菜单栏图标，默认关闭并持久化；该开关不改变 App 的
  激活策略。
- “隐藏 Dock 图标”默认开启并持久化，与菜单栏图标开关相互独立。Dock 和菜单栏
  图标都隐藏时，可通过重新打开 App 显示主窗口。
- 首次启动显示主窗口；关闭窗口只隐藏，不停止监控。
- 登录时启动由 `SMAppService.mainApp` 管理，默认关闭；登录启动只进入菜单栏，
  不主动显示主窗口。
- 不使用 AppKit 的自动登录恢复，避免与登录项重复启动。
- 翻译运行时准备完成后才启动 `MonitoringSession`。
- 有对应词典时，“智能融合”并行查询模型与词典，按共识和双方排序综合结果。
  “词典优先”与“模型优先”保留各自首选来源，完整句子优先使用模型。
  未加载对应词典时只走模型，不查询其他语言的词典。
- HUD 使用 borderless、non-activating `NSPanel`，加入所有 Space 与全屏空间。
- HUD 不抢焦点、不改变候选选择，也不创建新的内容根视图。
- HUD 高度只由字号和密度决定，不随单条/多条译文或候选数量变化。
- HUD 默认使用磨砂玻璃，提供“磨砂玻璃”“系统玻璃”和“纯色”三种背景。
  系统玻璃在 macOS 26
  及以上使用系统 Liquid Glass，旧系统回退到 `NSVisualEffectView` HUD 材质；
  磨砂玻璃使用固定深色的 `.popover` `NSVisualEffectView`。系统玻璃不叠加用户
  自定义背景色或透明度；磨砂玻璃使用系统默认材质效果，不提供不透明度设置；
  “纯色”模式提供背景色和不透明度调节。
- 英语单词译项可携带来自 ECDICT 释义行标签的最多两个标准英文词性缩写。词性使用
  次要文字样式紧跟英文词，只出现在选中模式；可用宽度不足时先移除词性，
  不得截断译文、改变字号或增加第二行。
- “显示与触发”提供持久化的“显示词性”开关，默认开启；关闭后选中模式只显示
  英文译文，不改变候选读取、插入或朗读。非英语状态隐藏词性开关。
  选中模式下，有对应词典才显示释义数量。
- 选中模式中，4 字以内的候选如果已有至少两条简洁释义，会隐藏超过 8 个
  英文词或 48 个字符的解释性候选；显示项与数字快捷键使用同一过滤后数组。
- 48 个字符只约束词典 gloss 和短词候选的简洁释义，不限制模型返回的自然短句。
  无可靠结果时仍发布当前候选 revision，由 HUD 原位显示省略占位，不能保留淡化旧译文。
- 候选读取层在生成快照时显式给出 `vertical`、`horizontal` 或 `unknown`
  布局方向，HUD 不得再根据原始窗口宽高自行推断。只有明确标记为 `vertical`
  的候选可以进入独立的竖排布局器：右侧优先，右侧不足时使用左侧，纵向中心对齐
  当前选中行；从左侧切回右侧需要保留至少 `8pt` 的右侧余量，避免临界宽度反复
  抖动。左右都不足时再回退到原有上下方判断。横排和未知布局始终只使用原有
  上下方与输入行避障逻辑，不得进入任何侧边分支。
- 竖排布局器与通用 HUD 布局分离，只共享系统可见边界、用户间距和最终 frame
  限制。通用层不包含 Rime 或透明窗口特例；候选读取层负责把输入法原始几何
  标准化一次，后续事件流只传播已经确定的方向，避免两层重复判断造成状态污染。
- 自动定位根据候选栏与光标矩形的相对位置避开输入行：候选栏在输入行上方时，
  HUD 放上方；在下方时放下方；缺少可靠几何时默认下方。首选侧放不下时回退到
  另一侧。用户可将显示位置切换为“候选栏上方”，此时忽略自动上下方向判断并
  优先放在候选栏上方，左边与候选栏左侧对齐，不再执行输入行避障；顶部空间不足
  时仍回退到另一侧，但继续只受系统可见区域边界约束。
  底部、顶部和左右都直接使用系统可见区域边界，不额外留白。标准
  `AXBoundsForRange` 缺失或返回零高度
  矩形时，可对折叠文本选区尝试 `AXBoundsForTextMarkerRange`；只接受位于文本框
  内、宽度不超过 4pt 的 marker 光标，整控件范围或其他异常范围必须丢弃。
  `AXSelectedTextRange` 缺失但 `AXTextInputMarkedRange` 有效时，先查询组合文字
  末尾的零宽范围；仍无有效边界时，只将组合文字末字符的边界转换为单行光标，
  且必须位于文本框内、尺寸符合单个文字范围，不读取文字内容。翻转后
  如果 HUD 与输入光标所在行重叠，且原始位置仍侵入光标右侧安全线，优先把完整
  HUD 放到光标右侧；候选栏本来已经在安全线外时保持候选对齐，不追随光标。右侧
  空间不足时，再沿当前候选方向越过该输入行。左对齐文本通常位于光标左侧，因此
  不把“光标左侧”作为安全位置。
  没有可用光标时，自动定位优先使用宿主暴露的可编辑文本区 frame 判断输入行
  方位。候选栏位于输入区上方，表示候选栏与输入栏已同时翻转：HUD 放候选栏
  上方并沿用候选栏对齐，不再避让输入字母。候选栏与输入区重叠或位于输入区
  下方时，HUD 优先放候选栏下方；只有底部空间不足、被迫在候选栏未翻转时移到
  上方，才必须避让输入字母。此时精确光标仍按右侧安全线避让；缺少精确光标时
  使用候选窗或候选行的完整 frame 做尾端避让：空间足够时把 HUD 右缘对齐到
  候选栏右缘，避开常见的左对齐拼音；候选栏比 HUD 窄时，再额外上移
  `max(24pt, 候选栏高度 × 0.75)`。缺少输入区 frame 时默认优先下方，被迫上移
  同样执行上述避让兜底。该流程不按宿主 App 增加分支，也不读取输入框正文。
- “自动”位置提供默认关闭的“翻转时隐藏”。开启后，仅在原本应放在下方、但因
  底部空间不足而强制放到候选栏上方时隐藏 HUD；候选栏本身已经位于输入行上方时，
  HUD 继续向上显示，不触发隐藏。没有可靠光标几何时，以候选栏底边到屏幕可见
  区域底边的距离兜底：距离至少为 `max(24pt, 候选栏高度 × 0.75)` 时视为候选栏
  下方仍有输入行空间并保持显示，否则只在 HUD 被迫翻到上方时隐藏；兜底判断使用
  3pt 滞回，避免临界位置反复闪烁。同一候选会话恢复到安全位置后重新显示现有译文，
  不重新翻译；候选结束后照常关闭。
- HUD 显示后继续监听候选栏和输入光标的几何变化；移动超过 2pt 时只重排现有
  panel，不增加翻译 revision、不重新翻译，也不重置淡化状态。翻译结果完成时
  使用当前最新光标位置，而不是开始翻译时的位置。
- “插入译文”不读取输入框正文，也不写入系统剪贴板。插入前结束当前输入法组合，
  使用候选会话记录的宿主 PID，通过定向 HID 键盘事件发送 Unicode 文本。插入不
  要求宿主暴露可编辑的文本输入 AX 节点，也不按应用维护白名单；发送前后校验当前
  前台 PID 和 Secure Input，任一变化即静默放弃。流程统一为先发送 Escape，等待
  输入法组合结束，再复查目标并发送 Unicode，不使用剪贴板。
  插入失败会恢复当前候选的快捷键，offer 已变化时不会恢复旧快捷键。
- 主窗口和 HUD 都通过 `AppEnvironment` 获取状态，不互相直接调用。
- 监控、候选 reader 和 HUD 均跳过 Glint 自身 PID。焦点监控在读取
  system-wide focused UI element 前先检查 `AXFocusedApplication` 的 PID，
  自身应用直接结束本轮查询，不在后台访问 Glint 的 AppKit/SwiftUI
  辅助功能树。Glint 菜单开始跟踪后，同步 gate 会暂停所有焦点 AX 查询，
  菜单结束后恢复，避免菜单事件循环与后台自身辅助功能读取并发。

候选 reader 输出 `AXCandidateGeometry`，区分横向锚点和纵向边界来自 `window`、
`list`、`item` 还是 `text`。输入法专属视觉校准由 reader 完成，HUD 只消费最终
presentation frame。苹果简体拼音的候选 item frame 包含上下各 `2.5pt` 的装饰
留白；专属 reader 只缩放派生纵向边界，原始 item frame 仍用于候选跟踪。panel
是唯一尺寸来源，`NSHostingView` 不得反向压缩窗口高度。

## 7. 运行时数据流

```text
InputSourceMonitor (TIS)
  → InputMethodIdentity
  → FocusMonitor
  → CandidateReaderRouter
      ├─ AXCandidateReader
      ├─ 微信 / 搜狗 / 豆包显式 reader
      ├─ 父级选中分组通用 Profile
      ├─ 鼠须管 Lua 候选桥
      └─ AdaptiveUnknownCandidateReader
  → MonitoringController
  → SmartRouter
      ├─ DictionaryEngine
      └─ TranslationEngine
  → PartOfSpeechProviding（仅英语最终单词）
  → HUDController
```

主窗口观察同一套监控状态：

```text
MonitoringSession → AppDelegate + HUDEventCoordinator
MainWindowModel → MainWindowView
```

选中项产生译文后，`MonitoringController` 还会发布仅在内存中存在的
`TranslationChoiceOffer`。界面默认最多显示四个翻译项，用户可在 `1–9`
范围内调整上限；选中模式限制独立释义数量，一栏模式限制参与翻译的前 N 个
可见候选，超出上限的候选不会创建翻译任务。只要当前译文
有效，`TranslationChoiceShortcutCoordinator` 就临时注册用户在“通用配置”中通过
本地录制控件配置的释义插入触发修饰键，默认是 `Option`。另有一套独立命名空间的
数字热键用于朗读，默认是 `Command`；两套触发键必须不同，但共享同一组
当前 `1–N` 译文。插入会消费当前 offer，朗读不会，因此可以连续试听不同选项。
朗读只把已发布的当前语言选项交给 `AVSpeechSynthesizer`，不录音、不缓存音频、不联网。
口音可选系统默认英语、美式或英式；系统默认选择首选英语地区，缺少英语偏好时
回退 `en-US`，首选英语语音未安装时再回退 `en-US`。显式美式或英式语音缺失时
静默跳过，不改成另一种口音。具体音色和性别由 macOS 选择；找不到可用英文语音时
同样静默跳过，不得回落到系统当前的非英文音色。非英语目标使用各自的语音 locale
和按语言保存的音色偏好；缺失时静默跳过，不回退英语音色。选中模式将独立释义
显示为 `1–N`
序号，且不使用候选高亮；多个释义按自然文字宽度排列，间距默认
`14pt`，用户可在 `8–24pt` 范围内调整。选中模式左右使用对称的内容内边距，
不与一栏模式的候选槽位边距复用。
语速提供“较慢”“标准”“较快”三档，默认“标准”，统一作用于手动朗读和
自动朗读；设置切换到 `AVSpeechUtterance.rate`，不依赖额外语音资源。
“朗读触发键”和“自动朗读”是两个独立模式：触发键为空时不注册数字热键，
只影响手动朗读，不影响自动朗读；关闭自动朗读只取消自动调度和自动语音，
不影响快捷键。口音与语速始终由两种模式共享。
用户改选英语口音或日语语音后，App 会用当前目标语言的固定样例立即试听；
启动、恢复默认和切换目标语言时不播放试听。
“自动朗读”默认关闭，“停顿时间”默认 `1.2s`，可在 `0.5–3.0s` 内调整。
`TranslationAutoSpeechScheduler` 从最后一次候选或行内高亮变化开始计时；每个
候选 revision 最多朗读一次，只朗读当前主译文。计时先结束时等待当前 revision
的匹配译文，翻译先完成时则等到停顿计时结束。新候选、高亮变化、候选结束、
手动朗读、关闭自动朗读、安全输入、切换输入法或停止监控都会取消待执行任务；
新候选
还会停止正在播放的自动语音，但停止自动语音不会打断用户手动触发的朗读。
保存插入或朗读触发键前，会临时注册该修饰键对应的数字 `1–9`；任一组合已被其他
全局热键占用时拒绝保存。此检测不能覆盖宿主 App 菜单、网页或 Electron 内部定义的
局部快捷键；HUD 有效期间 Glint 的全局热键可以暂时覆盖这些局部快捷键。
白名单只包含 Control、Option、Command、Shift 和 Caps Lock，允许组合使用。
录制仅在设置控件获得焦点时处理按键，不安装全局键盘监听。
存在有效译文时，Glint 只按当前已发布选项数量动态注册
“触发修饰键 + 数字”热键，两种模式都按用户上限注册 `1–N`。未显示或未发布
的序号不会注册，也不会触发插入。
“释义插入”触发键为空时，不注册任何数字选择热键。
触发键只接受当前 revision；候选变化、Secure Input 或监控停止都会立即撤销。
“一栏”模式按候选序号发布整行可见候选的首选翻译；任一 `触发键 + 数字`
都插入该序号对应的译文，不要求该候选当前处于高亮状态。

未知输入法的 Profile、资源上限和失败恢复见
[通用输入法与候选运行规则](GENERIC-INPUT-METHOD-ADAPTATION.md)。AX 结构、性能和验收
边界见 [AX Candidate Validation](AX-CANDIDATE-VALIDATION.md)。

鼠须管不暴露候选级 AX 语义，只能通过随 App 提供的 Rime Lua filter、本地中继
和用户专属 Unix Domain Socket 获取候选。安装器只处理已启用且已编译的方案，
并以事务化安装、备份和回滚保护用户配置。详见
[鼠须管候选桥接说明](SQUIRREL-CANDIDATE-BRIDGE.md)。

## 8. 候选读取与监控

- `MonitoringController` 是单一 actor 轮询循环；TCC 状态检查最多每秒一次。
- `CandidateReaderRouter` 只使用标准候选、显式 reader 和已验证 Profile，不扫描
  普通宿主 App 的 AX 列表。
- 轮询、候选停留、HUD 生命周期、Profile 恢复和 AX 资源上限以
  [通用输入法与候选运行规则](GENERIC-INPUT-METHOD-ADAPTATION.md)为唯一规范来源；具体
  AX 结构、性能和验证证据见 [AX Candidate Validation](AX-CANDIDATE-VALIDATION.md)。

## 9. 并发与状态

- `MonitoringController` 串行化输入源、焦点、候选、停留和翻译任务状态。
- `MonitoringSession` 串行化 start/stop 意图，并长期持有事件流。
- 插入选项和快捷键只在存在有效译文时存在；不轮询或保存普通键盘输入。
- 朗读快捷键与插入快捷键使用独立 Carbon 命名空间，只在当前 offer 有效时注册。
  `TranslationSpeechController` 保持在 `@MainActor`；新朗读会停止旧语音，
  切换输入法、安全输入或停止监控时立即停止，候选提交后允许短语音自然完成。
- `TranslationAutoSpeechScheduler` 保持在 `@MainActor`，只保存当前 revision、
  当前行内选择和已发布译文映射；不读取输入正文，不保存朗读历史。
- `AppDelegate` 只在 session 报告 running 后把 UI 置为已开启。
- `TranslationRuntime` 和 `TranslationMemo` 串行化模型加载、推理和请求合并。
- `TranslationRuntime` 不读取 `UserDefaults`；当前模型、方向和切换事务由 App 层协调器提供。
- `MainWindowModel` 为语言、模型、启动准备和系统语言包操作保存请求代次。异步完成后
  只允许当前代次更新 readiness、可用性、模型或状态文案；连续切换回同一语言时也不能
  复用旧完成结果。
- 系统语言包准备按方向和准备代次隔离。切换到新方向后，旧准备结果不得发布可用性，
  新方向可以在旧系统会话收尾期间开始自己的准备。
- `PluginManager`、目录服务和本地导入服务以 actor 隔离文件操作。
- `MainWindowModel` 和 `HUDController` 保持在 `@MainActor`。
- `MainWindowModel` 是设置窗口范围内唯一的可观察协调状态；下载器、安装事务和
  翻译运行时仍由独立模块执行。`GlintUI` 对 `GlintPlugins` 的依赖仅用于 manifest、
  市场摘要、进度和生命周期适配，不在视图层直接访问 URLSession、下载文件或数据库。
- 候选 revision 变化时取消旧翻译；只允许当前 revision 更新 HUD。
- 取消是正常的任务生命周期事件，不写入翻译运行时失败状态；候选持续停留时，
  可重试的翻译失败会在同一 revision 上按递增间隔有限重试，正常无结果不重试。
- HUD 首次入场动画必须有代次校验的超时兜底，任何动画完成回调缺失都不能让后续
  结果永久停留在等待状态。
- 监控结果流是 HUD 是否可展示的权威来源；不得再用可能滞后的可观察开关状态二次过滤，
  否则语言切换期间会丢弃已经生成的译文。
- 候选、翻译结果和输入历史不落盘；精确结果缓存只在内存中使用。
- 翻译缓存配置 token 必须包含字典路由代次；路由重载完成后更新代次，避免旧路由
  结果在新配置下继续命中。
- 系统朗读只消费当前目标语言译文，不读取输入正文，不保存音频或朗读历史。

## 10. 插件与模型

- manifest 是插件唯一入口，支持 `dictionary` 与 `translation`。
- 固定 runtime：
  - `cedict-sqlite`、`ecdict-rank`、`sqlite-v1`；
  - `ctranslate2-data` 仅用于在线 OPUS-MT；
  - `mlx` 用于可选翻译模型。
- CC-CEDICT、ECDICT 随 App 提供，不允许卸载。CC-CEDICT 与 ECDICT
  可把经过校验的更新安装到 Application Support 的同 ID 数据目录，加载失败时
  回退 bundled 基线。
- OPUS-MT 不在 App 内。用户下载后安装到 Application Support，并可切换到
  Apple Translation 后卸载。在线包只能携带模型数据，运行时始终来自签名 App。
- CC-CEDICT 仅允许用户手动从 MDBG 官方地址检查更新。更新器使用 HEAD 条件请求、
  同日 ETag 变化检测、gzip 流式解析、schema/数量/完整性校验和可回滚的原子插件
  安装；取消或失败不会替换当前可用词典。
- ECDICT 仅允许用户手动检查更新。更新器读取 GitHub 的 `ecdict.csv` 提交 Atom
  源检测 revision，下载固定 revision 的官方代码归档，流式解压并校验 CSV 结构，
  随后重建排序 SQLite 并执行同样的数量、完整性和可回滚安装校验。
- CC-CEDICT 与 ECDICT 的发布资源更新和 App 内更新共用 `GlintDictionary` 中的
  Swift 构建器。
- 可更新能力由 manifest 的 `coreUpdateKind` 声明，设置页与服务分发不再各自维护
  词典 ID 白名单。核心词典更新在 App 层全局串行，避免多个安装事务竞争。
- OPUS-MT 由 `scripts/prepare_opus_model.sh` 按固定 revision 转换并校验，
  由 `scripts/package_opus_model_data.sh` 生成固定 SHA256 的在线数据包。
  权重不进入 Git 或 App，运行库由 `runtime-lock.json` 固定。
- 可选 MLX 模型优先国内镜像，失败后回退官方源；下载、校验和安装阶段不重叠。
- Hugging Face 镜像顺序、URL 会话和远程地址白名单由单一策略统一提供；模型快照
  下载按来源选择、单文件下载、磁盘检查、进度上报和 SHA256 校验拆分。
- 模型和远程插件包在 `plugins/.downloads` 下按资源和 revision 隔离暂存。网络
  中断、App 退出或镜像失败后保留已完成文件与 `.glint-part`，下次安装使用
  HTTP `Range` 和 `Content-Range` 从已有字节继续；服务器忽略范围请求时截断并
  从头覆盖当前文件。成功安装后清理对应暂存，卸载时清理该资源的全部下载缓存，
  超过 7 天的旧 revision 暂存在下次安装时回收。
- 用户显式取消安装属于终止操作：取消任务完成退出后必须删除该插件的全部下载
  暂存。只有网络错误、镜像失败、进程退出等非显式取消才保留断点用于后续续传。
- 断点暂存只作为未验证输入；完成文件仍需通过大小和 SHA256 校验后才能进入原子
  安装，失败或被判定损坏的文件会删除并在后续重试重新下载。
- MLX 模型按 profile 使用官方输入协议和解码参数：Hy-MT2 使用单条 user 翻译
  模板与官方采样参数，Index-Translate 使用贪心解码并关闭 thinking，Qwen 使用
  system/user 分离。未知导入模型只发送原文；短输入出现指令回显时静默回退词典。
- 市场模型首先用仓库名、`base_model` 元数据和已知 profile 识别模型族。未知
  MLX 模型安装后依次探测直接原文、翻译指令和 system 指令，使用短词输出、语言、
  长度和指令回显检查选择协议，并把结果按目标语言写入模型目录内的隐藏文件
  `.glint-translation-adapter-<target>.json`。模型目录升级替换时缓存随之失效并重新探测。
- 翻译模型更新的检查结果和检查时间按模型持久化。进入“翻译模型”页面只读取
  缓存，不自动联网；App 启动后仅自动检查当前模型，成功冷却 6 小时、失败冷却
  15 分钟。行内“检查更新”由用户主动触发，并绕过冷却。
- 模型市场直接查询 Hugging Face / 国内镜像的上游仓库，不需要维护远端目录服务。
  搜索只负责发现；下载前读取 `config.json`、文件清单和 tokenizer 信息，并检查
  当前 MLX runtime 是否支持该 `model_type`。
- 空查询浏览上游翻译分类；主动搜索覆盖全部 MLX 模型，不因用途标签或内存估算
  隐藏结果，也不根据搜索元数据显示兼容结论。点击安装后才对固定 revision 执行
  架构、文件、tokenizer 和内存检查，并显示确定原因。
- 安装前检查通过后先展示模型架构、参数规模、量化精度、精确下载大小、预计运行
  内存、许可证和 revision；用户确认后才开始下载。
- 市场新模型下载后会在提交安装前加载并执行一次短句翻译；失败时卸载新模型并
  恢复原模型，成功时保持在原有模型选择上。
- 已安装模型通过上游 commit SHA 检查更新，不使用手工版本号判断。市场安装和更新
  都固定具体 revision；带 revision 的快照不读取可变化的 ModelScope `master`。
- 插件升级使用持久化事务；未完成激活的升级在下次启动时回滚。
- 不支持用户添加的远程翻译接口，候选与译文只进入本地受支持运行时。

## 11. 持久化、构建与测试

- 词典为只读 SQLite；模型为本地目录；偏好保存到 UserDefaults/JSON。
- 不保存候选文本、译文、输入历史、剪贴板或窗口标题。
- 译文插入不使用剪贴板，不读取输入框正文；仅使用选区范围、组合状态和宿主 PID
  判断是否允许写入。
- 推理阶段不联网；只有用户主动下载或更新插件、或检查 App 更新时使用
  URLSession。App 启动约 30 秒后后台检查一次，成功或失败均记录尝试时间，
  24 小时内不重复；自动检查失败保持静默，手动检查绕过冷却并在失败时显示结果。
  菜单栏、“概览”和“关于”页共享同一更新状态；App 更新检查只读取 GitHub
  Latest Release 的版本和发布页地址，不下载或替换 App。
- App target 只复制五个运行时核心资源，不从 `Resources` 整目录复制。
- Xcode workspace 使用本地 Swift packages；构建、测试和运行统一走 `scripts/`。
- 单元测试覆盖路由、候选分类、词典排序、插件状态、缓存和偏好边界。
- 集成测试使用 AX snapshot、frame 和 mock runtime 验证监控、HUD 和生命周期。
- Release 前运行完整测试、Release arm64 构建和分发校验。

## 12. 架构决策

- ADR-0001：不替换输入法，使用候选读取 + HUD。
- ADR-0002：Swift 6、AppKit 生命周期、SwiftUI 内容。
- ADR-0003：插件作为数据，固定 runtime adapter。
- ADR-0004：菜单栏、主窗口和单一非激活 HUD panel。
- ADR-0005：先完成本地评测，再接入生产推理运行时。
- ADR-0006：不持久化候选文本和翻译结果。
- ADR-0007：目标语言全局单选，当前开放英语、日语、西班牙语、法语、德语和俄语。
- ADR-0008：方向作为显式请求值贯穿路由、运行时和缓存。
- ADR-0009：模型/词典能力由显式方向声明，不按模型名称推断语言支持。
- ADR-0010：语言切换由可测试的 App 协调器串行化，失败不回退旧语言。
