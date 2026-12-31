# Usage: server.ps1 [-NoOpen] [-Port 0] [-IdleTimeoutSec 45]
$ErrorActionPreference='Stop'
if ($PSScriptRoot) { [Console]::OutputEncoding=[Text.UTF8Encoding]::new($false) }
$NoOpen=$false; $Port=0; $IdleTimeoutSec=45
for ($k=0;$k -lt $args.Count;$k++) {
    switch (($args[$k] -replace '-','').ToLowerInvariant()) {
        'noopen' { $NoOpen=$true }
        'port' { $Port=[int]$args[++$k] }
        'idletimeoutsec' { $IdleTimeoutSec=[int]$args[++$k] }
        default { throw '参数无效' }
    }
}
if ($Port -lt 0 -or $Port -gt 65535 -or $IdleTimeoutSec -lt 1) { throw '端口或超时时间无效' }
# The desktop executable already hosts these modules as application resources.
if ($PSScriptRoot) {
    . "$PSScriptRoot\rules.ps1"
    . "$PSScriptRoot\startup.ps1"
    . "$PSScriptRoot\memory.ps1"
}
$script:tree=$null
$script:dedup=$null
function Test-LongScan { return [Catalog]::Running -or $script:tree.Running -or $script:dedup.Running }
$script:documents=@{}
$serializer=New-Object Web.Script.Serialization.JavaScriptSerializer

