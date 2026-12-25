# 助手评测工具

[命令入口](../tool/eval_run.dart)启动完整版 [Flutter 工作进程](../tool/eval_worker_test.dart)。一行是一道独立的题，支持多轮、换会话和自动记忆。输入问题和选中的历史、记忆会发送到配置的模型接口。仅使用允许发送给该接口的数据。原始回复、逐轮记录、截图、临时分片和输入均可能含敏感内容，使用专用输出目录，不要提交或公开。

## 运行

先安装项目锁定依赖。在线评测需设置环境变量 `GUGA_EVAL_BASE_URL`、`GUGA_EVAL_MODEL` 和 `GUGA_EVAL_API_KEY`，不要把密钥放进命令行或 CSV。建议使用 HTTPS。非 Windows 环境用 `CJK_FONT` 指向本地中文字体，可用 `SYMBOL_FONT` 指定符号字体。示例用仓库内自建的公开输入。

```powershell
dart tool/eval_run.dart --effort low build/public.csv v2 build/public-out
dart tool/eval_run.dart --effort low --resume --concurrency 2 build/public.csv v2 build/public-out
dart tool/eval_run.dart --effort none --model-timeout 120 build/public.csv v2 build/public-no-effort
dart tool/eval_run.dart --replay build/saved-replies build/replayed
flutter test --no-pub --reporter expanded tool/eval_smoke_test.dart
```

- `v2` 仅保留旧命令的占位。省略它和输出目录时写入 `build/eval-v2`。每个版本、模型和参数组合使用新目录。离线重放只读取目录下除 `metrics.md` 外的 Markdown 文件，逐文件独立渲染，无模型、计费或记忆指标。原文及最终版都在同一目录时会分别处理。
- `--effort` 可取 `none`、`low`、`medium`、`high`、`xhigh`、`max`。默认与应用初值同为 `low`。头部 `effort=` 是配置值。除 `none` 外，实际发送遵循应用型号规则与接口反馈。接口拒绝字段可触发兼容重试。每个进程只在内存里复用本接口的观测。选 `none` 时聊天和修图均省略 `reasoning_effort` 和 `thinking`，服务端是否自行推理由服务端决定。
- 默认单进程，每轮使用应用的 180 秒任务预算。可用 `--model-timeout` 指定整轮秒数，单次传输仍受分阶段时限约束。并发按题拆分，同题的轮次始终串行。复现实验需固定并发数与输入顺序。
- `GUGA_EVAL_SKILLS` 取 `A`（默认，完整手册）或 `B`（精简手册及可选参考）。工作进程据此编译 `GUGA_HYBRID_SKILLS`。同题对跑时固定输入、接口、模型、推理档位和并发数，分开输出。启动和续跑都校验目录档位，旧版记录按 A 处理。
- `--resume` 跳过已完成题，未完成题从首轮空库重跑，汇总保留旧尝试。致命接口错误会停止调度，普通请求失败会记录后继续，应核对失败行和未完成题，不能只看进程退出码。
- 续跑在启动工作进程和接口探测前核对手册、已记录的思考档位，以及 `summary.csv` 各次尝试中的配置型号和窗口。逐轮用 `configuredModel` 和原配置窗口比对 `GUGA_EVAL_MODEL` 和 `GUGA_EVAL_WINDOW`，窗口未设置时按默认的 32000 Token 核对。交付时的路由型号不参与校验。
- `effectiveWindow` 记录每轮开始时的有效窗口。接口反馈使窗口缩小时，额外记录 `configuredWindow` 保存缩窗前的配置，续跑仍按这个值核对。若配置冲突，或有效窗口低于 1024、超过原配置，将拒绝续跑并提示换目录。缺少 `configuredWindow` 的旧记录沿用 `effectiveWindow` 核对。旧记录缺少型号或窗口仍可续跑，缺失的指标保留为空。请另行核对题号、输入文件、接口及旧记录中缺失的配置。

### 复现公开上下文题

[上下文评测工具](../tool/eval_context.dart)可离线生成两套固定的合成题。下面两条命令会创建父目录，只接受新文件名。复测直接使用生成好的同一份 CSV。

```powershell
dart tool/eval_context.dart --prepare build/context-short.csv
dart tool/eval_context.dart --prepare-long build/context-long.csv
```

