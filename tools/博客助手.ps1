param(
    [switch]$SelfTest,
    [string]$RepoDir
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$script:RepoDir = if ($RepoDir) { (Resolve-Path -LiteralPath $RepoDir).Path } else { Split-Path -Parent $PSScriptRoot }
$script:PostsDir = Join-Path $script:RepoDir 'source\_posts'
$script:SiteUrl = 'https://wynegi.github.io/'
$script:ActionsUrl = 'https://github.com/wynegi/wynegi.github.io/actions'
$script:Busy = $false
$script:Posts = @()
$script:State = $null
$script:PreviewProc = $null
$script:PreviewTimer = $null
$script:PreviewPort = 4000
$script:PreviewUrl = 'http://localhost:4000/'
$script:PreviewStarting = $false
$script:PreviewReady = $false
$script:PreviewStopping = $false
$script:PreviewOutLog = $null
$script:PreviewErrLog = $null
$script:PreviewOutOffset = 0L
$script:PreviewErrOffset = 0L
$script:PreviewLastLog = ''
$script:PreviewStartedAt = Get-Date
$script:AppIcon = $null
$script:IconPng = Join-Path $script:RepoDir 'source\images\favicon-32x32-next.png'
if (Test-Path -LiteralPath $script:IconPng) {
    try {
        $bmp = [Drawing.Image]::FromFile($script:IconPng)
        $script:AppIcon = [Drawing.Icon]::FromHandle($bmp.GetHicon())
        $bmp.Dispose()
    } catch { }
}

function Resolve-Exe {
    param([string]$Name, [string[]]$Candidates)
    $cmd = Get-Command $Name -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    foreach ($p in $Candidates) {
        if ($p -and (Test-Path -LiteralPath $p)) { return $p }
    }
    return $null
}

$script:GitExe = Resolve-Exe 'git.exe' @(
    "$env:LOCALAPPDATA\Programs\Git\cmd\git.exe",
    "$env:ProgramFiles\Git\cmd\git.exe",
    "${env:ProgramFiles(x86)}\Git\cmd\git.exe"
)
$script:NodeExe = Resolve-Exe 'node.exe' @(
    "$env:LOCALAPPDATA\Programs\nodejs\node.exe",
    "$env:ProgramFiles\nodejs\node.exe",
    "${env:ProgramFiles(x86)}\nodejs\node.exe"
)

function ConvertTo-QuotedArg {
    param([string]$Arg)
    if ([string]::IsNullOrEmpty($Arg)) { return '""' }
    if ($Arg -notmatch '[\s"]') { return $Arg }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append([char]34)
    $backslashes = 0
    foreach ($ch in $Arg.ToCharArray()) {
        if ($ch -eq [char]92) {
            $backslashes++
        } elseif ($ch -eq [char]34) {
            [void]$sb.Append([char]92, $backslashes * 2 + 1)
            [void]$sb.Append([char]34)
            $backslashes = 0
        } else {
            if ($backslashes -gt 0) {
                [void]$sb.Append([char]92, $backslashes)
                $backslashes = 0
            }
            [void]$sb.Append($ch)
        }
    }
    if ($backslashes -gt 0) { [void]$sb.Append([char]92, $backslashes * 2) }
    [void]$sb.Append([char]34)
    return $sb.ToString()
}

function Invoke-Native {
    param([string]$Exe, [string[]]$Arguments, [string]$WorkingDirectory = $script:RepoDir)
    if (-not $Exe) { return [pscustomobject]@{ ExitCode = 127; Output = '找不到需要的程序（git 或 node）。' } }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $psi.WorkingDirectory = $WorkingDirectory
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [Text.Encoding]::UTF8
    $quoted = @($Arguments | ForEach-Object { ConvertTo-QuotedArg ([string]$_) })
    $psi.Arguments = ($quoted -join ' ')
    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    try {
        [void]$proc.Start()
        $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
        $stderrTask = $proc.StandardError.ReadToEndAsync()
        $proc.WaitForExit()
        $stdout = $stdoutTask.Result
        $stderr = $stderrTask.Result
        $code = $proc.ExitCode
    } catch {
        return [pscustomobject]@{ ExitCode = 1; Output = "无法启动 $Exe：$($_.Exception.Message)" }
    } finally {
        $proc.Dispose()
    }
    $parts = @()
    if ($stdout) { $parts += $stdout.TrimEnd("`r", "`n") }
    if ($stderr) { $parts += $stderr.TrimEnd("`r", "`n") }
    return [pscustomobject]@{
        ExitCode = [int]$code
        Output   = ($parts -join [Environment]::NewLine)
    }
}

function Invoke-Git {
    param([string[]]$GitArguments)
    if (-not $script:GitExe) { return [pscustomobject]@{ ExitCode = 127; Output = '找不到 git。' } }
    $all = @('-C', $script:RepoDir) + $GitArguments
    return Invoke-Native -Exe $script:GitExe -Arguments $all -WorkingDirectory $script:RepoDir
}

function Get-ChangeLabel {
    param([string]$Code)
    $c = $Code.Trim()
    if ($c -eq '??') { return '新文件' }
    if ($c -match 'D') { return '删除' }
    if ($c -match 'R') { return '重命名' }
    if ($c -match 'C') { return '复制' }
    if ($c -match 'A') { return '新增' }
    if ($c -match 'M') { return '修改' }
    return '变更'
}

function Get-RepoState {
    $branchRes = Invoke-Git @('rev-parse', '--abbrev-ref', 'HEAD')
    $branch = if ($branchRes.ExitCode -eq 0 -and $branchRes.Output.Trim()) { $branchRes.Output.Trim() } else { '未知' }

    $por = Invoke-Git @('-c', 'core.quotepath=false', 'status', '--porcelain', '-uall')
    $changes = @()
    if ($por.ExitCode -eq 0) {
        foreach ($line in ($por.Output -split "`r?`n")) {
            if ([string]::IsNullOrWhiteSpace($line) -or $line.Length -lt 3) { continue }
            $code = $line.Substring(0, 2)
            $path = $line.Substring(3).Trim()
            $changes += [pscustomobject]@{
                Code    = $code.Trim()
                Path    = $path
                Display = ((Get-ChangeLabel $code) + '  ' + $path)
            }
        }
    }

    $ahead = 0
    $behind = 0
    $ab = Invoke-Git @('rev-list', '--left-right', '--count', 'origin/source...HEAD')
    if ($ab.ExitCode -eq 0 -and $ab.Output -match '^\s*(\d+)\s+(\d+)') {
        $behind = [int]$Matches[1]
        $ahead = [int]$Matches[2]
    }

    $lastHash = ''
    $lastSubject = '（还没有提交）'
    $last = Invoke-Git @('log', '-1', '--pretty=format:%h|%s')
    if ($last.ExitCode -eq 0 -and $last.Output -match '^([0-9a-f]+)\|(.*)$') {
        $lastHash = $Matches[1]
        $lastSubject = $Matches[2]
        if ($lastSubject.Length -gt 46) { $lastSubject = $lastSubject.Substring(0, 46) + '…' }
    }

    return [pscustomobject]@{
        Branch      = $branch
        Changes     = @($changes)
        Ahead       = $ahead
        Behind      = $behind
        LastCommit  = $lastHash
        LastSubject = $lastSubject
        StatusError = ($por.ExitCode -ne 0)
        StatusRaw   = $por.Output
    }
}

function Get-Posts {
    if (-not (Test-Path -LiteralPath $script:PostsDir)) { return @() }
    $posts = foreach ($f in (Get-ChildItem -LiteralPath $script:PostsDir -Filter '*.md' -File)) {
        $text = ''
        try { $text = [IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8) } catch { }
        $title = $f.BaseName
        if ($text -match '(?m)^title:\s*(.+?)\s*$') {
            $t = $Matches[1].Trim()
            $t = $t -replace '^["'']|["'']$', ''
            if ($t) { $title = $t }
        }
        $createdDT = $f.CreationTime
        if ($text -match '(?m)^date:\s*["'']?([0-9]{4}-[0-9]{2}-[0-9]{2}(?:[ T][0-9]{2}:[0-9]{2}(?::[0-9]{2})?)?)["'']?\s*$') {
            try {
                $createdDT = [datetime]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture)
            } catch { }
        }
        [pscustomobject]@{
            Title     = $title
            File      = $f.Name
            FullPath  = $f.FullName
            Created   = $createdDT.ToString('yyyy-MM-dd HH:mm')
            CreatedDT = $createdDT
            Updated   = $f.LastWriteTime.ToString('yyyy-MM-dd HH:mm')
            UpdatedDT = $f.LastWriteTime
        }
    }
    return @($posts | Sort-Object -Property @{ Expression = { $_.CreatedDT }; Descending = $true }, @{ Expression = { $_.Title }; Descending = $false })
}

