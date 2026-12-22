# Glint Model Evaluation

- 最近核对：2026-10-30
- 用例：`Resources/Evaluation/dictionary-benchmark.json` 中 `phrase` 与 `model`
  类别，共 13 条
- 工具：`Tools/GlintEval` 的 `TranslationCompare`
- 已评测方向：`zh-Hans → en`、`zh-Hans → ja`；西班牙语、法语、德语和俄语当前由
  Apple Translation 提供默认模型路径，发布前需补充对应质量评测

## 本次结果

测试使用同一 OPUS-MT int8 数据和本机已安装的 Hy-MT2 1.8B 4-bit。质量字段来自工具
对单个参考译文的精确率和 token F1；同义表达不会被完整计入，因此只能用于横向
比较，不等同于产品准确率。

| 模型 | Exact | Token F1 | p95 |
| --- | ---: | ---: | ---: |
| OPUS-MT int8 | 53.8% | 69.1% | 35.6 ms |
| Hy-MT2 1.8B 4-bit | 76.9% | 86.2% | 113.9 ms |

两条模型路径都能正确处理大多数问候语和完整短句。Hy-MT2 对“复盘”输出
`Review`；OPUS-MT 输出 `Duplicate`，仍是模型路径的已知语义缺口。

## Apple Translation 对照

苹果系统翻译通过公开 `Translation` 框架和 SwiftUI `translationTask`
调用。评测在同一进程、同一批 150 条用例上依次执行系统翻译与 OPUS-MT，
先做一轮不计时的首次调用和全量预热，再执行 3 轮计时。主机为
macOS 26.6.2 arm64，系统语言包已完成安装。

质量使用现有规则：只比较首选译文，转成小写并移除标点和空白后，命中任一
可接受参考即记为 Top-1。该规则偏低，因为部分自然同义表达不计分。

| 引擎 | Top-1 | 缺失 | p50 | p95 | 首次调用 | 加载/准备 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Apple Translation | 121/150（80.7%） | 0 | 18.8 ms | 27.1 ms | 110.4 ms | 4.2 ms |
| OPUS-MT int8 | 100/150（66.7%） | 0 | 13.8 ms | 26.6 ms | 22.5 ms | 77.6 ms |

按 Glint 的候选分类：

| 候选类型 | Apple Translation | OPUS-MT |
| --- | ---: | ---: |
| phrase | 112/139 | 94/139 |
| sentence | 9/11 | 6/11 |
| 合计 | 121/150 | 100/150 |

苹果翻译的优势主要出现在自然短语和完整短句。例如：

- “弹幕”：`Bullet screen`，OPUS-MT 为 `The curtain.`
- “需要”：`Need`，OPUS-MT 为 `Yes.`
- “今天天气不错”：`The weather is nice today.`，OPUS-MT 为
  `It's a nice day.`
- “请打开文件”：`Please open the file.`，OPUS-MT 为
  `Open file, please.`

OPUS-MT 在部分技术词和常见词上更准确，例如“用户”输出 `User`，苹果输出
`Consumer`；“默认”输出 `Default`，苹果输出 `Tacitly approve`；“内存”
输出 `Memory`，苹果输出 `Internal storage`。因此系统翻译不能直接取代
词典，也不适合无条件取代所有模型输入。

首次运行语言包尚未安装时，系统状态为 `supported`，
`prepareTranslation()` 会进入可见下载流程；本次准备调用耗时约 26.9 秒，
实际总等待还取决于用户确认、网络和后台下载。语言包安装后再次启动的
准备耗时为 4.5 毫秒。稳定推理没有明显的速度优势，但 p95 与 OPUS-MT
基本持平。

关闭系统下载窗口不代表下载已经终止。Glint 将这种情况显示为“安装未完成”，
再次点击时使用新的 `TranslationSession` 重新发起准备；后台安装完成会通过
`LanguageAvailability` 自动转为已安装状态。

结论：苹果系统翻译值得作为“已安装语言包时的短语/短句优先来源”，失败后
由现有路由回退词典，不自动切换到 OPUS-MT；普通词和技术术语继续词典优先。
苹果系统翻译现为默认翻译模型；OPUS-MT 作为可选在线模型保留，可随时卸载。

重新生成对照报告：

```bash
./scripts/run_apple_translation_compare.sh
```

报告写入 `build/apple-translation-benchmark.json`。首次运行需要在系统弹窗中
确认下载中文和英文语言包。

## 路由结论

- “智能融合”并行使用模型与词典结果，以精确候选共识提高排序质量；用户仍可
  明确选择“词典优先”或“模型优先”覆盖融合结果。
- 完整句子优先使用模型，模型失败后回退词典；“词典优先”不会让普通词典释义
  覆盖完整的自然语言翻译。
- 单词和短中文术语仍优先使用毫秒级词典。
- Hy-MT2 和 Index-Translate 使用各自官方翻译模板，不附加通用风格指令；
  Qwen3 使用 system/user 分离的非 thinking 模式；未知模型默认只发送原文。
- Hy-MT2 使用官方采样参数，Index-Translate 使用贪心解码；通用模型不能共用
  一套解码参数。
- 短输入的模型结果如果与翻译指令高度重合，按无效结果丢弃并回退词典。
- 未知市场或本地模型的安装验证会依次尝试直接原文、翻译指令和 system 指令，
  只有通过固定短词探测的协议才会被保存并用于后续请求。
