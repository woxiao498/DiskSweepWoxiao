# Process identifiers are never accepted from the browser. Every refresh replaces the allowlist.
$script:memoryIndex=@{}
$script:memoryCore='^(System|Idle|Registry|smss|csrss|wininit|winlogon|services|lsass|svchost|dwm|explorer|fontdrvhost|Memory Compression|RuntimeBroker|SearchHost|StartMenuExperienceHost|ShellExperienceHost|Taskmgr|conhost|powershell|pwsh|cmd|WindowsTerminal|chrome|msedge|msedgewebview2|firefox|brave|opera|vivaldi|QQBrowser|browser|sihost|audiodg|spoolsv|WmiPrvSE|TextInputHost|Secure System)$'
$script:secureApp='Hips|sysdiag|Huorong|火绒|Defender|MsMpEng|SecurityHealth|NisSrv|360|antivirus|NVIDIA|nvcontainer|^nv|^AMD|^ati|Intel|igfx|Realtek|RtkAudio|Vanguard|^vgc$|^vgk$|^ACE|AntiCheatExpert|EasyAntiCheat|BattlEye|BEService|Everything|VPN|WireGuard|tailscale|clash|sing-box|zerotier|wintun'
$script:creativeApp='^(WINWORD|EXCEL|POWERPNT|wps|et|wpp|AfterFX|Adobe Premiere Pro|Photoshop|Illustrator|blender|JianyingPro|CapCut|obs64|Code|devenv|idea64|pycharm64|Godot.*|Unity|notepad|notepad\+\+|ChatGPT|codex|DeepSeek Harness|WorkBuddy|Doubao|Feishu|DingTalk)$'
$script:temporaryApp='^(哔哩哔哩|bilibili|cloudmusic|QQMusic|SodaMusic|BaiduNetdisk|QuarkCloudDrive|wallpaper32|wallpaper64|KOOK|Discord|steam|steamwebhelper|EpicGamesLauncher|wegame|QQ|WeChat|Weixin|i4Tools)$'