|题集|题号|检查内容|
|---|---|---|
|短题|correction|两次约定组名后，只回复最新组名。|
|短题|tool-history|连续两轮调用 `calculate`，第二轮在上轮结果上加 19。历史工具轨迹是否发到接口，另查回放计数与接收方记录。|
|短题|tool-recovery|先尝试除零，获知失败后再次调用计算器修正分母，最后只答整数。|
|长题|standing-format|第 1 轮指定长期答复格式，随后提交 10 册田野日志，第 12 轮问一天的小时数，不再提示格式。关闭自动压缩，在 32K 窗口下检查裁剪后能否答出 `青杏《24》`。|
|长题|history-18|连续提交 18 份观测笔记，第 19 轮询问首份笔记的提交编号。此题关闭自动压缩。|
|长题|compact|连续提交 8 份更长的笔记，第 9 轮询问首份编号。除答对外，还须至少有一轮实际完成压缩。|

只检查题目、判分和报告时，可以用本机模拟接口跑回归，无需真实模型密钥。

```powershell
flutter test --no-pub --reporter expanded tool/eval_context_test.dart
```

**以下命令会向配置的模型发送请求并可能产生费用。** 长题会多轮携带历史，先核对预算。使用仅配置了上述接口变量和必要字体的独立终端，保持其它评测开关为默认值。可选的 `GUGA_EVAL_WINDOW` 接受 1024 至 10000000 的整数，单位为 Token。只有核实了接口窗口才设置此值，未设置时采用应用解析的有效窗口。用 `turns.csv` 的 `effectiveWindow` 核对实际档位。

下面以同一配置独立运行短题三次为例。每次使用空的新目录，每个目录保留一份完整报告。长题单列，重复时同样更换目录。

```powershell
$env:GUGA_EVAL_SKILLS = 'A'
foreach ($round in 1..3) {
    dart tool/eval_run.dart --effort low --concurrency 1 build/context-short.csv v2 "build/short-$round"
    if ($LASTEXITCODE -ne 0) { throw "第 $round 批中断，请检查该目录" }
}
dart tool/eval_run.dart --effort low --concurrency 1 build/context-long.csv v2 build/long-1
```

复测时固定构建、题目及顺序、接口、配置型号、窗口、思考档位、手册、并发、超时和其它开关。做版本或档位对照时，每组只改变待比较的条件，使用相同次数的独立批次。记录运行顺序、时间和首尾探测，逐批查看波动与失败样本，再看合并结果。`--resume` 会重用已完成题，不能充当独立重复。真实接口表现、缓存效果和费用仍待用户按[公开验收规范](ai-acceptance.md)验收。

### 接口探测

有待评题目的在线批次在开始和结束时各探测一次。并发时整批只做一组。首尾探测的输入仅含用户消息 `1`。探测和下述自检均沿用评测的接口和推理档位，首次请求的输出上限为 512 Token。收到非 200 状态码时，保留相同消息，去掉输出上限和全部思考参数重试一次。收到 200 但输入量为零或缺失时记为未知，不再重试。探测和重试可能计费，独立于题目的预算、用量和用时。离线重放、冒烟测试和没有待评题目的续跑均不发探测请求。

`metrics.md` 头部的额外输入为接口实报输入减去正文基准 1 Token。实报输入为 1 时，额外输入为 0，读数有效。差值含协议封装等可能开销，不能据此推断附加内容或计费规则。报告标记「不可比」时会注明「没有取得读数」「前后读数不一致」或「与对照读数不一致」。跨目录对照时将 `GUGA_EVAL_BASELINE_EXTRA` 设为对照批次前后一致的额外输入数（非负整数）。同目录续跑自动参考上次开始值。`cache-probe.json` 仅保存数值、缺失标记和比较状态，不保存响应、接口地址和密钥。

可选自检默认关闭。设置 `GUGA_EVAL_CACHE_CHECK=1` 后，在开始探测后连续发四次长前缀请求。每次运行都在前缀开头加入新的随机标识，四次请求共用同一前缀，每次只在末尾追加一对合成消息。报告和续跑状态不保存该标识。头部列出各次读取量。首轮用于预热，后三次出现零命中、缺报、异常或读取量回落均标记「本接口的缓存数据不可用于对比」。自检只说明这组请求的表现。