function Get-ObsidianInstall {
    try {
        $cmd = (Get-ItemProperty -LiteralPath 'Registry::HKEY_CLASSES_ROOT\obsidian\shell\open\command' -ErrorAction Stop).'(default)'
        if ($cmd) {
            $exe = if ($cmd -match '^"([^"]+)"') { $Matches[1] } else { ($cmd -split '\s+')[0] }
            if ($exe -and (Test-Path -LiteralPath $exe)) { return $exe }
        }
    } catch { }
    foreach ($p in @(
        "$env:LOCALAPPDATA\Obsidian\Obsidian.exe",
        "$env:LOCALAPPDATA\Programs\Obsidian\Obsidian.exe",
        "$env:ProgramFiles\Obsidian\Obsidian.exe"
    )) {
        if ($p -and (Test-Path -LiteralPath $p)) { return $p }
    }
    return $null
}

function Get-ObsidianVault {
    param([string]$Path)
    try {
        $cfg = Join-Path $env:APPDATA 'obsidian\obsidian.json'
        if (-not (Test-Path -LiteralPath $cfg)) { return $null }
        $j = Get-Content -LiteralPath $cfg -Raw -Encoding UTF8 | ConvertFrom-Json
        if (-not $j.vaults) { return $null }
        $full = [IO.Path]::GetFullPath($Path)
        foreach ($prop in $j.vaults.PSObject.Properties) {
            $vp = $prop.Value.path
            if (-not $vp) { continue }
            $vp = [IO.Path]::GetFullPath($vp).TrimEnd('\')
            if ($full.StartsWith($vp + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
                return [pscustomobject]@{ Root = $vp; Name = (Split-Path -Leaf $vp) }
            }
        }
    } catch { }
    return $null
}

function Open-WithEditor {
    param([string]$Path)
    $full = [IO.Path]::GetFullPath($Path)
    if (Get-ObsidianInstall) {
        $vault = Get-ObsidianVault $full
        if ($vault) {
            try {
                $rel = $full.Substring($vault.Root.Length + 1).Replace('\', '/')
                if ($rel.EndsWith('.md', [System.StringComparison]::OrdinalIgnoreCase)) {
                    $rel = $rel.Substring(0, $rel.Length - 3)
                }
                $uri = 'obsidian://open?vault=' + [Uri]::EscapeDataString($vault.Name) + '&file=' + [Uri]::EscapeDataString($rel)
                Start-Process -FilePath $uri | Out-Null
                return 'Obsidian'
            } catch {
                [void][Windows.Forms.MessageBox]::Show($script:MainForm, "用 Obsidian 打开文件失败：`n$Path`n`n$($_.Exception.Message)", '打开失败', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Warning)
                return $null
            }
        }
        [void][Windows.Forms.MessageBox]::Show($script:MainForm, "还没有在 Obsidian 里打开过文章文件夹。`n`n请先打开 Obsidian → 打开本地仓库 → 选择：`n$($script:PostsDir)`n`n只需要做一次，之后这里就会直接用 Obsidian 打开文章。", '需要先打开 Obsidian 仓库', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Information)
        return $null
    }
    $candidates = @(
        "$env:LOCALAPPDATA\Programs\Microsoft VS Code\Code.exe",
        "$env:ProgramFiles\Microsoft VS Code\Code.exe",
        "${env:ProgramFiles(x86)}\Microsoft VS Code\Code.exe",
        "$env:LOCALAPPDATA\Programs\Typora\Typora.exe",
        "$env:ProgramFiles\Typora\Typora.exe",
        "$env:ProgramFiles\Notepad++\notepad++.exe",
        "$env:LOCALAPPDATA\Programs\cursor\Cursor.exe"
    )
    $editor = $null
    foreach ($c in $candidates) {
        if ($c -and (Test-Path -LiteralPath $c)) { $editor = $c; break }
    }
    if (-not $editor) {
        $cmd = Get-Command 'code.cmd' -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($cmd) { $editor = $cmd.Source }
    }
    try {
        if ($editor) {
            Start-Process -FilePath $editor -ArgumentList ('"' + $Path + '"') | Out-Null
            return (Split-Path -Leaf $editor)
        }
        $np = Get-Command 'notepad.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($np) {
            Start-Process -FilePath $np.Source -ArgumentList ('"' + $Path + '"') | Out-Null
            return '记事本'
        }
        Invoke-Item -LiteralPath $Path
        return '默认程序'
    } catch {
        [void][Windows.Forms.MessageBox]::Show($script:MainForm, "打不开这个文件：`n$Path`n`n$($_.Exception.Message)", '打开失败', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Warning)
        return $null
    }
}

function Set-Log {
    param([string]$Text)
    if ($null -eq $script:LogBox) { return }
    $script:LogBox.Text = $Text
    $script:LogBox.SelectionStart = $script:LogBox.Text.Length
    $script:LogBox.ScrollToCaret()
}

function Set-Busy {
    param([bool]$Busy)
    $script:Busy = $Busy
    $script:BtnNew.Enabled = -not $Busy
    $script:BtnRefresh.Enabled = -not $Busy
    $script:BtnPublish.Enabled = -not $Busy
    if ($null -ne $script:BtnPreview) { $script:BtnPreview.Enabled = -not $Busy }
    if ($null -ne $script:MainForm) { $script:MainForm.UseWaitCursor = $Busy }
    [Windows.Forms.Application]::DoEvents()
}

function Refresh-All {
    if ($null -eq $script:PostList) { return }
    $script:Posts = @(Get-Posts)
    $script:PostList.BeginUpdate()
    try {
        $script:PostList.Items.Clear()
        foreach ($p in $script:Posts) {
            $item = New-Object System.Windows.Forms.ListViewItem($p.Title)
            [void]$item.SubItems.Add($p.File)
            [void]$item.SubItems.Add($p.Created)
            [void]$script:PostList.Items.Add($item)
        }
    } finally {
        $script:PostList.EndUpdate()
    }

    $state = Get-RepoState
    $script:State = $state
    $changeCount = @($state.Changes).Count
    $green = [Drawing.ColorTranslator]::FromHtml('#15803D')
    $orange = [Drawing.ColorTranslator]::FromHtml('#B45309')
    $red = [Drawing.ColorTranslator]::FromHtml('#B91C1C')
    $gray = [Drawing.ColorTranslator]::FromHtml('#6B7280')

    if ($state.StatusError) {
        $script:LblChanges.Text = '当前状态：读取 git 状态失败，请检查 D:\资料\wynegi-blog 是否正常。'
        $script:LblChanges.ForeColor = $red
    } else {
        $work = if ($changeCount -eq 0) { '工作区没有未提交的改动' } else { "$changeCount 个文件有未提交的改动" }
        $parts = @("当前状态：分支 $($state.Branch)", $work)
        if ($state.Ahead -gt 0) { $parts += "$($state.Ahead) 个本地提交待发布" }
        if ($state.Behind -gt 0) { $parts += "落后远程 $($state.Behind) 个提交" }
        if ($changeCount -eq 0 -and $state.Ahead -eq 0 -and $state.Behind -eq 0) {
            $parts += '已同步'
            $script:LblChanges.ForeColor = $green
        } elseif ($state.Behind -gt 0) {
            $script:LblChanges.ForeColor = $red
        } else {
            $script:LblChanges.ForeColor = $orange
        }
        $script:LblChanges.Text = $parts -join ' · '
    }
    if ($state.LastCommit) {
        $script:LblLatest.Text = "最近一次提交：$($state.LastCommit)  $($state.LastSubject)"
    } else {
        $script:LblLatest.Text = '最近一次提交：暂无'
    }
    $script:LblLatest.ForeColor = $gray
    $script:FormTitleRight.Text = "共 $($script:Posts.Count) 篇文章"
}

function Append-LogText {
    param([string]$Text)
    if ($null -eq $script:LogBox -or [string]::IsNullOrEmpty($Text)) { return }
    $nl = [Environment]::NewLine
    $old = $script:LogBox.Text
    if ($old -and -not $old.EndsWith("`n") -and -not $old.EndsWith("`r")) { $Text = $nl + $Text }
    $newText = $old + $Text
    if ($newText.Length -gt 16000) { $newText = $newText.Substring($newText.Length - 16000) }
    $script:LogBox.Text = $newText
    $script:LogBox.SelectionStart = $script:LogBox.Text.Length
    $script:LogBox.ScrollToCaret()
}

function Read-PreviewDelta {
    param([string]$Path, [long]$Offset)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) {
        return [pscustomobject]@{ Text = ''; Offset = $Offset }
    }
    $fs = $null
    try {
        $fs = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        if ($fs.Length -le $Offset) {
            return [pscustomobject]@{ Text = ''; Offset = $Offset }
        }
        [void]$fs.Seek($Offset, [IO.SeekOrigin]::Begin)
        $count = [int]([Math]::Min([long]65536, $fs.Length - $Offset))
        if ($count -le 0) { return [pscustomobject]@{ Text = ''; Offset = $Offset } }
        $buf = New-Object byte[] $count
        $n = $fs.Read($buf, 0, $count)
        return [pscustomobject]@{
            Text   = [Text.Encoding]::UTF8.GetString($buf, 0, $n)
            Offset = $Offset + $n
        }
    } catch {
        return [pscustomobject]@{ Text = ''; Offset = $Offset }
    } finally {
        if ($fs) { $fs.Dispose() }
    }
}

function Remove-PreviewFiles {
    foreach ($p in @($script:PreviewOutLog, $script:PreviewErrLog)) {
        if ($p) {
            try {
                if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue }
            } catch { }
        }
    }
}

