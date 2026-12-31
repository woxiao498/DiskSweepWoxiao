# Windows PowerShell 5.1. Shared read-only discovery for CLI and web.
Add-Type -AssemblyName Microsoft.VisualBasic,System.Web.Extensions
if (-not ('SafetyGuard' -as [type])) {
    $sources=@(Get-ChildItem -LiteralPath $PSScriptRoot -File -Filter '*.cs' | ForEach-Object { $_.FullName })
    Add-Type -Path $sources -ReferencedAssemblies System.Core,System.Web.Extensions,([Microsoft.VisualBasic.FileIO.FileSystem].Assembly.Location) -ErrorAction Stop
}
if ($PSScriptRoot) { $script:AppHome = Split-Path $PSScriptRoot -Parent }
else { $script:AppHome = Join-Path ([AppDomain]::CurrentDomain.BaseDirectory) 'app' }
[SafetyGuard]::ToolRoot = Split-Path $script:AppHome -Parent
$folders = Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders' -ErrorAction SilentlyContinue
$download = $folders.'{374DE290-123F-4565-9164-39C4925E467B}'
if (!$download) { $download = "$env:USERPROFILE\Downloads" }
[SafetyGuard]::Downloads = [Environment]::ExpandEnvironmentVariables($download).TrimEnd('\')

function Get-PlainChildren([string]$Folder, [string]$Mask='*', [switch]$Files) {
    if (![SafetyGuard]::NoLinks($Folder)) { return }
    try {
        $dir = [IO.DirectoryInfo]::new($Folder)
        if ($Files) { $all = $dir.EnumerateFiles($Mask) } else { $all = $dir.EnumerateDirectories($Mask) }
        foreach ($f in $all) { if ([SafetyGuard]::Plain($f)) { $f } }
    } catch { return }
}

function Get-QuickScan {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $drives = [DriveView]::All()
    $plan = @{}
    $temp = [SafetyGuard]::TempPath
    $local = $env:LOCALAPPDATA
    $roam = $env:APPDATA
    $docs = [Environment]::GetFolderPath('MyDocuments')
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    function Add-Candidate($path,$kind,$risk,$title,$desc,$effect,$direct=$false,$filter=$null) {
        if (!$path -or $plan.ContainsKey($path) -or ![SafetyGuard]::NoLinks($path)) { return }
        $i = [SweepItem]::new()
        $i.stage='quick'; $i.path=$path; $i.kind=$kind; $i.category=$kind; $i.risk=$risk
        $i.title=$title; $i.plainDesc=$desc; $i.consequence=$effect; $i.forceDirect=$direct
        if ($filter) { $i.filter=$filter }
        $plan[$path]=$i
    }
    Add-Candidate $temp temp safe '系统临时文件' '软件运行留下的临时碎屑，删了不影响任何个人文件' '只清 30 分钟前的临时碎屑，占用中的文件自动跳过。' $true
    $roots = @($docs,$local,$roam,"$roam\Tencent","$local\Tencent",$env:USERPROFILE)
    $installRoots = @([SafetyGuard]::Downloads)
    $squirrel = @("$local\SquirrelTemp")
    foreach ($d in $drives) {
        $root = $d.drive + ':\'
        $roots += $root.TrimEnd('\')
        if ($root.TrimEnd('\') -ne $env:SystemDrive) { $installRoots += $root }
        $squirrel += $root+'SquirrelTemp'
        Add-Candidate ($root+'$RECYCLE.BIN\'+$sid) recycle_bin safe ($d.drive+' 盘回收站') '已移入回收站的文件，清空后不可恢复。' '清空前扫一眼列表，确认里面没误删的宝贝。' $true
    }
    $updateText = '软件升级完忘删的旧安装包，本体已经装好，删了不影响使用。'
    foreach ($dir in (Get-PlainChildren $local '*-updater')) {
        Add-Candidate $dir.FullName updater safe ($dir.Name+' 更新包') '只检查升级包和补丁。' $updateText $false '\.(exe|nupkg|blockmap)$'
    }
    foreach ($path in $squirrel) { Add-Candidate $path squirrel safe '软件更新残留' 'Squirrel 安装临时目录' $updateText }
    Add-Candidate "$local\CrashDumps" dumps safe '程序崩溃转储' '软件报错时的调试包' '不影响软件运行，若正在排查崩溃请先保留。'
    foreach ($base in @($temp,$local)) {
        foreach ($dir in (Get-PlainChildren $base 'playwright_*')) {
            if ($dir.Name -cmatch '^playwright_(chromium|webkit|firefox)dev_profile-[A-Za-z0-9]+$') {
                Add-Candidate $dir.FullName profile safe 'Playwright 临时浏览器' '自动化测试临时配置' '仅清过期的测试配置，日常浏览器不受影响。'
            }
        }
    }
    foreach ($key in @('WeChat','Weixin')) {
        $wx = Get-ItemProperty -LiteralPath "HKCU:\Software\Tencent\$key" -ErrorAction SilentlyContinue
        foreach ($base in @($wx.FileSavePath,$wx.SavePath,$wx.DataPath)) {
            if ($base -match '^[A-Za-z]:\\') { $roots+=$base.TrimEnd('\') }
        }
    }
    $chat = '绝对不动聊天记录和手机备份；仅清临时图片缓存与运行日志，下次翻很久以前的聊天图可能重新加载 1–2 秒。'
    foreach ($base in ($roots | Where-Object { $_ } | Sort-Object -Unique)) {
        foreach ($family in @('xwechat_files','WeChat Files','Tencent Files')) {
            $root = "$base\$family"
            if ([IO.Path]::GetFileName($base) -eq $family) { $root=$base }
            foreach ($dir in (Get-PlainChildren $root)) {
                $account = $dir.FullName
                switch ($family) {
                    'xwechat_files' { Add-Candidate "$account\cache" chat review '微信图片缓存' '微信 4.0 临时文件' $chat $true }
                    'WeChat Files' { Add-Candidate "$account\FileStorage\Cache" chat review '微信图片缓存' '微信 3.x 临时文件' $chat $true }
                    'Tencent Files' { Add-Candidate "$account\nt_qq\nt_data\log" chat review 'QQ 运行日志' 'QQ NT 诊断记录' $chat $true }
                }
            }
        }
    }
    $browser = '绝对不动保存的密码、登录状态和书签；若浏览器正开着，占用中的文件会自动跳过，关掉浏览器再清可多释放空间。'
    foreach ($product in @('Google\Chrome','Microsoft\Edge')) {
        foreach ($profile in (Get-PlainChildren "$local\$product\User Data")) {
            foreach ($sub in @('Cache\Cache_Data','Code Cache','GPUCache')) {
                Add-Candidate ($profile.FullName+'\'+$sub) browser review ((Split-Path $product -Leaf)+' · '+$profile.Name+' 网页缓存') $sub $browser $true
            }
        }
    }
    foreach ($product in @('JianyingPro','CapCut')) {
        Add-Candidate "$local\$product\User Data\Cache" video review ($product+' 剪辑缓存') '剪辑产生的临时资源' '不动草稿工程，下次打开可能需要重建预览。' $true
    }
    $aeParents = @("$temp\Adobe\After Effects","$roam\Adobe\Common","$local\Adobe\After Effects","$roam\Adobe\After Effects")
    foreach ($base in $aeParents) {
        foreach ($dir in (Get-PlainChildren $base)) {
            $candidates = @(Get-PlainChildren $dir.FullName '*Disk Cache*')
            if ($dir.Name -match 'Disk Cache') { $candidates += $dir }
            foreach ($cache in $candidates) {
                Add-Candidate $cache.FullName ae review 'After Effects 磁盘缓存' '含 .aecache 的磁盘缓存目录' '不动工程和素材，下次预览会重新渲染。' $true
            }
        }
    }
    foreach ($base in ($installRoots | Sort-Object -Unique)) {
        foreach ($file in (Get-PlainChildren $base -Files)) {
            if ($file.Extension -in '.exe','.msi' -and $file.Name -match '(setup|installer|[_.-]inst|offline|miniloader)' -and $file.Length -ge 10MB -and $file.LastWriteTimeUtc -lt [datetime]::UtcNow.AddDays(-14)) {
                Add-Candidate $file.FullName installer review $file.Name '超过 14 天的疑似安装包' '装完软件后通常可删；如果某个 .exe 是免安装绿色软件本体，请不要勾选！'
            }
        }
    }
    # Separate nested rules before counting. The parent never consumes a child's files.
    foreach ($i in $plan.Values) {
        $i.except = @($plan.Keys | Where-Object { $_ -ne $i.path -and [SafetyGuard]::Under($_,$i.path) })
    }
    $items = [SafeCleaner]::Measure([SweepItem[]]@($plan.Values))
    return @{drives=$drives;items=$items;elapsedMs=$clock.ElapsedMilliseconds}
}

function Resolve-SweepDrives([string[]]$Letters) {
    $ready = @([DriveView]::All() | ForEach-Object { $_.drive })
    if (!$Letters.Count) { throw '请先选择磁盘' }
    foreach ($letter in ($Letters | Sort-Object -Unique)) {
        if ($letter -notmatch '^[a-zA-Z]$' -or $letter -notin $ready) { throw '无效的固定盘' }
        $letter.ToUpperInvariant()+':\'
    }
}