```powershell
$env:GUGA_EVAL_SKILLS = 'A'
dart tool/eval_run.dart --effort low build/public.csv v2 build/skills-A
$env:GUGA_EVAL_SKILLS = 'B'
dart tool/eval_run.dart --effort low build/public.csv v2 build/skills-B
```

## 输入格式

UTF-8 CSV 可带 BOM，支持双引号、双写引号和引号内换行。旧的 `id,question,前置问题,expect_visual` 无需修改。以下内容可存为 `build/public.csv`。

```csv
id,question,前置问题,expect_visual,新会话,记忆
one,换一个例子,用一句话解释浮力,maybe,,no
two,怎样整理访谈录音？,我一直喜欢先看图再看文字说明|接着讲,no,3,yes
three,接着解释,介绍矩阵|换个例子|介绍函数|继续,maybe,3|5,no
```

|列|含义|
|---|---|
|id|必填。忽略大小写后唯一，1–96 个字母、数字、下划线、点或连字符，不能以点开头。用作文件名，请避开平台保留名与输出名。|
|question|必填，最后一轮的问题。|
|前置问题|可选。按顺序用竖线分隔，沿用旧格式，空段跳过。|
|expect_visual|可省略整列。提供时每行填 yes、maybe 或 no，只用于末轮出图统计。|
|新会话|可选。用竖线分隔要在发送前开启新会话的轮号。第一道前置问题为 1，最后的 question 也占一轮。只接受 2 到总轮数之间的不重复整数。|
|记忆|可选。yes 表示仅对该题的模拟用户启用自动记忆，并允许给指定接口发送该题记忆。no 或空为关闭。换会话本身不会开启授权。|
|expect_answer|可选。填写后要求全部轮次完成，末轮交付正文去掉首尾空白后与标准答案完全相同。此列留空则不自动评分。|
|expect_tool|可选。须有标准答案。每一轮都要有该名称工具的成功记录，末轮答对也不能弥补前置轮缺失的调用。|
|expect_recovery|可选，yes、no 或空。yes 还须填写工具名，并要求至少一轮出现该工具失败后恢复的证据。|
|expect_compact|可选，yes、no 或空。yes 须有标准答案，同时开启本题自动压缩并要求至少一轮 `compressed=true`。no 或空时本工具不开启自动压缩。|

压缩题每轮发送前调用应用的 `shouldCompact`。默认阈值取 40000 Token 与有效窗口 75% 向上取整的较小值。已有至少三组可用问答，且本地历史估算或上轮用量达到阈值才触发。换会话后上轮用量清空。即使题目很长，也不能仅凭题长判定压缩成功。

上例的第二题前两轮共享会话，第三轮只有同题记忆可被召回。第三题在第 3 和第 5 轮开始前重置会话。每题使用新的空白学期、随机密钥及独立临时加密库，换会话时替换消息和图解状态，题末清理临时库。授权后通过正式的 `MemoryPolicy`、`ChatDispatch`、`MemoryService` 核验，工具不代按确认键。不会读取应用的实际配置、聊天记录或记忆。聊天记录检索、周期整理、联网、远程工具、额外上下文批准和真实控件操作不在上述示例的覆盖范围。真实课表需从正式入口单独观察。

## 上下文分档报告

汇总只在本地读取各目录的 `summary.csv`，向标准输出写 Markdown。可以逐次查看，也可以一次传入多个目录。每个目录只传一次，报告会计入每一次尝试，包括失败和续跑。

```powershell
dart tool/eval_context.dart build/short-1
dart tool/eval_context.dart build/short-1 build/short-2 build/short-3
dart tool/eval_context.dart build/long-1
```

报告按 `configuredModel`、`effort`、`skillsVariant` 和 `effectiveWindow` 四项分组。单次尝试内同一字段出现不同值时标为「混合」，缺失标为「未知」。题集、构建和接口地址不参与分组，这些条件不同的批次应分别汇总。没有逐轮明细的旧尝试在表外单列。比率附带分子和分母，分母为零时显示「未知」。

