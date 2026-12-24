# 助手评测工具

[命令入口](../tool/eval_run.dart)启动完整版 [Flutter 工作进程](../tool/eval_worker_test.dart)。一行是一道独立的题，支持多轮、换会话和自动记忆。输入问题和选中的历史、记忆会发送到配置的模型接口。仅使用允许发送给该接口的数据。原始回复、逐轮记录、截图、临时分片和输入均可能含敏感内容，使用专用输出目录，不要提交或公开。

## 运行

先安装项目锁定依赖，设置环境变量 `GUGA_EVAL_BASE_URL`、`GUGA_EVAL_MODEL` 和 `GUGA_EVAL_API_KEY`，不要把密钥放进命令行或 CSV。建议使用 HTTPS。非 Windows 环境用 `CJK_FONT` 指向本地中文字体，可用 `SYMBOL_FONT` 指定符号字体。示例用仓库内自建的公开输入。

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
- `--resume` 跳过已完成题，未完成题从首轮空库重跑。保留汇总中的旧尝试。旧版只有题级数据时不补造逐轮指标。记录已有档位时拒绝混档续跑。题号、输入文件、模型和接口一致性仍需操作者核对。致命接口错误会停止调度，普通请求失败会记录后继续，应核对失败行和未完成题，不能只看进程退出码。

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

第二题前两轮共享会话，第三轮只有同题记忆可被召回。第三题在第 3 和第 5 轮开始前重置会话。每题使用新的空白学期、随机密钥及独立临时加密库，换会话时替换消息和图解状态，题末清理临时库。授权后通过正式的 `MemoryPolicy`、`ChatDispatch`、`MemoryService` 核验，工具不代按确认键。不会读取应用的实际配置、聊天记录或记忆。聊天记录检索、周期整理、联网、远程工具、额外上下文批准和真实控件操作不在此命令的覆盖范围。真实课表需从正式入口单独观察。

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
