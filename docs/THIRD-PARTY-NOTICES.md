# 第三方数据许可与署名

App 内置的 `ios/ShadowReading/Resources/offline_dictionary.sqlite` 是基于下列开放数据裁剪、整理和转换得到的只读词典。完整原始数据集不随仓库或 App 分发。

## ECDICT

- 项目：ECDICT
- 来源：https://github.com/skywind3000/ECDICT
- 许可：MIT License
- 版权：Copyright (c) 2025 Linwei
- 使用与修改：筛选常用词、考试词汇和词形数据；将 CSV 字段整理为只读 SQLite；未改动原词条内容。

```text
MIT License

Copyright (c) 2025 Linwei

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Open English WordNet

- 项目：Open English WordNet (OEWN)
- 数据版本：2026 base 3.1.0
- 来源：https://github.com/globalwordnet/english-wordnet
- SQLite 发布：https://x-englishwordnet.github.io/sqlite/
- 许可：Creative Commons Attribution 4.0 International (CC BY 4.0)，https://creativecommons.org/licenses/by/4.0/
- 署名：Open English WordNet project and contributors；其前身包括 Princeton WordNet。
- 使用与修改：仅抽取与所选词条相关的英文示例；清理下划线与多余空白；过滤过短、过长、重复及不适合儿童的内容；未分发完整 WordNet 数据库。

建议引用：John P. McCrae, Alexandre Rademaker, Francis Bond, Ewa Rudnicka and Christiane Fellbaum (2019), *English WordNet 2019 – An Open-Source WordNet for English*. 本 App 使用其后续 2026 版本。

## Tatoeba 中英双语例句

- 项目：Tatoeba Project
- 分发整理：ManyThings.org / Anki `cmn-eng.zip`（2026-02-13）
- 来源：https://www.manythings.org/anki/ ，https://tatoeba.org/
- 许可：Creative Commons Attribution 2.0 France (CC BY 2.0 FR)，https://creativecommons.org/licenses/by/2.0/fr/
- 署名：www.manythings.org/anki 与 tatoeba.org；每条例句的原始句子编号和作者署名保存在数据库 `examples.attribution` 字段，并在词卡例句来源处显示。
- 使用与修改：从 32,028 条中英双语对中，为收录词条筛选最多两条例句；保留英文、中文与原始 attribution，未批量改写句子。

Tatoeba 数据可能包含少量原始语料错误；App 仅将筛选后的子集作为词典例句使用。