- 2–4 字短语在词典优先级高时保留词典结果；需要更高质量时由用户选择“模型优先”。
- 模型只在候选停留后执行，快速连续输入不会启动模型。

### 多语种方向

Apple Translation 的系统语言包状态必须按方向独立检查。当前开发主机
（macOS 26.6.2 arm64）实测：

```text
zh-Hans → en: installed
zh-Hans → ja: installed
```

macOS 26.6.2 已完成中文与日语语言资源下载。安装完成后：

- 165 条用例 × 3 轮
- 失败轮次 0、缺失结果 0、禁用输出 0
- p50 31.146ms、p95 36.523ms
- 精确命中 105/165；其中高频词 54/64、短句 36/83、技术词 15/18
- 165 条输出均为单行、非空、最长 23 个字符，不含英文回退、模型控制标记或换行，
  全部满足现有 HUD 显示门控

精确命中率低估了同义表达覆盖，但单词仍存在上下文歧义。例如“来”会输出
`来てください`，“注意”会输出 `ご注意ください`；这是模型对命令语气的选择，
不是错语言或空结果。未加载对应词典插件时，非英语目标坚持模型-only，不通过内置
英语词典强行覆盖这类表达。
高保真策略与默认策略在同一批用例上输出完全一致，因此不增加策略分支。

中日评测集位于 `Resources/Evaluation/japanese-translation-benchmark.json`，
共 165 条，其中 64 条高频词，覆盖单词、短语、短句、技术表达和日常表达。运行：

```bash
GLINT_APPLE_TRANSLATION_DIRECTION=zh-ja \
GLINT_APPLE_TRANSLATION_CASES="$PWD/Resources/Evaluation/japanese-translation-benchmark.json" \
./scripts/run_apple_translation_compare.sh
```

日语方向不加载中英 OPUS-MT 作为对照。评测报告按实际输出、语义可接受度和禁用
输出命中率判断质量，不能只看精确字符串 Top-1。发布前仍需由具备日语能力的中文
母语者复核单词语境，并在 macOS 15 真机完成语言包安装与切换矩阵。

西班牙语、法语、德语和俄语各准备了 30 条冒烟语料，覆盖常用词、技术词和完整
短句。它们用于语言包安装后的方向、单行输出和基本语义校验，不等同于发布级质量
评测。安装对应 Apple 语言包后逐项运行：

```bash
GLINT_APPLE_TRANSLATION_DIRECTION=zh-es \
GLINT_APPLE_TRANSLATION_CASES="$PWD/Resources/Evaluation/spanish-translation-smoke.json" \
GLINT_APPLE_TRANSLATION_OUTPUT="$PWD/build/apple-translation-es.json" \
./scripts/run_apple_translation_compare.sh

GLINT_APPLE_TRANSLATION_DIRECTION=zh-fr \
GLINT_APPLE_TRANSLATION_CASES="$PWD/Resources/Evaluation/french-translation-smoke.json" \
GLINT_APPLE_TRANSLATION_OUTPUT="$PWD/build/apple-translation-fr.json" \
./scripts/run_apple_translation_compare.sh

GLINT_APPLE_TRANSLATION_DIRECTION=zh-de \
GLINT_APPLE_TRANSLATION_CASES="$PWD/Resources/Evaluation/german-translation-smoke.json" \
GLINT_APPLE_TRANSLATION_OUTPUT="$PWD/build/apple-translation-de.json" \
./scripts/run_apple_translation_compare.sh

GLINT_APPLE_TRANSLATION_DIRECTION=zh-ru \
GLINT_APPLE_TRANSLATION_CASES="$PWD/Resources/Evaluation/russian-translation-smoke.json" \
GLINT_APPLE_TRANSLATION_OUTPUT="$PWD/build/apple-translation-ru.json" \
./scripts/run_apple_translation_compare.sh
```

## 模式对照

- 用例：模式专项用例与词典回归用例合并去重后共 150 条
- 模型：OPUS-MT int8、Hy-MT2 1.8B 4-bit

```bash
swift build \
  --package-path Tools/GlintEval \
  --product TranslationModeCompare

GLINT_CT2_LIBRARY="$PWD/Resources/CTranslate2Runtime/bin/libglintct2.dylib" \
  Tools/GlintEval/.build/debug/TranslationModeCompare \
  --output build/translation-mode-benchmark.json
```

| 模型 | 模式 | Top-1 | Top-3 | p95 |
| --- | --- | ---: | ---: | ---: |
| OPUS-MT | 智能融合 | 143/150 | 144/150 | 31.7 ms |
| OPUS-MT | 词典优先 | 144/150 | 144/150 | 31.4 ms |
| OPUS-MT | 模型优先 | 100/150 | 144/150 | 33.1 ms |
| Hy-MT2 | 智能融合 | 149/150 | 150/150 | 132.8 ms |
| Hy-MT2 | 词典优先 | 149/150 | 149/150 | 133.0 ms |
| Hy-MT2 | 模型优先 | 138/150 | 150/150 | 132.5 ms |

智能融合保留严格模式的语义，同时避免无词典支持的模型词语无条件压过多个词典
候选。切换模型仍会改变融合结果，例如“关于”在 OPUS-MT 下为 `about`，在
Hy-MT2 下为 `concerning`；“设置”分别为 `set` 和 `set up`。

由于词典优先在 Top-1 上仍略优且不需要为普通短词等待模型，默认模式保持
“词典优先”。智能融合作为需要模型参与排序时的可选模式；模型优先和词典优先
继续提供严格的显式覆盖语义。
