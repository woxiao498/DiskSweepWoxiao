![净界 DiskSweep](docs/images/cover.png)

<div align="center">

**看清空间用在哪，再决定删什么。**

Windows 10 / 11　·　中文界面　·　离线运行　·　深浅双主题

**[下载净界 v2.0.2 便携版](https://github.com/woxiao498/DiskSweepWoxiao/releases/download/v2.0.2/DiskSweep_v2.0.2.zip)**　｜　[版本说明](https://github.com/woxiao498/DiskSweepWoxiao/releases/tag/v2.0.2)　｜　[使用手册](./disk-cleaner/使用说明.txt)

</div>

## 第一次使用

1. 下载上方的 ZIP，完整解压到本机可写的普通文件夹。请避开临时目录和网盘链接。
2. 进入 `disk-cleaner`，双击 **净界.exe**，等待默认浏览器打开。无需安装或管理员权限。请保留同目录的 `app` 文件夹。
3. 先看看各盘剩余空间。想知道哪个文件夹最占地方，打开 **空间地图**。准备清理时，逐项核对路径和处理方式。
4. 点击右上角的 **退出工具** 结束会话。

> [!IMPORTANT]
> **直接清理的文件无法恢复。** 默认模式也包含直清项，确认前请区分「移入回收站」和「直接彻底清理」。先备份重要文件，拿不准的项目取消勾选。

## 空间地图

面积越大，占用空间越多。点击目录可逐层查看，右键能在资源管理器定位。地图只读，右侧列出当前目录及其子目录里的大文件。

[![净界的空间地图，按占用面积查看文件和目录](docs/images/02-map.png)](docs/images/02-map.png)

## 从体检到清理

| 磁盘清理 | 重复文件 |
| --- | --- |
| [![体检结果与清理范围](docs/images/01-clean.png)](docs/images/01-clean.png) | [![重复组中的底本和待清理副本](docs/images/03-duplicates.png)](docs/images/03-duplicates.png) |
| 旧版本、视频母带等建议来自文件特征，展开佐证再判断。完成后可查看跳过原因。 | 按大小、头尾内容、完整 SHA-256 依次比对，每组至少保留一份。不同项目也可能需要相同的文件。 |

## 内存与启动项

| 内存管理 | 开机自启 |
| --- | --- |
| [![深色模式下的内存分组和保护状态](docs/images/04-memory.png)](docs/images/04-memory.png) | [![启动项的分类、备份和还原入口](docs/images/05-startup.png)](docs/images/05-startup.png) |
| 查看内存、分页文件和应用占用。带窗口的应用组只尝试正常退出。关闭应用前请先保存工作。 | 用户启动项修改前会备份。系统级修改需单独导出脚本，审阅后再决定是否运行。 |

*以上截图来自 v2.0.1 界面，使用演示数据。v2.0.2 更新了启动方式。点击可看原图，示例容量与耗时不代表你的电脑。*

## 图标和隐私

- **净界.exe** 已内嵌 10 个尺寸的程序图标。可右键创建桌面快捷方式，图标随程序显示。另有 [ICO](disk-cleaner/app/web/DiskSweep.ico)、[PNG](docs/images/DiskSweep.png) 和 [SVG](docs/images/DiskSweep.svg)。
- 界面只连接本机服务。浏览器启动链接含会话信息，请勿转发。日志与备份可能包含个人路径，分享工具请直接发送发布页链接。

## 校验与自测

本版 EXE 未签名。请从正式发布页获取完整 ZIP，核对校验值。遇到系统拦截请先停止并核实来源，保留系统防护。升级时单独解压到新目录，妥善保留旧版的日志和备份。

正式包 **DiskSweep_v2.0.2.zip** 共 232,677 字节。在下载目录打开 PowerShell，执行下方命令并核对 SHA-256。

```powershell
Get-FileHash -Algorithm SHA256 -LiteralPath '.\DiskSweep_v2.0.2.zip'
```

```text
28BE45ADD3C7439A9983E2FAA04085E64462C1A332731259D91B13DB75362C60
```

<details>
<summary>从源码运行及复现 10 项自测</summary>

[净界启动器](disk-cleaner/app/launcher.cs) 将 C# 引擎和四个固定 PowerShell 模块编入同一进程，调用系统的 Windows PowerShell 5.1 组件及 .NET Framework。双击不会启动 BAT、修改执行策略或安装服务。启动前会按构建时的 SHA-256 核对引擎和前端文件。可查看 [清理引擎](disk-cleaner/app/engine)、[前端](disk-cleaner/app/web) 和 [测试脚本](disk-cleaner/app/tests/run_tests.ps1)。

在 Windows 上从源码重新构建时，在 `disk-cleaner` 下打开 PowerShell，先确认本地源码可信。下列命令会重新生成 EXE。若修改了引擎或前端源码，请同步更新 `app/launcher.cs` 中对应文件的 SHA-256（Base64），重新编译再测。若使用正式包可直接跳到自测步骤。

```powershell
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe'
$sdk = Get-ChildItem -LiteralPath "$env:WINDIR\Microsoft.NET\assembly\GAC_MSIL\System.Management.Automation" -Recurse -Filter System.Management.Automation.dll -File | Select-Object -First 1 -ExpandProperty FullName
& $csc /nologo /target:winexe /platform:anycpu /langversion:5 /optimize+ /debug- /warnaserror+ `
    /win32icon:app\web\DiskSweep.ico /reference:System.Windows.Forms.dll `
    /reference:System.Web.Extensions.dll /reference:Microsoft.VisualBasic.dll "/reference:$sdk" `
    /resource:app\engine\rules.ps1,rules.ps1 /resource:app\engine\startup.ps1,startup.ps1 `
    /resource:app\engine\memory.ps1,memory.ps1 /resource:app\engine\server.ps1,server.ps1 `
    /out:净界.exe app\launcher.cs app\engine\core.cs app\engine\treemap.cs app\engine\dedup.cs
```

自测请选择刚解压、尚未使用的目录，保留已有的用户日志和备份。正式包已包含两个所需空目录，Git 源码需要补齐。完整自测还会调用本机已安装的 Chrome 或 Edge。

```powershell
# 在 disk-cleaner 目录内执行
[void][IO.Directory]::CreateDirectory("$PWD\app\logs")
[void][IO.Directory]::CreateDirectory("$PWD\app\backup")
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\app\tests\run_tests.ps1
```

发布前通过 10/10 项自测。清理验证使用隔离的临时文件，关闭进程使用模拟对象。

</details>

---

净界 DiskSweep 由卧笑盘清更名而来。旧版可在 [v2.0 发布页](https://github.com/woxiao498/DiskSweepWoxiao/releases/tag/v2.0) 获取。
