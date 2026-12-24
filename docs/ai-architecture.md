# 助手正式架构

本文描述当前代码。安全与验收边界见[公开验收规范](ai-acceptance.md)，日常操作见[用户说明](ai-user-guide.md)，下一阶段演进规划见[下一阶段计划](ai-next-plan.md)。AI 4.1 历史重构计划与迁移去向已归档至 [4.1 计划](archive/ai-4.1-plan.md) 和 [函数与回归对照](archive/ai-4.1-m0-map.md)。

## 一次发送

1. [AssistantPage](../lib/features/ai/assistant.dart) 的 `request` 等待配置、权限与附件准备，检查当前草稿和会话，交给 [TurnInput.prepare](../lib/features/ai/turn_input.dart)。[TurnDecision.resolve](../lib/features/ai/turn_decision.dart) 根据用户本轮原话、技能、剧情与附件确定权限。`TurnShape` 只参与历史边界和追问。`Workbook.uiLanguage` 保留存档往返，不参与请求。
2. `_runRequest` 绑定预算、当时的工作区修订、会话、服务商和取消信号。[ChatDispatch.execute](../lib/features/ai/chat_dispatch.dart) 启动 `ChatTurn`，安装 `AgentReply.configure` 与空档绑定，记录问题。[TurnHistory.prepare](../lib/features/ai/turn_history.dart) 只修改出站副本。普通无图问答之间可以承接同会话的控件读数，图源取回和追溯边界见[图解历史](#图解历史)。
3. [TurnAnswer.finish](../lib/features/ai/turn_answer.dart) 依次检查身份、按权限召回记忆、经 `_complete` 调用 [runAgent](../lib/features/ai/agent.dart)。`model` 拼接提示，[AgentRuntime](../lib/features/ai/agent_runtime.dart) 调度工具。`validate` 拦截未授权操作。流式更新交给 `AgentReply.update` 和 `AgentRun.present`。
4. 每轮工具执行前，`AgentReply.nextRound` 保存清除内部协议的正文。`assemble` 合并末段后，`_checkEvidence` 核对整条回答的联网证据，[AgentReply.finalize](../lib/features/ai/agent_reply.dart) 去除内部协议，经 [ReplyProtocol.present](../lib/features/ai/reply_protocol.dart) 处理业务块，再调用 [checkGugaReply](../lib/features/ai/generative_ui/lang/repair.dart)。`_record` 将完整正文写入 `content`，将工具完成时的正文偏移、标签以及该次公开检索词和来源编号写入可选的 `toolSteps`。核对修订后的围栏长度后更新偏移。[Answer](../lib/features/ai/answer.dart) 按原文偏移分段，段末胶囊只合并当时已有的 `webSources` 编号，复制时保留原文编号并附标题和网址。运行时在段间显示步骤，完成后 [ReplyProcess](../lib/features/ai/search_view.dart) 用一行展示搜索次数和去重来源数，过程与来源分别展开。无步骤的旧消息沿用原有回放方式。页面接收消息、登记待确认项、解析提案并按会话策略持久化。回答交付并保存后，前台空闲时才调度已开启的周期整理。
5. 单次检索有独立结果类型。自动模式下，`TurnInput.directSearch` 只接受明确、单一的公开检索意图。默认按需自动检索和读页，设置禁网或当轮拒绝时不开启。单次检索和工具检索共用发送前隐私检查。当前模型接口无需额外授权，外部检索服务 Tavily 仅首次启用时告知，按接收方记录在安全存储。`ChatDispatch.execute` 内的 `ChatTurn.searchOnce` 不发送聊天历史或记忆，返回来源记录。附件、卡片、角色扮演、禁用工具、禁止联网或检索词含隐私内容时不能走这条捷径。普通问答不为路由增加模型请求。

商店版保留外部回复的粘贴预览与确认。内置模型、联网、工具、记忆和图解体验由发行版能力控制。未配置接口时预览已有文字不发模型请求。

## 表达、授权与预算

- [手册](../lib/features/ai/generative_ui/lang/handbook.dart)与 `gugaAnswerStrategy` 是统一前缀。模型可选择使用 `guga` 围栏。只用文字或要求代码时，[ReplyIntent](../lib/features/ai/reply_intent.dart) 同时约束提示与输出。图解源码在受限组件运行时求值，HTML 预览另有沙箱。拒绝所有工具的轮次不发工具定义。对课表的拒绝同时限制依赖课表的统计、空档和冲突查询。本机数据组件还受当前能力权限限制。
- 本机查找工具 `lookup_trace` 返回已核验的输入、下标约定、结果和逐步轨迹。工具说明和返回值都不要求模型复制旧图解。
- 上下文不足先裁手册示例。连必要的历史空间也不足时保留原则和核心语法，用 `HistoryWindow.select` 选取历史。服务端明确报告更低上限时仅本轮缩窗。原始记录不随选窗改变。
- [AgentBudget](../lib/features/ai/agent_budget.dart) 默认限时 3 分钟，最多 9 次模型请求、3 次检索、2 次读页、24 次工具尝试。技能封顶 5 轮，复习规划封顶 6 轮，每轮至多 6 个工具调用。重试、压缩、图解修复和周期审查共享模型预算。正常回答可一次完成。工具结果需要模型继续作答。
- [AgentRun.present](../lib/features/ai/agent_run.dart) 在累计流中识别顶层闭合 `guga` 围栏，发出 `guga.figure_start`、`guga.figure`、`guga.figure_end` 和创建事件。`figures` 记录图块数，`firstFigureMs` 记录首次闭合耗时。未闭合预览、普通代码中的示例和业务卡不计入。

## M2-A 模型适配

### 接口反馈与本机设置

[ChatTurn.start](../lib/features/ai/chat_turn.dart) 从 [AiProfiles](../lib/ai_settings.dart) 取得本轮 [ModelAdapter](../lib/features/ai/model_adapter.dart)。聊天、压缩、修图与定期记忆审查共用它。配置中的思考强度和既有型号规则只提供初值。只有本次发送过的字段才能记为被接受。明确的 400 或 422 拒绝会移除对应的 `reasoning_effort`、`thinking` 或 `stream_options`，可选的 `max_tokens` 同理。鉴权、限流和超时均不推断支持情况。用户主动测试连接时按原配置复核思考参数，可以纠正旧观测。接受只表示请求成功，无法确定上游是否真的执行了该强度。

每次写出请求时，适配器将实际思考字段或未发送的原因写入 `run.activity`。联网 Responses 记录自己的 `reasoning.effort`，不把两种协议的兼容性混用。过程面板和存档沿用同一活动列表。`parameterRecords`、各档次数、`withThinking`、`withoutEffort` 及 `effortFallbacks`、`streamFallbacks`、`outputFallbacks`、`toolFallbacks`、`contextFallbacks` 在运行指标中分列。计入下一次实际请求时才增加 `compatibilityRetries`。拒绝后保留先前的费用与 Token 预留，收到拆分用量时只结算当前请求。强制联网、附件工具或费用限制不能靠取消限制重试。正式修图仍只准发送一次，隐私检查根据原配置和已观测的省略字段独立构造允许的信封。

有的接口在思考模式下带 `tools` 时，要求每条历史 assistant 消息都带 `reasoning_content`，缺一条就返回 400。`ModelAdapter.reasoningHistory` 决定写法，`AgentContext` 只在出站和估算长度时转换，不改历史原行。

| 状态 | 何时使用 | 写法 |
|---|---|---|
| `normal` | 其他接口 | 只有同轮带 `tool_calls` 的行带自己的思考内容 |
| `fill` | 本次请求发了 `thinking.type=enabled`，或接口明确要求过 | 每条都带，没有真实内容时为一个空格 |
| `omit` | 接口明确不认识该字段 | 都不带 |

空格也被拒绝时，本轮改发 `thinking.type=disabled`，并记住这个接口不接受空格。同一种写法不重试第二次。`invalid_request_error` 只说明请求有误，不当成参数被拒。旧版据此误记的 `thinking: false` 会在读取时重判一次。

处于 `fill` 时，[ReasoningReplay](../lib/features/ai/reasoning_replay.dart) 把交付那次请求的思考原文存进回答的 `replay`（接口身份与原文，最多 8192 个字符），下次原样带回。思考内容比回答更敏感，模型当时看到的资料都可能写在里面，所以条件更严：

- 联网、读过文件、看过图片、远程工具、一次性授权、参考其他对话的回答不保存。照抄了带来源旧回答的、含敏感内容或凭据的也不保存。
- 发送时按 `exposedMemories` 与 `memoryRevisions` 的并集核对，不是 `usedMemories`。任一条记忆被删除、修改或停用，回答仍按原规则处理，思考内容不再发送。
- 接口地址或模型变化后不带。首次写出前记忆有变化就停止发送。
- 超过窗口或触发长历史选窗时，先去掉历史里的思考内容，再决定要不要选窗。

`replay` 不进入压缩、标题、搜索、回查、周期整理和诊断。界面显示的 `reasoning` 是清洗合并过的另一份，不用于回传。

画像保存在原系统安全存储的 `ai.profiles` 各接口项下的 `observations`，每接口最多保留最近更新的 32 个模型。索引为标准化聊天 URL（含网关路径）与完整模型 ID 组合的 SHA-256。键不含 API Key，值只含上述兼容性布尔值、工具尝试数和成功数、上次接口报告的窗口、用户已核对的窗口和耗时统计。没有用户原文、错误正文、记忆、工作区、会话、工具参数或返回值。与接口设置一起删除，不随课表备份导出。评测进程只在内存中复用反馈。

有效会话结束时合并本轮观测，异步写回仍存在的接口。停止或切走后不采纳迟到结果。工具成功按宿主校验通过并实际取得结果计，等待确认不能算成功。成功轮次的首个正文片段和完成时间以毫秒计算，第一次用实测值，此后按旧值 75% 和新值 25% 加权。失败率和耗时不参与删减能力。

### 四种等待上限

[ModelExchange](../lib/features/ai/model_exchange.dart) 管理聊天接口的单次 HTTP 往返。[任务预算](ai-acceptance.md#2-任务预算)约束整轮，包含授权等待、重试和后处理。各时限以先到者为准，不能相加。

|阶段|默认值|起止及依据|
|---|---|---|
|连接|15 秒|从请求连接到取得可写请求。沿用原客户端的连接上限，把连不通与模型生成慢分开。|
|首字|150 秒|从写出请求等到首个有效输出，含等待 HTTP 响应头的时间。历史中 120.9、122.0 秒曾触发旧超时，真机一次首字 84.7 秒、完整交付 103.8 秒。以 135 秒慢响应目标再留 15 秒余量。届时仍无有效输出，提示「未收到任何输出，模型首字超时」。|
|流式空闲|45 秒|首段有效输出到达即切换到此阶段，之后每次有效增量重新计时。真机上述首字到完成约 19.1 秒，初值留出两倍以上的间隔。连续 45 秒无进展，提示「输出中途停滞，模型流式空闲超时」。|
|任务|180 秒|沿用原硬上限。从任务创建计时，恢复时扣掉已用时间。每次模型调用只能使用剩余时间。|

[readCompletion](../lib/features/ai/completion.dart) 在解析每个事件前后比较累计字符数。正文、工具调用片段、推理内容（`reasoning_content` 或 `reasoning`）和推理摘要（`reasoning_summary` 或嵌套摘要）任一有新增字符就算有效输出。推理与摘要分开计算，即使面板只显示摘要，仍在增长的推理也会刷新空闲计时。心跳、注释、空增量、空摘要和纯角色帧均不续时。非流式接口等到完整 JSON 才能解析正文。

这项判断仅用于单次请求的等待计时。画像和过程面板的「首次显示正文」仍按正文统计。推理持续到第 160 秒后才开始回答也可正常交付，前提是各段间隔及整轮耗时都在限额内。持续推理不能延长 180 秒任务时限或释放已占用的费用额度。

任何阶段超时都经预算取消信号中止调度。正式聊天走 `ChatTurn.stop`，关闭网络和进度，保留带原因的临时停止快照，撤销未提交轮次。流解析在改写累计对象前复核是否仍有效，迟到回包不能写入下一轮。断开本机等待无法保证服务端停止计费。设置页的主动连接测试继续独占 5 秒，网页检索和其他外部工具沿用各自的超时。

### 请求分层与动态分配

**C1 已实现**，[同轮请求](../lib/features/ai/agent_context.dart)复用首次选取的历史和用户问题，按序追加完整工具往返，逐次核对授权与容量，诊断按用户更正、来源失效、授权变化、工具集变化、外发规则变化、容量不足、服务商缩窗、工具协议回退和参数回退分类计数（模型切换仅预留类别）。

[HandbookLevel.compose](../lib/features/ai/generative_ui/lang/handbook.dart) 首先写 L1 静态语法、组件表和范例，再写 L2 回答策略，最后写 L3 本轮权限、已授权的画像和记忆、业务卡协议、联网规则与状态。日期、作息和用户内容仅出现在动态部分。同一手册档的 L1 不读取时间、模型强弱、工作区或会话。必要输入超过可用窗口时先去示例，再精简组件说明，保留核心语法、组件名及绑定方式。剩余空间用于历史选择。连必要输入也放不下时明确拒绝，不能靠删除授权边界发出。

**M4 可选参考**。编译开关 `GUGA_HYBRID_SKILLS` 默认关闭，A 沿用完整手册和原调度。开启 B 后，允许原生工具的普通对话使用精简 L1，保留常用属性、绑定、五个基础图例和可选目录。模型可直接作答，也可一次调用 [load_skills](../lib/features/ai/prompt_skills.dart)，用 `ids` 选择 `visual-detail`（完整属性表及图标）、`visual-examples`（结构示例）或两者。宿主按固定顺序合并去重，工具、读写和确认范围仍由本轮授权决定。禁用工具或接口拒绝工具时沿用原有手册选窗及文本查询规则，文件和强制联网仍遵守各自限制。

同任务最多尝试一批，计一次工具调用，原生调用 ID 逐个配对。内置正文只放在当前任务的工具结果里，重试沿用已有记录，不写入聊天历史、断点或修图请求。内置参考本身不阻止修图，自动记忆仍按有工具调用处理。参数错误或装不下时返回短提示，继续用常驻说明回答。B 和开放了自定义参考加载的 A 在请求余额降到一次时关闭工具并要求交付，传输重试也遵守此限制。其余 A 沿用原调度，重试可能耗尽回答机会。

### 自定义技能（完整版）

[SkillImport.parse 和 UserSkillStore](../lib/features/ai/user_skills.dart) 处理单份文本。导入只解析头部顶层的 `name` 和 `description`，支持单双引号、缩进续行、`|` 和 `>` 块文本及其 `+`、`-` 修饰。这两个字段拒绝锚点、标签和别名。其余键连同列表、嵌套映射等值整段跳过，遇到 `allowed-tools` 提示已忽略，不授予权限。全文拒绝不可见与双向控制字符，仅对表情之间的 U+200D 连接符例外。无头部的文件保留正文，缺少的名称、说明和过长说明由用户补改。静态审查提示命令、附属文件、网址和可疑指令，不能证明内容安全。没有脚本执行、附属文件加载或网址导入。

技能以明文写在应用文档目录的 `user_skills.json`，本机各工作区共用。商店版不读取。增删改在同一队列内重新读取、校验、写临时文件并原子替换，损坏时报错保留原件。最多 20 项，名称 1–32 字且不与内置或其他技能重名，说明 1–200 字，非空正文最多 12 KiB。来源为自写或外部导入，编辑保留来源。只有名称、说明或正文变化才递增版本并更新 `updatedAt`，切换启用或自动选用不改变目录排序。

- 输入 `/名称 问题` 时内置命令优先。名称未匹配时保留整段输入和原有直接检索判断，匹配到停用技能时提示。[TurnInput](../lib/features/ai/turn_input.dart) 只把去掉点名命令的原话交给话题、联网、记忆、授权与图解判断。附件继续沿用独立来源检查。单次搜索不能点名技能。
- 会话的 `content` 沿用去掉命令的文本及原有附件格式，`originalInput` 保留点名原文。`userSkills` 只记录 ID、名称与版本。重试、恢复或编辑后命令未变时按原 ID 取当前版本，已删除或停用则中止。换命令按新名称匹配，删掉命令解除点名。自动加载的记录另标 `userSkillsAuto`，仅供展示，不写入恢复目标，也不约束重发时的选用。
- [AgentContext](../lib/features/ai/agent_context.dart) 把点名正文放在历史和本次问题之后，标明来源和权限边界，用 JSON 字符串和转义隔开宿主标记。从首包到本轮主请求工具循环结束，正文在原位置逐字节保留，回退到文本协议也保留。窗口不足时报错，不截断。
- 自动选用默认关闭，最多 8 项。未点名且允许原生工具的非剧情轮次才列出已启用的自动技能。目录按内容更新时间从新到旧放入尾部，含 ID、名称和说明，整段最多 1,600 个 UTF-8 字节，诊断只计省略项数。A 保留完整手册，B 可同批请求内置参考。目录和 `load_skills` 同时开放，接口回退到文本协议时同时撤掉。
- 自动加载的正文留在原工具结果中，后续主请求沿用相同的消息和工具配对。工具循环结束后，报告补写只在出站副本中移除点名指引和自定义工具正文，保留配对与内置参考。修图、会话、断点、下一轮历史和诊断均不复制技能正文。
- 使用自定义技能后，宿主禁止自动记忆候选和周期整理，在线修图按 `RepairSource.localTool` 拦截。导入技能还关闭记忆写入与 MCP。自动加载前已调用远程工具或记忆写入时拒绝加载导入项，同一批也不能混用。提案在模型回复和最终交付时都要通过原能力策略，并对导入项取原权限与原话明确要求的附件写入范围的交集，仍需用户确认。检索与远程调用继续执行本轮隐私检查。

默认配置上限 258K。未在任务预算中核对容量时，实际取配置与 32K 的较小值。核对后取配置与核对值的较小值。询问模型所得自报只供参考。服务端明确拒绝过长输入时，保留其报告值，只在本轮重新选窗一次。接口高级设置和任务预算页共用相同的计算和提示。

`ModelPlan` 只读用户明确要求的形式、已开放工具与实际中间结果。各档见[任务预算表](ai-acceptance.md#2-任务预算)。预留受上下文、Token 和费用剩余量限制。普通首轮在未验证 `max_tokens` 且无硬上限时不增加探测字段。该情形的预留用于本机计量，实际输出长度由接口决定。已经观测到支持、明确指定输出上限或复杂输出时按分配发送。配置费用或输出硬上限时必须带限制，接口拒绝就停止。没有额外的模型分类或逐轮复核请求。

[ReportWriting](../lib/features/ai/report.dart) 与 `ModelPlan` 共用本轮报告判定。报告专用的 L3 指引要求首稿按任务范围完整覆盖各组成部分。开篇给出核心判断，各节先给结论再说明依据。按问题需要展开总体与分项诊断、成因与对策、各阶段的转折与影响，或阶段目标、具体安排与检查方式。对比用一致标准逐项覆盖全部对象，区分事实和推断，示例注明假设。简单问题直接回答。

用户明确要求可视化、图解或图表时，首稿须用图呈现所有能由数据、结构、时间线、对比或流程支撑的主要结论。图展示数值、关系或变化，正文解释其意义。用户只要文字或拒绝配图时不画图，未指定形式时按内容需要配图。

工具循环结束后，`runAgent` 在本机核对本轮工具前后的正文。首稿明确达到输出上限、末尾围栏未闭合、残句或标题还等着下文、明确预告或用户点名的交付项缺失时，才按[任务预算表](ai-acceptance.md#2-任务预算)尝试补一次。匹配时区分指令、否定和可选要求，参考正文、表格和图卡，跳过代码示例。该检查只能识别明确的文字或结构信号，不评判论证质量。没有固定的节数、图数或额外的模型评审请求。

补写请求带首稿和临时指令，只用已有资料，不开放工具，不重试。流式显示和最终交付都从断点接续，保留原消息的工具位置、来源和整条图解检查。次数随任务预算保存，断点恢复不重置。补写接口失败、再次截断或引用无效时保留首稿。

## M2-B 自动布局与只读工具协作

[组件表](../lib/features/ai/generative_ui/lang/components.dart)与手册共用四个新标签。它们是独立的 V2 叶节点，可与 `svg` 并排或上下排列。原有图类仍走原生注册表和旧消息回放。模型自行选择表达形式。普通问答不为选图或布局增加请求。

- `plot` 的 `curves` 可含单参数箭头函数或有序点列。[运行时](../lib/features/ai/generative_ui/lang/runtime.dart)在原作用域和单图步数预算内调用函数，跟踪函数体实际读到的状态，向视图只传裁剪后的数据。每条函数从 128 个区间开始，对弦中点误差或反向折返再细分至多 5 层，无法收敛时断线。仅函数采样内部将除零作为非有限值处理。轨迹用 `null` 显式断开。[线段裁剪](../lib/features/ai/generative_ui/lang/curves.dart)保留两端在外、穿过视区的部分。绘制时使用同一映射生成刻度、参考线、标注和分段填充，画布再裁剪描边。有限采样不能保证找到窄于采样间隔的特征或任意孤立间断。
- `plot` 每帧略过范围外的有限标注点和参考线。个别曲线移出视区时保留序号，全部曲线不可见才报空图。[标注布局](../lib/features/ai/generative_ui/lang/figure_plot.dart)先在点周围翻侧、内移，避开已有文字、点、轴、参考线和曲线。浅色网格在字框处断开。仍放不下时依次尝试上方引线、按字素缩短、仅保留点。降级写入本机诊断，离屏检查按轮去重，不带标签原文，不触发在线修订。
- `plane` 将具名点和圆的外接范围等比缩放，在原坐标中计算长度和夹角。[绘制器](../lib/features/ai/generative_ui/lang/figure_view.dart)用实际排字尺寸试放标签，排除与文字、圆、点和线段相交的位置。过密时报告布局失败。
- `tiles` 按最长文字留出等宽单元格，`matrix` 加括号。`network` 在树模式按叶序分列、父节点居中，一般图按节点外接圆和弦间距排布。指针与高亮使用从零开始的下标。一般图最多 16 个节点，树最多 32 个节点，不支持自环、重复边和反向重边。图边之间可能相交。
- [数据校验](../lib/features/ai/generative_ui/lang/figures.dart)随首次求值及真实事件重算，空数据、无可见曲线、无效引用或越界下标进入 L1。[离屏探测](../lib/features/ai/generative_ui/lang/render_probe.dart)与会话使用同一组件，检查字框、节点和图元边界。修订沿用 M1 的次数、来源审查、控件和字面数据核对。

[远程目录](../lib/features/ai/mcp/mcp.dart)只把已授权工具的只读声明传给执行器，未知操作按可能写入处理。只读声明不改变连接前的定义复核、凭据过滤、确认、去重和恢复保护。带参数调用仍须逐次确认。免确认仍仅限用户持续允许的无参只读工具。

[runAgent](../lib/features/ai/agent.dart)在提供工具和执行前复用同一轮的来源限制，派发前校验整批。远程只读可与本机计算、查找及已获准的课表查询按原顺序执行。远程参数还须通过本轮 [SearchPrivacy](../lib/features/ai/research.dart) 检查。附件、单次上下文授权、记忆操作与联网检索均不共享远程调用授权。每轮至多一次远程调用，发起后即关闭检索、读页、后续远程、记忆操作和新的上下文授权，不能靠本机计算中转。正式入口继续用 `externalTool` 排除后续历史、业务变更和周期审查，远程来源禁止在线修图。

## M1 交付检查

正常流式首字沿用 `AgentReply.update`。完整回复到达后，`AgentReply.finalize` 在业务协议过滤与存档之间调用 [checkGugaReply](../lib/features/ai/generative_ui/lang/repair.dart)。正式聊天与评测都提供 [GugaRenderProbe](../lib/features/ai/generative_ui/lang/render_probe.dart)。不按题目或学科决定是否出图，不设最低字数，也没有逐轮模型评审。

1. **L1 检查实际展开结果。** `_validate` 调用 [inspectGuga](../lib/features/ai/generative_ui/lang/inspection.dart)，严格解析、首次求值，再检查 `GugaResult.hasVisibleNodes`。纯声明、空循环、未命中的条件、空容器和只有定义的 SVG 都可能展开为空。解析失败时，完整前缀只用于提取需要保留的数据和控件。原图和修订候选都经过同一套检查。
2. **L2 核对正文指向。** [FigureReferences](../lib/features/ai/generative_ui/lang/delivery_text.dart) 在普通正文里按原图序号、控件种类与名称、`@state` 名检查目标。图号限定同句内的后续操作，未指定图号时查交付图的集合。代码围栏、行内代码和纯文字限制不参加自然语言改写。仅识别“下图”“拖动滑块”和少量对应英文引导。缺少目标时就地标注，保留其他句子和有效图块。只有承诺而没有图源时在本机解释，不另发整段正文。自然语言引导的结论限于**在冻结样本内未观察到**，需要监督方以冻结样本复核。程序不能判定任意措辞、指代、讲解深度或学科正确性。
3. **L3 一次修订。** 只有存在具体失败图块时，`_revise` 才按首帧失败优先、同级按原序打包。按剩余窗口、Token 与费用选择目标，每项预留至少 512 输出 Token，总上限 4096。只发送语法、目标诊断和源码，不重进 `runAgent`。响应仅允许按顺序返回图解围栏。逐项重跑 L1，核对可提取的字面数据、单位、标签、原有控件和写入目标，拒绝引入本机数据组件或业务协议。对明确归属的操作再核对一次，合格的候选只替换原位。截断的语法、动态公式与自然语言之间的语义等价性仍要人工判断。

### 抽样和失败呈现

- 后台从真实事件快照独立取离散最小值、最大值、中点、布尔两态及至多 32 个选项。同一按钮沿可达分支连续触发至多 3 次。原图批次和候选批次分别共享 192 次事件求值、24 个交互离屏帧，另查每个可求值图的首帧。达到上限时记录诊断。`staticStates`、`drivesOutput` 和有限样本只提供诊断，保留重置、分步、隐藏分支、间接依赖和未观察到输出变化的控件。
- 离屏树按会话显示宽度、主题和当前权限重建，不注册提交回调。检查 Flutter 布局与绘制错误、Flex 主轴范围、SVG 变换后的路径边界和文字锚点。约每 12 毫秒在帧间让出事件循环。单帧可能更久。抽样不穷举组合、动画中间帧、字形外框、描边和标记，也不能证明每个像素都可见。
- 未闭合围栏进入 L1。源码边界明确时可修订，疑似吞入后文时留在本机并保留尾文。空图、越界和截断用 `guga-failure` 显示原因，能取到数值时给出初始读数。闭合的解析或首次求值错误使用原生可展开失败卡。仅运行抽样发生求值错误时保留可读首帧并记录异常。`readCompletion` 先交付末片，`ChatDispatch.fail` 和停止快照通过 `interruptedReply` 隔离半截图源，区分正文截断和图解截断。停止后不再采纳迟到的候选。

### 修订外发与计数

[TurnAnswer.finish](../lib/features/ai/turn_answer.dart) 合并本轮来源和 `AgentReply.repairSources`。[repairUiCompletion](../lib/features/ai/agent.dart) 在建立请求前和写入前都将即将发送的完整 JSON 交给 [RepairPrivacy.permits](../lib/features/ai/security/repair_privacy.dart)。核对本轮端点、当前工作区、会话、授权和唯一允许的请求结构。只允许一个修图用户消息，禁止追加历史、摘要、工具、附件或其他字段。`writeSerializedRequest` 原样写入通过审查的 UTF-8 内容并关闭重定向。拒绝时过程显示“为保护隐私，图解未在线修复”，不记录被拦载荷。

|来源|处理依据|
|---|---|
|普通回答、单一已核验查找、纯数值计算|只允许原接收方、原用途的图源与诊断。历史整项、保护值、敏感字段和凭据另作检查。|
|自动召回|重新检查当前服务商的召回授权与每条记忆的工作区或会话范围。原样出现的已授权记忆可用于原任务，不附加召回清单。敏感字段和凭据仍阻止发送。|
|剧情|角色上下文与当前任务难以分离，留在本机。|
|附件及上下文输入|授权只覆盖原请求，无法从输出可靠分离文件内容和嵌入的上下文，留在本机。|
|联网、来源复核、远程 MCP|来源可能带入第三方数据或指令，检索与工具调用的授权不扩展到修图。|
|其他本机工具、查找来源含混、记忆协议|可能混入课表、审批或记忆操作数据，留在本机。|

`AgentBudget.model` 在同一轮计入 `modelRequests`，兼容重试另记 `compatibilityRetries`，语义修订和控件减少的核对共用 `repairRequests`，每轮合计一次。计数、耗时和费用随预算快照恢复。正式修订请求关闭兼容重发。工具、压缩与周期审查沿用原预算。`AgentRun.metrics` 和过程面板分列 `repairSucceeded`、`safeDegraded`、`deliveryFailed`。`inspectionUs` 排除修订等待，包含 `layoutUs`，`layoutFrames` 记录实际帧数。

[评测程序](../tool/eval_worker_test.dart) 按原图位保留分母。失败卡不计为可见图。每题最后一轮的 `repairAttempted`、`repairSucceeded` 按轮计，至少一张正式采纳且复渲染成功才计成功轮。`attemptedFigures`、`repairedFigures` 分别按实际送修和修复成功的图数计。`safeDegraded`、`deliveryFailed` 按结果项计，同轮可有多项。旧记录无法还原的送修图数单列缺失轮数，不补造分母。历史汇总无法补验交互与语义。没有可用正文、图或初值时，单独失败卡仍计失败。

## 在回答里动手

[AgentActions](../lib/features/ai/agent_actions.dart) 提供三个工具，由页面传入，`runAgent` 按本轮权限注册：

| 工具 | 作用 | 谁来写入 |
| --- | --- | --- |
| `change_schedule` | 加课、调课、停课、换教室、改考试 | 页面，用户确认后 |
| `save_study_plan` | 按空档排复习并保存 | 页面，用户确认后 |
| `plan_steps` | 更新给用户看的任务清单 | 只显示，不改数据 |

- 参数先在本机核对，沿用 `parseAiReply` 和 `validateSchedule`。有错只把原因退给模型，不打扰用户。通过后才弹确认卡。
- 确认卡和写入在 [AssistantPage](../lib/features/ai/assistant.dart) 的 `_actionsFor`。写入时核对课表版本，等待期间课表被改过就作废。切走对话后确认卡随这一轮保留，切回来还能用。
- 返回给模型的是实际结果：写入了哪些、没写哪些、新增的冲突。用户不同意、没回应都不算执行成功，不会记进成功步骤。
- 等用户时 `AgentBudget.hold` 停表，[DeadlineWatch](../lib/features/ai/agent_budget.dart) 按剩余时间重新计时。页面限时五分钟。
- 用过动手工具的一轮最多 8 次模型请求，其余轮次的上限不变。
- 联网或调用远程工具之后不能改课表。复习计划可以参考网页，仍要确认。导入的技能、临时对话、角色扮演和「不要用工具」的轮次都不开放。
- 接口不支持工具、外部粘贴时，仍用回答末尾的变更代码块。

评测用 `GUGA_EVAL_ACT=approve` 或 `decline` 打开固定课表并模拟答复。

## 业务协议

`decision.schedule` 为真时，`runAgent.model` 将 [gugaCardProtocolPrompt](../lib/features/ai/components/renderer.dart) 传给 [agentPrompt](../lib/features/ai/tools.dart)。格式说明不授予工具和写入权限。具体查询取技能、明确限制与 `AiCapabilityPolicy` 的交集。网页、远程工具及只读任务的提案仍受生产校验约束。

|模型输出|宿主行为|
|---|---|
|`guga-card` 的 `type=study_plan`，`data.items` 给出日期、起止、科目与任务|`GugaCardRenderer` 出卡，`_previewPlan` 打开 `StudyPlanPreview`，调整日期、时长、起点后重算冲突。临时会话只预览。`PlanConfirmation.confirm` 固定来源和任务身份，核对会话、工作区、修订、五分钟有效期与冲突。[StudyPlanStore.savePlan](../lib/features/ai/plans/study_plan_store.dart) 在队列中再次核对并按来源去重，保存到独立计划文件。|
|`guga-card` 的 `type=free_time`|[AvailabilityBinding.card](../lib/features/ai/components/availability_binding.dart) 只采信本轮成功的 `find_free_time` 日期范围。最短时长优先采用用户要求。组件在本机计算空档，筛选值只在内存中保留。空档技能查询成功且允许展示时可由宿主补上筛选卡。|
|`json` 围栏的 `courses`、`exams`|`changePayload` 提取提案，`parseAiReply` 解析操作，页面 `parse` 生成勾选预览。`apply` 核对当前待确认项与修订后通过 `WorkspaceStore.change` 应用，`revert` 依赖应用后的修订。切换会话清除待确认项。|

**空档采用工作单选项 (a)**。它已经有专用类型、查询绑定和 Flutter 组件，沿用 `guga-card` 可以复用同一处权限检查与日期校验。新回答不解释或执行 `guga-ui` 指令，不为旧 `kind=availability` 开生成白名单。

## 图解历史

[首次检查](../lib/features/ai/generative_ui/lang/inspection.dart)把展开后的可见节点交给 [GugaFigureSummary](../lib/features/ai/generative_ui/lang/figure_summary.dart)。`TurnAnswer.finish` 将通过检查、实际交付的块与原消息对应，修订后使用采纳的版本。旧存档第一次使用时补做本地首帧求值。缓存跟随消息生命期，正文或版本改变就失效。原会话仍存源码，摘要和临时操作不落盘。

[ChatSession.outbound](../lib/features/ai/session.dart) 供历史组装、窗口估算和压缩共用。[figureContext](../lib/features/ai/generative_ui/figure_context.dart) 在原位写入不超过 300 个 UTF-16 码元的摘要。`Answer` 在控件事件成功绘制后向[状态注册表](../lib/features/ai/generative_ui/state.dart)登记，按工作区、会话、消息、块下标和原文匹配。同一条回复取最近一次成功交互。更新后的读数并入同一段，未操作的新图只给初值。追问无需特定措辞，明确换题、清空、场景、私密来源和工具轮限制回溯。

用户要求修改或复用时，[FigureEdit](../lib/features/ai/turn_shape.dart) 与 [TurnHistory](../lib/features/ai/turn_history.dart) 先按提问日期、话题内图号、标题和单图回复的正文引用取交集。没有这些限定时才用最近单图指代。省略指代的修改指令仅在紧邻的上一轮恰有一张合格图解、没有换题或其他目标限定时承接。[TurnInput](../lib/features/ai/turn_input.dart) 在推断新题前核对上一轮，[TurnDecision](../lib/features/ai/turn_decision.dart) 将这类指令保留在原话题。列举或解释要求的分句中出现动作词或图号，不据此取原件或放宽删除限制。纯提问、操作陈述、否定修改、紧邻多图或中间隔轮均不能单靠省略指代取图。原始问答按来源成对过滤，候选内容经过[凭据、敏感字段和保护值检查](../lib/features/ai/security/repair_privacy.dart)。

普通历史只在目标图的原位放回源码。若该图有成功交互帧，按消息、块下标和源码精确匹配，附上通过检查的有界可见读数。要求沿用当前状态时由模型写入新图初值，缺少读数时说明情况。旧消息、临时读数及存档格式均保持原状。[授权回查](ai-context-derived.md) 只提供获准的原件。两条路径共用本轮内存中的 `FigureEditTarget`。`HistoryWindow` 选窗后，`runAgent` 核对序列化请求中的历史是已批准消息的有序子集，仅在实际发送原件时启用对照。正文由模型说明修改或另画。

有目标且恰好交付一张 guga 图时，[原件对照](../lib/features/ai/generative_ui/lang/figure_edit.dart) 比较严格解析的结构，忽略源码位置、属性顺序和无效属性。规范化后无变化、引入本机数据组件或夹带业务协议时，最终消息放回原图并说明没有画成功，下一轮仍可继续修改。

可操作的控件或状态比原图少、而原图其余内容保留三分之一以上时，宿主不判断用户措辞，改由模型核对一次：请求中带上用户原话、原图和修改稿，模型要么确认保留修改稿，要么交回补齐后的图。补齐稿仍须通过校验且不再缺控件。修订预算已用完、隐私检查不通过、请求失败或答复不明确时，仍交付修改稿，并在图下写明少了哪些控件、没能确认是否符合要求。保留内容不足三分之一的按新图处理。其余字段差异仅记诊断。零张或多张按普通流程处理。流式展示沿用原流程。语法、求值和布局失败仍受原有隐私和预算约束，最多[修复](../lib/features/ai/generative_ui/lang/repair.dart)一次，修复稿按本轮同一条件重新对照原件。结构失败不送修。

## 历史回放和记忆

[回放模块](../lib/features/ai/generative_ui/replay.dart) 解释消息自己的版本。旧 JSONL 与简写使用受限解析器、状态注册表和本机组件，安全 SVG 由 `parseSafeSvg` 解析。旧 `kind=availability` 映射到本机空档组件，已存 `free_time` 也能筛选。旧卡使用内存状态，不安装提交、审批或保存回调。建议按钮最多回填空草稿。重新打开消息不调用生成或修复，也不从状态文字重建批准。旧明文文件的加密迁移在页面初始化时单独进行，按需改写存储，和打开一条已加密消息是两个操作。

### 首次使用和授权

完整版在第一次创建课表之前调用 [ChatStorage.initializeMemoryDefaults](../lib/features/ai/session.dart)。仅当应用支持目录没有旧数据或设置（忽略 Android 运行时的安装标记），且安全存储也为空时，写入一次 `auto_memory=true`。旧版本的关闭状态可能没有这个键。读取失败或只有部分数据都不推断为新装。参考聊天记录和周期整理初始关闭。首次进入对话页显示一次状态与管理入口。总开关关闭时，延至离开页面、退入后台或修改设置时保存引导标记，旧会话回放保持只读。

临时对话、附件或卡片上下文、剧情、用户拒绝使用记忆等轮次不注入画像。首次向接口发送记忆的授权独立于切换聊天服务商的授权，自动记忆开着且库为空也要询问。本次允许只覆盖当前轮。每轮按 [MemoryPolicy](../lib/features/ai/security/memory_policy.dart) 复核接口来源、能力、工作区和会话。授权失效、记忆版本发生变化或来源对话被删时，停止发送失效的载荷。

### 请求中的四层数据

[ChatDispatch](../lib/features/ai/chat_dispatch.dart) 读取一次授权范围内的加密库快照。[TurnAnswer](../lib/features/ai/turn_answer.dart) 负责选取，`runAgent` 只把本轮要用的片段加入 L3。L1 和 L2 不随记忆改变。

| 层 | 来源与取舍 |
| --- | --- |
| 核心画像 | [本机记忆](../lib/features/ai/memory/memory_recall.dart) 中的本人背景、目标、项目（`profile`、`goal`、`project`）和讲解偏好。每个允许召回的回合都带入，最多 6 条。限定偏好在原话前标明“（仅在…相关问题时适用）”，由模型按 L2 判断是否遵循。 |
| 相关记忆 | 同一快照中剩余的作息、学科进展和其他情景信息。按本轮问题、连续追问的近期原话、BM25 和本机双语活动概念评分。置顶只能提高有相关性的条目排名。与核心合计最多 12 条、估算 1000 token。 |
| 参考聊天记录 | 仅在独立开关开启且问题指向过往对话时，由 [ChatEvidence](../lib/features/ai/memory/chat_evidence.dart) 按最近写入时间筛选 12 个同课表、同授权来源的合格加密会话。排除当前会话、来源不明、跨接口、含敏感信息、私有上下文、工具、剧情或失败的记录。只选边界后的用户原句，逐条校验时间与删除指纹，整句装入 1200 token 的独立上限。消息保存来源 ID 和时间，当前界面用标题标注，重开用时间标注。引用片段不另存，不随该回答进入后续历史。 |
| 实时数据 | 课表、考试、空档、任务状态由当前工具处理。召回、按 ID 或路径读取和聊天检索都过滤实时安排。 |

核心画像上限 **512 token**。按 JSON 编码后整个片段的 UTF-8 字节数计上界，包含标题、范围标注、分隔和转义。聊天证据使用同一保守算法。实际分词和计费以接口为准。

预算足够时，画像内容和顺序与提问无关。超出条数或长度时优先置顶，同一置顶级别先保留本人背景和通用偏好，再按本轮 BM25 得分选取限定偏好，问题提及范围名加 1 分。同分按类别、固定 ID 取舍。装不下的条目整条跳过，继续尝试后面的条目，界面提示管理。发送时始终按置顶、类别、固定 ID 排列。超额条目不会转入相关记忆重试。

同一对话中，带记忆来源的问答再次进入请求前要校验接口、授权、修订号和遗忘时间。仅附带核心画像的图解可以沿用 M3-A 的摘要和操作读数，其他私有图解仍按原规则隔离。

### 从原话到提交

- 自然对话从本轮正式回复的隐藏 `memory_candidates` 取得候选，经过 `TurnAnswer.finish → MemoryService.candidates`。模型逐条提议，本机逐条核验，无需额外请求。先查本轮用户输入，找不到原话才从同会话未压缩的用户消息中倒查。先前轮必须成功完成，带有当时允许自动写入的同一服务商标记 `autoOrigin`，且晚于遗忘边界。重试、编辑、工具、附件、联网和剧情轮次不能提供这份授权。本轮出现过但被拒绝的引文不能借更早的同文重新授权。
- [显式工具](../lib/features/ai/memory/memory_tools.dart) 走 `applyToolOperations → confirm`。聊天内展示逐项差异，确认一次有效，五分钟到期。改写内容须有本人原话依据，移动、删除依据已确认的操作和原版本。
- [周期整理](../lib/features/ai/memory/periodic_review.dart) 走 `schedule → runIfDue → MemoryService.candidates`。正式调度只允许纠正本次列给模型的已有、未锁定自动条目。原有直接调用接口保留从未整理原话提取事实的能力，仍走同一提交检查。

[原话对齐](../lib/features/ai/memory/memory_evidence.dart)允许连续片段和逗号分句。匹配时折叠全半角、空白、标点和句末语气词，用偏移量回取原文，保留数字、技术名、否定和适用条件。原话默认采信。按所在分句和管辖它的前提排除引文、假设与扮演、他人陈述、事实否定、过时或本次限定、凭据和实时日程。候选无需特定开头或表达偏好的关键词。召回时保留原话中的适用条件，兼容已有的 `topic:` 标签。“写代码时”等活动条件直接从原话标注。参考聊天记录仍过滤不适用的原句，防止额外带入未标注的偏好。

三条路径都调用 [MemoryService._commit](../lib/features/ai/memory/memory_service.dart)。提交时复核原话、来源时间、权限、范围和可见范围内的重复事实。自动路径禁止删除、覆盖手动或锁定条目。[MemoryStore.commitPreview](../lib/features/ai/memory/memory_store.dart) 串行比对修订及 `reviewAfter`，在 AES-GCM 加密文件替换前再次检查授权与来源。删除和撤销推进遗忘边界并清理旧快照。仅用户删除后亲自重新提供的新原话可以作为新来源。卡片的撤销调用 `undoChange`，修订不符即提示冲突。

[原话核对](../lib/features/ai/memory/memory_protocol.dart)区分事实否定和长期讲解约束。用户说“讲证明时不要跳步”，偏好只在相关场景下使用。“这次先给出结论”不进入画像。更正时在同一范围、主体、类别和条件下匹配年级、学科或具体回答格式。无法确定改学对象、原条目受保护时放弃更正。明确交代新旧年级或学科时，[本机](../lib/features/ai/memory/memory_statement.dart)从整句提取当前分句作为正文，完整原话保留在加密证据中。参考聊天记录也要排除旧修订与含旧值的对照句。替换已有回答格式偏好时，同一事务写入旧值指纹、推进遗忘边界并刷新恢复快照。撤销恢复原值并继续递增修订号。

周期整理要求始终允许，达到轮次后等待前台空闲 400 毫秒，最多一个在途任务，沿用本轮剩余时间和请求预算。无可整理条目时不请求。新发送、切换会话、工作区或服务商、打开记忆管理、授权变更、退后台和页面退出会取消等待或在途调用。写入前重新检查来源行、授权、库变更及版本，过期结果丢弃。

## 消息排版和存档升级

[Answer](../lib/features/ai/answer.dart) 在流式和完成状态共用 Markdown 公式语法。[FormulaBuilder](../lib/features/ai/answer_format.dart) 把行内数学组件放入 `WidgetSpan`，让相邻文字、列表标点和公式一起换行。独立的 `$$` 与 `\[ … \]` 公式沿用居中容器，超宽公式仍可横向滚动。

- [ChatStorage](../lib/features/ai/session.dart) 加载会话时按 ID 验证 AES-GCM 附加数据。迁移会清掉旧引用里复制的记忆正文，完整版同时剥除内部协议。迁移仅改写需要清理的记录或旧明文。显式再保存更新写入时间。旧图源码留在消息中，旧 `figureContext` 摘要仍用于出站历史。
- [MemoryStore](../lib/features/ai/memory/memory_store.dart) 可读早期明文和 v1、v2 密文。旧条目按类别补全类型和路径，保留作用域、原文、时间和已有修订信息。加载墓碑时先更新 `reviewAfter`，再按保留期筛选。重写使用 v2 信封。读取失败时保护原库。
- 接口、模型、预算和观测跟随系统安全存储。早期按键分存的配置由 [AiProfiles.load](../lib/ai_settings.dart) 读取，下次保存转入 `ai.profiles`。旧版自动写入的 32000 且没有自定义标记时按当前默认上限解释，明确指定的 32000 仍保留。

## 工程验证和对照版本

[公开存档夹具](../test/fixtures/m4_archive.dart)与[往返测试](../test/ai_archive_roundtrip_test.dart)覆盖升级、回放和再次存取。[评测工作进程](ai-evaluation.md)调用正式的 `TurnInput.prepare → ChatDispatch.execute → TurnAnswer.finish`，独立管理端点观测和每题的加密库。应用不导入评测模块。

历史对照固定为 `bfb471d72322f8f00f001de9d724ceeacc69ed8d` 与 `b190041490bc09ac81dab96938cc14d1c64f49b6`。M0 从 `0482b7e4c123f2966a58692b141767126614ec02` 开始，M1 以 `67e6b22` 为基线。未公开评测与独立评分由监督方维护，仓库内仅存公开回归。