function Update-PreviewButtons {
    if ($null -eq $script:BtnStopPreview) { return }
    $running = $false
    if ($null -ne $script:PreviewProc) {
        try { $running = -not $script:PreviewProc.HasExited } catch { $running = $false }
    }
    $script:BtnStopPreview.Enabled = $running
}

function Stop-Preview {
    param([switch]$BeQuiet)
    $proc = $script:PreviewProc
    if ($proc) {
        try {
            if (-not $proc.HasExited) {
                try { $proc.Kill() } catch { }
                try { [void]$proc.WaitForExit(2000) } catch { }
                if (-not $proc.HasExited) {
                    $taskkill = Join-Path $env:SystemRoot 'System32\taskkill.exe'
                    if (Test-Path -LiteralPath $taskkill) {
                        [void](Invoke-Native -Exe $taskkill -Arguments @('/PID', [string]$proc.Id, '/T', '/F') -WorkingDirectory $script:RepoDir)
                    }
                }
            }
            try { [void]$proc.WaitForExit(2000) } catch { }
        } catch { }
        try { $proc.Dispose() } catch { }
    }
    $script:PreviewProc = $null
    if ($script:PreviewTimer) { $script:PreviewTimer.Stop() }
    $script:PreviewStarting = $false
    $script:PreviewReady = $false
    $script:PreviewStopping = $false
    Remove-PreviewFiles
    Update-PreviewButtons
    if (-not $BeQuiet -and $null -ne $script:LogBox) { Append-LogText '本地预览已停止。' }
}