function Get-MemoryOverview {
    $os=Get-CimInstance -ClassName Win32_OperatingSystem -Property TotalVisibleMemorySize,FreePhysicalMemory,LastBootUpTime -ErrorAction Stop
    $total=[long]$os.TotalVisibleMemorySize*1KB
    $free=[long]$os.FreePhysicalMemory*1KB
    $percent=[Math]::Round(100.0*($total-$free)/$total,1)
    $status=if ($percent -ge 85) {'critical'} elseif ($percent -ge 70) {'warning'} else {'healthy'}
    $up=(Get-Date)-$os.LastBootUpTime
    $tip=if ($up.TotalDays -gt 5) { "电脑已连续开机 $($up.Days) 天，建议通过【重启】而非关机彻底清空内核缓存。" } else { '' }
    $alloc=0L;$current=0L;$peak=0L
    foreach ($page in (Get-CimInstance -ClassName Win32_PageFileUsage -ErrorAction SilentlyContinue)) {
        $alloc+=$page.AllocatedBaseSize;$current+=$page.CurrentUsage;$peak+=$page.PeakUsage
    }
    return [ordered]@{totalBytes=$total;usedBytes=($total-$free);freeBytes=$free;usedPercent=$percent;status=$status
        pageFileAllocMB=$alloc;pageFileCurrentMB=$current;pageFilePeakMB=$peak
        uptimeSeconds=[long]$up.TotalSeconds;uptimeText=('{0} 天 {1} 小时 {2} 分钟' -f $up.Days,$up.Hours,$up.Minutes);uptimeTip=$tip}
}
function Get-ProcessAncestors {
    $parents=@{};$locked=@{}
    foreach ($entry in (Get-CimInstance -ClassName Win32_Process -Property ProcessId,ParentProcessId -ErrorAction Stop)) {
        $parents[[int]$entry.ProcessId]=[int]$entry.ParentProcessId
    }
    $id=[int]$PID
    while ($id -gt 0 -and !$locked[$id]) { $locked[$id]=$true;$id=$parents[$id] }
    return $locked
}
function Get-MemoryCategory($name,$path,$ancestor) {
    if ($ancestor -or $name -match $script:memoryCore -or $name -match $script:secureApp) {return 'core'}
    if ($name -match $script:creativeApp) {return 'creative'}
    if ($path -and ([SafetyGuard]::Under($path,$env:SystemRoot) -or [SafetyGuard]::Under($path,[SafetyGuard]::ToolRoot) -or
        $path -match '\\(Huorong|Defender|NVIDIA|AMD|Intel|Realtek|Riot Vanguard|AntiCheatExpert|EasyAntiCheat|BattlEye|Everything|[^\\]*VPN)(\\| )')) {return 'core'}
    if ($name -match $script:temporaryApp) {return 'safe_close'}
    return 'other'
}
function Get-MemoryInventory($ancestors) {
    foreach ($proc in [Diagnostics.Process]::GetProcesses()) {
        try {
            $name=$proc.ProcessName;$id=$proc.Id
            $path='';$title='';$start=0L;$window=$false;$session=-1
            try { $path=[string]$proc.MainModule.FileName } catch {}
            try { $start=$proc.StartTime.ToUniversalTime().Ticks;$session=$proc.SessionId } catch {}
            try { $window=($proc.MainWindowHandle -ne [IntPtr]::Zero);$title=$proc.MainWindowTitle } catch {}
            [pscustomobject]@{name=$name;id=$id;path=$path;start=$start;session=$session;window=$window;title=$title
                working=[long]$proc.WorkingSet64;private=[long]$proc.PrivateMemorySize64}
        } catch { continue } finally { $proc.Dispose() }
    }
}
function Get-MemoryStatus {
    $summary=Get-MemoryOverview
    $ancestors=Get-ProcessAncestors
    $session=[Diagnostics.Process]::GetCurrentProcess().SessionId
    $byName=@{};$next=@{}
    foreach ($member in (Get-MemoryInventory $ancestors)) {
        $name=$member.name
        if (!$byName.ContainsKey($name)) {
            $byName[$name]=[ordered]@{name=$name;groupId=[guid]::NewGuid().ToString('N');category='other'
                procCount=0;workingSetBytes=0L;privateBytes=0L;exePath='';hasWindow=$false;sampleTitle='';explanation=''}
            $next[$byName[$name].groupId]=[Collections.Generic.List[object]]::new()
        }
        $g=$byName[$name]
        $type=Get-MemoryCategory $name $member.path $ancestors[$member.id]
        if ($type -eq 'safe_close' -and (!$member.path -or !$member.start -or $member.session -ne $session)) { $type='core' }
        if ($g.category -ne 'core') { $g.category=$type }
        $g.procCount++;$g.workingSetBytes+=$member.working;$g.privateBytes+=$member.private
        if (!$g.exePath) { $g.exePath=$member.path }
        if ($member.window) { $g.hasWindow=$true;if (!$g.sampleTitle) { $g.sampleTitle=$member.title } }
        $next[$g.groupId].Add($member)
    }
    $groups=@($byName.Values | Sort-Object { $_.workingSetBytes } -Descending | Select-Object -First 25)
    $index=@{}
    foreach ($g in $groups) {
        $g.explanation=switch ($g.category) {
            core {'系统、安全、浏览器或工具运行所需，已锁定。'}
            creative {'可能含未保存作品，请手动保存后关闭。'}
            safe_close {'可稍后重开。请先完成聊天、同步、下载和游戏存档。'}
            default {'未列入安全退出清单，仅供查看。'}
        }
        $index[$g.groupId]=@{category=$g.category;name=$g.name;members=$next[$g.groupId]}
    }
    $script:memoryIndex=$index
    $summary.groups=$groups
    return $summary
}

