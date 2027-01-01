# Velora 商店本地化 · 1.0.2

App 名称为 Velora，Apple ID 为 6794250681，Bundle ID 为 black.velora.app。这里存放商店草稿，不包含签名、上传或发布操作。应用本身仍为七种语言，美英和英英共用英文界面。空间剧情录音只用英文，商店地区不参与配音调度。

| 商店语言 | 目录 | 对应 App 语言 |
| --- | --- | --- |
| 美国英语 | en-US | en |
| 英国英语 | en-GB | en |
| 简体中文 | zh-Hans | zh-Hans |
| 繁体中文 | zh-Hant | zh-Hant |
| 日语 | ja | ja |
| 韩语 | ko | ko |
| 西班牙语（墨西哥） | es-MX | es |
| 葡萄牙语（巴西） | pt-BR | pt-BR |

## 对照 App Store Connect

1. 在 App 信息中按地区核对名称（name）、副标题（subtitle）。隐私政策网址在 App 隐私页填写。商店名称实际可用性由 Apple 判定。
2. 在待发布版本中按地区填写推广文本（promotional_text）、描述（description）、关键词（keywords）、此版本的新增内容（release_notes）、技术支持网址（support_url）和营销网址（marketing_url）。支持页使用现有官网带 Contact 邮箱的页面。更新说明为 1.0.2 草稿，仅在相应功能随包发布时使用。
3. 每个地区使用 screenshots 对应目录，按 1、2、3 排序。iPhone 竖屏为 1320 × 2868，全彩无透明通道。图源为此前模拟器保存的英文 Space 画面，三位角色依次为 Sua、Vivienne、Odette。图外标题已本地化，未改写画面内的英文剧情和界面。商店图并不代表每篇故事均有七种字幕。
4. 现有公开 iPad 图为旧版，其中仍有 Live。请勿将它们或拉伸的 iPhone 图当作新版 iPad 截图。此项目支持 iPad，提交前需核对平板素材。收到新版竖屏 iPad 原图后按下节批量输出。检查真实页面和宣传内容一致，再由发布负责人决定何时更新商店。

## 本地复用

在本目录运行 `python3 review.py` 检查字段、字节数及截图尺寸，并生成可离线浏览的 review.html。不需要联网。预览不更新 App Store Connect。

新版本换图时，在独立文件夹放三个同设备竖屏原始 PNG，分别命名为 `sua-row-seven-replay-q1.png`、`vivienne-the-useless-key-replay-q1.png`、`odette-a-little-crooked-replay-q1.png`。使用 Node.js、Playwright、Chromium 和 Noto Sans、Noto Serif、Noto Sans CJK 字体。CHROMIUM_PATH 可指定系统 Chromium 路径。脚本离线排版，不启动模拟器。输出到新目录，核对后再替换商店图片。

```sh
node render.cjs ./source-iphone ./next-shots iphone
node render.cjs ./source-ipad ./next-shots ipad
```

标题来自 captions.json，可按商店分别修改。iPad 版输出 2064 × 2752，必须提供平板原图。每套商店图可以沿用三张英语截图，若希望图内界面也随语言变化，需分别提供对应语言的真实画面。
