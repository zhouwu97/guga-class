# 咕嘎课程表文档索引

咕嘎课程表无需注册，课表保存在手机上。应用商店版提供本机课表功能，GitHub 完整版还支持使用自选接口的 AI 学习助手。安装、功能概览、构建与发布命令见[项目首页](../README.md)。

## 咕嘎 AI 学习与课表助手（现行文档）

| 需要了解的内容 | 入口 |
| --- | --- |
| 日常上手：配置、学知识与互动图解、读课件、排复习、记忆与权限 | [助手使用说明](ai-user-guide.md) |
| 本地文档与附件：PDF / Office / 源码分段读取边界与调用规则 | [附件与本地文档工具](ai-file-tools.md) |
| 外部扩展：自定义 HTTPS 远程 MCP 工具授权与安全边界 | [远程 MCP 工具](ai-mcp.md) |
| 现行实现：单轨运行时、Guga Lang 协议、模型适配、权限与分层记忆 | [正式架构](ai-architecture.md) |
| 验收与评测：公开安全红线、任务预算与多模型评测口径 | [公开验收规范](ai-acceptance.md)、[评测工具](ai-evaluation.md) |
| 互动推演与图表 | [推演契约、离线回放和回退](trace-contract-v1.md) |

现行助手使用同一条聊天链路，图解可在本机交互，旧消息按保存版本只读回放；公开回归样本位于 [test/fixtures](../test/fixtures/)。

## 下一阶段规划

| 需要了解的内容 | 入口 |
| --- | --- |
| 演进方向（草案）：自适应上下文工程、职责解耦、边查边写、交互语义与 A/B/C 实测门禁 | [下一阶段计划](ai-next-plan.md) |
| 上下文实施顺序、原文与产物回查、删除与撤权、真实任务对照和回退 | [个人 Agent 上下文实施计划](ai-context-plan.md) |
| 规范与文献对照：Agent Skills、Tool Search、Prompt Caching 与源码锚点 | [参考规范与文献](ai-next-references.md) |

## 应用架构与维护

- [技术说明](technical-notes.md)：本机存储、学校登录会话隔离、网络证书、文件导入格式、提醒小组件与 AI 安全存储细节。
- [适配更新维护说明](adapter-updates.md)：学校适配资源打包、签名与发布流程。
- [立绘小咕嘎](live2d.md)：测试功能的代码结构、运行库编译与贴图处理。
- [公告维护](notice.md)：维护者公告与常用链接发布流程。

## 学校适配数据

[学校矩阵](school-matrix.md)与[校外可达性](school-reachability.md)分别列出现有 334 个教务入口（299 个学校名称、320 个适配脚本）和 2026-12-04 的网络探测结果。查单个入口可对照[可达性明细](school-reachability.tsv)和[脚本静态审计](adapter-audit.tsv)。网络探测、脚本启动和成功导入课表是三项独立的验证，历史结果不能保证当前可登录或可导入。

## 历史归档

已完成阶段与被取代的旧版计划统一收拢在 [历史归档索引](archive/README.md)，包括：

- **AI 4.1 归档**（已合入 `main`）：[4.1 计划](archive/ai-4.1-plan.md)、[十维验收记录](archive/ai-4.1-acceptance-record.md)、[M0–M4 工作单与工程证据](archive/README.md#ai-41已合入-main)。
- **适配更新首期记录**：[实施计划](archive/adapter-update-plan.md)、[初验记录](archive/adapter-update-validation.md)。
- **AI 2.0–4.0 早期设计**：[AI 4.0 文献对照](archive/ai-4-references.md)、[图解语言方案](archive/guga-ui-language-plan.md)、[自动记忆设想](archive/ai-memory-auto.md)等。
