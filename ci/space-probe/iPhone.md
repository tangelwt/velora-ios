# 21 篇空间真机验收

检查候选提交 `ada6a74`，对照版本 50 的 `508e07a`。在受信任的 Mac 上签名运行该候选提交的 Velora 开发版。验收时使用正式入口和专用测试账号。不要运行隔离测试分支里的替代入口，不要重置真实用户的存档。记录 iPhone 型号、iOS 版本、提交、日期、账号类型和网络情况。每个单元格填入结果及对应录屏时间。

- 首次进入时确认第一题显示正确角色名，播放完可以操作。每题向左右滑动查看三个选项，逐题交替选第 1、2、3 项，确认每次只前进一题。开篇一条路线有 4 题，续篇有 3 题。续篇的左右分支互斥。
- 回答过程中保留当前图。回复结束后等约 1.2 秒，下一题使用对应的新图，淡入后才开始播放问题。检查慢网、清缓存与缓存命中。回复本身有问号时也要等下一题。
- 真正的结尾才出现「本篇已结束」。没有自动续篇、额外建议卡或中间导航，输入框保留。退出检查下一篇推荐。
- 在另一轮未完成进度下，从中途退出后再进，检查继续的是下一道未答题。最后一次回答后在结局播放前退出，确认未完成的结尾仍能交付一次。
- 从目录重新点开已完成的篇目，确认从第一题重新开始。换另一条路线走完，确认没有重写原来记忆、重复结尾消息或改变下一篇推荐。
- 遇到异常保留题目原文、上一次选择、当前图、下一张图和退出再进记录。任何一项未过或未测均不能作为打包验收通过的依据。

| 角色 | 篇目 | 路线题数 | 三个选项 | 推进 | 换图与语音 | 中途续看 | 结尾 | 完成后重看 | 设备与证据 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Vivienne | 凌晨 2:17 · 2:17 A.M. | 4 | 待测 | 待测 | 待测 | 待测 | 待测 | 待测 | — |
| Vivienne | 一把没用的钥匙 · The Useless Key | 3 | 待测 | 待测 | 待测 | 待测 | 待测 | 待测 | — |
| Vivienne | 星期一，老板休假 · Mondays Are Mine | 3 | 待测 | 待测 | 待测 | 待测 | 待测 | 待测 | — |
| Vivienne | 停电菜单 · Off the Menu | 3 | 待测 | 待测 | 待测 | 待测 | 待测 | 待测 | — |
| Vivienne | 留在袖口的气味 · On Your Cuff | 3 | 待测 | 待测 | 待测 | 待测 | 待测 | 待测 | — |
| Vivienne | 请翻到 B 面 · Please Turn Over | 3 | 待测 | 待测 | 待测 | 待测 | 待测 | 待测 | — |
| Vivienne | 下一站，二十三分钟 · Twenty-Three Minutes | 3 | 待测 | 待测 | 待测 | 待测 | 待测 | 待测 | — |
| Sua | 雨天便利店 · Rainy Convenience Store | 4 | 待测 | 待测 | 待测 | 待测 | 待测 | 待测 | — |
| Sua | 烘干还剩十八分钟 · Eighteen Minutes on the Dryer | 3 | 待测 | 待测 | 待测 | 待测 | 待测 | 待测 | — |
| Sua | 水母不认得我 · Jellyfish Don’t Know Me | 3 | 待测 | 待测 | 待测 | 待测 | 待测 | 待测 | — |
| Sua | 只拍三张 · Just Three Photos | 3 | 待测 | 待测 | 待测 | 待测 | 待测 | 待测 | — |
| Sua | 零号听众 · Listener Zero | 3 | 待测 | 待测 | 待测 | 待测 | 待测 | 待测 | — |
| Sua | 接机名单漏了一个 · One More Arrival | 3 | 待测 | 待测 | 待测 | 待测 | 待测 | 待测 | — |
| Sua | 第七排的暗号 · Row Seven | 3 | 待测 | 待测 | 待测 | 待测 | 待测 | 待测 | — |
| Odette | 最后一分钟 · The Last Minute | 4 | 待测 | 待测 | 待测 | 待测 | 待测 | 待测 | — |
| Odette | 焦掉的爱心 · A Little Burnt Around the Edges | 3 | 待测 | 待测 | 待测 | 待测 | 待测 | 待测 | — |
| Odette | 歪一点也好 · A Little Crooked | 3 | 待测 | 待测 | 待测 | 待测 | 待测 | 待测 | — |
| Odette | 婚礼散场以后 · After the Wedding | 3 | 待测 | 待测 | 待测 | 待测 | 待测 | 待测 | — |
| Odette | 教练的第一课 · Coach on Wheels | 3 | 待测 | 待测 | 待测 | 待测 | 待测 | 待测 | — |
| Odette | 能见度两米 · Visibility Two Meters | 3 | 待测 | 待测 | 待测 | 待测 | 待测 | 待测 | — |
| Odette | 这回合听你的 · Your Round | 3 | 待测 | 待测 | 待测 | 待测 | 待测 | 待测 | — |

## 单独复查存档与题目

在隔离测试分支的仓库根目录运行以下命令。`MANIFESTS` 指向仅包含当前 18 个已发布详情响应的本地目录，每份文件保留网关响应外层结构。每轮检查全部选择路径、未完成进度、完成后重看和题图标识。此检查不能代替真机验收。

```sh
swift build --package-path Packages/ChatXCore
b=$(swift build --package-path Packages/ChatXCore --show-bin-path)
swiftc -I "$b/Modules" ci/space-probe/Audit.swift "$b"/ChatXCore.build/*.swift.o -o "$b/space-audit"
"$b/space-audit" "$MANIFESTS"/*-*.json
```
