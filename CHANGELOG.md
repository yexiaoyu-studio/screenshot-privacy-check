# 更新记录

## v2026.12.18

### Mac Beta 0.2.2

- 沿用聊天测试版 8 的本地 Vision 检测。增加折行网址的分段选区、部分遮挡提示、客户字段、姓名与撤回昵称候选。
- 为单聊和群聊增加顶栏、头像、发言人、侧栏和引用提示。部分浅灰引用按竖线及冒号边界定位署名，边界不清时请补画。
- 仅提供 Apple 芯片版本，最低构建目标 macOS 13。应用临时签名、未公证，系统可能阻止打开。旧版系统与 Intel 未验证。
- 既有测试版在 Apple 芯片 Mac 上完成合成图原生识别、预检、PNG 重读及遮挡边界回归。发布包另做文件清单、签名与可执行权限检查。

### Windows 2.3

- 保留 Windows PowerShell 5.1、系统 OCR、主动粘贴和默认公开模式。加入折行网址、姓名字段、撤回昵称、客户字段和聊天布局候选。
- 在有上文、左侧竖线和可确认冒号时尝试只遮引用署名。分栏、头像、模糊文字和复杂引用仍需人工核对。
- 发布前用 PowerShell 7 在 Linux 做脚本解析和局部模拟像素检查，覆盖标题、署名、半角与全角冒号、未确认边界提示和普通消息对照。未在 Windows 原生 OCR、WinForms 或系统剪贴板上验证此版本。

### 下载

在 [Releases](https://github.com/yexiaoyu-studio/screenshot-privacy-check/releases) 中选择对应压缩包。

- Screenshot-Privacy-Check-Mac-Beta-0.2.2.zip
- Screenshot-Privacy-Check-Windows-2.3.zip

分享前仍须检查导出图。没有命中不能作为安全证明。
