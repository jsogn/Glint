# Glint AX Candidate Validation

- 状态：现行
- 最近校准：2026-12-31
- 验证环境：Apple M4 Pro、48GB、macOS 27.2.1（26B131）

本文记录 Glint 使用的公开 Accessibility 候选结构、兼容边界和验证证据。候选
运行规则、Profile、缓存和资源上限统一由
[通用输入法与候选运行规则](GENERIC-INPUT-METHOD-ADAPTATION.md)定义。

## 结论

Glint 通过 Accessibility 读取当前输入法候选，不使用截图、OCR 或键盘监听。
该方案可覆盖宿主 App 标准候选、独立输入法进程和不同候选实现，但 AX 节点层级
不属于 Apple 文档化稳定契约，输入法升级后仍需回归。

| 结构 | 高亮来源 | 使用方 |
| --- | --- | --- |
| 宿主 `InputMethodCandidateList` | 父列表 `AXSelectedChildren` | Apple 拼音 |
| 独立分组文本项 | 候选项容器 `AXSelected` | 通用 Profile |
| 独立分组集合 | 父 `AXCollectionList` 的 `AXSelectedChildren` | 通用 `isolatedSelectedChildGroups` |
| 独立文字样式 | 唯一高亮数字组的前景亮度 | 微信显式 reader |
| 独立匿名 `AXList` | 无高亮语义，首候选降级 | 搜狗显式 reader |

单行候选、展开布局、HUD 生命周期和故障恢复的规范见
[通用输入法与候选运行规则](GENERIC-INPUT-METHOD-ADAPTATION.md)；本页只记录结构
证据和验证结果。

## 已确认结构

### Apple 拼音

候选位于宿主 App 的 AX 窗口树，而不是只在 `SCIM_Extension` 进程中：

```text
TextEdit AXWindow / AXDialog
└─ AXList  AXIdentifier = InputMethodCandidateList
   ├─ AXButton  AXTitle = 你   ← AXSelectedChildren
   ├─ AXButton  AXTitle = 尼
   ├─ AXButton  AXTitle = 泥
   └─ ...
```

- 候选文字通常位于 `AXTitle`，`AXValue` 为空。
- 候选自身的 `AXSelected` 不可用于判断高亮。
- 当前候选由父列表的 `AXSelectedChildren` 给出。
- 候选 `AXFrame` 提供屏幕位置；方向键切换后 frame 同步移动。
- 候选 item frame 包含上下各约 `2.5pt` 的视觉装饰留白。专属 reader 只将
  派生纵向边界向内校准，原始 frame 不修改，用户设置的 HUD 间距从可见候选行
  边界开始计算。
- 组合结束后候选列表消失。Escape、提交、失焦和切换输入源均会结束会话。

TextEdit、Safari 和 Chrome 已完成代表性验证。Safari/WebKit 与
Electron/Chromium 的合成键盘事件可能直接写入正文而不建立输入法组合会话，
不能以自动化未出现候选推断真实输入失败；这些宿主必须用人工键入完成候选验收。

### 独立输入法进程

- 讯飞候选位于独立 `AXWindow/AXSystemDialog`，其结构由通用
  `isolatedSelectedChildGroups` Profile 读取。候选集合是 `AXList/AXCollectionList`，
  父列表 `AXSelectedChildren` 直接指向当前候选组；每个候选组由覆盖按钮和
  `AXStaticText.value` 组成。方向键切换后选中组与 frame 同步变化，Profile 只使用
  该原生高亮语义，不退回首候选。讯飞路由保留已知输入源提示，因此首次组合输入
  无需等待后台 Profile 探测。
- 微信候选由独立 `AXWindow` 暴露，没有原生 `AXSelected`。数字和文字的前景亮度
  随高亮变化，唯一更亮的数字组用于定位当前候选；无法判断时退回首候选。
- 搜狗候选位于匿名 `AXList`，文字和 frame 可读取，但没有可用的当前高亮语义。
  默认选中模式使用首候选并返回 `selectionIsExact=false`，不伪造高亮。
- 豆包使用“候选项容器 + 数字序号 + 文字”结构，容器自身提供 `AXSelected`；
  容器 frame 用于候选定位，内部文字 frame 不作为选中依据。
- 独立候选窗口和匿名列表只从当前 TIS 输入源对应的输入法进程读取，不扫描普通
  宿主 App 的 `AXList`。

## 性能与稳定性

以下数据用于识别数量级，不作为所有设备或版本的固定 SLA。

| 场景 | 结果 |
| --- | --- |
| Apple 热路径，Release | p50 `0.37–0.40ms`，p95 `1.15–1.76ms` |
| Apple 首次发现 | 约 `35–94ms` |
| Apple 无候选扫描 | 约 `12–24ms` |
| 豆包冷读取 | 约 `45.7–47.9ms` |
| 豆包热读取，选中 | p50 `4.156ms`，p95 `13.159ms` |
| 豆包热读取，整行 | p50 `4.428ms`，p95 `8.106ms` |
| 稳定候选 CPU | Glint 约 `1.3%`，豆包约 `1.2%` |

AX 调用偶发出现数百毫秒长尾，极端样本曾超过 3 秒，因此不能将 AX 读取描述为
始终零延迟。组合状态门控、单次消息超时、总读取预算和低频稳定轮询用于控制影响。

2026-10-26 豆包异常注入验证：