function Update-Preview {
    if ($null -eq $script:PreviewProc) {
        if ($script:PreviewTimer) { $script:PreviewTimer.Stop() }
        return
    }
    $out = Read-PreviewDelta $script:PreviewOutLog $script:PreviewOutOffset
    $script:PreviewOutOffset = [long]$out.Offset
    $err = Read-PreviewDelta $script:PreviewErrLog $script:PreviewErrOffset
    $script:PreviewErrOffset = [long]$err.Offset
    $chunk = ''
    if ($out.Text) { $chunk += $out.Text }
    if ($err.Text) { $chunk += $err.Text }
    if ($chunk) {
        # 去掉 ANSI 控制符，把 Hexo/NexT 启动横幅的乱码方块过滤掉，并统一成 CRLF 供 WinForms 显示。
        $esc = [char]27
        $chunk = $chunk -replace ([regex]::Escape([string]$esc) + '\[[0-9;?]*[ -/]*[@-~]'), ''
        $chunk = $chunk -replace "`r`n", "`n" -replace "`r", "`n"
        $kept = @()
        foreach ($line in ($chunk -split "`n")) {
            if ($line -match '^[\s=]+$') { continue }
            if ($line -match '[\u2500-\u259F\u25A0-\u25FF]') { continue }
            $kept += $line
        }
        $chunk = (($kept -join "`n") -replace "`n", "`r`n")
        $script:PreviewLastLog = ($script:PreviewLastLog + $chunk)
        if ($script:PreviewLastLog.Length -gt 3000) {
            $script:PreviewLastLog = $script:PreviewLastLog.Substring($script:PreviewLastLog.Length - 3000)
        }
        if ($script:PreviewStarting -and -not $script:PreviewReady) {
            Append-LogText $chunk.TrimEnd("`r", "`n")
        }
    }

    $running = $true
    try { $running = -not $script:PreviewProc.HasExited } catch { $running = $false }
    if (-not $running) {
        $ready = $script:PreviewReady
        $stopping = $script:PreviewStopping
        $tail = $script:PreviewLastLog.Trim()
        try { $script:PreviewProc.Dispose() } catch { }
        $script:PreviewProc = $null
        if ($script:PreviewTimer) { $script:PreviewTimer.Stop() }
        $script:PreviewStarting = $false
        $script:PreviewReady = $false
        $script:PreviewStopping = $false
        Remove-PreviewFiles
        Update-PreviewButtons
        if (-not $stopping) {
            if ($ready) {
                Append-LogText '本地预览已停止。'
            } else {
                $msg = "本地预览没有启动成功。`r`n请检查端口或稍后重试；日志末尾：`r`n" + $tail
                Append-LogText $msg.TrimEnd()
                [void][Windows.Forms.MessageBox]::Show($script:MainForm, $msg, '本地预览', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Warning)
            }
        }
        return
    }

    if ($script:PreviewStarting -and -not $script:PreviewReady) {
        $elapsed = ((Get-Date) - $script:PreviewStartedAt).TotalSeconds
        if ($elapsed -gt 25) {
            $tail = $script:PreviewLastLog.Trim()
            $script:PreviewStopping = $true
            Stop-Preview -BeQuiet
            $msg = "本地预览启动超时（25 秒），请稍后重试或检查日志：`r`n" + $tail
            Append-LogText $msg.TrimEnd()
            [void][Windows.Forms.MessageBox]::Show($script:MainForm, $msg, '本地预览', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Warning)
            return
        }
        $ready = $false
        $client = $null
        try {
            $client = New-Object System.Net.Sockets.TcpClient
            $iar = $client.BeginConnect('127.0.0.1', $script:PreviewPort, $null, $null)
            if ($iar.AsyncWaitHandle.WaitOne(150, $false)) {
                $client.EndConnect($iar)
                $ready = $true
            }
        } catch {
            $ready = $false
        } finally {
            if ($client) { $client.Close() }
        }
        if ($ready) {
            $script:PreviewReady = $true
            $script:PreviewStarting = $false
            Append-LogText ("本地预览已启动：" + $script:PreviewUrl + "`r`n浏览器已打开；点「停止预览」可以关闭本地服务。")
            try { Start-Process $script:PreviewUrl | Out-Null } catch { }
        }
    }
}

function Start-Preview {
    if ($script:Busy) { return }
    if ($script:PreviewProc) {
        $alive = $false
        try { $alive = -not $script:PreviewProc.HasExited } catch { $alive = $false }
        if ($alive) {
            Append-LogText ("本地预览已经在运行：" + $script:PreviewUrl)
            try { Start-Process $script:PreviewUrl | Out-Null } catch { }
            return
        }
        $script:PreviewStopping = $true
        Stop-Preview -BeQuiet
    }
    if (-not $script:NodeExe) {
        [void][Windows.Forms.MessageBox]::Show($script:MainForm, '找不到 Node.js，无法启动本地预览。请确认 Node.js 已安装。', '本地预览', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Warning)
        return
    }
    $hexoBin = Join-Path $script:RepoDir 'node_modules\hexo-cli\bin\hexo'
    if (-not (Test-Path -LiteralPath $hexoBin)) {
        [void][Windows.Forms.MessageBox]::Show($script:MainForm, "找不到 Hexo（$hexoBin）。`n`n请先确认博客工程里的 node_modules 还在。", '本地预览', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Warning)
        return
    }
    if (-not (Test-Path -LiteralPath (Join-Path $script:RepoDir 'node_modules\hexo-server\package.json'))) {
        [void][Windows.Forms.MessageBox]::Show($script:MainForm, '找不到预览组件 hexo-server。请先在博客工程目录安装依赖（npm install）。', '本地预览', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Warning)
        return
    }

    $port = $null
    foreach ($p in 4000..4010) {
        $listener = $null
        try {
            $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $p)
            $listener.Start()
            $port = $p
            break
        } catch {
        } finally {
            if ($listener) { $listener.Stop() }
        }
    }
    if (-not $port) {
        [void][Windows.Forms.MessageBox]::Show($script:MainForm, '端口 4000 到 4010 都被占用了，请先关闭占用端口的程序再试。', '本地预览', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Warning)
        return
    }
    $script:PreviewPort = [int]$port
    $script:PreviewUrl = "http://localhost:$port/"
    $tag = [Guid]::NewGuid().ToString('N').Substring(0, 8)
    $script:PreviewOutLog = Join-Path $env:TEMP ("wynegi-blog-preview-$PID-$tag.out.log")
    $script:PreviewErrLog = Join-Path $env:TEMP ("wynegi-blog-preview-$PID-$tag.err.log")
    $script:PreviewOutOffset = 0L
    $script:PreviewErrOffset = 0L
    $script:PreviewLastLog = ''
    Set-Log ("正在启动本地预览（" + $script:PreviewUrl + "）...")
    $argLine = (ConvertTo-QuotedArg $hexoBin) + " server --port $port --ip 127.0.0.1"
    try {
        $script:PreviewProc = Start-Process -FilePath $script:NodeExe -ArgumentList $argLine -WorkingDirectory $script:RepoDir -RedirectStandardOutput $script:PreviewOutLog -RedirectStandardError $script:PreviewErrLog -WindowStyle Hidden -PassThru
    } catch {
        $script:PreviewProc = $null
        Remove-PreviewFiles
        Append-LogText ("启动本地预览失败：" + $_.Exception.Message)
        [void][Windows.Forms.MessageBox]::Show($script:MainForm, ("启动本地预览失败：`r`n" + $_.Exception.Message), '本地预览', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Warning)
        return
    }
    $script:PreviewStarting = $true
    $script:PreviewReady = $false
    $script:PreviewStopping = $false
    $script:PreviewStartedAt = Get-Date
    $script:PreviewTimer.Start()
    Update-PreviewButtons
}

