# Glance · 刘海小抽屉

[English](README.en.md) · [源码预览版](https://github.com/syz-123/glance-notch/releases/tag/v0.16.0)

**下一件事，抬眼就知道。开会前，点一下就进去。**

鼠标在 MacBook 刘海上停一下，就能看到今天的日期、当前温度，和下一件要做的事。比如 **14:00 项目评审 +3**，意思是评审之后，今天还有三项定时安排。想看完整日程，点开往下滚。看完，抽屉收回去。

## 你会在哪些时候用到它？

- **快开会了，入口就在刘海。** 会前先短暂提示，最后三分钟出现 **Join**。如果日历邀请里有可识别的链接，点一下就交给腾讯会议、Teams、Zoom、Google Meet、飞书／Lark 或钉钉打开。
- **挑一天出门，顺手看看会不会下雨。** 展开月历看哪天有安排，彩点沿用 Apple Calendar 的日历颜色。天气一栏有近期降水概率，点开能看七天预报，也能换城市。
- **刚截的图，放一下就走。** 悬停刘海，点右侧托盘图标。截图名会省掉开头的 Screenshot，鼠标移到文件名上就能预览。确认后可以拖走，或点下载箭头在桌面另存一份。
- **想到一件事，随手记下来。** 在抽屉里新建 Apple Calendar 事件或 Apple Reminders 提醒。装了 Daily Queue 还可以直接建 Project Task。

需要共享屏幕或公开演示时，可以手动打开 **Presentation Mode**，收起抽屉并暂停会议提示。自动识别取决于会议应用和系统权限。

## 让截图自动进入托盘

在 Glance 菜单里点 **Open Screenshot Folder**。再按 `⌘⇧5`，在 **Options → Other Location…** 选中 `~/Library/Application Support/Glance/Screenshots`。以后保存在这里的截图会出现在托盘，跨过午夜后，未点 **Keep** 的截图会在 Glance 运行清理时移到废纸篓。录屏也可能保存到同一文件夹，Glance 会保留录屏。

手动拖进去的文件仍然按拖入时间保留 24 小时。点 **Save a copy to Desktop** 会另存副本，同名时自动加编号，桌面副本不会随托盘清理。

## 试用

目前发布的是 **源码预览**。需要 **Apple Silicon Mac、macOS 26 或更新版本，以及带 macOS 26 SDK 的 Xcode 或命令行工具**。下载并解压源码后，在项目目录运行：

```sh
./build.sh
open build/Glance.app
```

本地构建使用 ad hoc 签名。已公证的应用下载包待发布。Calendar、Reminders、定位和可选的自动演示检测会按功能申请权限。天气由 [Open-Meteo](https://open-meteo.com/) 提供。更多权限和验证细节见 [英文说明](README.en.md)。

代码使用 [MIT 许可证](LICENSE)。