- 候选显示期间暂停输入法 1 秒，恢复后读取与 HUD 更新正常。
- 终止输入法后旧 HUD 关闭；服务以新 PID 重启后约 `9.2ms` 恢复读取。
- 展开为 6 行、35 个子项时旧 HUD 立即隐藏；收起后恢复翻译。
- 设置页将候选停留从 `80ms` 改为 `300ms` 后实测约 `312ms`，恢复后约 `94ms`，
  确认偏好实时进入运行链路。

2026-10-30 输入法升级回归：

- 豆包 `1.0.3-1` 在用户真机升级后通过候选读取与翻译验收。
- 输入法版本变化时保留旧 Profile 作为临时回退，同时安排一次后台重验证；
  持续成功读取不会取消或反复作废该验证。
- 专用 reader 明确返回候选结束时不再执行通用二次扫描；结构失配和不可用等
  可恢复状态仍保留 universal fallback。

## 已验证范围

- Apple 拼音：TextEdit、Safari、Chrome 的候选、方向键和组合结束。
- 豆包输入法 1.0.2：TextEdit、Safari、Chrome、候选展开/收起和进程重启。
- 豆包输入法 1.0.3-1：输入法升级后候选读取与翻译通过。
- 微信输入法 `3.0.0`：用户完成宿主人工键入验收。
- 讯飞输入法 `1.1.1010`：TextEdit 中的候选读取、左右方向键切换、Escape、
  提交、候选展开、输入源切换和输入法进程重启通过；读取到 6 个单行候选，选中
  索引与分组 frame 同步变化。正式监控链路中 HUD 随选中候选移动，展开多行、
  提交、切换输入源或进程退出后关闭，服务重启后恢复；独立 Profile 探测返回
  `isolatedSelectedChildGroups`。启用 Secure Input 后，即使独立探针仍能读取
  候选栏，Glint HUD 仍保持关闭。
- 微信 App `4.1.15 (270115)`，Apple 拼音与微信输入法 `3.0.0`：聚焦聊天输入区
  后会暴露 `chat_input_field` / `AXTextArea` 及其控件 frame，统一的目标 PID
  插入路径已完成真实运行验证。候选栏显示时，输入区字符数和 `AXValue` 为空、没有
  `AXTextInputMarkedRange`，`AXBoundsForRange` 没有有效光标，
  `AXRangeForPosition` 在拼音行返回 `nil`；候选列表只提供候选项及候选窗 frame。
  `AXTextArea.frame` 仍可用于判断输入区与候选栏的相对方位。候选栏位于输入区
  上方时按两者已同时翻转处理，HUD 在候选栏上方沿用候选栏对齐且不避让字母；
  候选栏未翻转而底部空间不足、被迫上移时，精确字母位置不可用，只能使用候选窗
  的完整 frame 做尾端避让，候选栏比 HUD 窄时再改为垂直净空。
- 搜狗拼音：独立匿名候选列表的文字和位置读取；无高亮项时按能力降级。
- 候选会话支持 Escape、提交、失焦、输入源切换和多行展开关闭。
- 2026-10-26 发布快照：GlintMac 124 项测试、完整 `./scripts/test.sh`、
  Debug/Release arm64 构建和单实例 readiness 启动均通过。
- 2026-10-30 0.6.0 候选读取回归：GlintMac 288 项、其余产品包 310 项、
  Python 31 项和 Rime Lua 测试通过；Debug arm64 构建和单实例 readiness 启动通过。
- 2026-11-17 讯飞支持回归：GlintMac 348 项、GlintCore 122 项及完整
  `./scripts/test.sh` 通过；Debug arm64 构建和单实例 readiness 启动通过。

## 已知边界

- `InputMethodCandidateList` 和输入法内部 AX 结构都可能随系统或输入法升级变化。
- 微信输入法 `3.0.5 (711)` 默认启用优化候选渲染器，单行候选视图默认不向
  Accessibility 暴露候选文本，候选窗只包含 `AXButton` 与 `AXImage`；相关
  无障碍和渲染开关由微信输入法远程配置管理，配置刷新会移除本地覆盖。Glint
  不写入微信输入法私有存储，不终止或重启其进程；候选结构不可用时静默跳过。
- 译文插入使用定向 HID 事件，不依赖宿主暴露文本输入 AX 节点；少数自绘、游戏或
  受限输入架构可能忽略合成事件，这是应用事件处理差异，不要求用户手动配置。
- VS Code 仍需人工输入完成完整验收；飞书、Word、多显示器、全屏和不同缩放比例
  尚未形成完整矩阵。
- 第三方输入法皮肤可能增加透明或装饰区域。搜狗默认皮肤固定保留上下 `8pt`
  透明边距，其他皮肤由用户 HUD 间距兜底。
- 飞书和部分 Chromium/Electron App 的 `AXEnhancedUserInterface` 状态会影响
  可见 AX 树。写入后必须回读；返回值 `-25208` 不能单独作为失败结论。
- 宿主进程状态使用“PID + Bundle ID + 启动时间 + 可执行路径”识别，避免 PID
  复用后继承旧缓存。
- 分组文本项缓存热路径验证进程会话、窗口归属、父链、子节点数量和候选项身份；
  任意不一致时重新发现，不使用无验证的长期节点缓存。

验证工具的构建和运行方式见
[Tools/AXCandidateLab/README.md](../Tools/AXCandidateLab/README.md)。