function Test-LiveMember($proc,$member,$ancestors) {
    try {
        $proc.Refresh()
        return !$proc.HasExited -and $proc.Id -eq $member.id -and $proc.ProcessName -eq $member.name -and
            $proc.StartTime.ToUniversalTime().Ticks -eq $member.start -and $proc.SessionId -eq $member.session -and
            $proc.MainModule.FileName -eq $member.path -and
            (Get-MemoryCategory $proc.ProcessName $member.path $ancestors[$proc.Id]) -eq 'safe_close'
    } catch {return $false}
}
function Invoke-MemoryLighten($ids,[bool]$allowForce) {
    $chosen=@{};$targets=@()
    foreach ($id in $ids) {
        $g=$script:memoryIndex[$id]
        if (!$g -or $chosen.ContainsKey($id) -or $g.category -ne 'safe_close' -or $g.name -notmatch $script:temporaryApp) {throw '分组无效或受保护'}
        $chosen[$id]=$g
    }
    $before=Get-MemoryOverview
    $ancestors=Get-ProcessAncestors
    try {
        # Validate the complete snapshot before signaling even one window.
        foreach ($g in $chosen.Values) {
            foreach ($member in $g.members) {
                if ($member.name -ne $g.name -or $member.id -eq $PID -or $ancestors[$member.id]) {throw '受保护进程'}
                $p=Get-Process -Id $member.id -ErrorAction Stop
                $targets+=@{process=$p;member=$member;window=$member.window}
                if (!(Test-LiveMember $p $member $ancestors)) {throw '进程已变化，请刷新'}
            }
        }
        $script:memoryIndex=@{}
        $wait=[Diagnostics.Stopwatch]::StartNew()
        foreach ($t in $targets) {
            $p=$t.process
            if (!(Test-LiveMember $p $t.member $ancestors)) {continue}
            try { if ($p.MainWindowHandle -ne [IntPtr]::Zero) { $t.window=$true;[void]$p.CloseMainWindow() } } catch { $t.window=$true }
        }
        foreach ($t in $targets) {
            if ($t.window) { try { [void]$t.process.WaitForExit([Math]::Max(0,3000-[int]$wait.ElapsedMilliseconds)) } catch {} }
        }
        if ($allowForce) {
            $ancestors=Get-ProcessAncestors
            # Protect the whole group if a window was seen or membership changed while waiting.
            $noForce=@{}
            foreach ($t in $targets) { if ($t.window) { $noForce[$t.member.name]=$true } }
            foreach ($g in $chosen.Values) {
                if ($noForce[$g.name]) {continue}
                $live=@()
                try {
                    $live=@(Get-Process -Name $g.name -ErrorAction Stop)
                    if ($live.Count -ne $g.members.Count) { $noForce[$g.name]=$true;continue }
                    foreach ($p in $live) {
                        if ($p.Id -notin $g.members.id -or $p.MainWindowHandle -ne [IntPtr]::Zero) { $noForce[$g.name]=$true;break }
                    }
                } catch { $noForce[$g.name]=$true }
                finally { foreach ($p in $live) { $p.Dispose() } }
            }
            foreach ($t in $targets) {
                $p=$t.process
                if ($noForce[$t.member.name] -or !(Test-LiveMember $p $t.member $ancestors)) {continue}
                try {
                    if ($p.MainWindowHandle -ne [IntPtr]::Zero) { $noForce[$t.member.name]=$true;continue }
                    $p.Kill();[void]$p.WaitForExit(500)
                } catch { $noForce[$t.member.name]=$true }
            }
        }
        $results=@(foreach ($g in $chosen.Values) {
            $closed=0;$freed=0L
            foreach ($t in $targets) {
                if ($t.member.name -eq $g.name -and $t.process.HasExited) { $closed++;$freed+=$t.member.working }
            }
            $remaining=$g.members.Count-$closed
            $status=if (!$remaining) {'closed'} elseif ($closed) {'partial'} else {'skipped'}
            $reason=if (!$remaining) {'已退出'} elseif (!$allowForce) {'未响应关闭请求，请右键托盘退出或勾选允许强制结束'} else {'仍有进程运行，请检查窗口或权限并手动退出。'}
            @{name=$g.name;closedCount=$closed;remainingCount=$remaining;freedEstimateBytes=$freed;status=$status;reason=$reason}
        })
        return @{before=$before;after=(Get-MemoryOverview);results=$results}
    } finally { foreach ($t in $targets) { $t.process.Dispose() } }
}