function Check-Keys($body,[string[]]$allowed) {
    foreach ($key in $body.Keys) { if ($key -cnotin $allowed) { throw '字段无效' } }
}
function Check-Array($list) {
    if ($list -isnot [array] -or !$list.Length) { throw '列表不能为空' }
    foreach ($v in $list) { if ($v -isnot [string] -or !$v) { throw '格式无效' } }
}
function Register-Document($path) {
    $id=[guid]::NewGuid().ToString('N')
    $script:documents[$id]=$path
    return $id
}
function Invoke-SweepClean($body) {
    Check-Keys $body @('itemIds','mode')
    Check-Array $body['itemIds']
    $mode=$body['mode']
    if ($mode -isnot [string] -or $mode -cnotin 'recycle','permanent' -or (Test-LongScan)) { throw '模式错误或扫描中' }
    $items=@()
    $seen=@{}
    foreach ($id in $body['itemIds']) {
        $i=[Catalog]::Find($id)
        if (!$i -or $i.activeLocked -or $seen[$id]) { throw '项目无效' }
        $items+=$i;$seen[$id]=$true
    }
    return Write-CleanReport $items $mode
}
function Write-CleanReport($items,$mode) {
    $folder="$script:AppHome\logs"
    if (![SafetyGuard]::NoLinks($folder)) { throw '日志不可用' }
    $path="$folder\clean-$(Get-Date -Format yyyyMMdd-HHmmss).txt"
    if ([IO.File]::Exists($path)) {
        Start-Sleep -Milliseconds (1010-(Get-Date).Millisecond)
        $path="$folder\clean-$(Get-Date -Format yyyyMMdd-HHmmss).txt"
    }
    $before=[DriveView]::All()
    $log=[IO.StreamWriter]::new([IO.File]::Open($path,'CreateNew','Write','Read'),[Text.Encoding]::UTF8)
    try {
        $log.AutoFlush=$true
        $log.WriteLine("净界 DiskSweep  $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  模式 $mode")
        # Empty the previous bin first. Newly recycled items must remain recoverable.
        $results=@(foreach ($entry in ($items | Sort-Object { $_.kind -ne 'recycle_bin' })) {
            $r=[SafeCleaner]::Clean($entry,$mode)
            $log.WriteLine("$($r.path)  $($r.action)  处理 $($r.deleted) 文件  跳过 $($r.skipped)  体积 $($r.bytes) B  $($r.reason)")
            if ($entry.kind -ne 'dedup') { [Catalog]::Forget($entry.id) }
            $r
        })
        $after=[DriveView]::All()
        foreach ($d in $after) {
            $prior=$before | Where-Object { $_.drive -eq $d.drive }
            $log.WriteLine("$($d.drive) 盘  可用 $($prior.freeBytes) B → $($d.freeBytes) B  实际变化 $($d.freeBytes-$prior.freeBytes) B")
        }
    } finally { $log.Dispose() }
    return @{results=$results;before=$before;after=$after;logId=(Register-Document $path)}
}
function Invoke-Route($request) {
    $body=if ($request.Body) { $serializer.DeserializeObject($request.Body) } else { @{} }
    if ($body -isnot [Collections.IDictionary]) { throw '对象无效' }
    $route=$request.Method+' '+$request.Route
    if ($request.Query -and $request.Route -ne '/api/treemap/node') { throw '不支持此参数' }
    if ($route -in @('POST /api/treemap/scan','POST /api/dedup/scan','POST /api/scan/deep') -and (Test-LongScan)) {
        $request.Reply(409,'{"error":"已有扫描正在运行，请先等待或取消。"}');return
    }
    $status=200
    switch -CaseSensitive ($route) {
        'POST /api/scan/quick' {
            if ([Catalog]::Running) { $request.Reply(409,'{"error":"深度扫描进行中"}');return }
            $result=Get-QuickScan
            [Catalog]::SetQuick($result.items)
            $request.Reply(200,[LocalServer]::Json($result));return
        }
        'POST /api/scan/deep' {
            Check-Keys $body @('drives')
            Check-Array $body['drives']
            $roots=@(Resolve-SweepDrives $body['drives'])
            [Catalog]::Start([string[]]$roots)
            $status=202;$result=@{state='running';threads=8}
        }
        'POST /api/treemap/scan' {
            Check-Keys $body @('drive')
            if ($body['drive'] -isnot [string]) { throw '盘符无效' }
            $drive=Resolve-SweepDrives @($body['drive'])
            $script:tree=[TreeScan]::new($drive)
            $status=202;$result=@{state='running';threads=8}
        }
        'GET /api/treemap/status' {
            if ($script:tree) { $request.Reply(200,$script:tree.Status());return }
            $result=@{state='idle';done=$false;fileCount=0;dirCount=0;currentDir='';skipped=0;error=$null;rootId=$null;totalBytes=0;elapsedMs=0}
        }
        'POST /api/treemap/cancel' {
            Check-Keys $body @()
            if ($script:tree) { $script:tree.Cancel() }
            $result=@{ok=$true}
        }
        'GET /api/treemap/node' {
            if (!$script:tree -or $request.Query -cnotmatch '^nodeId=([0-9a-f]{32})$') { throw '无效节点' }
            $request.Reply(200,$script:tree.Node($Matches[1]));return
        }
        'POST /api/dedup/scan' {
            Check-Keys $body @('drives','minSizeMB')
            Check-Array $body['drives']
            $min=$body['minSizeMB']
            if ($min -isnot [int] -or $min -notin 1,10,50,100) { throw '筛选大小无效' }
            $roots=@(Resolve-SweepDrives $body['drives'])
            $script:dedup=[DedupScan]::new([string[]]$roots,$min)
            $status=202;$result=@{state='running';threads=8}
        }
        'GET /api/dedup/status' {
            if ($script:dedup) { $request.Reply(200,$script:dedup.Status());return }
            $result=@{state='idle';phase='collecting';done=$false;scannedFiles=0;candidateFiles=0;hashedFiles=0;groupCount=0;reclaimableBytes=0;currentPath='';skipped=0;error=$null}
        }
        'POST /api/dedup/cancel' {
            Check-Keys $body @()
            if ($script:dedup) { $script:dedup.Cancel() }
            $result=@{ok=$true}
        }
        'POST /api/dedup/clean' {
            Check-Keys $body @('fileIds','mode')
            Check-Array $body['fileIds']
            $mode='recycle'
            if ($body.ContainsKey('mode')) { $mode=$body['mode'] }
            if (!$script:dedup -or (Test-LongScan) -or $mode -isnot [string] -or $mode -cnotin 'recycle','permanent') { throw '操作无效' }
            try { $plan=$script:dedup.Prepare([string[]]$body['fileIds']) }
            catch { $request.Reply(400,'{"error":"文件已变化或无法保留底本，整批未清理，请重新查重。"}');return }
            try {
                $script:dedup=$null
                $result=Write-CleanReport $plan.Items.ToArray() $mode
            } finally { $plan.Dispose() }
        }
        'GET /api/memory/status' { $result=Get-MemoryStatus }
        'POST /api/memory/lighten' {
            Check-Keys $body @('groupIds','allowForce')
            Check-Array $body['groupIds']
            if ($body.ContainsKey('allowForce') -and $body['allowForce'] -isnot [bool]) { throw '强制选项格式无效' }
            try { $result=Invoke-MemoryLighten $body['groupIds'] ([bool]$body['allowForce']) }
            catch { $request.Reply(400,'{"error":"包含受保护、未知或已变化的进程组，请刷新后重新选择。"}');return }
        }
        'POST /api/clean' { $result=Invoke-SweepClean $body }
        'POST /api/open-location' {
            Check-Keys $body @('itemId','viewId','nodeId','fileId')
            if ($body.Count -ne 1) { throw '编号无效' }
            if ($body['itemId'] -is [string]) { $path=[Catalog]::Find($body['itemId']).path }
            elseif ($body['viewId'] -is [string]) {
                $path=[Catalog]::View($body['viewId'])
                if (!$path -and $script:tree) { $path=$script:tree.Resolve($body['viewId']) }
            }
            elseif ($body['nodeId'] -is [string] -and $script:tree) { $path=$script:tree.Resolve($body['nodeId']) }
            elseif ($body['fileId'] -is [string] -and $script:dedup) { $path=$script:dedup.Resolve($body['fileId']) }
            else { throw '编号无效' }
            if (!$path -or ![SafetyGuard]::NoLinks($path)) { throw '位置已失效' }
            $arg=if ([IO.Directory]::Exists($path)) { '"'+$path+'"' } else { '/select,"'+$path+'"' }
            Start-Process -FilePath "$env:SystemRoot\explorer.exe" -ArgumentList $arg
            $result=@{ok=$true}
        }
        'POST /api/open-document' {
            Check-Keys $body @('id')
            $path=$script:documents[$body['id']]
            if (!$path -or ![SafetyGuard]::NoLinks($path)) { throw '编号无效' }
            $app=if ([IO.Directory]::Exists($path)) { "$env:SystemRoot\explorer.exe" } else { "$env:SystemRoot\System32\notepad.exe" }
            Start-Process -FilePath $app -ArgumentList ('"'+$path+'"')
            $result=@{ok=$true}
        }
        'GET /api/startup/list' { $result=Get-StartupList }
        'POST /api/startup/toggle' {
            Check-Keys $body @('startupId','enabled')
            if ($body['startupId'] -isnot [string] -or $body['enabled'] -isnot [bool]) { throw '参数无效' }
            Switch-Startup $body['startupId'] $body['enabled']
            $result=@{ok=$true}
        }
        'POST /api/startup/restore-all' { $result=Restore-Startup }
        'POST /api/startup/export-admin-scripts' {
            Check-Keys $body @('serviceNames','hklmNames','adminTaskNames')
            foreach ($key in $body.Keys) { if ($body[$key] -isnot [array]) { throw '参数无效' } }
            $path=Export-AdminScripts $body
            $result=@{path=$path;id=(Register-Document $path)}
        }
        default { $request.Reply(404,'{"error":"没有此接口"}');return }
    }
    $request.Reply($status,(ConvertTo-Json -InputObject $result -Depth 9 -Compress))
}
function Start-SweepServer($webRoot) {
    $server=[LocalServer]::new($Port,$IdleTimeoutSec,$webRoot)
    try {
        $url="http://127.0.0.1:$($server.Port)/#token=$($server.Token)"
        if ($NoOpen) {
            if ($PSScriptRoot) { Write-Output $url }
            else { [Console]::WriteLine($url); [Console]::Out.Flush() }
        } else {
            if ($PSScriptRoot) { Write-Host '净界 DiskSweep 正在本地运行。请保留此窗口，在网页右上角退出。' }
            Start-Process $url
        }
        while (!$server.Stopping) {
            $request=$server.Take()
            if (!$request) { continue }
            try { Invoke-Route $request }
            catch { $request.Reply(400,'{"error":"操作未完成，请核对选择、权限和备份目录，刷新清单后再试。"}') }
        }
    } finally {
        if ($script:tree) { $script:tree.Cancel() }
        if ($script:dedup) { $script:dedup.Cancel() }
        $server.Dispose()
    }
}
if ($MyInvocation.InvocationName -ne '.') { Start-SweepServer "$script:AppHome\web" }
