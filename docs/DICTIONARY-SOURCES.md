# Glint Dictionary Sources

- 最近核对：2026-12-25
- 目标：筛选可用于离线安装的词典来源
- 判断标准：中文-英文覆盖、许可证、数据格式、质量、可再分发性
- 目标语言边界：内置词典仅提供中译英。可选词典可声明 Glint 已支持的其他目标语言。

## sqlite-v1

可选词典沿用插件目录中的 `manifest.json` 和 `dictionary.sqlite3`。
以下是中译法、中译德共用一个数据库时的配置片段。

```json
{
  "runtime": "sqlite-v1",
  "translationTargets": ["fr", "de"],
  "role": "fallback",
  "priority": 10
}
```

- `entries` 表需要 `source`、`target`、`frequency`、`source_order`、`source_lang`
  和 `target_lang`。源语言为 `zh-Hans`，目标语言代码须与配置一致。
  旧词典未声明 `translationTargets` 时只支持英语。模型的默认语言范围保持不变。
- 安装时，目录与压缩包可分别提供 `translationTargets`、`role`、`priority`。
  同一字段只在一处声明时保留该值，两处声明冲突时取消安装并保留原词典。
  目标语言按集合比较，顺序不影响匹配。下载地址、版本和校验值仍以目录为准。
- `authoritative` 合并主要来源的命中结果。没有命中时，依次查询 `fallback`
  来源，取第一个有效结果。可选词典默认使用 `fallback`。
- 同类来源按 `priority` 从小到大查询，相同时按插件 ID 排序。省略时沿用目录顺序。
  优先级决定查询顺序。主词典合并后按译文得分排序，同分按文本排序。
  沿用原有评分规则，`priority` 从 10 起不再提供额外加分。
- 内置 CC-CEDICT 与 ECDICT 继续使用原有英语引擎。同 ID 更新只替换方向匹配的
  词典数据，保留内置的角色与优先级。

## 已接入

### CEDICT 西语词典（可选）