function New-Article {
    if ($script:Busy) { return }
    $script:NewTitle = $null
    $dlg = New-Object System.Windows.Forms.Form
    $script:NewDlg = $dlg
    $dlg.Text = '新建文章'
    $dlg.Font = $script:UIFont
    $dlg.AutoScaleMode = [Windows.Forms.AutoScaleMode]::None
    $dlg.FormBorderStyle = [Windows.Forms.FormBorderStyle]::FixedDialog
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false
    $dlg.ShowIcon = $false
    $dlg.StartPosition = [Windows.Forms.FormStartPosition]::CenterParent
    $dlg.ClientSize = New-Object Drawing.Size(460, 240)
    $dlg.BackColor = [Drawing.ColorTranslator]::FromHtml('#FFFFFF')

    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Text = '文章标题'
    $lbl.AutoSize = $true
    $lbl.Location = New-Object Drawing.Point(24, 22)
    $dlg.Controls.Add($lbl)

    $txt = New-Object System.Windows.Forms.TextBox
    $script:NewTitleBox = $txt
    $txt.Location = New-Object Drawing.Point(24, 48)
    $txt.Size = New-Object Drawing.Size(410, 28)
    $txt.Font = [Drawing.Font]::new('Microsoft YaHei UI', 11)
    $dlg.Controls.Add($txt)

    $hint = New-Object System.Windows.Forms.Label
    $hint.Text = "文件名会自动加上今天日期：`r`n例如 2026-12-27-标题.md（空格变连字符）。"
    $hint.AutoSize = $false
    $hint.Location = New-Object Drawing.Point(24, 86)
    $hint.Size = New-Object Drawing.Size(412, 44)
    $hint.ForeColor = [Drawing.ColorTranslator]::FromHtml('#6B7280')
    $dlg.Controls.Add($hint)

    $btnCancel = New-Object System.Windows.Forms.Button
    $btnCancel.Text = '取消'
    $btnCancel.Location = New-Object Drawing.Point(344, 182)
    $btnCancel.Size = New-Object Drawing.Size(90, 34)
    $btnCancel.DialogResult = [Windows.Forms.DialogResult]::Cancel
    $dlg.Controls.Add($btnCancel)

    $btnOk = New-Object System.Windows.Forms.Button
    $btnOk.Text = '创建文章'
    $btnOk.Location = New-Object Drawing.Point(230, 182)
    $btnOk.Size = New-Object Drawing.Size(100, 34)
    $btnOk.BackColor = [Drawing.ColorTranslator]::FromHtml('#2563EB')
    $btnOk.ForeColor = [Drawing.Color]::White
    $btnOk.FlatStyle = [Windows.Forms.FlatStyle]::Flat
    $btnOk.FlatAppearance.BorderSize = 0
    $btnOk.UseVisualStyleBackColor = $false
    $dlg.Controls.Add($btnOk)
    $dlg.CancelButton = $btnCancel

    $btnOk.Add_Click({
        $t = $script:NewTitleBox.Text.Trim()
        if (-not $t) {
            [void][Windows.Forms.MessageBox]::Show($script:NewDlg, '请先输入文章标题。', '新建文章', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Information)
            return
        }
        if ($t -match '[\\/:*?"|]') {
            [void][Windows.Forms.MessageBox]::Show($script:NewDlg, '标题里不能包含 \ / : * ? " | 这些符号。', '新建文章', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Warning)
            return
        }
        $t = $t.TrimEnd('.', ' ')
        if (-not $t) { return }
        $script:NewTitle = $t
        $script:NewDlg.DialogResult = [Windows.Forms.DialogResult]::OK
    })
    $dlg.Add_Shown({ try { [void]$script:NewTitleBox.Focus() } catch { } })

    $result = $dlg.ShowDialog($script:MainForm)
    $dlg.Dispose()
    $script:NewDlg = $null
    if ($result -ne [Windows.Forms.DialogResult]::OK -or -not $script:NewTitle) { return }

    $title = $script:NewTitle
    if (-not $script:NodeExe) {
        [void][Windows.Forms.MessageBox]::Show($script:MainForm, '找不到 Node.js，无法新建文章。请确认 Node.js 已安装。', '新建文章', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Warning)
        return
    }
    $hexoBin = Join-Path $script:RepoDir 'node_modules\hexo-cli\bin\hexo'
    if (-not (Test-Path -LiteralPath $hexoBin)) {
        [void][Windows.Forms.MessageBox]::Show($script:MainForm, "找不到 Hexo（$hexoBin）。`n`n请先在 D:\资料\wynegi-blog 里执行一次 npm install。", '新建文章', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Warning)
        return
    }

    $stamp = Get-Date -Format 'yyyy-MM-dd'
    $safe = (($title -replace '[<>:"/\\|?*]', '') -replace '\s+', '-').Trim([char[]]'- ')
    if (-not $safe) {
        [void][Windows.Forms.MessageBox]::Show($script:MainForm, '标题里没有可以用于文件名的文字，请换一个标题。', '新建文章', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Information)
        return
    }
    $newRel = "$stamp-$safe.md"
    if (Test-Path -LiteralPath (Join-Path $script:PostsDir $newRel)) {
        [void][Windows.Forms.MessageBox]::Show($script:MainForm, "今天已经有一篇同名文章了：`n$newRel`n`n请换一个标题，或者直接打开已有文章修改。", '新建文章', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Information)
        return
    }

    Set-Busy $true
    try {
        $before = @{}
        foreach ($f in (Get-ChildItem -LiteralPath $script:PostsDir -Filter '*.md' -File)) { $before[$f.FullName] = $true }
        Set-Log "正在创建文章《$title》..."
        $res = Invoke-Native -Exe $script:NodeExe -Arguments @($hexoBin, 'new', 'post', $title, '--path', $newRel) -WorkingDirectory $script:RepoDir
        if ($res.ExitCode -ne 0) {
            Set-Log $res.Output
            [void][Windows.Forms.MessageBox]::Show($script:MainForm, "创建文章失败：`n$($res.Output)", '新建文章', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Warning)
            return
        }
        $newFile = Get-ChildItem -LiteralPath $script:PostsDir -Filter '*.md' -File | Where-Object { -not $before.ContainsKey($_.FullName) } | Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if (-not $newFile) {
            Set-Log $res.Output
            [void][Windows.Forms.MessageBox]::Show($script:MainForm, "文章好像没有生成出来。`n`n$($res.Output)", '新建文章', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Warning)
            return
        }
        Refresh-All
        Set-Log ("已创建：$($newFile.FullName)`r`n" + $res.Output)
        $ans = [Windows.Forms.MessageBox]::Show($script:MainForm, "文章已创建：`n$($newFile.Name)`n`n现在打开编辑吗？", '新建文章', [Windows.Forms.MessageBoxButtons]::YesNo, [Windows.Forms.MessageBoxIcon]::Information)
        if ($ans -eq [Windows.Forms.DialogResult]::Yes) { [void](Open-WithEditor $newFile.FullName) }
    } catch {
        Set-Log $_.Exception.Message
        [void][Windows.Forms.MessageBox]::Show($script:MainForm, "创建文章时出错：`n$($_.Exception.Message)", '新建文章', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Warning)
    } finally {
        Set-Busy $false
    }
}

