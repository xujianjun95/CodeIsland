# CodeIsland JJ

CodeIsland 在 Mac 屏幕顶部显示 AI 编码助手的会话状态。展开面板可以查看进度、处理审批，或点击卡片回到对应会话。

本仓库从 [wxtsky/CodeIsland](https://github.com/wxtsky/CodeIsland) 的 `v1.0.41` 分叉，主要改进 macOS 上的额度显示、Codex 桌面对话和多桌面体验。项目由原作者 wxtsky 和上游贡献者开发。

## 本版改动

- **面板形态** — 在「设置 → 外观 → 面板」切换刘海模式和灵动岛模式。灵动岛收起时显示为悬浮胶囊，自动避开摄像头，悬停后展开。胶囊高度可独立调节，范围为 24–60 点，默认 32 点。
- **Codex 额度** — 会话列表底部显示 5 小时和每周剩余额度及重置时间。显示 Codex 额度时，每 30 秒读取一次本地记录，展开列表和本机 Codex 每轮对话结束后也会刷新。
- **Cursor 和 Grok 用量** — Cursor 显示当前账期的套餐用量，Grok 显示每周额度。开启后使用本机已有登录向各自服务查询。
- **用量设置** — 把 Claude、Codex、Cursor 和 Grok 的用量选项集中到「用量与额度」。面板底部按当前会话所属的助手显示相应信息。
- **Codex 桌面对话** — 识别由 ChatGPT 辅助进程启动的 Codex，合并此前误识别的重复卡片。点击桌面卡片可直接打开对应对话。
- **Codex 审批** — 将 Codex 送来的权限请求显示在灵动岛，可在卡片上处理。
- **会话名称** — Cursor、Grok、WorkBuddy、CodeBuddy、Kiro、ZCode、OpenCode 和 MiMo Code 可从本机记录补读标题，重新展开时同步改名。Codex 索引缺少名称时会再查本地会话库。
- **Antigravity 会话** — 从本机读取会话标题，重新展开列表时同步改名。卡片显示模型名称和可用的推理强度。反重力等待权限确认时，灵动岛按提醒设置展开卡片。已有 macOS 辅助功能权限且能核对桌面版当前会话、审批步骤和单次运行选项时，可在岛上允许一次或拒绝。单选提问会显示题目和选项，核对一致后可在岛上选择并提交。多选、多道题、自填答案或无法核对时，可前往反重力处理。收起卡片不会同意或拒绝请求。CodeIsland 已停用 Antigravity 额度查询。
- **macOS 多桌面** — 修复切换桌面后灵动岛可能消失的问题，显示桌面和进入调度中心时面板固定在屏幕顶部。

## 从源码构建

macOS 构建脚本面向 Apple Silicon。请先安装 Xcode。

```bash
git clone https://github.com/xujianjun95/CodeIsland.git
cd CodeIsland
./build.sh
open .build/release/CodeIsland.app
```

## 许可证

本项目沿用 [MIT 许可证](LICENSE)。
