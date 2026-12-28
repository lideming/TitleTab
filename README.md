# TitleTab

macOS 窗口切换小工具：按住 ⌘ 按 Tab，用标题列表切换窗口。原生 Swift，无第三方依赖，不联网。需要 macOS 14 及以上。

安装、授权和按键见 [使用说明.txt](使用说明.txt)。

## 编译

只需要 Xcode 命令行工具（`xcode-select --install`）：

```sh
./test.sh      # 测试，不会弹窗或动到你的窗口
./build.sh     # 生成 build/TitleTab.app
./package.sh   # 打包成 zip
```

**避免每次编译后重新授权：** 默认的临时签名每次编译都会变，系统授权随之失效。在「钥匙串访问 > 证书助理 > 创建证书」里建一个名为 `TitleTab Local Signing`、类型为「代码签名」的自签名证书，`build.sh` 会自动使用它。

## 代码

| 文件 | 内容 |
|---|---|
| `Sources/WindowStore.swift` | 枚举窗口、最近使用排序、聚焦 / 关闭 / 退出 |
| `Sources/Switcher.swift` | 按键处理、列表界面、搜索 |
| `Sources/Shortcuts.swift` | 快捷键配置和设置窗口 |
| `Sources/Pins.swift` | 数字固定和匹配规则 |
| `Sources/main.swift` | 菜单栏、授权、启动 |

改之前值得知道：

- 其他桌面的窗口没有公开接口可用，`WindowStore.swift` 开头集中了用到的私有 API，系统大版本升级时先查这里。
- 按键回调在主线程，不能阻塞，所以辅助功能（AX）调用都放在后台队列。
- 排查窗口缺失：`open -n -W -o /tmp/tt.txt ~/Applications/TitleTab.app --args --list`，输出每个 App 的窗口数和查询耗时，不含标题。