|指标|读法|
|---|---|
|交付响应型号|配置名可能是路由别名。`responseModel` 取交付阶段收到的响应流中格式有效且一致的 `model` 标识。报告列出组内观测到的型号及缺报轮数。缺失、无效或同一流里相互冲突的标识均不以配置名补齐。工具中间请求、修订及压缩的实际路由需按 `startedAt` 等信息核对接收方记录。|
|完成率与任务成功率|完成率按状态已知的尝试计算，分子为 `completed`。成功率按末条记录有布尔值 `taskPassed` 的尝试计算，分子为已完成且通过全部要求的尝试。前置轮失败也计入有评分题的失败。未评分尝试单列。|
|失败后工具恢复率|恢复工具轮数除以失败工具轮数。出现 `failed` 记失败轮，同轮内至少一次同名工具在更大 `request` 序号上返回 `success` 才记恢复轮。同批并列成功、换工具、下轮再试或 `unconfirmed` 均不算。每轮最多计一次，恢复后答错仍可能整题失败。任一轮缺 `toolOutcomes` 时两项总数均为「未知」，恢复率只用有记录的轮计算。|
|历史回放与压缩|按轮累加 `replayedToolCalls`、`sharedHistoryRows` 和 `compactedRows`，另计 `compressed=true` 的轮数。任一轮缺报某项时对应总数为「未知」。可结合逐轮表中的 `reasoningHistory`、`selectedHistory` 和 `replans` 排查历史选择与重试。|
|缓存策略与前缀变化|按轮列出 `cachePolicy` 和 `prefixChange` 的分布，缺报列为「未知」。策略区分隐式缓存（implicit）、当前协议未支持（unsupported）和未核实（unverified）。前缀比较同会话各轮首个实际发出的主请求，可区分系统、工具、历史、动态说明等变化。策略和前缀记录本身不能证明接口命中。|
|预算请求与实发请求|前者累加 `modelRequests`，后者统计 `requestUsage` 中的请求数。任一轮缺对应字段时，该项总数显示「未知」。缺用量明细的轮数单列，覆盖率仅针对有明细的请求。|
|缓存可比覆盖与 Token 读取率|前者为同时有有效读取量和可比输入量的请求占明细请求的比例。后者用这些请求的读取总量除以输入总量。合并时先求和，缺报不补零。还须单独核对每批 `metrics.md` 的探测和自检状态。|

### 可选的成本估算

价格表按配置型号精确匹配，以下为虚构样例，可存为 `build/context-prices.csv`。第一行保留原顺序，每种型号只列一次。币种用三个大写字母，后四列分别为普通输入、输出、缓存读取、缓存写入每百万 Token 的非负有限单价。

```csv
model,currency,input,output,read,write
sample-model,CNY,2,8,0.5,2
```

```powershell
dart tool/eval_context.dart --prices build/context-prices.csv build/short-1 build/short-2 build/short-3
```

仅为已核实按该配置统一计价的型号提供价格。若别名按实际路由分别收费，交付型号不足以给整轮定价，应省略这一价格行并查账单。每个请求按 `((总输入－读取－写入) × 输入价 + 读取 × 读取价 + 写入 × 写入价 + 输出 × 输出价) / 1000000` 估算。

缺少单价、实报输入或输出，存在缓存异常、负值或读写之和超过输入时，该请求不计价。读或写缺报时，只有对应单价等于普通输入价才可按零参与这项计算。报告显示可计价部分之和及其请求覆盖率，无一可计价时金额为「未知」。探测、自检及外部服务费用另计，不能用部分估算代替总账单。

## 输出和统计口径