function Show-PublishDialog {
    param($Changes, [string]$DefaultMessage)
    $script:PubResult = $null
    $dlg = New-Object System.Windows.Forms.Form
    $script:PubDlg = $dlg
    $dlg.Text = '确认发布'
    $dlg.Font = $script:UIFont
    $dlg.AutoScaleMode = [Windows.Forms.AutoScaleMode]::None
    $dlg.FormBorderStyle = [Windows.Forms.FormBorderStyle]::FixedDialog
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false
    $dlg.ShowIcon = $false
    $dlg.StartPosition = [Windows.Forms.FormStartPosition]::CenterParent
    $dlg.ClientSize = New-Object Drawing.Size(600, 420)
    $dlg.BackColor = [Drawing.ColorTranslator]::FromHtml('#FFFFFF')

    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Text = '下面这些改动会一起发布到网站：'
    $lbl.AutoSize = $true
    $lbl.Location = New-Object Drawing.Point(24, 20)
    $dlg.Controls.Add($lbl)

    $lst = New-Object System.Windows.Forms.TextBox
    $lst.Multiline = $true
    $lst.ReadOnly = $true
    $lst.ScrollBars = [Windows.Forms.ScrollBars]::Vertical
    $lst.Location = New-Object Drawing.Point(24, 48)
    $lst.Size = New-Object Drawing.Size(552, 160)
    $lst.BackColor = [Drawing.ColorTranslator]::FromHtml('#F9FAFB')
    $lst.Font = [Drawing.Font]::new('Consolas', 9.5)
    $lst.Text = (@($Changes | ForEach-Object { $_.Display }) -join "`r`n")
    $dlg.Controls.Add($lst)

    $lbl2 = New-Object System.Windows.Forms.Label
    $lbl2.Text = '发布说明（只记录在 Git 提交里，不会显示在网页上）：'
    $lbl2.AutoSize = $true
    $lbl2.Location = New-Object Drawing.Point(24, 224)
    $dlg.Controls.Add($lbl2)

    $tb = New-Object System.Windows.Forms.TextBox
    $script:PubMsgBox = $tb
    $tb.Location = New-Object Drawing.Point(24, 250)
    $tb.Size = New-Object Drawing.Size(552, 30)
    $tb.Text = $DefaultMessage
    $dlg.Controls.Add($tb)

    $hint = New-Object System.Windows.Forms.Label
    $hint.Text = '点「发布」后会自动执行 git add → git commit → git push；GitHub 收到后自动重建整站。'
    $hint.AutoSize = $false
    $hint.Location = New-Object Drawing.Point(24, 290)
    $hint.Size = New-Object Drawing.Size(552, 44)
    $hint.ForeColor = [Drawing.ColorTranslator]::FromHtml('#6B7280')
    $dlg.Controls.Add($hint)

    $btnCancel = New-Object System.Windows.Forms.Button
    $btnCancel.Text = '取消'
    $btnCancel.Location = New-Object Drawing.Point(484, 352)
    $btnCancel.Size = New-Object Drawing.Size(92, 36)
    $btnCancel.DialogResult = [Windows.Forms.DialogResult]::Cancel
    $dlg.Controls.Add($btnCancel)

    $btnOk = New-Object System.Windows.Forms.Button
    $btnOk.Text = '发布'
    $btnOk.Location = New-Object Drawing.Point(378, 352)
    $btnOk.Size = New-Object Drawing.Size(96, 36)
    $btnOk.BackColor = [Drawing.ColorTranslator]::FromHtml('#2563EB')
    $btnOk.ForeColor = [Drawing.Color]::White
    $btnOk.FlatStyle = [Windows.Forms.FlatStyle]::Flat
    $btnOk.FlatAppearance.BorderSize = 0
    $btnOk.UseVisualStyleBackColor = $false
    $dlg.Controls.Add($btnOk)
    $dlg.CancelButton = $btnCancel

    $btnOk.Add_Click({
        $m = $script:PubMsgBox.Text.Trim()
        if (-not $m) {
            [void][Windows.Forms.MessageBox]::Show($script:PubDlg, '请填写发布说明（随便写几个字就行）。', '确认发布', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Information)
            return
        }
        $script:PubResult = $m
        $script:PubDlg.DialogResult = [Windows.Forms.DialogResult]::OK
    })
    $dlg.Add_Shown({
        try {
            [void]$script:PubMsgBox.Focus()
            $script:PubMsgBox.SelectAll()
        } catch { }
    })

    $result = $dlg.ShowDialog($script:MainForm)
    $answer = if ($result -eq [Windows.Forms.DialogResult]::OK) { $script:PubResult } else { $null }
    $dlg.Dispose()
    $script:PubDlg = $null
    return $answer
}

function Invoke-Publish {
    if ($script:Busy) { return }
    $state = Get-RepoState
    if ($state.StatusError) {
        [void][Windows.Forms.MessageBox]::Show($script:MainForm, "读取 git 状态失败：`n$($state.StatusRaw)", '发布到网站', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Warning)
        return
    }
    if ($state.Behind -gt 0) {
        [void][Windows.Forms.MessageBox]::Show($script:MainForm, "远程仓库有 $($state.Behind) 个本地还没有的提交。`n`n这个助手只负责从这台电脑发布；遇到这种情况需要先做一次同步，可以来找我处理。", '发布到网站', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Warning)
        return
    }
    $changeCount = @($state.Changes).Count
    if ($changeCount -eq 0 -and $state.Ahead -eq 0) {
        Set-Log '准备就绪：没有需要发布的改动。'
        [void][Windows.Forms.MessageBox]::Show($script:MainForm, "没有需要发布的改动，网站已经和本地一致了。`n`n改完文章并保存后，再来点「发布到网站」。", '发布到网站', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Information)
        return
    }

    $message = $null
    $pushOnly = $false
    if ($changeCount -eq 0) {
        $pushOnly = $true
        $ans = [Windows.Forms.MessageBox]::Show($script:MainForm, "有 $($state.Ahead) 个本地提交还没有发布到网站。`n`n现在发布吗？", '发布到网站', [Windows.Forms.MessageBoxButtons]::YesNo, [Windows.Forms.MessageBoxIcon]::Question)
        if ($ans -ne [Windows.Forms.DialogResult]::Yes) { return }
    } else {
        $default = '更新博客 ' + (Get-Date -Format 'yyyy-MM-dd HH:mm')
        if ($changeCount -eq 1 -and $state.Changes[0].Path -match '^source/about/') { $default = '更新关于页面' }
        elseif ($changeCount -eq 1 -and $state.Changes[0].Path -match '^source/_posts/') { $default = '更新文章' }
        $message = Show-PublishDialog -Changes $state.Changes -DefaultMessage $default
        if (-not $message) { return }
    }

    Set-Busy $true
    try {
        $log = New-Object System.Text.StringBuilder
        if (-not $pushOnly) {
            Set-Log '正在暂存并提交改动...'
            $r = Invoke-Git @('add', '-A')
            if ($r.ExitCode -ne 0) { throw "git add 失败：`n$($r.Output)" }
            $tmp = [IO.Path]::GetTempFileName()
            try {
                [IO.File]::WriteAllText($tmp, $message, [Text.UTF8Encoding]::new($false))
                $r = Invoke-Git @('commit', '-F', $tmp)
            } finally {
                Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
            }
            [void]$log.AppendLine($r.Output)
            if ($r.ExitCode -ne 0) { throw "git commit 失败：`n$($r.Output)" }
        }
        Set-Log ((($log.ToString() + [Environment]::NewLine + '正在推送到 GitHub，请稍等...').Trim()))
        [Windows.Forms.Application]::DoEvents()
        $r = Invoke-Git @('push')
        [void]$log.AppendLine($r.Output)
        if ($r.ExitCode -ne 0) {
            throw "git push 失败：`n$($r.Output)`n`n改动已经安全保存在本地。网络恢复后再点一次「发布到网站」即可，不需要重写内容。"
        }
        Refresh-All
        Set-Log ((($log.ToString() + [Environment]::NewLine + '发布成功。GitHub Actions 正在重建网站，通常 20 秒到 1 分钟后生效。').Trim()))
        [void][Windows.Forms.MessageBox]::Show($script:MainForm, "已发布到 GitHub！`n`nGitHub 会自动重建网站，通常 20 秒到 1 分钟后生效。`n稍后点「打开网站」查看（记得刷新）。", '发布成功', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Information)
    } catch {
        Refresh-All
        Set-Log $_.Exception.Message
        [void][Windows.Forms.MessageBox]::Show($script:MainForm, $_.Exception.Message, '发布没有完成', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Warning)
    } finally {
        Set-Busy $false
    }
}

