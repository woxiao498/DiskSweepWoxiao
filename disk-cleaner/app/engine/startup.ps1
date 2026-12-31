# Machine entries are inventory only. Exporting scripts never runs them.
$script:runKey = 'Software\Microsoft\Windows\CurrentVersion\Run'
$script:approvalKey = 'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved'
$script:backup = "$script:AppHome\backup"
$script:journal = "$script:backup\startup_changes.json"
$script:startupIndex = @{}
$script:important = '(?i)Hips|sysdiag|Huorong|火绒|Defender|SecurityHealth|安全|杀毒|360|antivirus|security|NVIDIA|nvcontainer|(?<![a-z0-9])(?:AMD|Intel)(?![a-z0-9])|Realtek|Vanguard|AntiCheatExpert|\bACE(?:\b|Base|Guard|Service|Driver|[-_])|Everything|ClickToRun|vgc\b|vgk\b|EasyAntiCheat|BattlEye|驱动|OneDriveSetup|Synaptics|Qualcomm'
function Get-Executable([string]$Command) {
    $s = [Environment]::ExpandEnvironmentVariables($Command.Trim())
    if ($s -match '^"([^"]+)"') { return $Matches[1] }
    if ($s -match '^(.*?\.(?:exe|com|bat|cmd|ps1|vbs))(?=\s|$)') { return $Matches[1] }
    return ($s -split '\s+')[0]
}
function Test-StartupProtection($name,$command,$exe) {
    # Registry keys, shortcut locations and command arguments are not executable paths.
    if (!$exe) { return $true }
    return "$name $command" -match $script:important -or
        $exe.Replace('/','\') -match '(?:^|\\)(?:Windows\\(?:System32|SysWOW64)\\|Microsoft\\Windows\\|WindowsApps\\Microsoft)'
}
function Get-Approval($key,$name) {
    $values = Get-Item -LiteralPath $key -ErrorAction SilentlyContinue
    if ($values -and $name -in $values.GetValueNames()) {
        $raw=$values.GetValue($name)
        if ($raw -is [byte[]] -and $raw.Length) { return [Convert]::ToBase64String($raw) }
    }
    return ''
}
function Add-StartupEntry($source,$name,$command,$user,$enabled,$detail,$approval='',$approvedName='') {
    $exe = Get-Executable "$command"
    $group='optional'
    $explain='关闭后不会跟着开机启动，需要时再手动打开。'
    $state=''
    if ($approval) {
        if (!$approvedName) { $approvedName=$name }
        $state=Get-Approval $approval $approvedName
        if ($state) { $enabled=([Convert]::FromBase64String($state)[0] -notin 3,7) }
    }
    if ((Test-StartupProtection $name $command $exe) -or $source -eq 'approval' -or ($source -eq 'service' -and $detail -match $script:important)) {
        $group='protected'; $explain='系统、安全、驱动或目标不明的项目，已锁定。'
    } elseif ($exe -match '^[a-zA-Z]:\\' -and [IO.Directory]::Exists([IO.Path]::GetPathRoot($exe)) -and !(Test-Path -LiteralPath $exe -PathType Leaf -ErrorAction SilentlyContinue)) {
        $group='zombie'; $explain='找不到启动文件，可能已卸载或移到别处，请核对路径。'
    } elseif ($source -eq 'service') {
        $explain='第三方后台服务，改为手动可能影响软件功能。'
    } elseif ($source -eq 'task') { $explain='定时或登录时执行的任务，禁用可能影响更新或备份。' }
    $id=[guid]::NewGuid().ToString('N')
    $entry=[ordered]@{startupId=$id;source=$source;name=$name;command=$command;group=$group;userLevel=[bool]$user;enabled=[bool]$enabled;explanation=$explain;detail=$detail;approval=$approval;approvedName=$approvedName;initial=$state}
    $script:startupIndex[$id]=$entry
}
function Get-StartupList {
    $script:startupIndex=@{}
    $warnings=@()
    foreach ($hive in 'HKCU','HKLM','WOW') {
        $key="HKLM:\$script:runKey"; $approval="HKLM:\$script:approvalKey\Run"
        if ($hive -eq 'HKCU') { $key="HKCU:\$script:runKey";$approval="HKCU:\$script:approvalKey\Run" }
        if ($hive -eq 'WOW') { $key='HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run';$approval="HKLM:\$script:approvalKey\Run32" }
        $reg=Get-Item -LiteralPath $key -ErrorAction SilentlyContinue
        if (!$reg) { continue }
        foreach ($name in $reg.GetValueNames()) {
            if ($name -and $reg.GetValueKind($name) -in 'String','ExpandString') {
                Add-StartupEntry 'run' $name ($reg.GetValue($name)) ($hive -eq 'HKCU') $true $key $approval
            }
        }
    }
    $shell=New-Object -ComObject WScript.Shell
    foreach ($special in 'Startup','CommonStartup') {
        $dir=[Environment]::GetFolderPath($special)
        $hive=if ($special -eq 'Startup') {'HKCU:'} else {'HKLM:'}
        foreach ($file in (Get-PlainChildren $dir -Files)) {
            if ($file.Name -eq 'desktop.ini') { continue }
            if ($file.Extension -ne '.lnk') {
                Add-StartupEntry 'folder' $file.Name '' $false $true $file.FullName "$hive\$script:approvalKey\StartupFolder"
                continue
            }
            try {
                $link=$shell.CreateShortcut($file.FullName)
                $cmd=if ($link.TargetPath) { '"'+$link.TargetPath+'" '+$link.Arguments } else { '' }
                Add-StartupEntry 'folder' $file.Name $cmd ($special -eq 'Startup') $true $file.FullName "$hive\$script:approvalKey\StartupFolder"
            } catch { $warnings+='有快捷方式不可读' }
        }
    }
    foreach ($hive in 'HKCU:','HKLM:') {
        foreach ($key in (Get-ChildItem -LiteralPath "$hive\$script:approvalKey" -ErrorAction SilentlyContinue)) {
            $location="$hive\$script:approvalKey\$($key.PSChildName)"
            foreach ($name in $key.GetValueNames()) {
                $known=$false
                foreach ($row in $script:startupIndex.Values) {
                    if ($row.approval -eq $location -and $row.name -eq $name) { $known=$true;break }
                }
                if (!$known -and $name) { Add-StartupEntry approval $name '' $false $true $location $location }
            }
        }
    }
    try {
        $me=[Security.Principal.WindowsIdentity]::GetCurrent()
        foreach ($t in (Get-ScheduledTask -ErrorAction Stop)) {
            if ($t.TaskPath -like '\Microsoft\*') { continue }
            $taskName=$t.TaskPath+$t.TaskName
            $user=($t.Principal.UserId -in @($me.Name,$me.User.Value,$env:USERNAME) -and $t.Principal.RunLevel -ne 'Highest')
            $cmd=(@($t.Actions | ForEach-Object { if ($_.Execute) { '"'+$_.Execute.Trim('"')+'" '+$_.Arguments } }) -join ' | ')
            Add-StartupEntry task $taskName $cmd $user ($t.State -ne 'Disabled') $t.TaskPath
        }
    } catch { $warnings+='未能读全计划任务' }
    try {
        foreach ($s in (Get-CimInstance Win32_Service -Filter "StartMode='Auto'" -ErrorAction Stop)) {
            if (!$s.PathName -or [SafetyGuard]::Under((Get-Executable $s.PathName),$env:SystemRoot)) { continue }
            Add-StartupEntry service $s.Name $s.PathName $false $true $s.DisplayName
        }
    } catch { $warnings+='未能读全自动服务' }
    $list=@($script:startupIndex.Values | Sort-Object { $_.name })
    return @{items=$list;warnings=$warnings;canRestore=(Test-Path -LiteralPath $script:journal)}
}

function Write-BackupJson($path,$data) {
    if (![SafetyGuard]::NoLinks($script:backup)) { throw '备份目录不可用' }
    $json=ConvertTo-Json -InputObject $data -Depth 8
    $tempFile=$path+'.'+[guid]::NewGuid().ToString('N')
    [IO.File]::WriteAllText($tempFile,$json,[Text.Encoding]::UTF8)
    if ([IO.File]::Exists($path)) { [IO.File]::Replace($tempFile,$path,$path+'.previous')
        [IO.File]::Delete($path+'.previous') }
    else { [IO.File]::Move($tempFile,$path) }
}
function Save-Initial {
    if (![SafetyGuard]::NoLinks($script:backup)) { throw '请检查备份目录' }
    $reg="$script:backup\HKCU_Run_initial.reg"
    $snapshot="$script:backup\startup_initial_backup.json"
    if (!(Test-Path -LiteralPath $reg)) {
        if (Test-Path -LiteralPath "HKCU:\$script:runKey") {
            & "$env:SystemRoot\System32\reg.exe" export "HKCU\$script:runKey" $reg | Out-Null
            if ($LASTEXITCODE -ne 0) { throw '无法备份注册表' }
        } else { 'Windows Registry Editor Version 5.00' | Set-Content -LiteralPath $reg -Encoding Unicode }
    }
    if (!(Test-Path -LiteralPath $snapshot)) { Write-BackupJson $snapshot @($script:startupIndex.Values) }
}
function Set-UserEntry($row,[bool]$enabled,[bool]$restore) {
    if (!$row.userLevel -or $row.group -eq 'protected' -or (Test-StartupProtection $row.name $row.command (Get-Executable $row.command))) { throw '受保护' }
    if ($row.source -eq 'task') {
        $task=Get-ScheduledTask -ErrorAction Stop | Where-Object { $_.TaskPath -eq $row.detail -and ($_.TaskPath+$_.TaskName) -eq $row.name }
        $me=[Security.Principal.WindowsIdentity]::GetCurrent()
        if (@($task).Count -ne 1 -or $task.Principal.UserId -notin @($me.Name,$me.User.Value,$env:USERNAME)) { throw '任务归属已改变' }
        $actual=(@($task.Actions | ForEach-Object { if ($_.Execute) { '"'+$_.Execute.Trim('"')+'" '+$_.Arguments } }) -join ' | ')
        if ($actual -ne $row.command -or $task.Principal.RunLevel -eq 'Highest') { throw '任务已更改' }
        if ($enabled) { $task | Enable-ScheduledTask -ErrorAction Stop | Out-Null }
        else { $task | Disable-ScheduledTask -ErrorAction Stop | Out-Null }
        return
    }
    if ($row.source -notin 'run','folder' -or $row.approval -notin @("HKCU:\$script:approvalKey\Run","HKCU:\$script:approvalKey\StartupFolder")) { throw '不可改动' }
    if ($row.source -eq 'run') {
        $key=Get-Item -LiteralPath "HKCU:\$script:runKey"
        if ($key.GetValue($row.name) -ne $row.command) { throw '启动命令已变化' }
        if ($row.group -eq 'zombie' -and !$enabled -and !$restore) {
            $writable=[Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($script:runKey,$true)
            try { $writable.DeleteValue($row.name) } finally { $writable.Dispose() }
            return
        }
    } else {
        if (![SafetyGuard]::NoLinks($row.detail)) { throw '快捷方式已改变' }
        $lnk=(New-Object -ComObject WScript.Shell).CreateShortcut($row.detail)
        if (('"'+$lnk.TargetPath+'" '+$lnk.Arguments) -ne $row.command) { throw '快捷方式已变化' }
    }
    $key=[Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($row.approval.Substring(6))
    try {
        if ($restore -and !$row.initial) { $key.DeleteValue($row.name,$false);return }
        if ($restore) { $bytes=[Convert]::FromBase64String($row.initial) }
        else {
            $bytes=New-Object byte[] 12
            $bytes[0]=2
            if (!$enabled) { $bytes[0]=3;[BitConverter]::GetBytes([datetime]::UtcNow.ToFileTimeUtc()).CopyTo($bytes,4) }
        }
        $key.SetValue($row.name,$bytes,[Microsoft.Win32.RegistryValueKind]::Binary)
    } finally { $key.Dispose() }
}

function Switch-Startup([string]$id,[bool]$enabled) {
    $row=$script:startupIndex[$id]
    if (!$row -or !$row.userLevel -or $row.group -eq 'protected') { throw '不可修改此项' }
    if ($row.enabled -eq $enabled -and !($row.group -eq 'zombie' -and !$enabled)) { return }
    Save-Initial
    $entries=@()
    if (Test-Path -LiteralPath $script:journal) { $entries=@(Get-Content -Raw -Encoding UTF8 -LiteralPath $script:journal | ConvertFrom-Json) }
    if (!($entries | Where-Object { $_.detail -eq $row.detail -and $_.name -eq $row.name })) {
        if ($row.source -eq 'run') {
            $reg=Get-Item -LiteralPath "HKCU:\$script:runKey"
            $row.raw=$reg.GetValue($row.name,$null,[Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            $row.valueType=$reg.GetValueKind($row.name).ToString()
        }
        $entries+=$row
        Write-BackupJson $script:journal $entries
    }
    Set-UserEntry $row $enabled $false
    $script:startupIndex=@{}
}
function Restore-Startup {
    if (!(Test-Path -LiteralPath $script:journal)) { return @{restored=0;skipped=0} }
    $entries=@(Get-Content -Raw -Encoding UTF8 -LiteralPath $script:journal | ConvertFrom-Json)
    $failed=@()
    foreach ($row in $entries) {
        try {
            if (!$row.userLevel -or $row.group -eq 'protected' -or (Test-StartupProtection $row.name $row.command (Get-Executable $row.command))) { throw '受保护' }
            if ($row.source -eq 'run' -and $row.group -eq 'zombie' -and $row.detail -eq "HKCU:\$script:runKey") {
                $key=[Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($script:runKey,$true)
                try {
                    if ($null -eq $key.GetValue($row.name)) { $key.SetValue($row.name,$row.raw,[Microsoft.Win32.RegistryValueKind]$row.valueType) }
                } finally { $key.Dispose() }
            }
            Set-UserEntry $row $row.enabled $true
        } catch { $failed+=$row }
    }
    if ($failed.Count) { Write-BackupJson $script:journal $failed }
    else { [IO.File]::Delete($script:journal) }
    $script:startupIndex=@{}
    return @{restored=($entries.Count-$failed.Count);skipped=$failed.Count}
}

function Export-AdminScripts($body) {
    $selected=@()
    foreach ($type in 'serviceNames','hklmNames','adminTaskNames') {
        foreach ($name in $body[$type]) {
            $matchesList=@($script:startupIndex.Values | Where-Object {
                !$_.userLevel -and $_.name -ceq $name -and (
                    ($type -eq 'serviceNames' -and $_.source -eq 'service') -or
                    ($type -eq 'hklmNames' -and $_.source -in 'run','folder') -or
                    ($type -eq 'adminTaskNames' -and $_.source -eq 'task'))
            })
            if ($matchesList.Count -ne 1 -or $matchesList[0].group -eq 'protected' -or !$matchesList[0].enabled) { throw '系统项不存在、重名、已禁用或受保护' }
            $row=$matchesList[0]
            if ($row.source -eq 'service') {
                $row.delayed=[bool](Get-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\$name" -ErrorAction SilentlyContinue).DelayedAutoStart
            }
            $selected+=$row
        }
    }
    if (!$selected.Count -or ![SafetyGuard]::NoLinks($script:backup)) { throw '未选择有效项' }
    $dest="$script:backup\admin-scripts"
    [void][IO.Directory]::CreateDirectory($dest)
    if (![SafetyGuard]::NoLinks($dest)) { throw '导出目录不可用' }
    # Input remains literal JSON data. No command line from inventory is executed.
    $template=@'
$principal=[Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
if (!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host '请右键点击对应的 .bat 文件，选择【以管理员身份运行】'
    exit 1
}
# 仅处理下方导出时选中的项目。不会停止正在运行的服务。
$ErrorActionPreference='Stop'
$restore=__MODE__
$entries=ConvertFrom-Json -InputObject '__DATA__'
foreach ($item in $entries) {
    $name=$item.name
    Write-Host $name
    switch ($item.source) {
        'service' {
            $svc=Get-CimInstance Win32_Service | Where-Object { $_.Name -eq $name }
            if (!$svc -or $svc.PathName -ne $item.command) { throw '服务已改变' }
            $mode=if (!$restore) {'demand'} elseif ($item.delayed) {'delayed-auto'} else {'auto'}
            & "$env:SystemRoot\System32\sc.exe" config $name start= $mode
            if ($LASTEXITCODE) { throw '服务设置失败' }
        }
        'task' {
            $task=Get-ScheduledTask | Where-Object { $_.TaskPath -eq $item.detail -and ($_.TaskPath+$_.TaskName) -eq $name }
            if (@($task).Count -ne 1) { throw '找不到原任务' }
            $cmd=(@($task.Actions | ForEach-Object { if ($_.Execute) { '"'+$_.Execute.Trim('"')+'" '+$_.Arguments } }) -join ' | ')
            if ($cmd -ne $item.command) { throw '任务已改变' }
            if ($restore) { $task | Enable-ScheduledTask } else { $task | Disable-ScheduledTask }
        }
        default {
            if ($item.source -eq 'run' -and (Get-Item -LiteralPath $item.detail).GetValue($name) -ne $item.command) { throw '命令已改变' }
            if ($item.source -eq 'folder') {
                $link=(New-Object -ComObject WScript.Shell).CreateShortcut($item.detail)
                if (('"'+$link.TargetPath+'" '+$link.Arguments) -ne $item.command) { throw '快捷方式已改变' }
            }
            $key=[Microsoft.Win32.Registry]::LocalMachine.CreateSubKey($item.approval.Substring(6))
            try {
                if (!$restore) {
                    $bytes=New-Object byte[] 12
                    $bytes[0]=3
                    [BitConverter]::GetBytes([datetime]::UtcNow.ToFileTimeUtc()).CopyTo($bytes,4)
                    $key.SetValue($name,$bytes,[Microsoft.Win32.RegistryValueKind]::Binary)
                } elseif ($item.initial) {
                    $key.SetValue($name,[Convert]::FromBase64String($item.initial),[Microsoft.Win32.RegistryValueKind]::Binary)
                } else { $key.DeleteValue($name,$false) }
            } finally { $key.Dispose() }
        }
    }
}
Write-Host '操作完成，请重启后核对。'
'@
    $data=(ConvertTo-Json -InputObject $selected -Depth 5 -Compress).Replace("'","''")
    foreach ($action in 'apply','restore') {
        $file=$action+'_admin_optimize.ps1'
        $bat=if ($action -eq 'apply') { '01_右键以管理员身份运行_应用优化.bat' } else { '02_右键以管理员身份运行_一键还原.bat' }
        $mode=if ($action -eq 'apply') { '$false' } else { '$true' }
        $content=$template.Replace('__MODE__',$mode).Replace('__DATA__',$data)
        $lines=@('@echo off','pushd "%~dp0"',('powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\'+$file+'"'),'popd','pause')
        foreach ($target in @($file,$bat)) {
            if ([IO.File]::Exists("$dest\$target")) {
                if (![SafetyGuard]::NoLinks("$dest\$target")) { throw '脚本路径异常' }
                [IO.File]::Copy("$dest\$target","$dest\$target.$([datetime]::Now.Ticks).bak")
                [IO.File]::Delete("$dest\$target")
            }
        }
        [IO.File]::WriteAllText("$dest\$file",$content,[Text.Encoding]::UTF8)
        [IO.File]::WriteAllLines("$dest\$bat",$lines,[Text.Encoding]::ASCII)
    }
    return $dest
}
