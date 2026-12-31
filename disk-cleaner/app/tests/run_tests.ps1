param([switch]$FixtureServer)
$ErrorActionPreference='Stop'
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
$homeApp=Split-Path $PSScriptRoot -Parent
$root=Split-Path $homeApp -Parent
if ($FixtureServer) {
    # A test child loads the original router. No test path or override is available via HTTP.
    $box=[IO.Path]::GetDirectoryName($env:TEMP)
    if ([IO.Path]::GetDirectoryName($box) -ne $PSScriptRoot -or [IO.Path]::GetFileName($box) -notmatch '^sandbox-[a-f0-9]{32}$') {throw 'Invalid test environment'}
    . "$homeApp\engine\server.ps1" -NoOpen -IdleTimeoutSec 6
    if (![SafetyGuard]::NoLinks($box)) { throw 'Invalid sandbox' }
    $script:AppHome=$box
    $script:backup="$box\backup"
    $script:journal="$script:backup\startup_changes.json"
    [SafetyGuard]::ToolRoot="$box\tool"
    function Resolve-SweepDrives([string[]]$Letters) {
        if ($Letters.Count -ne 1 -or $Letters[0] -ne 'T') { throw 'Fixture drive only' }
        "$box\volume"
    }
    $script:realQuick=(Get-Command Get-QuickScan).ScriptBlock
    function Get-QuickScan {
        $q=& $script:realQuick
        $q.items=[SweepItem[]]@($q.items | Where-Object { [SafetyGuard]::Under($_.path,$box) })
        return $q
    }
    # Capture Explorer's actual argument in the isolated router, without launching it.
    function Start-Process($FilePath,$ArgumentList) {
        if ($FilePath -ne "$env:SystemRoot\explorer.exe") {throw 'Unexpected launcher'}
        [IO.File]::WriteAllText("$box\location.txt",[string]$ArgumentList)
    }
    function Get-MemoryInventory($ancestors) {
        # Include the serving process itself and a fictitious editor in the same classification pipeline.
        $self=[Diagnostics.Process]::GetCurrentProcess()
        [pscustomobject]@{name=$self.ProcessName;id=$PID;path=$self.MainModule.FileName;start=$self.StartTime.Ticks;window=$false;title='';working=$self.WorkingSet64;private=$self.PrivateMemorySize64}
        [pscustomobject]@{name='notepad';id=-1;path='notepad.exe';start=1;window=$true;title='fixture';working=1024;private=1024}
    }
    Start-SweepServer "$homeApp\web"
    return
}
function Assert-True($value,$message) { if (!$value) { throw $message } }
Assert-True ($PSVersionTable.PSVersion.Major -eq 5 -and $PSVersionTable.PSVersion.Minor -eq 1) 'Use Windows PowerShell 5.1'
$scripts=@(Get-ChildItem -LiteralPath $root -Filter '*.ps1' -Recurse -File)
foreach ($file in $scripts) {
    $bytes=[IO.File]::ReadAllBytes($file.FullName)
    Assert-True ([BitConverter]::ToString($bytes,0,3) -eq 'EF-BB-BF') "BOM: $($file.Name)"
    [void][Text.UTF8Encoding]::new($true,$true).GetString($bytes)
    $tokens=$null;$errors=$null
    [void][Management.Automation.Language.Parser]::ParseFile($file.FullName,[ref]$tokens,[ref]$errors)
    Assert-True (!$errors.Count) "Parse errors: $errors"
}
$launcher=Get-Item -LiteralPath "$root\净界.exe"
$exe=[IO.File]::ReadAllBytes($launcher.FullName)
$pe=[BitConverter]::ToInt32($exe,60)
Assert-True ([BitConverter]::ToUInt32($exe,$pe) -eq 0x4550 -and [BitConverter]::ToUInt16($exe,$pe+92) -eq 2) 'Expected Windows GUI executable'
Assert-True ($launcher.VersionInfo.FileVersion -eq '2.0.2.0' -and $launcher.VersionInfo.ProductName -eq '净界 DiskSweep') 'Launcher metadata'
$icon=[IO.File]::ReadAllBytes("$homeApp\web\DiskSweep.ico")
$frames=[BitConverter]::ToUInt16($icon,4)
Assert-True ([BitConverter]::ToUInt16($icon,2) -eq 1 -and $frames -eq 10) 'Windows icon missing sizes'
$binary=[Text.Encoding]::GetEncoding(28591)
$rawExe=$binary.GetString($exe)
for($i=0;$i -lt $frames;$i++){
    $offset=[BitConverter]::ToInt32($icon,18+16*$i)
    $length=[BitConverter]::ToInt32($icon,14+16*$i)
    Assert-True ($length -gt 0 -and $rawExe.Contains($binary.GetString($icon,$offset,$length))) "Embedded icon frame $i"
}
Write-Output "[1/10] PASS PS1=$($scripts.Count) UTF-8 BOM, ParseFile errors=0, Windows GUI EXE, icon frames=$frames"
. "$homeApp\engine\rules.ps1"
. "$homeApp\engine\startup.ps1"
Write-Output "[2/10] PASS powershell.exe $($PSVersionTable.PSVersion) Add-Type $($sources.Count) C# sources, C# 5 errors=0"