if ($SelfTest) {
    $st = Get-RepoState
    $ps = @(Get-Posts)
    [pscustomobject]@{
        RepoDir = $script:RepoDir
        GitExe  = $script:GitExe
        NodeExe = $script:NodeExe
        Branch  = $st.Branch
        Ahead   = $st.Ahead
        Behind  = $st.Behind
        StatusError = $st.StatusError
        LastCommit = $st.LastCommit
        LastSubject = $st.LastSubject
        Changes = @($st.Changes | ForEach-Object { $_.Display })
        Posts   = @($ps | ForEach-Object { "$($_.Title) | $($_.File) | $($_.Created)" })
    } | ConvertTo-Json -Depth 5
    exit 0
}

# ---------------------------------------------------------------------------
# 主窗口
# ---------------------------------------------------------------------------
$script:UIFont = [Drawing.Font]::new('Microsoft YaHei UI', 10)
$script:Accent = [Drawing.ColorTranslator]::FromHtml('#2563EB')
$script:PageBg = [Drawing.ColorTranslator]::FromHtml('#F6F8FB')

$MainForm = New-Object System.Windows.Forms.Form
$script:MainForm = $MainForm
$MainForm.Text = '博客助手 · wynegi.github.io'
$MainForm.Font = $script:UIFont
$MainForm.AutoScaleMode = [Windows.Forms.AutoScaleMode]::None
$MainForm.StartPosition = [Windows.Forms.FormStartPosition]::CenterScreen
$MainForm.ClientSize = New-Object Drawing.Size(900, 688)
$MainForm.FormBorderStyle = [Windows.Forms.FormBorderStyle]::FixedSingle
$MainForm.MaximizeBox = $false
$MainForm.BackColor = $script:PageBg
if ($script:AppIcon) { $MainForm.Icon = $script:AppIcon }

$lblTitle = New-Object System.Windows.Forms.Label
$lblTitle.Text = '博客助手'
$lblTitle.Font = [Drawing.Font]::new('Microsoft YaHei UI', 20, [Drawing.FontStyle]::Bold)
$lblTitle.ForeColor = [Drawing.ColorTranslator]::FromHtml('#111827')
$lblTitle.AutoSize = $true
$lblTitle.Location = New-Object Drawing.Point(26, 14)
$MainForm.Controls.Add($lblTitle)

$lblSub = New-Object System.Windows.Forms.Label
$lblSub.Text = '写点东西，剩下的交给按钮。'
$lblSub.ForeColor = [Drawing.ColorTranslator]::FromHtml('#6B7280')
$lblSub.AutoSize = $true
$lblSub.Location = New-Object Drawing.Point(29, 54)
$MainForm.Controls.Add($lblSub)

$script:FormTitleRight = New-Object System.Windows.Forms.Label
$script:FormTitleRight.Text = '共 0 篇文章'
$script:FormTitleRight.ForeColor = [Drawing.ColorTranslator]::FromHtml('#6B7280')
$script:FormTitleRight.AutoSize = $true
$script:FormTitleRight.Anchor = [Windows.Forms.AnchorStyles]::Top -bor [Windows.Forms.AnchorStyles]::Right
$script:FormTitleRight.Location = New-Object Drawing.Point(790, 56)
$MainForm.Controls.Add($script:FormTitleRight)

$grpPosts = New-Object System.Windows.Forms.GroupBox
$grpPosts.Text = '文章'
$grpPosts.Location = New-Object Drawing.Point(24, 88)
$grpPosts.Size = New-Object Drawing.Size(852, 300)
$grpPosts.ForeColor = [Drawing.ColorTranslator]::FromHtml('#374151')
$MainForm.Controls.Add($grpPosts)

$script:PostList = New-Object System.Windows.Forms.ListView
$script:PostList.Location = New-Object Drawing.Point(16, 26)
$script:PostList.Size = New-Object Drawing.Size(820, 216)
$script:PostList.View = [Windows.Forms.View]::Details
$script:PostList.FullRowSelect = $true
$script:PostList.HideSelection = $false
$script:PostList.MultiSelect = $false
$script:PostList.GridLines = $true
$script:PostList.BackColor = [Drawing.Color]::White
[void]$script:PostList.Columns.Add('标题', 390)
[void]$script:PostList.Columns.Add('文件', 260)
[void]$script:PostList.Columns.Add('生成时间', 165)
$grpPosts.Controls.Add($script:PostList)

$btnNew = New-Object System.Windows.Forms.Button
$script:BtnNew = $btnNew
$btnNew.Text = '＋ 新建文章'
$btnNew.Location = New-Object Drawing.Point(16, 254)
$btnNew.Size = New-Object Drawing.Size(130, 34)
$btnNew.BackColor = $script:Accent
$btnNew.ForeColor = [Drawing.Color]::White
$btnNew.FlatStyle = [Windows.Forms.FlatStyle]::Flat
$btnNew.FlatAppearance.BorderSize = 0
$btnNew.UseVisualStyleBackColor = $false
$btnNew.Font = [Drawing.Font]::new('Microsoft YaHei UI', 10, [Drawing.FontStyle]::Bold)
$grpPosts.Controls.Add($btnNew)

$btnFolder = New-Object System.Windows.Forms.Button
$btnFolder.Text = '打开文章文件夹'
$btnFolder.Location = New-Object Drawing.Point(156, 254)
$btnFolder.Size = New-Object Drawing.Size(140, 34)
$grpPosts.Controls.Add($btnFolder)

$btnRefresh = New-Object System.Windows.Forms.Button
$script:BtnRefresh = $btnRefresh
$btnRefresh.Text = '刷新'
$btnRefresh.Location = New-Object Drawing.Point(306, 254)
$btnRefresh.Size = New-Object Drawing.Size(88, 34)
$grpPosts.Controls.Add($btnRefresh)