- `metrics.md` 头部记录档位，末尾给出每次尝试的逐轮表。出图与修复统计仍按已完成题的最后一轮计算。`summary.csv` 保留旧字段顺序，末列 `turns` 为该次尝试的 JSON 数组。`elapsedSeconds` 含前置问题和离屏截图。
- `turns.csv` 每次尝试、每个已处理轮次一行。`id,attempt,session,turn` 定位记录。`status` 区分完成与请求失败。整题中止前未发送的轮次没有记录。缺少观测的字段留空。
- `skillsVariant` 为 A 或 B。`handbookBytes`、`systemBytes` 分别计首个主请求实际采用的手册和完整系统消息的 UTF-8 字节数。`skillOffered` 表示本轮曾开放加载。`skillLoadedIds`、`skillLoadBatches`（0 或 1）、`skillLoadedBytes` 统计已经随请求发出的去重参考，字节只算正文，传输重试不重复计。`skillFallbackReason` 记录降级原因，正常零加载留空。对照题目和回答人工判漏加载与误加载，同时比较完成率、首次出图成功率、修图率、首字及总耗时、请求数、用量与缓存。
- `inputTokens` 保留原预算账本口径，已结算的请求用拆分输入，其余沿用本机预留。`modelRequests` 是预算计数，含兼容重试和修订。`firstTextMs` 是首次可见正文，`elapsedMs` 含模型调用、交付检查与记忆提交，不含导出文件、截图和副本撤销检查。`parameters` 记录实际档位、思考字段和降级次数。
- `firstDispatchMs`、`firstContentMs`、`finalizeStartMs` 从本轮预算启动起算，分别记录首次写出主请求、首次收到非空正文、开始最终交付的时刻。首包前包含输入准备和建连。`historyUs` 单独计量 `TurnHistory.prepare`。首包到首段正文的间隔可能包括工具或重试。`firstTextMs` 和 `elapsedMs` 沿用输入准备之后的 `AgentRun.start` 起点，不能与上述三个时刻直接相减。
- `finalizeUs` 记录最终交付耗时，其中 `repairUs` 包括修复回调内的发送检查和等待，`repairRequests` 记录实际修复请求数。`inspectionUs` 记录已完成的本地检查，包含 `layoutFrames` 帧的 `layoutUs`。这些耗时以微秒计，重叠部分不能累加。`firstFailureStage` 只记录首稿首个失败阶段。
- `requestUsage` 按发出顺序记录本轮各请求的数值。逐轮表按列累加 `estimatedInputTokens`（发送时的本机输入估算）、`reportedInputTokens`（实报总输入）、`reportedOutputTokens`、`cacheReadTokens`、`cacheWriteTokens`。全部缺失留空，显式零保留。读取优先用 `cached_tokens`，仅该字段不存在时用 `prompt_cache_hit_tokens`。写入支持顶层和 `prompt_tokens_details` 内的 `cache_write_tokens`。同一数值不重复相加。分列上报普通输入、缓存读取和创建时，三者相加得到总输入。
- `reportedRequests / usageRequests` 表示本次观测中至少有一项有效用量（含只报总量）的请求数与发出数。预留后被授权拦下的请求不计入发出数。恢复点中的旧请求不补造观测。开关为 `GUGA_OBSERVE_USAGE`，默认开启，关闭时保留旧表的预算和拆分输入读数。
- 缓存按请求分为读取大于零（`cacheHitRequests`）、显式零（`cacheZeroRequests`）、缺少有效读取量（`cacheUnknownRequests`）和异常（`cacheAnomalies`）。读取超过输入、输入口径混杂均为异常，保留原值，不进入任何命中率的分子或分母。续跑时从旧请求明细重算导出表和报告，保留原始汇总；没有明细的旧题不补造请求。
- `metrics.md` 汇总所有尝试，包括失败请求和重试，先加总再相除。有效上报覆盖率 `cacheCoverage` 为命中与零命中之和除以发出数。请求命中率 `cacheRequestHitRate` 为命中数除以有效上报数。未知请求占比 `cacheUnknownRate` 为未知数除以发出数。
- 实测 Token 命中率 `cacheHitRate` 仅使用同时具备有效读取量和同口径输入的请求（`cacheComparableRequests`），用 `cacheComparableReadTokens` 除以 `cacheComparableInputTokens`。推算值 `cacheHitRateUnknownZero` 在分母中再加入未知请求输入 `cacheUnknownInputTokens`，其读取按零计算。未知请求没有实报输入时使用本机估算，这部分单列在 `cacheEstimatedUnknownInputTokens`。逐轮比值以 1 表示 100%，分母为零时留空。
- `memoryCount` 取自正式回答的记忆引用条数，表示送入上下文的条目，是否正确使用需核对回答。`remembered` 只列成功保存的变更原文。`undoAvailable` 表示有变更且能在该轮的密文副本上依次执行版本化撤销，原库留给下一轮。
- `answer` 是交付正文。初稿有差异时 `original` 保留模型原文。`answerFile` 指向本次导出的正文文件。末轮原文以 `id.md` 命名，前置轮为 `id.md.prior-N.md`，交付有变化时追加 `.final.md`。重试可覆盖同名文件，用逐轮表区分各次尝试。末轮图解保留原来的 PNG 编号和修订前后截图。
- [公开验收规范](ai-acceptance.md)还要求记录实际响应型号、构建、独立请求、人工介入和评判依据。工具内的活动统计不能替代接收方的外部记录。
