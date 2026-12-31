# 运行检查

在装有 Xcode 的 macOS 上，从仓库根目录运行。

| 命令 | 范围 |
| --- | --- |
| `make lint` | Git 改动中的空白错误、Swift / Bash / Python 语法、Xcode 工程及 plist 格式、沙盒声明、常用文档本地链接 |
| `make check` | 上述检查及换包事务、导出像素、直线标注、保存权限与并发写入、选区方向键、长截图引擎与向上连续滚动回归。使用临时文件与合成样本 |
| `bash tests/run-line-annotation-checks.sh` | 旧工具栏升级、短直线和箭头的整体移动与端点、Shift 对齐、属性与撤销，检查裁剪、贴图、长图的 1×／2× 像素及临时文件与独立剪贴板的一致性 |
| `bash tests/run-line-annotation-checks.sh --ui` | 在原生测试窗口内点击直线及箭头，拖动线身和端点，检查 Shift 预览和松手结果。可用 `LIBRESHOT_QA_OUTPUT` 指定预览图输出目录 |
| `bash tests/run-selection-move-checks.sh` | 1×／2× 选区和标注移动、方向键每步 1 像素、Shift 每步 10 像素、长按、边界、输入焦点和自定义快捷键优先级 |
| `bash tests/run-shortcut-settings-checks.sh` | 使用独立偏好打开原生设置窗口，检查通用首屏与选项、录入冲突、取消、清除、双击与空格、工具预览定位、拖动排序、显隐、持久化和恢复确认。只向测试窗口投递事件。可用 `LIBRESHOT_QA_OUTPUT` 保存浅色、深色和交互状态图 |
| `make list` | 从目录列出专项脚本。用 `bash tests/run-…-checks.sh` 运行选定项 |

命令行编译共用 [compile-checks.sh](compile-checks.sh)，可传输出路径和独立 Swift 入口，设置 `LIBRESHOT_OPTIMIZE=1` 启用优化。需要签名、交互和实际屏幕的场景按[安装验收规范](../docs/operations/install-and-permissions.md)单独验证。历次结果见 [QA 记录](../docs/qa/)。

保存回归用独立偏好设置、临时目录和专用剪贴板，模拟拒绝写入、磁盘满和取消授权。可单独运行 `bash tests/run-save-permission-checks.sh`。预览取消、失败后重试及关闭释放由 `bash tests/run-pinned-memory-checks.sh` 验证，该脚本会短暂显示测试窗口。

## 长截图

```bash
make list | grep -E 'long-capture|upward'
bash tests/diagnostics/run-upward-probe.sh --require-continuity
```

严格模式检查起手向上经过留白时有无误报，已包含在 `make check`。回看已截内容、最终成图正确和滚动全程无误报是三个不同的观察结果。见[复现样本与对照](../docs/design/long-capture-upward-20261213.md)。

人工检查可用 `python3 -m http.server 8768 --bind 127.0.0.1 --directory tests/fixtures` 启动[编号页面](http://127.0.0.1:8768/capture-check.html)。从页面中间分别起手向上、向下，再测折返，核对首步提示、编号、接缝和保存的 PNG。已有公开图像可用 `LIBRESHOT_CAPTURE_FIXTURE=/absolute/path/image.png bash tests/run-issue4-checks.sh` 逐像素对照。

## 有副作用或环境要求的检查

- 多屏跟随用 `run-pointer-follow-checks.sh`，单屏会跳过。全屏与权限遮罩用 `run-fullscreen-overlay-checks.sh`、`run-overlay-permission-checks.sh`，会显示窗口，使用注入的预览。
- 工具栏和 OCR 检查会实际调用系统 Vision。跨语言翻译依赖已安装的模型，缺失时记录跳过。交互样例 `run-roadmap-ui.sh` 和 `build-visual-qa.sh` 可能弹出下载提示，无人值守时不要批准下载。后者输出到 `/tmp/LibreShot-Visual-QA`，设置 `LIBRESHOT_QA_CUSTOM_TOOLBAR=1` 查看自定义顺序。
- `run-memory-checks.sh` 使用独立设置与剪贴板。`run-ocr-sandbox-isolation-profile.sh production` 只测 OCR 驻留增量。整机空闲采样用 `bash tests/profile-idle-app.sh /absolute/path/LibreShot.app`，先退出同名应用，脚本会启动并退出指定应用，沿用其设置。
- 需要原生渲染样本时，给 `run-toolbar-checks.sh` 传目录变量 `LIBRESHOT_QA_OUTPUT` 或 `LIBRESHOT_CHECK_SELECTION`。设置 `LIBRESHOT_CHECK_PERFORMANCE=1` 只测工具栏计算。其他输出目录变量有 `LIBRESHOT_ISSUE4_QA`、`LIBRESHOT_ISSUE9_QA` 和 `LIBRESHOT_PROPERTY_QA_OUTPUT`，分别对应 issue4、issue9 和 tool-properties 检查。

## 按问题定位脚本

| 编号 | 入口 | 主要场景 |
| --- | --- | --- |
| #4、#9 | `run-issue4-checks.sh`、`run-issue9-checks.sh` | 圆角导出、拼接、快捷键、权限与编辑 |
| #16–19 | `run-inline-editing-checks.sh`、`run-issue17-18-checks.sh`、`run-issue19-checks.sh` | 文字与序号、长图回看、悬停和选择 |
| #22、#29 | `run-tool-properties-checks.sh` | 属性、设置迁移与撤销 |
| #25 | `run-issue25-checks.sh` | 双击完成与编辑保护 |