$lblHint = New-Object System.Windows.Forms.Label
$lblHint.Text = '双击用 Obsidian 编辑；可先「本地预览」再「发布到网站」。'
$lblHint.ForeColor = [Drawing.ColorTranslator]::FromHtml('#6B7280')
$lblHint.AutoSize = $true
$lblHint.Location = New-Object Drawing.Point(408, 261)
$grpPosts.Controls.Add($lblHint)

$grpPublish = New-Object System.Windows.Forms.GroupBox
$grpPublish.Text = '发布与预览'
$grpPublish.Location = New-Object Drawing.Point(24, 402)
$grpPublish.Size = New-Object Drawing.Size(852, 258)
$grpPublish.ForeColor = [Drawing.ColorTranslator]::FromHtml('#374151')
$MainForm.Controls.Add($grpPublish)

$script:LblChanges = New-Object System.Windows.Forms.Label
$script:LblChanges.Text = '当前状态：读取中...'
$script:LblChanges.Font = [Drawing.Font]::new('Microsoft YaHei UI', 10, [Drawing.FontStyle]::Bold)
$script:LblChanges.AutoSize = $true
$script:LblChanges.Location = New-Object Drawing.Point(16, 28)
$grpPublish.Controls.Add($script:LblChanges)

$script:LblLatest = New-Object System.Windows.Forms.Label
$script:LblLatest.Text = '最近一次提交：读取中...'
$script:LblLatest.AutoSize = $true
$script:LblLatest.Location = New-Object Drawing.Point(16, 54)
$grpPublish.Controls.Add($script:LblLatest)

$btnPublish = New-Object System.Windows.Forms.Button
$script:BtnPublish = $btnPublish
$btnPublish.Text = '发布到网站'
$btnPublish.Location = New-Object Drawing.Point(16, 84)
$btnPublish.Size = New-Object Drawing.Size(190, 42)
$btnPublish.BackColor = $script:Accent
$btnPublish.ForeColor = [Drawing.Color]::White
$btnPublish.FlatStyle = [Windows.Forms.FlatStyle]::Flat
$btnPublish.FlatAppearance.BorderSize = 0
$btnPublish.UseVisualStyleBackColor = $false
$btnPublish.Font = [Drawing.Font]::new('Microsoft YaHei UI', 11.5, [Drawing.FontStyle]::Bold)
$grpPublish.Controls.Add($btnPublish)

$btnOpenSite = New-Object System.Windows.Forms.Button
$btnOpenSite.Text = '打开网站'
$btnOpenSite.Location = New-Object Drawing.Point(220, 86)
$btnOpenSite.Size = New-Object Drawing.Size(116, 38)
$grpPublish.Controls.Add($btnOpenSite)

$btnActions = New-Object System.Windows.Forms.Button
$btnActions.Text = '查看部署进度'
$btnActions.Location = New-Object Drawing.Point(348, 86)
$btnActions.Size = New-Object Drawing.Size(136, 38)
$grpPublish.Controls.Add($btnActions)

$btnPreview = New-Object System.Windows.Forms.Button
$script:BtnPreview = $btnPreview
$btnPreview.Text = '本地预览'
$btnPreview.Location = New-Object Drawing.Point(496, 86)
$btnPreview.Size = New-Object Drawing.Size(130, 38)
$grpPublish.Controls.Add($btnPreview)

$btnStopPreview = New-Object System.Windows.Forms.Button
$script:BtnStopPreview = $btnStopPreview
$btnStopPreview.Text = '停止预览'
$btnStopPreview.Location = New-Object Drawing.Point(634, 86)
$btnStopPreview.Size = New-Object Drawing.Size(112, 38)
$btnStopPreview.Enabled = $false
$grpPublish.Controls.Add($btnStopPreview)

$script:LogBox = New-Object System.Windows.Forms.TextBox
$script:LogBox.Multiline = $true
$script:LogBox.ReadOnly = $true
$script:LogBox.ScrollBars = [Windows.Forms.ScrollBars]::Vertical
$script:LogBox.Location = New-Object Drawing.Point(16, 140)
$script:LogBox.Size = New-Object Drawing.Size(820, 102)
$script:LogBox.BackColor = [Drawing.ColorTranslator]::FromHtml('#F9FAFB')
$script:LogBox.Font = [Drawing.Font]::new('Consolas', 9.5)
$script:LogBox.Text = '准备就绪。'
$grpPublish.Controls.Add($script:LogBox)

$btnNew.Add_Click({ New-Article })
$btnFolder.Add_Click({
    try {
        $p = $script:PostsDir
        Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $p + '"') | Out-Null
    } catch {
        [void][Windows.Forms.MessageBox]::Show($script:MainForm, "打不开文件夹：`n$($_.Exception.Message)", '打开失败', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Warning)
    }
})
$btnRefresh.Add_Click({
    if ($script:Busy) { return }
    Refresh-All
    Set-Log '已刷新本地状态。'
})
$script:PostList.Add_DoubleClick({
    if ($script:Busy) { return }
    $idx = -1
    if ($script:PostList.SelectedIndices.Count -gt 0) { $idx = $script:PostList.SelectedIndices[0] }
    if ($idx -lt 0 -or $idx -ge $script:Posts.Count) { return }
    $p = $script:Posts[$idx]
    $opened = Open-WithEditor $p.FullPath
    if ($opened) { Set-Log "已用 $opened 打开：$($p.File)`r`n保存后回到这个窗口，再点「发布到网站」。" }
})
$btnPublish.Add_Click({ Invoke-Publish })
$btnOpenSite.Add_Click({
    try { Start-Process $script:SiteUrl | Out-Null } catch { }
})
$btnActions.Add_Click({
    try { Start-Process $script:ActionsUrl | Out-Null } catch { }
})
$btnPreview.Add_Click({ Start-Preview })
$btnStopPreview.Add_Click({
    if ($null -ne $script:PreviewProc) {
        $script:PreviewStopping = $true
        Stop-Preview
    } else {
        Update-PreviewButtons
    }
})
$MainForm.Add_Activated({
    if ($script:Busy) { return }
    $selected = -1
    if ($script:PostList.SelectedIndices.Count -gt 0) { $selected = $script:PostList.SelectedIndices[0] }
    Refresh-All
    if ($selected -ge 0 -and $selected -lt $script:PostList.Items.Count) { $script:PostList.Items[$selected].Selected = $true }
})
$MainForm.Add_FormClosing({
    if ($null -ne $script:PreviewProc) {
        $script:PreviewStopping = $true
        Stop-Preview -BeQuiet
    }
})
$MainForm.Add_FormClosed({ [Windows.Forms.Application]::Exit() })

$script:PreviewTimer = New-Object System.Windows.Forms.Timer
$script:PreviewTimer.Interval = 600
$script:PreviewTimer.Add_Tick({ Update-Preview })

# 让表单第一次显示时完成一次刷新
Refresh-All
[void]$MainForm.ShowDialog()
