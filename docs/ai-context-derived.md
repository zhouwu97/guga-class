# AI 上下文派生内容清单

## 现行边界（以本节为准）

下面 C2b、C2-0、C0 各节是当时阶段的核查记录，其中“压缩前原文须经 request_context 批准才能回查”已不再适用。

- **访问与窗口分开**　`accessFrom` 决定还能不能读，`compactedTo` 只决定默认带多少。压缩后的 `[A,C)` 不再自动发送，但 [search_context / read_context](../lib/features/ai/context_search.dart) 可以查到，本会话和其他会话相同。重置、来源不明的旧档案、场景起点仍会挡住更早的原文。
- **本轮入口**　[TurnInput.prepare](../lib/features/ai/turn_input.dart) 把显式选择、附件或卡片来源交给 [TurnAccess.resolve](../lib/features/ai/turn_access.dart)。点选技能或输入 `/技能名` 才会指定内置技能，普通问题走自由对话。停用的技能不能借显式命令打开工具。带上下文的输入关闭记忆与历史回查，用户主动附带的文件或图片仍可按权限使用课表能力。旧场景起点只用于回读旧存档。
- **能力与记忆授权**　[AiCapabilityPolicy](../lib/features/ai/security/capabilities.dart) 限制课表、考试、空闲时间、提案和记忆读写。[MemoryPolicy](../lib/features/ai/security/memory_policy.dart) 分别判断自动召回、主动检索、写入和整理。读取长期记忆须开启总开关，具有读取能力，并获当前服务商授权。普通会话回查同一服务商的本会话历史单独判断。跨会话还须允许参考聊天记录、具有读取能力且获服务商授权。关闭长期记忆不自动关闭单独获准的会话或资料库来源。
- **资料库文件**　来源 `file` 需要该接口的资料库授权，只查当前课表与「所有课表」里开着查找的文件，规则见[资料库](ai-file-tools.md#资料库)。只读过文件的回答记录 `libraryRefs`（文件编号、版本和位置），不记 `contextRead`，因此可以继续追问。每次发送前逐份核对文件仍在、版本未变、仍允许查找，任一不符就省略整个问答。压缩、跨会话回查和周期整理都不使用这类回答。读过的正文与历史原文一样，联网前核对整句照抄。
- **执行与派发**　[ContextSearch](../lib/features/ai/context_search.dart) 根据本轮和实时权限生成 `sources`，执行搜索、读取候选时复核来源。未发布的来源返回错误，不能改查其他来源。[ChatDispatch._loadSources](../lib/features/ai/chat_dispatch.dart) 为历史与摘要核对来源版本、授权和会话边界。[TurnAnswer](../lib/features/ai/turn_answer.dart) 传递本轮取材检查，[runAgent](../lib/features/ai/agent.dart) 在等待检查点后、写出请求字节前再次调用 `authorize`。工具的注册、实际允许执行的调用和模型看到的结果需分别核对。
- **会话归属**　[页面生命周期](../lib/features/ai/session_lifecycle.dart) 允许一轮已发出的普通对话切到后台，冻结本轮授权并清除一次性许可。正常结束时仅更新原会话。停用或撤权时未交付的响应不能写回。已确认的本机操作仍留回执。查看旧消息时按当前读取权限显示记忆引用，关闭读取后清除页面缓存。删除会话会清除对应图片显示缓存。编辑分支可共用加密原图，只有完整扫描未见引用且文件满一小时后，[pruneImages](../lib/features/ai/session.dart) 才能清理。
- **扫描与缓存**　一次查找最多扫描最近 200 份会话、1.5 秒。解开的会话按文件时间、大小和写入次数缓存在内存里，合计不超过 8 MB，写入、删除、重置后失效，不落盘。没有扫完时返回 `partial` 和说明，已解开的部分留给下一次查找。
- **查过资料再联网**　用 `search_context` 查过历史和记忆后仍可 `web_search`，联网后不能再查资料。检索词在本机核对：课程教师、教室、课程号、考试地点、凭据和技能正文一律不发；历史、记忆、标题和课程名里的内容，按下面的规则核对，用户本轮原话里已有的除外。检索词会显示在过程记录里。
  - 与历史或记忆原文连续相同达到 10 个单位时不发，汉字按 1 计，一个外文词或一串数字按 2 计。校名、产品名一般不到这个长度，可以检索。
  - 课程名、考试名和记忆条目整项出现时不发。会话标题和很短的历史提问只当名称，不单独拦截。
  - 六位以上的数字，中间用空格或短横隔开也不发，整串都是年份的除外，例如「2026-2027 学年」。
  - 达不到上述长度的片段（例如「室友」加人名）本机识别不出来，依靠模型遵守提示。
  - 远程工具参数和修图仍按原来的严格规则，连续 7 字相同即拦。
- **工具连续失败**　连续两轮没有取得结果时撤下全部工具，再请求一次只要最终回答，不再让整轮报错。收尾轮仍调用工具才算失败。联网一次都没查成时，沿用「本轮未取得联网证据」的说明。
- **读取后的来源边界**　`request_context` 一次性授权的资料读取后仍不联网，远程 MCP 仍与个人资料互斥。
- **长内容**　`read_context` 单次最多 6 KB，资料库文件最多 12 KB，截断时给出 `from`、`next` 和总字数，用 `from=next` 连续读取。长图解从头连续读完才作为修改用的原件。

C0 · 基于 `b4c3d5e` 的代码核查和本地回环测试。表中注明本轮修复，其余记录现状。路径相对于应用支持目录。会话和记忆文件通过各自的存储类解密读取。下文的“定位”指能从派生内容反查当时的源对象和版本，找到同名对象或当前列表下标只能算部分定位。

## C2b 本会话单次授权回查（nx-c2b）

默认选窗、压缩、记忆取证、图解控件和任务恢复仍沿用 C2-0 的范围。只有用户批准本轮 [request_context](../lib/features/ai/context_request.dart) 后，[lookupHistory](../lib/features/ai/history_lookup.dart) 才能回查压缩前的原文。起点取访问下限、当前场景起点和从访问下限复核所得场景起点的最大值。剧情归属不明时不返回候选。换题能截断默认窗口，重置会同时截断回查。

宿主按当轮原话中的关键词或时间查找完整问答，先排除私密、失败、联网、单次授权和聊天证据等受限来源，再判断是否唯一。定位分三层（[rankLookup](../lib/features/ai/history_lookup.dart)）：引文原样只出现在一条候选里即唯一；否则按与选窗相同的词项切分，只对不是所有候选都有的区分词项按 ln(1+候选数/出现数) 计分，最高分至少是第二名两倍且有两个以上区分词项、或一个三字以上中文片段、外文词或数字时唯一；只有一条候选命中任何词项时也返回，但标为弱匹配，由模型核对；其余只给目录。图解来源无词项命中时，范围内唯一合格图解按弱匹配返回，多张给目录。目录标签取当时提问开头 24 字或图解标题，不含助手正文。`history` 唯一命中返回用户原话和最多三段助手正文，每段至多 600 字，省略内容时标记截断。`figure` 按图块判断唯一性，只取通过检查的完整图解源码，放不下时停止。多项只给最多三个日期和短标签，用户澄清后需重新授权。无可用匹配统一返回“未找到”。

本轮在内存中保留问答对象引用、原文和相关元数据。[TurnAnswer](../lib/features/ai/turn_answer.dart) 在发送、收取回复和交付时核对来源与授权。被替换、编辑、删除或越界的资料失效，旧回查结果不能用于下一轮。没有跨轮定位符、额外的历史索引或新存档字段。

图解编辑时，用户原话中的日期进一步限定回查范围。唯一原件随工具结果实际发送后，沿用[图解历史的原件对照](ai-architecture.md#图解历史)。弱匹配保留核对提示。目录、拒绝、未找到、来源失效或原件被排除时均不能据此对照。回查不额外读取或发送操作帧。以下 C2-0 和 C0 各节保留相应阶段的核查结果。

## C2-0 会话范围与降级保证（nx-c2a）

原始消息数组长度记为 N。`accessFrom` 是访问下限 A，`compactedTo` 是默认原文起点 C，始终满足 `0 ≤ A ≤ C ≤ N`。压缩只推进 C，重置将 A、C 和周期整理游标移到 N，并撤销摘要、剧情标记、服务商关联、连续讲解和任务恢复点。分支在切点 k 分别取 `min(A,k)` 与 `min(C,k)`，切入摘要时丢弃摘要，游标设为 k，不继承恢复点。切入已压缩区后即使没有摘要，也不重新外发更早的原文。

默认上下文从 C 选取。现有原文读取路径仍从 `max(A,C)` 开始，并叠加场景、授权和来源过滤。区间 `[A,C)` 只保留范围信息，尚未开放按需回查。周期整理取 `max(reviewedMessages,A,C)`，上限为 N。重置会使当前轮的旧快照失效，并通知同一会话存储实例撤销已取出的跨会话证据。同一存储实例在重置保存完成之前（包括写入失败后）不从旧文件取证，重新打开时仅保留本地气泡。通知和异常计数只在内存中保留，若保存失败后进程退出，磁盘仍是最后一次成功保存的状态。

- **迁移**　旧文件只有 `boundary=B` 时取 `A=C=B`。摘要和剧情标记都无法排除曾经重置的可能。没有任何边界字段的旧文件沿用 C1 的零起点。读取时不批量改写，正常保存或既有的明文、敏感内容迁移时才写入新字段。
- **异常**　新字段残缺、非整数、越界、次序错误或兼容字段与 C 不一致时，保留本地消息，按重置处理，`A=C=N`。消息数组混入非对象项时，沿用旧版的跳过行为，其余消息仍可在本地阅读。此时原下标可能已错位，同样按重置处理，N 取保留的消息数。每次从磁盘读到异常，`ChatStorage.invalidBoundaryReads` 加一。自动迁移跳过原文件，下次正常保存才写回。文件无法解析或消息字段本身不是数组等原本不可读的情况沿用既有失败处理。
- **恢复点**　新版在派发前可只保存任务目标和剩余预算。双边界校验通过的新档、`boundary=0` 的旧档都允许继续纯目标。只有 `boundary>0` 的旧档要求末尾可读的失败问答与目标正文、运行编号均匹配。无法证明来源的目标在读取时丢弃，不再写回，该档案仍从本次聊天证据候选中排除。继续任务仍需校验会话、课表、接口、模型、有效期和预算，并由用户确认。只有匹配的中断问答才会被替换。
- **回退**　会话加密信封和 `pendingTask` 格式不变，写入 `boundary=C`。C1 按原规则跳过整个前缀。是否需要中断问答证明只在内存中标记，每次读取根据文件重新判断。新版保存后重开按新格式处理。C1 重写会丢弃两个新字段，再升级时 A 收紧到 C，恢复点也重新按旧档规则校验。
- **保证范围**　降级保证覆盖默认上下文、授权回查、压缩、周期整理、聊天证据、图解和任务恢复等自动路径。用户仍能在本地阅读旧气泡，亲自点击编辑或重新发送属于明确的新操作，两个版本均保留入口。独立保存的记忆和计划仍按各自权限管理。

**C1 恢复点的两个例外。** 在 `7a8c13c` 上，重置会清除内存中的目标，但空消息会话跳过了保存。另一个可复现的顺序是用户确认继续，撤销恢复点的写入尚未完成时重置，旧写入随后失败，错误处理将原目标放回内存。此后置顶会把原目标和已经推进的边界一起保存。仅凭旧文件中的目标、边界和任务时间无法区分这种情况与重置后新发的任务。当前版本在清空只有目标的会话时也保存，且重置后不再接受旧保存的回调。两条路径由 `ai_background_turn_test.dart` 的 T13 界面测试覆盖。

以下清单保留 C0 核查时的历史记录。会话范围、恢复和失效规则的变更以上述 C2-0 说明为准。

## 会话、任务和检索

| 内容和存放位置 | 生成方式和代码 | 来源定位 | 删除、重置或失效 |
| --- | --- | --- | --- |
| 压缩摘要、剧情标记和边界，`ai_sessions/<id>.json` 的 `summary/storySummary/boundary` | [ChatTurn.compact](../lib/features/ai/chat_turn.dart) 将可见前缀和旧摘要交给模型，按完整问答推进 [ChatSession.compact](../lib/features/ai/session.dart) | **不能逐条定位**。只有会话和结束下标，没有所用消息、摘要代次、附件或记忆版本。压缩与重置共用一个起点 | `reset` 清摘要并移至末尾。`forkBefore` 切入边界之前会丢弃摘要。任意中间删除不会自动重建已有摘要。原文留在原记录，普通请求与授权回查都从边界之后开始 |
| 标题、上下文长度与连续讲解，标题在会话文件，权重及 `lastLessonRunId` 在内存 | [ChatSession.record/tokens/forkBefore](../lib/features/ai/session.dart) 以首段文字取题名，用消息弱引用缓存长度。[LessonTopic.previous](../lib/features/ai/lesson_topic.dart) 按最近讲解提取题名 | 标题**不能定位**首条原版本，用户也可重命名。长度按消息对象、角色、正文及语言匹配。讲解按 `runId` 与相邻问答复查 | 原地编辑保留标题，重置不删除本地标题。计数只使用仍可见的消息。讲解标识不随分支复制，新话题和边界限制回溯 |
| 历史窗口、近文、一次回查和保护值，只在本轮内存及请求副本 | [TurnHistory.prepare/recall](../lib/features/ai/turn_history.dart)、[HistoryWindow.select](../lib/features/ai/history_window.dart)、[ContextRequestTool.execute](../lib/features/ai/context_request.dart)、[SearchPrivacy](../lib/features/ai/research.dart) | 选窗词频、命中和稀有度都是临时数组，按过滤后的位置定位。回查返回至多三条去重原话，**没有消息版本**。没有独立落盘的历史索引 | 下一轮重新选取。回查按当前会话、场景、边界和私有来源过滤。已组装的副本不会自动跟踪任意列表编辑。单次授权结果的隔离见下文 |
| 回复、工具步骤和状态，随原消息落盘 | [TurnAnswer._record](../lib/features/ai/turn_answer.dart)、[AgentRun.finishTool](../lib/features/ai/agent_run.dart)、[ChatDispatch.fail](../lib/features/ai/chat_dispatch.dart) | 新回复有 `runId`，用户消息一般有 `sentAt`。工具步骤记录标签、正文偏移及可选公开查询和来源号，**没有逐句来源或工具结果版本** | 随消息删除。独立的历史回答不会因删掉某条记忆就改写。记忆来源失效会限制再次外发。失败、联网、远程记录有额外过滤 |
| 任务恢复点，所在会话的 `pendingTask` | [TaskRecovery.install/_checkpoint/inspect/discard](../lib/features/ai/task_recovery.dart) 在派发前存目标、预算、步骤及作用范围 | 部分定位。含运行、会话、学期、课表摘要值、模型、地址和时间。`version` 是格式版本，**没有原消息版本或附件、记忆依赖表** | 一天内核对范围和课表版本，重新走授权。高风险派发、交付、取消及重置撤销入口，编辑分支不复制。不能按任一已删源逐个撤销旧检查点 |
| 停止和后台中断副本 | [ChatTurn.committedCopy/captureStopped/interruptedCopy/finish](../lib/features/ai/chat_turn.dart)、[AssistantPage](../lib/features/ai/assistant.dart) | 发送前快照关联目标会话。本页停止态可带文字、图片引用和部分正文，**无完整依赖版本** | 停止态只在内存，失效轮回滚。后台中断副本可把问题与失败提示写入会话，成功后覆盖。迟到正文不能当作交付落盘 |

## 记忆和来源

| 内容和存放位置 | 生成方式和代码 | 来源定位 | 删除、重置或失效 |
| --- | --- | --- | --- |
| 记忆、证据及旧修订，`ai_memory/memories.json` | [MemoryService.candidates/_commit](../lib/features/ai/memory/memory_service.dart)、[groundedDraft](../lib/features/ai/memory/memory_protocol.dart)、[MemoryItem](../lib/features/ai/memory/memory_model.dart) 处理自动候选、周期整理和显式操作 | 记忆可用 `id/revision` 定位。自动证据可含 `sessionId/messageId/timestamp/quote`，`m下标` 会随编辑移动，显式、导入和旧记录可缺证据。**不能稳定定位原消息版本** | 删除单条记忆清除该项及随附历史。删除来源会话时用户可选择 [removeBySession](../lib/features/ai/panels.dart)。单删或编辑消息不级联清理独立记忆，重置不会重写记忆库 |
| 记忆恢复快照、墓碑和遗忘时间，`ai_memory/memories.bak.json` 和主库 | [MemoryStore._writeRaw/removeBatch/undoChange](../lib/features/ai/memory/memory_store.dart) 串行覆盖，正常备份上一版 | 快照有当时的条目版本，墓碑只有条目 ID、归一化文本指纹和删除时间，**不反查原消息** | 遗忘操作刷新或移除含旧值的恢复副本，推进 `reviewAfter`。快照有效期 7 天，墓碑保留期 90 天，时间界线不等于逐条依赖 |
| 核心画像、相关记忆、工具读数与聊天引用 | [MemoryRecall](../lib/features/ai/memory/memory_recall.dart)、[MemoryService.search](../lib/features/ai/memory/memory_service.dart)、[ChatDispatch.execute](../lib/features/ai/chat_dispatch.dart)、[TurnAnswer](../lib/features/ai/turn_answer.dart) 按本轮快照和范围构造 | 选择和词法评分在内存。回答可存 `memories` 的 ID、类别等及 `memoryOrigin/memoryAt/memoryRevisions`，自动召回可核对版本。主动工具读取的来源**不一定逐项登记** | 新轮按权限、版本与遗忘时间检查，失效问答被过滤。删除后下次检索使用当前库。原始工具正文不另存，模型转述仍可能在聊天正文中 |
| 其他会话的证据，临时片段和标题，回答的 `chatReferences` | [ChatStorage.newestEncrypted](../lib/features/ai/session.dart) 按文件时间解密，[ChatEvidence.retrieve](../lib/features/ai/memory/chat_evidence.dart) 在独立授权下筛选同工作区、同来源记录 | 只记来源会话 ID 与一个时间，同会话多处命中合并，**缺少每个片段的消息 ID 和版本** | 删会话后不参与后续扫描，发送前核对删除计数。带聊天引用的问答不进入后续历史。测试中的跨会话隔离指未开启此额外授权且记忆限定在会话内 |
| 周期整理材料和游标 | [PeriodicMemoryReviewer](../lib/features/ai/memory/periodic_review.dart) 从未审查的合格原话和已有自动条目生成临时提示。会话保存 `reviewedMessages` | 工作期间核对下标、`sentAt`、正文、授权来源和库代次。游标本身**没有版本或来源清单** | 重置把游标移到末尾，编辑分支设为切点。C0 修复后触发和取材起点均不早于 `boundary`，发送与提交复查边界。游标不证明单条已删除消息的依赖已经清理 |

## 附件、图解与业务成果

| 内容和存放位置 | 生成方式和代码 | 来源定位 | 删除、重置或失效 |
| --- | --- | --- | --- |
| 图片引用、缩略展示与追问原图 | [TurnInput.recordQuestion/messageImages/carriedImages](../lib/features/ai/turn_input.dart)、[ChatStorage.saveImage/readImage/pruneImages](../lib/features/ai/session.dart) 将图片加密为 `ai_sessions/media/<id>.img`，会话存引用和尺寸 | 图片 UUID 可取回原件，**没有独立版本和逐图接收方记录**。追问检查会话的服务商来源及最近用户消息 | 失去引用、越过边界、换服务商或文件损坏时不能自动携带该原图。编辑分支可共享文件。完整扫描且最后修改满一小时后才可清理孤儿图片，清理需被调用 |
| 文档目录和读段 | [SelectedDocument.parse](../lib/features/ai/files/document.dart)、[selectedFileTools](../lib/features/ai/files/file_tools.dart)、[TurnInput.content](../lib/features/ai/turn_input.dart) 按本轮选择解析目录、分段、检索与统计 | 当前轮可定位文件序号、页行或单元格，**没有跨轮附件 ID 或版本**。内置文档正文只在内存，原消息可保留文件名，旧合并正文无法可靠拆分 | 更换附件重建本轮工具，旧序号不授权旧文件。原消息、文件名和模型的正文转述不会随撤下附件自动改写 |
| 图解摘要、源码定位、交互读数和旧图解查找锚点 | 消息正文保留原图或采纳的修订版。[HistoryFigure](../lib/features/ai/generative_ui/figure_context.dart) 弱缓存首帧和摘要，[状态注册表](../lib/features/ai/generative_ui/state.dart) 保存操作帧，[TurnHistory](../lib/features/ai/turn_history.dart) 生成出站副本 | 按消息对象、正文和 `uiLanguage` 匹配。实时帧按工作区、会话、`runId` 或位置、图块下标和源码复核。**旧位置回退缺少稳定版本** | 正文或语言改变会重算。失去可见源消息时不再选用其图，注册表内存项不保证即时销毁。旧摘要或已转述的数值不能逐句追溯 |
| 空档筛选、课程变更预览和待确认项 | [AvailabilityBinding](../lib/features/ai/components/availability_binding.dart)、[CardStateStore](../lib/features/ai/components/card_state.dart)、[对话页](../lib/features/ai/assistant.dart) 将工具结果与回答卡片绑定，预览和批准在内存，原卡及可选操作状态在消息中 | 通过会话、运行、卡片和工作区修订等核对，**没有通用的源文件或原工具结果版本** | 切换清除本轮确认，正式应用前复核。回放不重放批准。用户已应用的课程与考试按工作区操作管理 |
| 检索出处、摘录和公开证据 | [AgentResearch](../lib/features/ai/research.dart)、[ChatTurn.searchOnce](../lib/features/ai/chat_turn.dart) 生成。会话保存 `webSources`、可选 `planSources` 和步骤，[ChatSession._persistentMessage](../lib/features/ai/session.dart) 移除摘录 `evidence` | 可按本轮编号和网址定位，**没有网页内容版本** | 本地随消息删除。联网记录不当作一般对话历史，站点变化不会更新既存正文 |
| 已确认保存的复习计划，`ai_plans/plans.json` | [PlanConfirmation](../lib/features/ai/plans/plan_confirmation.dart) 核对预览和权限后交给 [StudyPlanStore](../lib/features/ai/plans/study_plan_store.dart) | 计划有自己的 ID、工作区、时间与修订历史。`origin` 用运行或会话 ID、位置和卡片键去重，可附来源网址。**不等同于原消息版本** | 属于独立成果。删除聊天、记忆或附件不撤销计划，按计划自身权限修改或删除 |

## 计量与授权痕迹

- [模型适配器](../lib/features/ai/model_adapter.dart) 按接口和模型汇总字段兼容性、时延和工具计数，由 [AiProfiles](../lib/ai_settings.dart) 写入安全存储。它们不定位消息，删会话不重置接口画像。记忆授权按标准化来源、用途与有效期独立判断，参见 [MemoryPolicy](../lib/features/ai/security/memory_policy.dart)。
- [AgentRun.metrics](../lib/features/ai/agent_run.dart) 随会话消息的 `runMetrics` 落盘。[AgentBudget.snapshot](../lib/features/ai/agent_budget.dart) 随恢复点落盘，周期整理也以它恢复剩余额度。C0 的 `usageCounts` 与 `requestUsage` 只存在当前预算实例内，未接入上述两份数据。调试控制台仅用汇总数字。评测导出在操作者指定的私有输出目录，不能据此反查应用中的原始消息。
- 本轮 [回归测试](../test/ai_context_boundary_test.dart) 证实两条原有外发路径。单次授权工具返回的记忆可被回答复述，删除后仍随历史发出。现在 [inHistory](../lib/features/ai/session.dart) 按已有的成功工具标签排除该问答，压缩与授权回查共用此判断。另一路是周期整理游标早于压缩边界，修复见上表。两处均保留本地历史和旧文件格式。
- 这两项修复约束后续选取。既有摘要中无法定位来源的片段、手动复制到独立消息的文字及第三方已经收到的内容不能据此回收。当前没有单独删除中间问答的产品入口，测试以删除后的有序消息列表保存、重开、回查。C2 开放原文回查前仍需解决表中缺少稳定定位或失效关联的项目。