[CEDICT Translations](https://github.com/jmjm93/cedict-translations) 将 CC-CEDICT
的英文释义机器翻译为西班牙语，未经逐条人工校对。数据及转换后的 SQLite 沿用
CC BY-SA 4.0。固定版本、源文件摘要及归属声明见
[`Tools/DictionaryLab/cedict-es`](../Tools/DictionaryLab/cedict-es)。

插件使用 `sqlite-v1`，只声明中译西。已登记到插件目录，可在“插件与模型”的词典列表安装或卸载。
不随 App 内置，未安装时中译西继续使用模型。安装后沿用用户的翻译偏好和原有回退流程。

#### 构建与验证

在仓库根目录运行，使用 Python 3 标准库。已有固定版本的源文件时可加
`--input /path/to/cedict_es.u8` 离线构建。

```bash
python3 Tools/DictionaryLab/build_spanish_dictionary.py
zsh scripts/test_python_tools.sh
swift test --package-path Packages/GlintPlugins --filter testOptionalSpanishArchive
```

构建时校验源文件 SHA-256、语言、许可和词条数，为简繁词形建立查询记录。
转换器按 `/` 保留义项组，逐项去重。Glint 读取后再展开组内的 `;`，同一组的多个译法只占用一个查询名额。

- 去除用法注释时保留否定词。公式和词尾中紧连的括号改用全角，避免显示时被当成注释删除。
- 只移除拉丁专名后重复的中文名及注音，跳过缺少独立译文的引用。
- 无其他释义且词条没有 `fig.` 标注时，才采用可独立展示的简短 `lit.` 直译。

产物写入 `build/cedict-es/`。ZIP 内含清单、数据库、来源记录、许可证和变更说明。
`provenance.json` 记录源文件与数据库的摘要，安装时按目录中的 SHA-256 校验整个 ZIP。
开发时可将 `GLINT_PLUGIN_CATALOG_URL` 指向本机 `catalog.json` 的绝对 `file://` URL。

安装测试优先使用已构建的完整包。干净检出时（包括 CI）会用 Python 测试中的小样本
在临时目录离线打包，再用正式安装器和词典路由验证安装、多释义、语言隔离及卸载。
发布前请用完整词表重新构建并运行上述测试，按[词典发布流程](RELEASE-PLAN.md#可选词典发布)上架。

### CC-CEDICT

- 来源：[CC-CEDICT](https://cc-cedict.org/)
- 许可证：CC BY-SA
- 角色：中文词和短语的基础开放词典
- 状态：已内置；生产 schema-v3 使用 `terms` 与 `senses` 两张
  `WITHOUT ROWID` 表保留 125,331 个原始词条、203,301 条简繁查询映射和
  199,703 个义项。拼音不参与 Glint 展示或查询，因此不进入生产数据库
- 候选清洗：以引号开头的词条只提取引号内的头词，并丢弃逗号后的解释性
  定义；引号内的逗号保持不变
- 展示门控：超过 48 字符或 8 个英文词、或包含明确解释句式的候选不进入 HUD。
  CC-CEDICT 只有解释性 gloss 时视为未命中，继续按 ECDICT 和
  本地模型回退；不按普通逗号拆分专名或并列短语
- 更新：用户可在“插件与模型”中手动检查；App 从 MDBG 官方地址下载，在本地构建
  SQLite 并校验后原子安装，失败时继续使用内置版本

```bash
swift run --package-path Packages/GlintDictionary glint-dictionary-builder cedict \
  --input /tmp/cedict_1_0_ts_utf-8_mdbg.txt.gz \
  --output Resources/Plugins/dict-cedict/cedict.sqlite3
```

解析和数据库生成只有 Swift 一份实现。

### ECDICT

- 来源：[ECDICT](https://github.com/skywind3000/ECDICT)
- 许可证：MIT
- 角色：英语词频和义项排序补充
- 状态：已内置；作为词频、Collins、Oxford 和考试标签排序层，同时可把
  CC-CEDICT 的多词释义拆成更高频的英文头词候选。权威结果少于三项时，允许带
  考试标签的 ECDICT 词作为低优先级补充；无标签词和独立回退结果不会覆盖权威项
- 数据：提交 `9c46923fb81a2eb6c264a3a1689562ea7bc56b6a`，CSV SHA256
  `d1ecbdf9ee2b920afb6f430ca6b6bb9f559588cf0dff86e04bd255f9390843cc`；
  生成 96,558 个中文词项和 144,791 条排序记录。排序表沿用
  `(term, english)` 主键的 `WITHOUT ROWID` 结构，不再维护重复的次级词项索引。
  索引会忽略括号中的语境、人名/地名/影视元数据和标题式片段，避免把说明文字
  误当翻译
- 固定 ECDICT revision 的 `pos` 比例列为空；Glint 从 `translation` 的释义行
  前缀提取词性，并按英文词写入 schema-v4 的 `english_parts_of_speech` 表。
  当前索引包含 173,603 个英文词。最终英文译文无论来自词典还是模型，都统一使用
  该表。未知或非目标标签不进入 HUD。
- 更新：用户可在“插件与模型”中手动检查；App 通过提交 Atom 源检测 revision，
  下载固定 revision 的官方归档，校验 CSV 后流式重建 SQLite，失败时继续使用当前
  版本

```bash
swift run --package-path Packages/GlintDictionary glint-dictionary-builder ecdict \
  --input /tmp/ecdict.csv \
  --output /tmp/ecdict_rank.sqlite3 \
  --source-checksum d1ecbdf9ee2b920afb6f430ca6b6bb9f559588cf0dff86e04bd255f9390843cc \
  --source-date 2026-10-20T02:25:07Z \
  --source-revision 9c46923fb81a2eb6c264a3a1689562ea7bc56b6a
```

排序规则不会在 Python 中另行实现。

## 排序质量门禁

```bash
./scripts/benchmark_dictionary.sh
```

基准覆盖日常、通用、技术、歧义、短语和无效片段。短语以及词典源没有覆盖的
现代义项属于本地模型路径，单独报告；词典类别必须同时满足 `Top-1 >= 98%`、
`Top-3 >= 98%`，且明确列出的错误候选不得出现。回退链只采用第一个有结果的来源，
避免不同低质量来源相互污染。同一门槛在 CI 与 Release workflow 中执行。

## 评估后暂不接入

### Wiktionary / Kaikki

- 来源：[Kaikki Chinese](https://kaikki.org/dictionary/Chinese/)
- 许可证：CC BY-SA 4.0 + GFDL
- 状态：2026-10-31 从内置资源移除，不再随 App 分发或加载
- 数据：36 MB、227,203 条义项记录；其中约 88,000 个词条不在
  CC-CEDICT 和 ECDICT 中，但主要是繁体、方言、地名、人名和生僻表达
- 评估：150 条产品评测仅新增一个正确结果；50 条模型用词没有独立贡献；
  条目缺少频率信号，部分首项排序不可靠
- 结论：当前不进入默认词典链路；如未来出现明确的方言、繁体或生僻词需求，
  再作为独立可下载 SQLite 词典插件重新评估

### IATE

- 来源：[IATE](https://iate.europa.eu/download-iate)
- 许可证：下载文件允许个人及商业再利用，但主要覆盖欧盟语言
- 结论：不作为中文-英文默认源；可作为未来欧盟术语包

### PanLex

- 来源：[PanLex](https://panlex.org/license/)
- 许可证：CC BY-NC-SA 4.0
- 结论：默认商业版本不能直接分发；需要单独获得 PanLex 书面许可

### Microsoft Terminology

- 来源：[Microsoft Terminology](https://learn.microsoft.com/en-us/globalization/reference/microsoft-terminology)
- 格式：TBX
- 结论：技术术语质量高，但再分发条款需单独确认，暂不打包

### 商业词典

Oxford、Cambridge、Collins、Longman、现代汉语词典等需要正式授权或 API 合作，不能直接抓取和打包。
