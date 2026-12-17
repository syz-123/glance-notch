# Glance 0.17.0 · Launch at Login

- 菜单新增 **Launch at Login**：登录后自动在后台运行，不再需要每次重启手动打开。
- 建议把 `Glance.app` 放到 `/Applications` 后再开启这个开关（macOS 的登录项要求）。

其余功能与 0.16.0 一致：悬停刘海看今天、月历、天气、日程、截图托盘。

安装：解压后把 Glance.app 放到 `/Applications`。本包为 ad-hoc 签名、未公证；首次打开请右键 → 打开，或执行 `xattr -dr com.apple.quarantine /Applications/Glance.app`。
