# WoW 双区服战网启动器（macOS）

在 Mac 上用一个命令行菜单切换启动 **外服** / **国服** 战网，并让每个战网各自指向正确的魔兽世界客户端目录。

## 为什么需要

两个战网共用同一套 Battle.net 配置和后台 Agent（`/Users/Shared/Battle.net/Agent`）。WoW 安装路径由 Agent 持有，战网启动时读取的是 Agent 里最后一次注册的值，所以直接各自启动会指向同一个客户端。本脚本在启动前正常退出战网和 Agent，修改共享配置，再通过 Agent 的本地接口注册所选区服的路径，并读回校验。

## 使用

1. 双击 `launch_battlenet.command`（首次若被 macOS 拦截，到“系统设置 → 隐私与安全性”中允许）。
2. 用 ↑↓ 选择，回车确认，q 取消。
3. 选“设置”可修改战网和魔兽世界路径。设置保存在 `~/Library/Application Support/BattleNetLauncher/settings.conf`。
4. 成功后按空格键关闭窗口。

启动器可放在任意路径运行。启动时会检测战网/魔兽世界所在的外接硬盘（如 `/Volumes/macdata`）是否已挂载。

## 注意

- 依赖 Battle.net 的 Agent 本地接口（`POST /register`、`GET /game/wowf`）。战网大版本更新后可能失效，失效时脚本会报错而不是静默出错。
- 启动前会正常退出正在运行的战网和 Agent（Agent 用 SIGTERM）。未能退出则中止，不修改配置。
- 每次修改配置前会备份到 `~/Library/Application Support/Battle.net/config_backups/`。
- 仅在 macOS 上测试，系统自带 bash 3.2 兼容。
