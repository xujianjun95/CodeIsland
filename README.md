# CodeIsland JJ · Pulsar

**在 Mac 屏幕顶部，看看哪个 AI 编码助手正在工作，哪个在等你。**

把鼠标移到屏幕顶部的 Pulsar 面板，就能看到各个项目的分支、最近一条回复和正在执行的命令。按状态分组，先处理等你确认的请求。按 Agent 分组，看看每个助手手上有哪些任务。

![Pulsar 会话面板。Cursor 在等用户回答，Claude Code 正在编辑文件，Codex 正在跑测试，Gemini 已完成文档更新。](docs/images/readme-hero-zh.png)

[从源码安装](#从源码安装) · [切换面板形态](#切换面板形态) · [审批与提问](#审批与提问) · [用量与额度](#用量与额度)

## 从源码安装

需要配备 Apple Silicon 的 Mac、macOS 14 或更高版本，以及 Xcode。仓库和构建产物沿用 `CodeIsland` 这个名字，打开后面板左上角显示 **Pulsar**。

```bash
git clone --branch dev https://github.com/xujianjun95/CodeIsland.git
cd CodeIsland
./build.sh
open .build/release/CodeIsland.app
```

首次启动时，CodeIsland 会在 `~/.codeisland` 下安装本地组件，并为已启用的命令行助手配置事件通知（Hooks）。可以在 **设置 → Hooks** 查看接入情况。

打开一个 Claude Code 或 Codex 会话，发起一项任务，再把鼠标移到屏幕顶部。点击会话卡片可以回到对应的应用或终端。对于 Codex 桌面版，CodeIsland 会合并同一对话的重复卡片，点击后直接打开该对话。

Cursor、Grok、WorkBuddy、CodeBuddy、Kiro、ZCode、OpenCode 和 MiMo Code 的会话标题可从本机记录补全。在原应用里改名后，重新展开面板就能看到新标题。

## 切换面板形态

在 **设置 → 外观 → 面板 → 面板形态** 中选择，切换后立即生效。

- **刘海模式**（默认）贴合屏幕上沿，适合有摄像头刘海的 MacBook。
- **灵动岛模式** 收起时显示为圆角胶囊。菜单栏高度足够时，胶囊会垂直居中。宽度和高度都能调，高度范围为 24–60 点，默认 32 点。

![灵动岛模式。收起的胶囊显示 web-app 项目、待处理提醒和会话数量。](docs/images/readme-capsule-zh.png)

不想让完成通知打断工作，可以打开 **设置 → 行为 → 仅在需要决定时展开**。任务完成后面板保持收起，遇到审批或提问时再展开。随时可以悬停查看全部会话。

## 审批与提问

### 核对命令，再决定是否允许

例如，Claude Code 准备运行测试时，卡片会列出项目、分支、命令和用途。选择「允许一次」只放行当前请求。想稍后决定，点「收起」就能保留请求。

<img src="docs/images/readme-approval-zh.png" width="668" alt="Claude Code 请求在 web-app 中运行测试并生成覆盖率报告，可收起、拒绝或允许一次">

### 直接回答助手的问题

助手需要你做选择时，卡片会显示题目、选项和说明。下图中，Claude Code 正在询问仪表盘要用哪个状态管理库。

<img src="docs/images/readme-question-zh.png" width="668" alt="Claude Code 的提问卡片，列出 Zustand、Redux Toolkit、React Context 和其他选项">

### 反重力（Antigravity）桌面版

在岛上操作需要为 CodeIsland 开启 macOS 辅助功能权限，并让反重力打开对应会话。CodeIsland 会在提交前核对会话、当前步骤和弹窗内容。

| 遇到的请求 | 可以怎么处理 |
| --- | --- |
| 工具运行审批 | 核对成功后，可允许一次或拒绝 |
| 单道单选题 | 选好答案，再点「提交」 |
| 多选、多道题、自填答案，或无法核对当前弹窗 | 点「前往反重力处理」，在原会话中完成 |

## 用量与额度

在 **设置 → 外观 → 用量与额度** 中按需开启。面板底部会随当前助手切换，显示对应的用量或剩余额度。

| 助手 | 显示内容 | 数据来源 |
| --- | --- | --- |
| Claude Code | 近 5 小时和今天的 Token 用量 | 本机会话记录 |
| Claude Code | 5 小时和每周套餐额度 | 使用 macOS 钥匙串中的 Claude Code 登录信息，向 Anthropic 查询 |
| Codex | 5 小时和每周剩余额度、重置时间 | 本机 Codex 额度记录，显示期间每 30 秒检查一次 |
| Cursor | 当前账期的套餐用量 | 使用本机已有登录，向 Cursor 查询 |
| Grok | 每周额度 | 使用本机已有登录，向 Grok 查询 |

Codex 完成一轮任务或面板重新展开时，也会刷新本机额度记录。Antigravity 卡片会显示模型名称和可用的推理强度，额度查询已停用。

## 项目来源

CodeIsland JJ 基于 [wxtsky/CodeIsland](https://github.com/wxtsky/CodeIsland) 的 `v1.0.41` 分叉。此版本主要改进了 Pulsar 面板、Codex 桌面对话定位、Antigravity 交互、额度显示和 macOS 多桌面体验。以上配图均由当前版本使用演示会话渲染。

感谢 wxtsky 和上游贡献者。项目沿用 [MIT 许可证](LICENSE)。