function New-FixtureFile($path,[long]$bytes=32,[double]$age=2) {
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    $file=[IO.File]::Open($path,'CreateNew','Write','None')
    try { $file.SetLength($bytes) } finally { $file.Dispose() }
    [IO.File]::SetLastWriteTimeUtc($path,[datetime]::UtcNow.AddDays(-$age))
}
function Measure-Fixture($path,$kind='sample') {
    $i=New-Object SweepItem
    $i.kind=$kind;$i.path=$path;$i.risk='safe';$i.forceDirect=$true
    return [SafeCleaner]::Measure([SweepItem[]]@($i))
}
$box=Join-Path $PSScriptRoot ('sandbox-'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($box)
$priorRoot=[SafetyGuard]::ToolRoot
[SafetyGuard]::ToolRoot="$box\tool"
$junction="$box\inside\bridge"
$custom=$null
try {
    $targets=@($env:SystemRoot,[IO.Path]::GetPathRoot($root),$env:USERPROFILE,$env:ProgramFiles,$env:ProgramData,[SafetyGuard]::Downloads)
    foreach ($part in @('nt_db','PSOCache','ShaderCache','WeChat Files\u\Msg','xwechat_files\Backup','xwechat_files\u\msg','WeChat Files\u\Backup','WeChat Files\u\FileStorage\File','WeChat Files\u\FileStorage\Image','Cookies','Login Data','Web Data','Local State','Bookmarks','WindowsApps','Recovery','System Volume Information','Documents','Pictures','Videos','Desktop','Downloads')) {
        $path="$box\guards\$part"
        [void][IO.Directory]::CreateDirectory($path)
        $targets+=$path
    }
    foreach ($target in $targets) { Assert-True (![SafetyGuard]::ValidateTarget($target,'cache')) 'Protected target accepted' }
    foreach ($target in $targets) {Assert-True (![SafetyGuard]::ValidateTarget($target,'dedup')) 'Dedup target accepted'}
    $blocked=@('Windows\bad.exe','Program Files\bad.bin','Program Files (x86)\bad.bin','ProgramData\bad.bin','AppData\bad.bin','WindowsApps\bad.bin','System Volume Information\bad.bin','$RECYCLE.BIN\bad.bin','Recovery\bad.bin','node_modules\bad.bin','.git\bad.bin','.venv\bad.bin','steamapps\common\bad.bin','WeGameApps\bad.bin','Epic Games\bad.bin','Riot Games\bad.bin','tool\bad.bin','nt_db\bad.bin')
    foreach ($suffix in 'dll','sys','ocx','mui','so','pyd','pak','ucas','utoc','vpk','rpf','class','obj','pdb','lib','cat','inf','manifest') { $blocked+="file.$suffix" }
    foreach ($part in $blocked) {
        New-FixtureFile "$box\$part"
        Assert-True (![SafetyGuard]::ValidateTarget("$box\$part",'dedup')) 'Dedup exclusion failed'
    }
    Write-Output "[3/10] PASS SafetyGuard $($targets.Count)/$($targets.Count), dedup extra exclusions=$($blocked.Count)"
    New-FixtureFile "$box\outside\keep.bin" 123
    New-FixtureFile "$box\inside\discard.bin" 321
    $hash=[Security.Cryptography.SHA256]::Create()
    $original=[Convert]::ToBase64String($hash.ComputeHash([IO.File]::ReadAllBytes("$box\outside\keep.bin")))
    [void](New-Item -ItemType Junction -Path $junction -Target "$box\outside")
    Assert-True (![SafetyGuard]::ValidateTarget("$junction\keep.bin",'cache')) 'Link ancestor accepted'
    $sample=Measure-Fixture "$box\inside"
    Assert-True ($sample.sizeBytes -eq 321 -and $sample.fileCount -eq 1) 'Linked content counted'
    $cleaned=[SafeCleaner]::Clean($sample,'permanent')
    Assert-True ($cleaned.deleted -eq 1 -and !(Test-Path -LiteralPath "$box\inside\discard.bin")) 'Fixture not cleaned'
    Assert-True ([Convert]::ToBase64String($hash.ComputeHash([IO.File]::ReadAllBytes("$box\outside\keep.bin"))) -eq $original) 'Junction target changed'
    $hash.Dispose()
    [IO.Directory]::Delete($junction,$false)
    Write-Output '[4/10] PASS Junction skipped, internal deleted=1, external SHA256 unchanged'
    $sampleRoot="$box\deep"
    foreach ($version in 'app-2.9.0','app-2.10.0') {
        New-FixtureFile "$sampleRoot\$version\lib.bin" 51MB 10
        [IO.Directory]::SetLastWriteTimeUtc("$sampleRoot\$version",[datetime]::UtcNow.AddDays(-10))
    }
    New-FixtureFile "$sampleRoot\bundle.zip" 50MB
    New-FixtureFile "$sampleRoot\bundle\extracted.bin" 40MB
    New-FixtureFile "$sampleRoot\lonely.7z" 50MB
    $iteration=[DeepScan].GetField('Iteration',[Reflection.BindingFlags]'Static,NonPublic').GetValue($null)
    foreach ($k in 1..5) {
        Assert-True ($iteration.IsMatch("opt0$k")) 'Iteration pattern regression'
        $sub="$sampleRoot\run0$k"
        New-FixtureFile "$sub\payload.bin" 205MB (8-$k)
        [IO.Directory]::SetLastWriteTimeUtc($sub,[datetime]::UtcNow.AddDays($k-8))
    }
    New-FixtureFile "$sampleRoot\film_master.mov" 500MB
    New-FixtureFile "$sampleRoot\film_final.mp4"
    New-FixtureFile "$sampleRoot\2026-12-25 18-04-35.mov" 500MB
    New-FixtureFile "$sampleRoot\2026-12-25 19-00-52.mp4"
    New-FixtureFile "$sampleRoot\借半边_V2_ProRes422.mov" 500MB
    New-FixtureFile "$sampleRoot\借半边_V2_4K60.mp4"
    New-FixtureFile "$sampleRoot\IMG0_raw.mkv" 500MB
    New-FixtureFile "$sampleRoot\IMG0_export.mp4"
    New-FixtureFile "$sampleRoot\npm-cache\active.bin" 100MB 0
    New-FixtureFile "$sampleRoot\app.asar.unpacked\node_modules\data" 300MB
    $scan=[DeepScan]::new([string[]]@($sampleRoot),[string[]]@())
    $limit=[datetime]::UtcNow.AddSeconds(45)
    while (!$scan.done -and [datetime]::UtcNow -lt $limit) { Start-Sleep -Milliseconds 20 }
    Assert-True ($scan.done -and !$scan.error) "Deep scan failed $($scan.error)"
    $names=@($scan.items | ForEach-Object { [IO.Path]::GetFileName($_.path) })
    $expected=@('app-2.9.0','bundle.zip','run01','run02','run03','film_master.mov','借半边_V2_ProRes422.mov','npm-cache')
    Assert-True (!(Compare-Object $expected $names)) "Deep candidates: $names"
    $active=$scan.items | Where-Object { $_.kind -eq 'dev_cache' }
    Assert-True ($active.activeLocked -and [SafeCleaner]::Clean($active,'permanent').deleted -eq 0) 'Active folder not locked'
    Assert-True ($scan.topDirs.Count -gt 0 -and $scan.topDirs.Count -le 15) 'Top dirs'
    New-FixtureFile "$box\changed\old.bin"
    $sample=Measure-Fixture "$box\changed"
    New-FixtureFile "$box\changed\new.bin" 12 0
    Assert-True ([SafeCleaner]::Clean($sample,'permanent').deleted -eq 0) 'Post-scan change not blocked'
    $priorBackup=$script:backup
    $script:backup="$box\backup"
    [void][IO.Directory]::CreateDirectory($script:backup)
    Add-StartupEntry 'task' '\demo' '"example.exe"' $false $true '\'
    $runDetail="HKCU:\$script:runKey"
    Add-StartupEntry run 'Viewer' '"example.exe"' $true $true $runDetail
    Add-StartupEntry run 'Portable' '"tool_amd64.exe"' $false $true "HKLM:\$script:runKey"
    Add-StartupEntry folder 'Viewer.lnk' '"viewer.exe"' $true $true 'Microsoft\Windows\Start Menu\Programs\Startup\Viewer.lnk'
    Add-StartupEntry run 'ArgOnly' '"viewer.exe" "%SystemRoot%\System32\example.txt"' $true $true $runDetail
    foreach ($entry in $script:startupIndex.Values) {
        Assert-True ($entry.group -eq 'optional') "Ordinary startup locked: $($entry.name)"
    }
    foreach ($name in '火绒','Defender','SecurityHealth','Riot Vanguard','ACE','NVIDIA','AMD','Intel') {
        Add-StartupEntry run $name '"example.exe"' $true $true $runDetail
    }
    Add-StartupEntry run 'SystemTool' '"%SystemRoot%\System32\example.exe"' $true $true $runDetail
    Add-StartupEntry run 'SystemTool32' '"%SystemRoot%\SysWOW64\example.exe"' $true $true $runDetail
    Add-StartupEntry run 'SystemApp' '"%ProgramFiles%\WindowsApps\Microsoft.Demo\viewer.exe"' $true $true $runDetail
    $locked=@($script:startupIndex.Values | Where-Object { $_.group -eq 'protected' })
    Assert-True ($locked.Count -eq 11) 'Protected startup classification'
    $outDir=Export-AdminScripts @{adminTaskNames=@('\demo')}
    Assert-True (@(Get-ChildItem -LiteralPath $outDir -File).Count -eq 4) 'Export files'
    foreach ($f in (Get-ChildItem -LiteralPath $outDir -Filter '*.ps1')) {
        [void][Management.Automation.Language.Parser]::ParseFile($f.FullName,[ref]$tokens,[ref]$errors)
        Assert-True (!$errors.Count -and [BitConverter]::ToString([IO.File]::ReadAllBytes($f.FullName),0,3) -eq 'EF-BB-BF') 'Export syntax'
        $code=[IO.File]::ReadAllText($f.FullName)
        Assert-True ($code.IndexOf('WindowsBuiltInRole]::Administrator') -ge 0 -and $code.IndexOf('exit 1') -gt 0 -and $code.IndexOf('exit 1') -lt $code.IndexOf('$entries=') -and $code.Contains('请右键点击对应的 .bat 文件，选择【以管理员身份运行】')) 'Admin preflight missing'
    }
    # Exercise the journal against an in-memory task only. No real registry or task is modified.
    & {
        $savedJournal=$script:journal
        $script:journal="$script:backup\startup_changes.json"
        [IO.File]::WriteAllText("$script:backup\HKCU_Run_initial.reg",'fixture')
        $sim=[pscustomobject]@{enabled=$true}
        function Get-ScheduledTask {
            [pscustomobject]@{TaskName='sample';TaskPath='\';Principal=@{UserId=$env:USERNAME;RunLevel='Limited'};Actions=@(@{Execute='fixture.exe';Arguments=''})}
        }
        function Enable-ScheduledTask { $sim.enabled=$true }
        function Disable-ScheduledTask { $sim.enabled=$false }
        Add-StartupEntry task '\sample' '"fixture.exe" ' $true $true '\'
        $taskRow=$script:startupIndex.Values | Where-Object { $_.name -eq '\sample' }
        Switch-Startup $taskRow.startupId $false
        Assert-True (!$sim.enabled -and (Test-Path -LiteralPath "$script:backup\startup_initial_backup.json") -and (Test-Path -LiteralPath $script:journal)) 'Simulated task backup'
        $restored=Restore-Startup
        Assert-True ($sim.enabled -and $restored.restored -eq 1 -and !$restored.skipped) 'Simulated task restore'
        $script:journal=$savedJournal
    }
    $script:backup=$priorBackup
    Write-Output '[5/10] PASS versions=2.9.0 only, archive=1, run01-03 only, master=2, false matches=0, startup protection OK, activeLocked=true, runtime excluded, recheck OK, export=4, mock restore=1'
    [SafetyGuard]::ToolRoot=$priorRoot
    $childIds=[Collections.Generic.List[int]]::new()
    function New-TestProcess($arguments,$fixtureRoot=$null,[switch]$UseLauncher) {
        $start=[Diagnostics.ProcessStartInfo]::new("$PSHOME\powershell.exe","-NoProfile -NonInteractive -ExecutionPolicy Bypass -File $arguments")
        if ($UseLauncher) {
            $start.FileName=$launcher.FullName
            $start.Arguments=$arguments
            $start.WorkingDirectory=$box
        }
        $start.UseShellExecute=$false
        $start.RedirectStandardOutput=$true
        $start.RedirectStandardError=$true
        $start.StandardOutputEncoding=[Text.Encoding]::UTF8
        $start.StandardErrorEncoding=[Text.Encoding]::UTF8
        $start.CreateNoWindow=$true
        if ($fixtureRoot) {
            $start.EnvironmentVariables['TEMP']="$fixtureRoot\temp"
            $start.EnvironmentVariables['TMP']="$fixtureRoot\temp"
            $start.EnvironmentVariables['LOCALAPPDATA']="$fixtureRoot\local"
            $start.EnvironmentVariables['APPDATA']="$fixtureRoot\roam"
        }
        $child=[Diagnostics.Process]::Start($start)
        $childIds.Add($child.Id)
        return $child
    }
    function Test-Api($path,$auth,$expected,$body='{}',$origin='',$hostHeader='',$method='POST',[switch]$raw) {
        $request=[Net.HttpWebRequest]::Create($base+$path)
        $request.Proxy=$null;$request.Method=$method;$request.Timeout=20000
        $request.ContentType='application/json'
        if ($auth) { $request.Headers['X-Session-Token']=$auth }
        if ($origin) { $request.Headers['Origin']=$origin }
        if ($hostHeader) { $request.Host=$hostHeader }
        if ($method -eq 'POST') {
            $bytes=[Text.Encoding]::UTF8.GetBytes($body)
            $request.ContentLength=$bytes.Length
            $s=$request.GetRequestStream();$s.Write($bytes,0,$bytes.Length);$s.Close()
        }
        try { $response=$request.GetResponse() } catch [Net.WebException] { $response=$_.Exception.GetBaseException().Response; if (!$response) { throw $_.Exception.GetBaseException().Message } }
        Assert-True ($null -ne $response) "No HTTP response $path"
        try {
            $code=[int]$response.StatusCode
            $reader=[IO.StreamReader]::new($response.GetResponseStream())
            $text=$reader.ReadToEnd();$reader.Dispose()
            Assert-True ($code -eq $expected) "$path expected $expected got $code"
            if ($raw) {return $text}
            return $text | ConvertFrom-Json
        } finally { $response.Close() }
    }

    function Test-Location($key,$id,$expectedPath) {
        Assert-True ([SafetyGuard]::Under($expectedPath,$box)) 'Location outside fixture'
        $payload=@{};$payload[$key]=$id
        [IO.File]::WriteAllText("$box\location.txt",'')
        $reply=Test-Api '/api/open-location' $token 200 (ConvertTo-Json -InputObject $payload -Compress)
        $expected=if ([IO.Directory]::Exists($expectedPath)) { '"'+$expectedPath+'"' } else { '/select,"'+$expectedPath+'"' }
        Assert-True ($reply.ok -and [IO.File]::ReadAllText("$box\location.txt") -ceq $expected) "Wrong Explorer target for $key"
    }
    function Test-CleanupBrowser($url,$tempFolder,[switch]$LaunchOnly) {
        $binary=@("$env:ProgramFiles\Google\Chrome\Application\chrome.exe","${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe","$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe","$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe") |
            Where-Object { [IO.File]::Exists($_) } | Select-Object -First 1
        Assert-True $binary 'Browser regression needs installed Edge or Chrome'
        $profile=[IO.Path]::GetFullPath((Join-Path $box 'headless'))
        Assert-True ([IO.Path]::GetDirectoryName($profile) -eq $box -and [SafetyGuard]::NoLinks($box) -and !(Test-Path -LiteralPath $profile)) 'Invalid browser profile'
        $browser=$null;$socket=$null
        $timeout=[Threading.CancellationTokenSource]::new(45000)
        $cdp=@{seq=0;console=0;errors=0}
        function Send-Cdp($method,$parameters=@{}) {
            $cdp.seq++
            $json=ConvertTo-Json -InputObject @{id=$cdp.seq;method=$method;params=$parameters} -Depth 6 -Compress
            $data=[ArraySegment[byte]]::new([Text.Encoding]::UTF8.GetBytes($json))
            $socket.SendAsync($data,'Text',$true,$timeout.Token).GetAwaiter().GetResult() | Out-Null
            do {
                $buffer=[ArraySegment[byte]]::new([byte[]]::new(64KB))
                $stream=[IO.MemoryStream]::new()
                try {
                    do {
                        $read=$socket.ReceiveAsync($buffer,$timeout.Token).GetAwaiter().GetResult()
                        if ($read.MessageType -eq 'Close') {throw 'Browser disconnected'}
                        $stream.Write($buffer.Array,0,$read.Count)
                    } until ($read.EndOfMessage)
                    $packet=[Text.Encoding]::UTF8.GetString($stream.ToArray()) | ConvertFrom-Json
                } finally { $stream.Dispose() }
                if ($packet.method -eq 'Runtime.consoleAPICalled') { $cdp.console++ }
                if ($packet.method -eq 'Runtime.exceptionThrown' -or ($packet.method -eq 'Log.entryAdded' -and $packet.params.entry.level -eq 'error')) { $cdp.errors++ }
            } until ($packet.id -eq $cdp.seq)
            if ($packet.error) {throw $packet.error.message}
            return $packet.result
        }
        try {
            $flags='--headless=new --disable-extensions --disable-background-networking --disable-sync --no-first-run --no-default-browser-check --disable-gpu --remote-debugging-port=0 --user-data-dir="'+$profile+'" about:blank'
            $start=[Diagnostics.ProcessStartInfo]::new($binary,$flags)
            $start.UseShellExecute=$false;$start.CreateNoWindow=$true;$start.RedirectStandardError=$true
            $browser=[Diagnostics.Process]::Start($start)
            $childIds.Add($browser.Id)
            $stderr=$browser.StandardError.ReadToEndAsync()
            $portFile=Join-Path $profile 'DevToolsActivePort'
            for ($k=0;$k -lt 100 -and ![IO.File]::Exists($portFile);$k++) { Start-Sleep -Milliseconds 120 }
            $port=[int][IO.File]::ReadAllLines($portFile)[0]
            $client=New-Object Net.WebClient
            $client.Proxy=$null
            try { $pages=ConvertFrom-Json -InputObject $client.DownloadString("http://127.0.0.1:$port/json/list") }
            finally { $client.Dispose() }
            $page=$pages | Where-Object type -eq 'page' | Select-Object -First 1
            $socket=[Net.WebSockets.ClientWebSocket]::new()
            $socket.ConnectAsync([uri]$page.webSocketDebuggerUrl,$timeout.Token).GetAwaiter().GetResult() | Out-Null
            foreach ($method in 'Page.enable','Runtime.enable','Log.enable') { [void](Send-Cdp $method) }
            [void](Send-Cdp 'Emulation.setDeviceMetricsOverride' @{width=980;height=420;deviceScaleFactor=1;mobile=$false})
            [void](Send-Cdp 'Page.navigate' @{url=$url})
            if ($LaunchOnly) {
                # Read-only test of the real EXE. Do not enter the cleanup branch on this session.
                $check=@'
(async () => {
  for (let k=0;k<200;k++) {
    if (document.getElementById('scanState')?.textContent.includes('闪电体检完成')) break;
    await new Promise(resolve=>setTimeout(resolve,100));
  }
  if (!document.querySelector('#drives .drive') || !document.getElementById('scanState').textContent.includes('闪电体检完成')
      || location.hash || !document.getElementById('notice').hidden) return false;
  document.getElementById('quit').click();
  for (let k=0;k<60 && !document.body.textContent.includes('净界已退出');k++) await new Promise(resolve=>setTimeout(resolve,80));
  return document.body.textContent.includes('净界已退出') && !sessionStorage.getItem('session');
})()
'@
                $view=Send-Cdp 'Runtime.evaluate' @{expression=$check;returnByValue=$true;awaitPromise=$true}
                Assert-True ($view.result.value -and !$cdp.console -and !$cdp.errors) 'EXE browser scan/exit failed'
                Write-Output '       PASS EXE browser scan, quit button, session cleared, console=0 pageerror=0'
                return
            }
            for ($k=0;$k -lt 120;$k++) {
                $ready=Send-Cdp 'Runtime.evaluate' @{expression='document.querySelectorAll("#items article").length > 0'}
                if ($ready.result.value) {break}
                Start-Sleep -Milliseconds 120
            }
            Assert-True $ready.result.value 'Fixture quick scan failed in browser'
            $check=@'
(async () => {
  const temp = items.find(i => i.category === 'temp' && i.path === __TEMP__);
  if (!temp || !temp.forceDirect || temp.sizeBytes !== 151) throw Error('Unexpected temp fixture');
  $('clear').click();
  $('i' + temp.id).click();
  if (selected.size !== 1 || !selected.has(temp.id)) throw Error('Unsafe selection');
  const report = $('report'), scroll = report.scrollIntoView;
  let called = false;
  report.scrollIntoView = function(options) {
    called = options.block === 'center';
    return scroll.call(this,options);
  };
  $('clean').click();
  if (!$('dialog').open) throw Error('No confirmation');
  $('confirm').click();
  for (let k=0;k<150 && busy;k++) await new Promise(done=>setTimeout(done,60));
  await new Promise(done=>setTimeout(done,200));
  const rect = report.getBoundingClientRect();
  const title = report.querySelector('h2')?.textContent;
  const result = {rendered:!report.hidden && /^已处理 1 个文件 · 跳过 [1-9]\d*$/.test(title) &&
      !!report.querySelector('.grid > div') && !!report.querySelector('details[open] .detail'),
    centered:called && scrollY>0 && Math.abs(rect.top+rect.height/2-innerHeight/2)<3,
    notice:$('notice').textContent, clean:!busy && !selected.size};
  note('previous'); $('mapTab').click();
  if (!$('notice').hidden || $('notice').textContent) throw Error('Stale notice');
  // Two simulated progress updates exercise the real polling/render loop without a volume scan.
  const realApi = api, panel = $('mapProgress');
  let polls = 0, removed = 0;
  const observer = new MutationObserver(changes => { for (const m of changes) removed += m.removedNodes.length; });
  try {
    api = async path => {
      if (path === 'fixture/scan') return {};
      if (path !== 'fixture/status') return realApi(path);
      if (++polls === 1) observer.observe(panel,{childList:true});
      return {done:polls === 3, currentDir:'step'+polls};
    };
    await volumeScan('map','fixture',{},()=>{},s=>s.currentDir,()=>{});
    if (removed || polls !== 3 || !panel.querySelector('.running') || panel.querySelector('.path').textContent !== 'step2')
      throw Error('Progress loader remounted or text stale');
  } finally { api = realApi; observer.disconnect(); }
  return result;
})()
'@
            $expr=$check.Replace('__TEMP__',(ConvertTo-Json -InputObject $tempFolder -Compress))
            $reply=Send-Cdp 'Runtime.evaluate' @{expression=$expr;returnByValue=$true;awaitPromise=$true}
            if ($reply.exceptionDetails) {throw $reply.exceptionDetails.exception.description}
            $view=$reply.result.value
            Assert-True ($view.rendered -and $view.centered -and $view.clean -and !$view.notice) "Report rendered=$($view.rendered), centered=$($view.centered), notice=$($view.notice)"
            Assert-True (!$cdp.console -and !$cdp.errors) "Browser console=$($cdp.console) errors=$($cdp.errors)"
            Assert-True (!(Test-Path -LiteralPath "$tempFolder\browser.tmp") -and (Test-Path -LiteralPath "$tempFolder\new.tmp") -and (Test-Path -LiteralPath "$tempFolder\late.tmp")) 'Browser cleanup scope'
            Write-Output '       PASS headless confirm=151 B, report centered, tab reset, loader stable, console=0 pageerror=0'
        } finally {
            if ($socket) {
                if ($socket.State -eq 'Open') {try {[void](Send-Cdp 'Browser.close')} catch {}}
                $socket.Dispose()
            }
            $timeout.Dispose()
            if ($browser) {
                if (!$browser.WaitForExit(6000)) { $browser.Kill();$browser.WaitForExit() }
                $browser.Dispose()
            }
            for ($k=0;$k -lt 30 -and [IO.Directory]::Exists($profile);$k++) {
                try { [IO.Directory]::Delete($profile,$true) } catch { Start-Sleep -Milliseconds 150 }
            }
            Assert-True (![IO.Directory]::Exists($profile)) 'Browser profile remains'
        }
    }
    function Get-FixtureHash($path) {
        $sha=[Security.Cryptography.SHA256]::Create()
        $inputFile=[IO.File]::OpenRead($path)
        try { return [BitConverter]::ToString($sha.ComputeHash($inputFile)) }
        finally { $inputFile.Dispose();$sha.Dispose() }
    }
    function Wait-Scan($kind) {
        $end=[datetime]::UtcNow.AddSeconds(45)
        do {
            Start-Sleep -Milliseconds 40
            $status=Test-Api "/api/$kind/status" $token 200 -method GET
            Assert-True (!$status.error -and [datetime]::UtcNow -lt $end) "$kind error or timeout"
        } until ($status.done)
        return $status
    }
    function Test-CliJson($options) {
        $child=New-TestProcess ('"'+$homeApp+'\cli.ps1" '+$options+' --json') $box
        try {
            $out=$child.StandardOutput.ReadToEndAsync()
            Assert-True ($child.WaitForExit(12*60*1000) -and $child.ExitCode -eq 0) "CLI failed: $options"
            return $out.Result | ConvertFrom-Json
        } finally {if (!$child.HasExited) {$child.Kill();$child.WaitForExit()};$child.Dispose()}
    }

    $badLaunch=New-TestProcess '--no-open --path invalid' -UseLauncher
    try { Assert-True ($badLaunch.WaitForExit(5000) -and $badLaunch.ExitCode -eq 2) 'Unexpected launch arguments accepted' }
    finally { if (!$badLaunch.HasExited) { $badLaunch.Kill();$badLaunch.WaitForExit() };$badLaunch.Dispose() }
    # Simulate an unavailable package file without altering its contents.
    $lockedFile=[IO.File]::Open("$homeApp\web\style.css",'Open','Read','None')
    try {
        $blocked=New-TestProcess '--no-open' -UseLauncher
        try { Assert-True ($blocked.WaitForExit(6000) -and $blocked.ExitCode -eq 1) 'Incomplete package did not fail closed' }
        finally { if (!$blocked.HasExited) { $blocked.Kill();$blocked.WaitForExit() };$blocked.Dispose() }
    } finally { $lockedFile.Dispose() }
    $serverProc=New-TestProcess '--no-open' -UseLauncher
    try {
        $line=$serverProc.StandardOutput.ReadLineAsync()
        Assert-True ($line.Wait(20000)) 'Server startup timed out'
        if (!$line.Result) { throw $serverProc.StandardError.ReadToEnd() }
        Assert-True ($line.Result -match '^(http://127\.0\.0\.1:\d+)/#token=([a-f0-9]{64})$') 'Server URL invalid'
        $base=$Matches[1];$token=$Matches[2]
        $children=@(Get-CimInstance -ClassName Win32_Process -Filter "ParentProcessId=$($serverProc.Id) AND Name='powershell.exe'" -Property ProcessId)
        Assert-True ($children.Count -eq 0) 'Unexpected PowerShell process'
        [void](Test-Api '/api/heartbeat' $token 200)
        [void](Test-Api '/api/clean' '' 403)
        [void](Test-Api '/api/clean' 'wrong' 403)
        [void](Test-Api '/api/clean' $token 403 '{}' 'http://invalid.test')
        [void](Test-Api '/api/clean' $token 403 '{}' '' 'invalid.test')
        [void](Test-Api '/api/clean' $token 400 '{"path":"invalid","mode":"permanent"}')
        [void](Test-Api '/api/open-location' $token 400 '{"path":"invalid"}')
        [void](Test-Api '/api/scan/deep' $token 400 '{"drives":["../"]}')
        $q=Test-Api '/api/scan/quick' $token 200
        Assert-True ($q.drives.Count -gt 0 -and $q.items -is [array]) 'Quick scan response shape'
        foreach ($i in $q.items) {
            Assert-True ($i.id -and $i.itemId -eq $i.id -and $i.sizeBytes -gt 0 -and $i.risk -in 'safe','review','advanced' -and $i.stage -eq 'quick' -and $i.path -and $i.title -and $i.plainDesc -and $i.consequence -and $i.fileCount -and $i.drive -and $i.lastWrite -and $i.activeLocked -is [bool] -and $i.defaultChecked -is [bool] -and $i.forceDirect -is [bool]) 'Empty or invalid item'
        }
        [void](Test-Api '/api/clean' $token 400 '{"itemIds":["unknown"],"mode":"recycle"}')
        [void](Test-Api '/api/treemap/status' '' 403 -method GET)
        [void](Test-Api '/api/dedup/scan' 'wrong' 403)
        [void](Test-Api '/api/memory/status' $token 403 -method GET -origin 'http://invalid.test')
        $live=Test-Api '/api/memory/status' $token 200 -method GET
        $liveCount=$live.groups.Count
        $startupView=Test-Api '/api/startup/list' $token 200 -method GET
        Assert-True ($startupView.items -is [array] -and $startupView.canRestore -is [bool]) 'Startup inventory unavailable in EXE'
        Assert-True ($live.totalBytes -gt 0 -and $live.usedBytes+$live.freeBytes -eq $live.totalBytes -and $live.status -in 'healthy','warning','critical' -and $liveCount -ge 1 -and $liveCount -le 25) 'Memory data invalid'
        $last=[long]::MaxValue
        foreach ($app in $live.groups) {
            Assert-True ($app.groupId -and $app.procCount -gt 0 -and $app.category -in 'core','creative','other','safe_close' -and $app.workingSetBytes -le $last) 'Group order or shape'
            $last=$app.workingSetBytes
        }
        $html=Test-Api '/' '' 200 -method GET -raw
        Assert-True ($html.Contains('净界 · DiskSweep v2.0.2') -and $html.Contains('data:image/svg+xml,')) 'Brand or favicon missing'
        $assets=@(Get-ChildItem -LiteralPath "$homeApp\web" -Filter '*.js' -File)
        foreach ($scriptFile in $assets) {
            $url='/'+$scriptFile.Name
            $asset=Test-Api $url '' 200 -method GET -raw
            Assert-True ($html.Contains($url) -and $asset -ceq [IO.File]::ReadAllText($scriptFile.FullName)) 'Static JS missing'
        }
        $cli=New-TestProcess ('"'+$homeApp+'\cli.ps1" --scan-quick --json')
        try {
            $json=$cli.StandardOutput.ReadToEndAsync()
            Assert-True ($cli.WaitForExit(25000) -and $cli.ExitCode -eq 0) 'CLI failed'
            $obj=$json.Result | ConvertFrom-Json
            Assert-True ($obj.drives.Count -gt 0 -and $obj.items -is [array]) 'CLI JSON'
        } finally { if (!$cli.HasExited) { $cli.Kill();$cli.WaitForExit() };$cli.Dispose() }
        [void](Test-Api '/api/shutdown' '' 403)
        Test-CleanupBrowser $line.Result $null -LaunchOnly
        Assert-True ($serverProc.WaitForExit(5000) -and $serverProc.ExitCode -eq 0) 'Server did not exit cleanly'
        Write-Output "[6/10] PASS EXE + in-process engine, auth=403/403/403/403 invalid=400 quick=200 drives=$($q.drives.Count) items=$($q.items.Count) time=$($q.elapsedMs)ms JS=$($assets.Count) startup=200 CLI=0 JSON=OK shutdown=200 exit=0"
    } finally {
        if (!$serverProc.HasExited) { $serverProc.Kill();$serverProc.WaitForExit() }
        $serverProc.Dispose()
    }
    foreach ($dir in @("$box\logs","$box\backup","$box\temp","$box\local")) { [void][IO.Directory]::CreateDirectory($dir) }
    Assert-True (!(Test-Path -LiteralPath "$box\engine") -and !(Test-Path -LiteralPath "$box\web")) 'Fixture must use the original source'
    $tempFolder="$box\temp"
    New-FixtureFile "$tempFolder\old-dir\old.tmp" 117
    [IO.Directory]::SetLastWriteTimeUtc("$tempFolder\old-dir",[datetime]::UtcNow.AddHours(-2))
    [void][IO.Directory]::CreateDirectory("$tempFolder\fresh-empty")
    New-FixtureFile "$tempFolder\new.tmp" 49 0
    New-FixtureFile "$tempFolder\playwright_chromiumdev_profile-test1\entry" 55
    New-FixtureFile "$tempFolder\Adobe\After Effects\test\Disk Cache demo\frame.aecache" 68
    New-FixtureFile "$box\local\demo-updater\part.blockmap" 89
    New-FixtureFile "$box\local\demo-updater\keep.txt" 87
    $custom=New-TestProcess ('"'+$PSCommandPath+'" -FixtureServer') $box
    $line=$custom.StandardOutput.ReadLineAsync()
    Assert-True ($line.Wait(20000) -and $line.Result -match '^(http://127\.0\.0\.1:\d+)/#token=([a-f0-9]{64})$') 'Isolated service URL'
    $base=$Matches[1];$token=$Matches[2]
    $q=Test-Api '/api/scan/quick' $token 200
    $fixture=@($q.items | Where-Object { $_.path -ceq $tempFolder -and $_.category -eq 'temp' })
    Assert-True ($fixture.Count -eq 1 -and $fixture[0].sizeBytes -eq 117 -and $fixture[0].forceDirect) 'Temp split/active exclusion failed'
    foreach ($pair in @(@('profile',55),@('ae',68),@('updater',89))) {
        $part=@($q.items | Where-Object { $_.category -eq $pair[0] -and [SafetyGuard]::Under($_.path,$box) })
        Assert-True ($part.Count -eq 1 -and $part[0].sizeBytes -eq $pair[1]) "Bad split: $($pair[0])"
    }
    Test-Location itemId $fixture[0].id $tempFolder
    [void](Test-Api '/api/open-location' $token 400 '{}')
    [void](Test-Api '/api/open-location' $token 400 (ConvertTo-Json -InputObject @{itemId=$fixture[0].id;fileId='invalid'} -Compress))
    New-FixtureFile "$tempFolder\late.tmp" 21 4
    $payload=ConvertTo-Json -Compress -InputObject @{itemIds=@($fixture[0].id);mode='recycle'}
    $res=Test-Api '/api/clean' $token 200 $payload
    Assert-True ($res.results.Count -eq 1 -and $res.results[0].deleted -eq 1 -and $res.results[0].bytes -eq 117 -and $res.logId -and $res.before.Count -and $res.after.Count) 'Clean report'
    Assert-True (!(Test-Path -LiteralPath "$tempFolder\old-dir") -and (Test-Path -LiteralPath "$tempFolder\fresh-empty") -and (Test-Path -LiteralPath $tempFolder) -and (Test-Path -LiteralPath "$tempFolder\late.tmp") -and (Test-Path -LiteralPath "$tempFolder\new.tmp") -and (Test-Path -LiteralPath "$tempFolder\playwright_chromiumdev_profile-test1\entry") -and (Test-Path -LiteralPath "$tempFolder\Adobe\After Effects\test\Disk Cache demo\frame.aecache")) 'Unexpected fixture change'
    Assert-True (@(Get-ChildItem -LiteralPath "$box\logs" -Filter 'clean-*.txt').Count -eq 1) 'Log missing'
    [void](Test-Api '/api/clean' $token 400 $payload)
    Write-Output '       PASS isolated API clean=117 B, temp/profile/AE split OK, report=1, replay=400'
    $volume="$box\volume"
    New-FixtureFile "$volume\media\raw\source.mov" 8192
    New-FixtureFile "$volume\media\sound.wav" 2048
    foreach ($k in 1..65) { New-FixtureFile "$volume\item$k.txt" $k }
    $junction="$volume\link"
    [void](New-Item -ItemType Junction -Path $junction -Target "$box\outside")
    [void](Test-Api '/api/treemap/scan' $token 400 '{"drive":"T","path":"invalid"}')
    [void](Test-Api '/api/treemap/scan' $token 202 '{"drive":"T"}')
    $tree=Wait-Scan treemap
    Assert-True ($tree.state -eq 'done' -and $tree.totalBytes -eq 12385 -and $tree.fileCount -eq 67 -and $tree.skipped -eq 1) 'Treemap size or junction'
    $node=Test-Api ("/api/treemap/node?nodeId="+$tree.rootId) $token 200 -method GET
    Assert-True ($node.node.sizeBytes -eq 12385 -and $node.children.Count -eq 61 -and $node.children[60].synthetic -and !$node.children[60].nodeId -and $node.children[60].sizeBytes -eq 21) 'Lazy tree aggregation'
    Assert-True ($node.topFiles.Count -eq 20 -and $node.topFiles[0].category -eq 'video' -and $node.topFiles[1].category -eq 'audio') 'Top 20 types'
    for ($k=1;$k -lt 20;$k++) {Assert-True ($node.topFiles[$k-1].sizeBytes -ge $node.topFiles[$k].sizeBytes) 'Top file order'}
    $media=Test-Api ("/api/treemap/node?nodeId="+$node.children[0].nodeId) $token 200 -method GET
    $rawNode=Test-Api ("/api/treemap/node?nodeId="+$media.children[0].nodeId) $token 200 -method GET
    Assert-True ($media.node.sizeBytes -eq 10240 -and $rawNode.node.sizeBytes -eq 8192 -and $rawNode.breadcrumbs.Count -eq 3 -and $rawNode.breadcrumbs[0].nodeId -eq $tree.rootId -and $rawNode.breadcrumbs[1].name -eq 'media' -and $rawNode.breadcrumbs[2].name -eq 'raw') 'Breadcrumb chain'
    [void](Test-Api '/api/scan/deep' $token 202 '{"drives":["T"]}')
    $deep=Wait-Scan 'scan/deep'
    Test-Location viewId $deep.topDirs[0].viewId "$volume\media"
    Test-Location nodeId $media.node.nodeId "$volume\media"
    Test-Location viewId $node.topFiles[0].viewId "$volume\media\raw\source.mov"
    [void](Test-Api '/api/open-location' $token 400 '{"nodeId":"unknown"}')
    [void](Test-Api '/api/treemap/node?nodeId=unknown' $token 400 -method GET)
    [void](Test-Api '/api/clean' $token 400 (ConvertTo-Json -InputObject @{itemIds=@($tree.rootId);mode='permanent'} -Compress))
    Write-Output '[7/10] PASS treemap=12385 B, 67 files, 60+other, breadcrumbs=3, top20 sorted, junction skipped=1'
    foreach ($name in 'one','two','three') {New-FixtureFile "$volume\$name.bin" 1MB}
    foreach ($name in 'left','right') {
        New-FixtureFile "$volume\$name.dat" (1MB+16)
        New-FixtureFile "$volume\$name.dll" 1MB
        New-FixtureFile "$volume\$name.dat2" (1MB+32)
    }
    foreach ($file in 'right.dat','right.dat2') {
        $stream=[IO.File]::OpenWrite("$volume\$file")
        try { if ($file -eq 'right.dat') { $stream.Position=512KB };$stream.WriteByte(1) } finally { $stream.Dispose() }
        [IO.File]::SetLastWriteTimeUtc("$volume\$file",[datetime]::UtcNow.AddDays(-2))
    }
    New-FixtureFile "$volume\recent.bin" 1MB 0
    New-FixtureFile "$volume\node_modules\lib.bin" 1MB
    $scanBody='{"drives":["T"],"minSizeMB":1}'
    [void](Test-Api '/api/dedup/scan' $token 400 '{"drives":["T"],"minSizeMB":2}')
    [void](Test-Api '/api/dedup/scan' $token 202 $scanBody)
    $dupes=Wait-Scan dedup
    Assert-True ($dupes.candidateFiles -eq 7 -and $dupes.quickHashedFiles -eq 7 -and $dupes.hashedFiles -eq 5 -and $dupes.groupCount -eq 1 -and $dupes.reclaimableBytes -eq 2MB) 'Hash stages or exclusions'
    $g=$dupes.groups[0]
    Assert-True ($g.files.Count -eq 3 -and $g.sizeBytes -eq 1MB -and $g.sha256Short.Length -eq 12 -and $g.reclaimableBytes -eq 2MB) 'Group metadata'
    foreach ($f in $g.files) {Assert-True ([SafetyGuard]::Under($f.path,$volume) -and $f.name -in 'one.bin','two.bin','three.bin') 'Foreign target'}
    Test-Location fileId $g.files[0].fileId (Join-Path $volume $g.files[0].name)
    Write-Output '       PASS open-location itemId/nodeId/viewId/fileId exact targets, invalid keys rejected, Explorer launches=0'
    $survivor=$g.files[2].path
    $digest=Get-FixtureHash $survivor
    $all=ConvertTo-Json -Compress -InputObject @{fileIds=@($g.files.fileId);mode='permanent'}
    $two=ConvertTo-Json -Compress -InputObject @{fileIds=@($g.files[0].fileId,$g.files[1].fileId);mode='permanent'}
    [void](Test-Api '/api/dedup/clean' $token 400 $all)
    [void](Test-Api '/api/dedup/clean' $token 400 (ConvertTo-Json -Compress -InputObject @{fileIds=@($g.files[0].fileId);mode=@('permanent')}))
    foreach ($f in $g.files) {Assert-True ((Get-FixtureHash $f.path) -eq $digest) 'Delete-all touched file'}
    $stamp=[IO.File]::GetLastWriteTimeUtc($survivor)
    [IO.File]::SetLastWriteTimeUtc($survivor,[datetime]::UtcNow)
    [void](Test-Api '/api/dedup/clean' $token 400 $two)
    [IO.File]::SetLastWriteTimeUtc($survivor,$stamp)
    $clean=Test-Api '/api/dedup/clean' $token 200 $two
    Assert-True ($clean.logId -and $clean.before.Count -and $clean.after.Count -and $clean.results.Count -eq 2 -and @($clean.results | Where-Object deleted -eq 1).Count -eq 2) 'Dedup report'
    Assert-True (!(Test-Path -LiteralPath $g.files[0].path) -and !(Test-Path -LiteralPath $g.files[1].path) -and (Get-FixtureHash $survivor) -eq $digest) 'Survivor changed'
    Assert-True (@(Get-ChildItem -LiteralPath "$box\logs" -Filter 'clean-*.txt').Count -eq 2) 'Dedup log missing'
    [void](Test-Api '/api/dedup/clean' $token 400 $two)
    [IO.Directory]::Delete($junction,$false)
    Write-Output '[8/10] PASS dedup 7 quick / 5 full / 1 group, middle-byte and DLL false positives=0, all=400, changed=400, deleted=2, retained SHA256 OK, log OK'
    $memory=Test-Api '/api/memory/status' $token 200 -method GET
    $core=@($memory.groups | Where-Object category -eq 'core')
    $creative=@($memory.groups | Where-Object category -eq 'creative')
    Assert-True ($core.Count -eq 1 -and $core[0].name -eq 'powershell' -and $creative.Count -eq 1) 'Core/creative classification'
    foreach ($group in @($core[0],$creative[0])) {
        $payload=ConvertTo-Json -InputObject @{groupIds=@($group.groupId);allowForce=$true} -Compress
        [void](Test-Api '/api/memory/lighten' $token 400 $payload)
    }
    [void](Test-Api '/api/memory/lighten' $token 400 '{"pid":0,"allowForce":true}')
    [void](Test-Api '/api/memory/lighten' $token 400 '{"groupIds":["unknown"],"allowForce":"false"}')
    [IO.File]::SetLastWriteTimeUtc("$tempFolder\late.tmp",[datetime]::UtcNow)
    New-FixtureFile "$tempFolder\browser.tmp" 151
    Test-CleanupBrowser $line.Result $tempFolder
    [void](Test-Api '/api/heartbeat' $token 200)
    Assert-True ($custom.WaitForExit(11000) -and $custom.ExitCode -eq 0) 'Idle exit'
    # All process operations here are on simulated objects with negative IDs.
    & {
        . "$homeApp\engine\memory.ps1"
        [SafetyGuard]::ToolRoot="$box\tool"
        function Get-MemoryOverview { @{} }
        function Get-ProcessAncestors { @{} }
        function Get-Process([int]$Id,$Name) {
            if ($Name) { $fake.Values | Where-Object ProcessName -eq $Name } else { $fake[$Id] }
        }
        $fake=@{}
        function New-FakeMember([int]$id,$name,[bool]$window) {
            $now=[datetime]::UtcNow
            $path="$box\$name.exe"
            $proc=[pscustomobject]@{Id=$id;ProcessName=$name;StartTime=$now;SessionId=1;MainModule=@{FileName=$path}
                MainWindowHandle=[IntPtr][int]$window;HasExited=$false;closes=0;kills=0;waits=0}
            $proc | Add-Member ScriptMethod Refresh {}
            $proc | Add-Member ScriptMethod Dispose {}
            $proc | Add-Member ScriptMethod CloseMainWindow { $this.closes++;return $true }
            $proc | Add-Member ScriptMethod WaitForExit { param($ms) $this.waits++;return $this.HasExited }
            $proc | Add-Member ScriptMethod Kill { $this.kills++;$this.HasExited=$true }
            $fake[$id]=$proc
            return @{name=$name;id=$id;path=$path;start=$now.Ticks;session=1;window=$window;working=1024}
        }
        $script:memoryIndex=@{
            mix=@{name='Discord';category='safe_close';members=@((New-FakeMember -1 Discord $false),(New-FakeMember -2 Discord $true))}
            tray=@{name='QQMusic';category='safe_close';members=@((New-FakeMember -3 QQMusic $false))}
            changed=@{name='KOOK';category='safe_close';members=@((New-FakeMember -4 KOOK $false))}
        }
        [void](New-FakeMember -5 KOOK $true) # New window since inventory.
        [void](Invoke-MemoryLighten @('mix','tray','changed') $true)
        Assert-True (!$fake[-4].kills -and !$fake[-5].kills) 'New window in group was ignored'
        Assert-True ($fake[-2].closes -eq 1 -and $fake[-2].waits -eq 1 -and !$fake[-2].kills -and !$fake[-1].kills) 'Mixed group forced'
        Assert-True ($fake[-3].kills -eq 1) 'Windowless group was not handled independently'
        foreach ($name in 'codex','DeepSeek Harness','WorkBuddy','ChatGPT','Doubao','Feishu','DingTalk') {
            Assert-True ((Get-MemoryCategory $name '' $false) -eq 'creative' -and $name -notmatch $script:temporaryApp) 'Session classification'
        }
        Write-Output '       PASS simulated mixed group close=1 wait=1 kills=0, windowless kills=1, new window kills=0, creative=7'
    }
    [SafetyGuard]::ToolRoot=$priorRoot
    $cliMem=Test-CliJson '--memory-status'
    Assert-True ($cliMem.totalBytes -gt 0 -and $cliMem.groups.Count -gt 0) 'Memory CLI JSON'
    $ready=@([DriveView]::All() | Where-Object { $_.drive+':' -ne $env:SystemDrive -and $_.drive -ne $root.Substring(0,1) })
    $letter=if ($ready.Count) {$ready[0].drive} else {$env:SystemDrive.Substring(0,1)}
    foreach ($suffix in '',' --json') {
        $bad=New-TestProcess ('"'+$homeApp+'\cli.ps1" --dedup-scan '+$letter+' --min-mb'+$suffix) $box
        try {
            $err=$bad.StandardError.ReadToEndAsync()
            Assert-True ($bad.WaitForExit(15000) -and $bad.ExitCode -eq 1 -and $err.Result -match '--min-mb 后请提供') 'Missing --min-mb value'
        } finally { if (!$bad.HasExited) { $bad.Kill();$bad.WaitForExit() };$bad.Dispose() }
    }
    $cliDedup=Test-CliJson ("--dedup-scan $letter --min-mb 50")
    Assert-True ($cliDedup.done -and !$cliDedup.error -and $cliDedup.groups -is [array]) 'Dedup CLI JSON'
    $copied=@(Get-ChildItem -LiteralPath $box -File -Recurse -Force | Where-Object { $_.Extension -in '.cs','.js','.html','.css' -or ($_.Extension -eq '.ps1' -and $_.Directory.Name -ne 'admin-scripts') })
    Assert-True (!$copied.Count) 'Unexpected source in fixture'
    Write-Output "[9/10] PASS memory GET=200, live groups=$liveCount, core/self=400, creative fixture=400, PID=400, CLI memory/dedup=0 JSON OK, idle exit=0"
} finally {
    [SafetyGuard]::ToolRoot=$priorRoot
    if ([IO.Directory]::Exists($junction)) { [IO.Directory]::Delete($junction,$false) }
    if ($custom) { if (!$custom.HasExited) { $custom.Kill();$custom.WaitForExit() }; $custom.Dispose() }
    $full=[IO.Path]::GetFullPath($box)
    if ([IO.Path]::GetDirectoryName($full) -eq $PSScriptRoot -and [IO.Path]::GetFileName($full) -match '^sandbox-[0-9a-f]{32}$') {
        [IO.Directory]::Delete($full,$true)
    }
}
$hits=0
$patterns=@('(?i)(?<![a-z0-9])[a-z]:[\\/](?![\\/\s"''])[\p{L}\d_-]+','(?i)wxid_[a-z0-9]{5,}','(?<![#a-zA-Z0-9])\d{6,12}(?![a-zA-Z0-9])')
if ($env:USERNAME.Length -ge 3) { $patterns+=('(?i)(?<!\w)'+[regex]::Escape($env:USERNAME)+'(?!\w)') }
foreach ($file in (Get-ChildItem -LiteralPath $root -Recurse -Force -File)) {
    $reader=[IO.StreamReader]::new([IO.File]::Open($file.FullName,'Open','Read','ReadWrite'))
    try { $content=$reader.ReadToEnd() } finally { $reader.Dispose() }
    Assert-True ($content.Replace('\.','.') -notmatch '(?i)https?://(?!127\.0\.0\.1|invalid\.test|"\+host)' -and $content -notmatch '(?i)(?:src|href)\s*=\s*["'']//') 'External URL detected'
    foreach ($pattern in $patterns) {
        $found=[regex]::Matches($content,$pattern)
        if ($found.Count) { Write-Output "Inspect possible identifier in $($file.Name), matches=$($found.Count)"; $hits+=$found.Count }
    }
}
Assert-True ($hits -eq 0) 'Privacy inspection failed'
Assert-True (!(Test-Path -LiteralPath $box) -and !(Get-ChildItem -LiteralPath $PSScriptRoot -Directory -Filter 'sandbox-*')) 'Sandbox remains'
Assert-True (!(Get-ChildItem -LiteralPath "$homeApp\logs","$homeApp\backup" -Force)) 'Non-empty logs or backup'
foreach ($childId in $childIds) { Assert-True (!(Get-Process -Id $childId -ErrorAction SilentlyContinue)) 'A test process is still running' }
Write-Output '[10/10] PASS privacy=0 external URLs=0 source copies=0 logs=0 backups=0 sandbox=0 test children=0'
Write-Output 'PASS 10/10'
