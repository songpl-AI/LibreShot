# 本机换包命令

在仓库根目录使用 Python 3 和 Xcode。先看[安装与授权验收规范](install-and-permissions.md)。脚本不修改版本、不推送、不发布。

## 新包

```sh
pkg="dist/LibreShot-$(date +%Y%m%d-%H%M%S)"
python3 scripts/upgrade_local.py package "$pkg"
```

使用新的输出目录。默认 ad-hoc，记录源码提交和已跟踪差异，存在未跟踪输入时停止。失败日志在输出目录旁。构建完成后自动校验文件。

## 已有包

把 `pkg` 指向原包目录。以下命令可在应用运行时执行，不替换文件、不改权限。

```sh
python3 scripts/upgrade_local.py status
python3 scripts/upgrade_local.py verify "$pkg"
python3 scripts/upgrade_local.py verify "$pkg" --installed
```

`verify` 核对 DMG 校验值、只读挂载内容与候选应用，检查各架构的签名和沙盒。有 `SOURCE.json` 时同时核对版本和构建号。`--installed` 还会比对 `/Applications/LibreShot.app`。用户自行安装后可直接复核。

## 替换

正常退出 LibreShot 和 Preview 后，先查看清单再安装同一包。

```sh
python3 scripts/upgrade_local.py install "$pkg" --plan
python3 scripts/upgrade_local.py install "$pkg"
```

`--plan` 只校验和列出操作。安装会备份偏好，把旧安装副本及 `dist/*` 中同身份的旧候选和归档应用移入废纸篓，保留当前候选和旧 DMG。安装记录见 `INSTALL.json` 与 `retired-apps.json`。替换失败时脚本尝试恢复，核对 `rollback.json` 和实际文件。已有安装记录的包不会被静默重装。

文件校验通过后仍要完成[权限与实截验收](install-and-permissions.md#3-逐项检查并恢复授权)。
