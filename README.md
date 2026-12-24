# QuickFiles

键盘优先的原生 macOS 文件管理器，用来替代 Finder。

支持 macOS 13 及以上，Apple 芯片和 Intel 都可以用。

## 安装

1. 从 [Releases](https://github.com/goodjin/QuickFiles/releases) 下载 `QuickFiles.dmg`，打开后把 QuickFiles 拖到“应用程序”。
2. 第一次打开时，macOS 会提示无法验证开发者（应用还没有用 Apple 开发者证书签名）。点“完成”，然后到“系统设置 → 隐私与安全性”，在页面下方点“仍要打开”。只需要做一次。
3. 浏览桌面、文稿、下载等文件夹时，macOS 会询问是否允许访问，点“允许”。想一次全部允许，可以在“隐私与安全性 → 完全磁盘访问权限”里加入 QuickFiles。

## 快捷键

| 操作 | 快捷键 |
| --- | --- |
| 上级文件夹 | `⌘↑` 或 `⌫` |
| 后退 / 前进 | `⌘[` / `⌘]` |
| 输入路径，或输入几个字跳到文件夹 | `⌘L` |
| 打开 | `⌘↓`、`⌘O` 或双击 |
| 新建文件 | `⌥⌘N` |
| 新建文件夹 | `⇧⌘N` |
| 重命名 | `↩` 或 `F2` |
| 剪切 / 拷贝 / 粘贴 | `⌘X` / `⌘C` / `⌘V` |
| 撤销 / 重做文件操作 | `⌘Z` / `⇧⌘Z` |
| 移到废纸篓 | `⌘⌫` |
| 新建 / 关闭标签页 | `⌘T` / `⌘W` |
| 切换标签页 | `⌃⇥`、`⌘1`–`⌘9` |
| 双栏 | `⌘\` |
| 切换到另一栏 | `⇥` |
| 拷贝 / 移动到另一栏 | `F5` / `F6` |
| 收藏当前文件夹 | `⌃⌘T` |
| 快速查看 | 空格 |
| 显示隐藏文件 | `⇧⌘.` |

在路径栏里，`⇥` 补全，`↑` `↓` 选择，`↩` 前往，`esc` 取消。

## 开发

需要 Xcode 16 或更新版本。

```bash
swift test              # 运行测试
scripts/build-app.sh    # 生成 dist/QuickFiles.app 和 dist/QuickFiles.dmg
```

- `Sources/QuickFilesCore`：文件操作、撤销、列目录、路径跳转，不依赖界面，有单元测试。
- `Sources/QuickFiles`：AppKit 界面。

推送 `v*` 标签会自动构建并发布到 Releases。有 Apple 开发者证书时，设置 `SIGN_IDENTITY` 再运行打包脚本即可正式签名。
