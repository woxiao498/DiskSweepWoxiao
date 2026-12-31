$ErrorActionPreference='Stop'
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
try {
    . "$PSScriptRoot\engine\rules.ps1"
    $json=$args -contains '--json'
    $deep=[array]::IndexOf($args,'--scan-deep')
    $duplicates=[array]::IndexOf($args,'--dedup-scan')
    if ($args -contains '--memory-status') {
        . "$PSScriptRoot\engine\memory.ps1"
        $data=Get-MemoryStatus
        $text=ConvertTo-Json -InputObject $data -Depth 6 -Compress
    } elseif ($duplicates -ge 0) {
        if ($duplicates+1 -ge $args.Length) { throw '请提供盘符' }
        $drives=@(Resolve-SweepDrives ($args[$duplicates+1] -split ','))
        $index=[array]::IndexOf($args,'--min-mb')
        if ($index -ge 0 -and ($index+1 -ge $args.Length -or [string]::IsNullOrWhiteSpace($args[$index+1]) -or $args[$index+1] -like '--*')) {
            throw '--min-mb 后请提供最小文件大小（1、10、50 或 100 MB）。'
        }
        $min=if ($index -lt 0) {10} else {[int]$args[$index+1]}
        $job=[DedupScan]::new([string[]]$drives,$min)
        while ($job.Running) { Start-Sleep -Milliseconds 150 }
        $text=$job.Status()
        $data=$text | ConvertFrom-Json
        if ($data.error) { throw $data.error }
    } elseif ($deep -ge 0) {
        if ($deep+1 -ge $args.Length) { throw '请提供盘符' }
        $drives=@(Resolve-SweepDrives ($args[$deep+1] -split ','))
        [Catalog]::Start([string[]]$drives)
        while ([Catalog]::Running) { Start-Sleep -Milliseconds 200 }
        $text=[Catalog]::Status()
        $data=$text | ConvertFrom-Json
        if ($data.error) { throw $data.error }
    } elseif ($args -contains '--scan-quick' -or $args -contains '--clean-safe-dryrun') {
        $data=Get-QuickScan
        if ($args -contains '--clean-safe-dryrun') {
            $data.items=[SweepItem[]]@($data.items | Where-Object { $_.defaultChecked -and !$_.activeLocked })
            $data.dryRun=$true
        }
        $text=[LocalServer]::Json($data)
    } else { throw 'Usage: --scan-quick | --scan-deep D,E | --clean-safe-dryrun | --dedup-scan D,E [--min-mb 10] | --memory-status [--json]' }
    if ($json) { [Console]::WriteLine($text) }
    else {
        Write-Host '只读预览 · 不执行删除'
        if ($data.drives) { $data.drives | Format-Table drive,freeBytes,freePercent,status }
        if ($data.items) { $data.items | Format-Table risk,title,sizeBytes,fileCount,activeLocked,path -Wrap }
        if ($data.totalBytes) {
            Write-Host ("物理内存 {0} / {1}（{2}%） · 已运行 {3}" -f [DeepScan]::Size($data.usedBytes),[DeepScan]::Size($data.totalBytes),$data.usedPercent,$data.uptimeText)
            Write-Host ("分页文件 当前 {0} MB / 分配 {1} MB · 峰值 {2} MB" -f $data.pageFileCurrentMB,$data.pageFileAllocMB,$data.pageFilePeakMB)
            if ($data.uptimeTip) { Write-Host $data.uptimeTip }
            $data.groups | Format-Table name,category,procCount,workingSetBytes,privateBytes
        } elseif ($duplicates -ge 0) {
            Write-Host ("重复 {0} 组 · 最多可省 {1} · 仅列前 200 组" -f $data.groupCount,[DeepScan]::Size($data.reclaimableBytes))
            foreach ($group in $data.groups) {
                Write-Host ("{0} · 每份 {1}" -f $group.sha256Short,[DeepScan]::Size($group.sizeBytes))
                $group.files | Format-Table path,lastWrite -Wrap
            }
        }
        if ($data.topDirs) { $data.topDirs | Format-Table sizeBytes,path -Wrap }
    }
    exit 0
} catch { [Console]::Error.WriteLine($_.Exception.Message);exit 1 }
