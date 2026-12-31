# 卧笑盘清 · DiskSweepWoxiao

给 Windows 10 / 11 用户的离线磁盘清理工具。先看空间被什么占用，再决定哪些文件可以清理。界面在默认浏览器打开，服务只监听本机。

**[下载 v2.0 便携包](https://github.com/woxiao498/DiskSweepWoxiao/releases/download/v2.0/DiskSweepWoxiao_v2.0.zip)** · [版本说明与校验值](https://github.com/woxiao498/DiskSweepWoxiao/releases/tag/v2.0) · [完整使用说明](./disk-cleaner/使用说明.txt)

## 第一次使用

1. 下载上方的正式 ZIP，完整解压到本机可写的普通文件夹，避免放在临时目录或网盘链接中。
2. 打开 `disk-cleaner`，双击 **点我启动-卧笑盘清.bat**。保留运行窗口，等待浏览器打开。常规操作使用普通用户权限即可。
3. 查看体检结果和路径，取消不确定的项目。确认清理前，先看清哪些会移入回收站，哪些会直接删除。
4. 用右上角的 **退出工具** 结束本次会话。

## 能做什么

| 功能 | 用法和边界 |
| --- | --- |
| 磁盘体检 | 查看临时文件、缓存与大文件建议。版本和视频母带属于规则推测，删除前请核对。 |
| 空间地图 | 按占用大小逐层查看目录，定位到资源管理器。地图只读。 |
| 重复文件 | 按大小、头尾内容和完整 SHA-256 分阶段核对。每组至少留一份，跨工程的同内容文件也可能各有用途。 |
| 内存管理 | 按应用分组查看占用。带窗口的进程组只尝试正常关闭。先保存工作，强制结束选项默认关闭。 |
| 启动项管理 | 用户项修改前备份。管理员操作单独导出脚本，需要自行审阅后运行。 |

> **直接删除不可恢复。** 默认模式也有直清项目。请先备份重要文件，逐项核对确认窗口。不要公开本机会话链接、运行日志或备份，它们可能含私人路径或命令行。

## 校验正式包

在下载目录打开 PowerShell，运行下面的命令。文件名不同时请替换为实际名称。

```powershell
Get-FileHash -Algorithm SHA256 -LiteralPath '.\DiskSweepWoxiao_v2.0.zip'
```

v2.0 的 SHA-256 为 `60BFAA9CCBDEE6DCF86273678F36092E0769983C79816E4300E68EDE258F3FE5`。

## 源码和自测

运行使用 Windows PowerShell 5.1、.NET Framework 和本机浏览器。引擎位于 [app/engine](./disk-cleaner/app/engine)，前端位于 [app/web](./disk-cleaner/app/web)。完整自测还会启动本机安装的 Edge 或 Chrome 无头实例。

建议在刚解压、尚未使用的正式包中执行测试。若使用 Git 源码，先在 `disk-cleaner` 下补齐 Git 未跟踪的两个空目录。请保留已有的用户日志和备份。

```powershell
# 在 disk-cleaner 目录内运行
[void][IO.Directory]::CreateDirectory("$PWD\app\logs")
[void][IO.Directory]::CreateDirectory("$PWD\app\backup")
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\app\tests\run_tests.ps1
```

本次发布前在 Windows PowerShell 5.1 下通过 10/10 项自测。清理验证使用隔离的测试文件，进程关闭验证使用模拟对象。
