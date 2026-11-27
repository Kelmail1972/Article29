# Article29.ps1 - Version 1.1
# Auto VLESS VPN with 10-thread parallel scanning, auto-switching, fixed tables UI

# Настройки
$ErrorActionPreference = "SilentlyContinue"
$ProgressPreference = "SilentlyContinue"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$XrayPath = Join-Path $PSScriptRoot "xray.exe"
$BaseTestPort = 10820
$ParallelXrayWorkers = 10
$RunSocksPort = 10809
$RunHttpPort = 10810

$TcpBatchSize = 250
$SwitchImprovementRatio = 0.50
$HealthCheckIntervalSec = 15
$MaxPingThresholdMs = 2500
$MaxFailsBeforeSwitch = 2
$BgUpdateIntervalMin = 15
$SitesCheckIntervalSec = 10

# Приоритетные отборные источники
$PrioritySources = @(
    "https://raw.githubusercontent.com/igareck/vpn-configs-for-russia/main/BLACK_VLESS_RUS.txt",
    "https://raw.githubusercontent.com/igareck/vpn-configs-for-russia/main/BLACK_VLESS_RUS_mobile.txt",
    "https://raw.githubusercontent.com/igareck/vpn-configs-for-russia/main/Vless-Reality-White-Lists-Rus-Mobile.txt",
    "https://raw.githubusercontent.com/kort0881/vpn-vless-configs-russia/main/githubmirror/clean/vless.txt",
    "https://raw.githubusercontent.com/kort0881/vpn-vless-configs-russia/main/githubmirror/ru-sni/vless_ru.txt",
    "https://raw.githubusercontent.com/sakazxc1400-creator/free-vpn-sub/data/output/sub-stable.txt",
    "https://raw.githubusercontent.com/sakazxc1400-creator/free-vpn-sub/data/output/sub.txt"
)

$FallbackSources = @(
    "https://raw.githubusercontent.com/barry-far/V2ray-config/main/Splitted-By-Protocol/vless.txt",
    "https://raw.githubusercontent.com/0xRadikal/Free-v2ray-Configs/refs/heads/main/protocols/vless_base64.txt",
    "https://raw.githubusercontent.com/sevcator/5ubscrpt10n/main/protocols/vl.txt"
)

# Список запрещённых в России сайтов для проверки доступности
$BlockedSites = @(
    @{ Name = "YouTube";        Host = "youtube.com";          Url = "http://www.youtube.com/generate_204" },
    @{ Name = "Facebook";       Host = "facebook.com";         Url = "http://www.facebook.com" },
    @{ Name = "Instagram";      Host = "instagram.com";        Url = "http://www.instagram.com" },
    @{ Name = "Twitter/X";      Host = "x.com";                Url = "http://x.com" },
    @{ Name = "Discord";        Host = "discord.com";          Url = "http://discord.com" },
    @{ Name = "LinkedIn";       Host = "linkedin.com";         Url = "http://www.linkedin.com" },
    @{ Name = "Wikipedia";      Host = "wikipedia.org";        Url = "http://www.wikipedia.org" },
    @{ Name = "Google";         Host = "google.com";           Url = "http://www.google.com/generate_204" },
    @{ Name = "Telegram Web";   Host = "web.telegram.org";     Url = "http://web.telegram.org" },
    @{ Name = "Archive.org";    Host = "archive.org";          Url = "http://www.archive.org" }
)

# Запоминание исходных настроек прокси Windows
$RegPath = "HKCU:\Software\Microsoft\CurrentVersion\Internet Settings"
$Script:OrigProxyEnable = (Get-ItemProperty -Path $RegPath -Name ProxyEnable -ErrorAction SilentlyContinue).ProxyEnable
$Script:OrigProxyServer = (Get-ItemProperty -Path $RegPath -Name ProxyServer -ErrorAction SilentlyContinue).ProxyServer
if ($null -eq $Script:OrigProxyEnable) { $Script:OrigProxyEnable = 0 }

# Очистка старых временных файлов и зависших ядер
Get-Process -Name "xray" -ErrorAction SilentlyContinue | Stop-Process -Force
Get-ChildItem -Path $PSScriptRoot -Filter "temp_test_*.json" | Remove-Item -Force
Get-ChildItem -Path $PSScriptRoot -Filter "temp_curl_*.txt" | Remove-Item -Force

# === ФИКСИРОВАННЫЕ КООРДИНАТЫ ТАБЛИЦ ===
$Table1Row = 0    # Таблица 1: Информация о соединении (строки 0-7, высота 8)
$Table1Height = 8
$Table2Row = 8    # Таблица 2: 10-поточный поиск (строки 8-19, высота 12)
$Table2Height = 12
$Table3Row = 20   # Таблица 3: Заблокированные сайты (строки 20-32, высота 13)
$Table3Height = 13
$LogRow = 33      # Начало зоны лога событий
$TableWidth = 78

# Универсальная функция записи строки в фиксированную позицию (без сдвига буфера)
function Write-FixedLine {
    param([int]$Row, [string]$Text, [string]$Color = "White")
    try {
        [Console]::SetCursorPosition(0, $Row)
        $Padded = $Text.PadRight($TableWidth).Substring(0, $TableWidth)
        Write-Host -NoNewline $Padded -ForegroundColor $Color
    } catch {}
}

# === ТАБЛИЦА 1: Информация о соединении ===
function Update-InfoTable {
    param($CurrentNode, $PoolCount, $RawCursor, $TotalNodes, $IsScanning, $StartTime)
    $border = "═" * $TableWidth
    $origRow = 0
    try { $origRow = [Console]::CursorTop } catch {}
    
    Write-FixedLine -Row ($Table1Row + 0) -Text ("╔$border╗") -Color Cyan
    Write-FixedLine -Row ($Table1Row + 1) -Text ("║" + " AUTO VLESS VPN - CONNECTION INFO & STATISTICS ".PadRight($TableWidth)) -Color Cyan
    Write-FixedLine -Row ($Table1Row + 2) -Text ("╠$border╣") -Color Cyan
    
    $status = if ($CurrentNode) { "[CONNECTED]" } else { "[SEARCHING...]" }
    $uptime = if ($StartTime) { ((Get-Date) - $StartTime).ToString("hh\:mm\:ss") } else { "00:00:00" }
    $server = if ($CurrentNode) { "$($CurrentNode.Host):$($CurrentNode.Port)" } else { "N/A" }
    $proto = if ($CurrentNode) { "VLESS / $($CurrentNode.Security.ToUpper())" } else { "N/A" }
    $ping = if ($CurrentNode -and $CurrentNode.RealPing -lt 9999) { "$($CurrentNode.RealPing) ms" } else { "..." }
    $bgProg = if ($IsScanning -and $TotalNodes -gt 0) { "Scan: $([math]::Floor(($RawCursor/$TotalNodes)*100))% ($RawCursor/$TotalNodes)" } else { "Idle / Waiting" }
    
    Write-FixedLine -Row ($Table1Row + 3) -Text ("║ Status: {0,-15} Uptime: {1,-15} ║" -f $status, $uptime) -Color White
    Write-FixedLine -Row ($Table1Row + 4) -Text ("║ Server: {0,-30} Protocol: {1,-20} ║" -f $server, $proto) -Color White
    Write-FixedLine -Row ($Table1Row + 5) -Text ("║ Ping: {0,-15} Pool Size: {1,-15} ║" -f $ping, $PoolCount) -Color White
    Write-FixedLine -Row ($Table1Row + 6) -Text ("║ {0,-76} ║" -f $bgProg) -Color White
    Write-FixedLine -Row ($Table1Row + 7) -Text ("╚$border╝") -Color Cyan
    
    try { [Console]::SetCursorPosition(0, $origRow) } catch {}
}

# === ТАБЛИЦА 2: 10-поточный поиск серверов ===
function Update-SearchTable {
    param(
        [int]$ProcessedCount,
        [int]$TotalCount,
        [array]$ThreadStates,
        [string]$HeaderPrefix = "10-ПОТОЧНЫЙ ПОИСК"
    )
    $border = "═" * $TableWidth
    $origRow = 0
    try { $origRow = [Console]::CursorTop } catch {}
    
    $Pct = if ($TotalCount -gt 0) { [math]::Floor(($ProcessedCount / $TotalCount) * 100) } else { 0 }
    $BarWidth = 26
    $Filled = [math]::Floor(($Pct / 100) * $BarWidth)
    $Empty = $BarWidth - $Filled
    $BarStr = ("█" * $Filled) + ("░" * $Empty)
    $Header = " $HeaderPrefix [$BarStr] $Pct% ($ProcessedCount/$TotalCount) "
    
    Write-FixedLine -Row ($Table2Row + 0) -Text ("╔$border╗") -Color Cyan
    Write-FixedLine -Row ($Table2Row + 1) -Text ("║" + $Header.PadRight($TableWidth)) -Color Cyan
    Write-FixedLine -Row ($Table2Row + 2) -Text ("╠$border╣") -Color Cyan
    
    for ($t = 0; $t -lt $ParallelXrayWorkers; $t++) {
        $St = $ThreadStates[$t]
        $Color = "DarkGray"
        if ($St.Status -eq "RUN") { $Color = "Yellow" }
        elseif ($St.Status -eq "OK") { $Color = "Green" }
        elseif ($St.Status -eq "FAIL") { $Color = "Red" }
        $NumStr = ($t + 1).ToString().PadLeft(2, '0')
        $SlotInfo = if ($St.Port -gt 0) { "Port $($St.Port)" } else { "CPU Core" }
        $Line = "║  [#$NumStr | $SlotInfo] $($St.Text)"
        Write-FixedLine -Row ($Table2Row + 3 + $t) -Text $Line -Color $Color
    }
    
    Write-FixedLine -Row ($Table2Row + 11) -Text ("╚$border╝") -Color Cyan
    
    try { [Console]::SetCursorPosition(0, $origRow) } catch {}
}

# === ТАБЛИЦА 3: Заблокированные сайты ===
function Update-BlockedSitesTable {
    param($CurrentNode, [hashtable]$SitesStatus)
    $border = "═" * $TableWidth
    $origRow = 0
    try { $origRow = [Console]::CursorTop } catch {}
    
    $proto = if ($CurrentNode) { "VLESS/$($CurrentNode.Security.ToUpper())" } else { "NO CONNECTION" }
    $Header = " ЗАБЛОКИРОВАННЫЕ САЙТЫ РФ (туннель: $proto) "
    
    Write-FixedLine -Row ($Table3Row + 0) -Text ("╔$border╗") -Color Cyan
    Write-FixedLine -Row ($Table3Row + 1) -Text ("║" + $Header.PadRight($TableWidth)) -Color Cyan
    Write-FixedLine -Row ($Table3Row + 2) -Text ("╠$border╣") -Color Cyan
    
    for ($i = 0; $i -lt $BlockedSites.Count; $i++) {
        $Site = $BlockedSites[$i]
        $Key = $Site.Host
        $Status = $SitesStatus[$Key]
        
        if (-not $Status) {
            $Mark = "..."
            $CodeStr = "---"
            $PingStr = "---"
            $Color = "DarkGray"
        } elseif ($Status.Ok) {
            $Mark = "[OK]"
            $CodeStr = $Status.Code.ToString().PadLeft(3)
            $PingStr = "$($Status.Ping)ms".PadLeft(6)
            $Color = "Green"
        } else {
            $Mark = "[XX]"
            $CodeStr = if ($Status.Code) { $Status.Code.ToString().PadLeft(3) } else { "ERR" }
            $PingStr = if ($Status.Ping) { "$($Status.Ping)ms".PadLeft(6) } else { "  --- " }
            $Color = "Red"
        }
        
        $Line = "║  $Mark $($Site.Name.PadRight(14)) $($Site.Host.PadRight(22)) $CodeStr  $PingStr"
        Write-FixedLine -Row ($Table3Row + 3 + $i) -Text $Line -Color $Color
    }
    
    Write-FixedLine -Row ($Table3Row + 12) -Text ("╚$border╝") -Color Cyan
    
    try { [Console]::SetCursorPosition(0, $origRow) } catch {}
}

# Функция одиночного прогресс-бара (для загрузки ядра)
function Show-ConsoleBar {
    param([string]$Title, [int]$Current, [int]$Total, [string]$Extra = "")
    if ($Total -le 0) { $Total = 1 }
    if ($Current -gt $Total) { $Current = $Total }
    $Percent = [math]::Floor(($Current / $Total) * 100)
    $BarWidth = 22
    $Filled = [math]::Floor(($Percent / 100) * $BarWidth)
    $Empty = $BarWidth - $Filled
    $BarStr = ("█" * $Filled) + ("░" * $Empty)
    $Line = "`r$Title [$BarStr] $Percent% ($Current/$Total) $Extra"
    Write-Host -NoNewline ($Line.PadRight(98)) -ForegroundColor Cyan
}

# Автоматическое скачивание Xray-core
function Ensure-XrayCore {
    if (Test-Path $XrayPath) {
        Write-Host "[OK] Ядро Xray-core найдено." -ForegroundColor Green
        return
    }
    Write-Host "[Установка] Файл xray.exe не найден. Подключаюсь к GitHub..." -ForegroundColor Yellow
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $ApiUrl = "https://api.github.com/repos/XTLS/Xray-core/releases/latest"
        $Release = Invoke-RestMethod -Uri $ApiUrl -Headers @{ "User-Agent" = "AutoVLESS-Script" } -TimeoutSec 15
        $Arch = if ([Environment]::Is64BitOperatingSystem) { "Xray-windows-64.zip" } else { "Xray-windows-32.zip" }
        $Asset = $Release.assets | Where-Object { $_.name -eq $Arch } | Select-Object -First 1
        if (-not $Asset) { throw "Не найден архив $Arch в последнем релизе GitHub." }
        $ZipPath = Join-Path $PSScriptRoot "xray_temp.zip"
        $ExtractDir = Join-Path $PSScriptRoot "xray_temp_dir"
        Write-Host "[Установка] Скачиваю $($Asset.name) (версия $($Release.tag_name))..." -ForegroundColor Cyan
        $WebClient = New-Object System.Net.WebClient
        $DownloadTask = $WebClient.DownloadFileTaskAsync($Asset.browser_download_url, $ZipPath)
        $TotalBytes = [long]$Asset.size
        while (-not $DownloadTask.IsCompleted) {
            if (Test-Path $ZipPath) {
                $CurrentBytes = (Get-Item $ZipPath).Length
                $CurMB = [math]::Round($CurrentBytes / 1MB, 1)
                $TotMB = [math]::Round($TotalBytes / 1MB, 1)
                Show-ConsoleBar -Title "Загрузка ядра" -Current $CurrentBytes -Total $TotalBytes -Extra "($CurMB / $TotMB МБ)"
            }
            Start-Sleep -Milliseconds 150
        }
        Show-ConsoleBar -Title "Загрузка ядра" -Current $TotalBytes -Total $TotalBytes -Extra "Готово!      "
        Write-Host ""
        $WebClient.Dispose()
        if ($DownloadTask.IsFaulted) { throw $DownloadTask.Exception.InnerException }
        Write-Host "[Установка] Распаковка файлов..." -ForegroundColor Cyan
        if (Test-Path $ExtractDir) { Remove-Item $ExtractDir -Recurse -Force }
        Expand-Archive -Path $ZipPath -DestinationPath $ExtractDir -Force
        $ExtractedExe = Get-ChildItem -Path $ExtractDir -Filter "xray.exe" -Recurse | Select-Object -First 1
        if ($ExtractedExe) { Move-Item -Path $ExtractedExe.FullName -Destination $XrayPath -Force }
        Get-ChildItem -Path $ExtractDir -Filter "*.dat" -Recurse | ForEach-Object {
            Copy-Item -Path $_.FullName -Destination (Join-Path $PSScriptRoot $_.Name) -Force
        }
        Remove-Item $ZipPath -Force
        Remove-Item $ExtractDir -Recurse -Force
        if (Test-Path $XrayPath) {
            Write-Host "[OK] Xray-core ($($Release.tag_name)) успешно установлен!`n" -ForegroundColor Green
        } else {
            throw "Не удалось извлечь xray.exe из архива."
        }
    } catch {
        Write-Host "`nОШИБКА автоматического скачивания Xray-core: $_" -ForegroundColor Red
        Pause
        exit
    }
}

# Аварийный автопоиск свежих репозиториев на GitHub
function Discover-FreshGithubSources {
    param([bool]$Silent = $false)
    $DiscoveredUrls = New-Object System.Collections.Generic.HashSet[string]
    $Queries = @("vless+russia", "vless+reality+free", "v2ray+configs+russia")
    $Headers = @{ "User-Agent" = "AutoVLESS-Discovery" }
    if (-not $Silent) {
        Write-Host "[Автопоиск GitHub API] Ищу свежие репозитории с ключами..." -ForegroundColor Magenta
    }
    foreach ($Q in $Queries) {
        try {
            $SearchUrl = "https://api.github.com/search/repositories?q=$Q&sort=updated&order=desc&per_page=5"
            $Res = Invoke-RestMethod -Uri $SearchUrl -Headers $Headers -TimeoutSec 10
            if ($Res.items) {
                foreach ($Repo in $Res.items) {
                    $FullName = $Repo.full_name
                    $Branch = $Repo.default_branch
                    if ([string]::IsNullOrEmpty($Branch)) { $Branch = "main" }
                    try {
                        $TreeUrl = "https://api.github.com/repos/$FullName/git/trees/$Branch?recursive=1"
                        $Tree = Invoke-RestMethod -Uri $TreeUrl -Headers $Headers -TimeoutSec 8
                        if ($Tree.tree) {
                            foreach ($File in $Tree.tree) {
                                if ($File.type -eq "blob" -and ($File.path -match "(vless|sub|rus|russia|configs).*(\.txt)?$" -and $File.path -notmatch "\.(md|py|sh|yml|json|js|html|png|jpg)$")) {
                                    $RawUrl = "https://raw.githubusercontent.com/$FullName/$Branch/$($File.path)"
                                    [void]$DiscoveredUrls.Add($RawUrl)
                                }
                            }
                        }
                    } catch {}
                }
            }
        } catch {}
    }
    $ResultList = New-Object string[] $DiscoveredUrls.Count
    $DiscoveredUrls.CopyTo($ResultList)
    $LimitedList = @($ResultList | Select-Object -First 15)
    if (-not $Silent) {
        Write-Host "[Автопоиск GitHub API] Найдено свежих файлов подписок: $($LimitedList.Count) шт." -ForegroundColor Green
    }
    return $LimitedList
}

function Set-WindowsProxy {
    param([bool]$Enable, [string]$ProxyServer = "")
    if ($Enable) {
        Set-ItemProperty -Path $RegPath -Name ProxyEnable -Value 1
        Set-ItemProperty -Path $RegPath -Name ProxyServer -Value $ProxyServer
    } else {
        Set-ItemProperty -Path $RegPath -Name ProxyEnable -Value 0
    }
}

# 10-поточный параллельный парсер и фильтр
function Filter-LinksIn10Threads {
    param([string[]]$LinksArray, [bool]$Silent = $false)
    $TotalLinks = $LinksArray.Count
    if ($TotalLinks -eq 0) { return @() }
    $Pool = [RunspaceFactory]::CreateRunspacePool(1, $ParallelXrayWorkers)
    $Pool.Open()
    $WorkerScript = {
        param([string[]]$Chunk)
        $ValidList = New-Object System.Collections.Generic.List[object]
        foreach ($Uri in $Chunk) {
            if ($Uri -notmatch "^vless://([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})@([^:/?#]+):(\d+)\??([^#]*)") { continue }
            $Uuid = $Matches[1]; $HostName = $Matches[2]; $Port = [int]$Matches[3]; $Query = $Matches[4]
            if ($Port -le 0 -or $Port -gt 65535) { continue }
            $Params = @{}
            if ($Query) {
                foreach ($Pair in $Query.Split('&')) {
                    $Idx = $Pair.IndexOf('=')
                    if ($Idx -gt 0) {
                        $Key = $Pair.Substring(0, $Idx).ToLower()
                        $Val = [System.Uri]::UnescapeDataString($Pair.Substring($Idx + 1))
                        $Params[$Key] = $Val
                    }
                }
            }
            $Security = if ($Params["security"]) { $Params["security"].ToLower() } else { "none" }
            if ($Security -ne "tls" -and $Security -ne "reality") { continue }
            $Pbk = if ($Params["pbk"]) { $Params["pbk"].Trim() } else { "" }
            if ($Security -eq "reality" -and [string]::IsNullOrEmpty($Pbk)) { continue }
            $Type = if ($Params["type"]) { $Params["type"].ToLower() } else { "tcp" }
            if ($Type -notin @("tcp", "ws", "grpc", "xhttp", "splithttp", "httpupgrade")) { continue }
            $ValidList.Add([PSCustomObject]@{
                Uri = $Uri; Uuid = $Uuid; Host = $HostName; Port = $Port; Security = $Security
                Sni = if ($Params["sni"]) { $Params["sni"] } else { $HostName }
                Fp = if ($Params["fp"]) { $Params["fp"] } else { "chrome" }
                Pbk = $Pbk
                Sid = if ($Params["sid"]) { $Params["sid"] } else { "" }
                Type = $Type
                Path = if ($Params["path"]) { $Params["path"] } else { "/" }
                HostHeader = if ($Params["host"]) { $Params["host"] } else { "" }
                Flow = if ($Params["flow"]) { $Params["flow"] } else { "" }
                TcpPing = 9999; RealPing = 9999
            })
        }
        return $ValidList
    }
    $ChunkSize = [math]::Ceiling($TotalLinks / $ParallelXrayWorkers)
    $Jobs = @()
    $ThreadStates = @()
    for ($t = 0; $t -lt $ParallelXrayWorkers; $t++) {
        $StartIdx = $t * $ChunkSize
        if ($StartIdx -lt $TotalLinks) {
            $EndIdx = [math]::Min($StartIdx + $ChunkSize - 1, $TotalLinks - 1)
            $Chunk = @($LinksArray[$StartIdx..$EndIdx])
            $PS = [PowerShell]::Create()
            $PS.RunspacePool = $Pool
            [void]$PS.AddScript($WorkerScript).AddArgument($Chunk)
            $Handle = $PS.BeginInvoke()
            $Jobs += [PSCustomObject]@{ Index = $t; PS = $PS; Handle = $Handle; Count = $Chunk.Count; Done = $false }
            $ThreadStates += [PSCustomObject]@{ Port = 0; Status = "RUN"; Text = "Фильтрация блока из $($Chunk.Count) ссылок..." }
        } else {
            $ThreadStates += [PSCustomObject]@{ Port = 0; Status = "IDLE"; Text = "Нет данных для потока" }
        }
    }
    # Отрисовка таблицы 2 во время фильтрации
    Update-SearchTable -ProcessedCount 0 -TotalCount $TotalLinks -ThreadStates $ThreadStates -HeaderPrefix "10-ПОТОЧНЫЙ ФИЛЬТР"
    $MergedNodes = New-Object System.Collections.Generic.List[object]
    $ProcessedTotal = 0
    while ($true) {
        $AllDone = $true; $Changed = $false
        foreach ($Job in $Jobs) {
            if (-not $Job.Done) {
                if ($Job.Handle.IsCompleted) {
                    $Job.Done = $true; $Changed = $true; $ProcessedTotal += $Job.Count
                    $Res = $Job.PS.EndInvoke($Job.Handle); $Job.PS.Dispose()
                    $ValidInChunk = 0
                    if ($Res) {
                        foreach ($Item in $Res) {
                            if ($Item -and $Item.Host) { [void]$MergedNodes.Add($Item); $ValidInChunk++ }
                        }
                    }
                    $ThreadStates[$Job.Index].Status = "OK"
                    $ThreadStates[$Job.Index].Text = "[ГОТОВО] Проверено: $($Job.Count) -> Валидных: $ValidInChunk шт."
                } else { $AllDone = $false }
            }
        }
        if ($Changed) {
            Update-SearchTable -ProcessedCount $ProcessedTotal -TotalCount $TotalLinks -ThreadStates $ThreadStates -HeaderPrefix "10-ПОТОЧНЫЙ ФИЛЬТР"
        }
        if ($AllDone) { break }
        Start-Sleep -Milliseconds 40
    }
    $Pool.Close(); $Pool.Dispose()
    return @($MergedNodes | Sort-Object { Get-Random })
}

function Build-XrayConfig {
    param($Node, [int]$SocksPort, [int]$HttpPort = 0)
    $StreamSettings = @{ network = $Node.Type; security = $Node.Security }
    if ($Node.Security -eq "tls") {
        $StreamSettings["tlsSettings"] = @{ serverName = $Node.Sni; fingerprint = $Node.Fp }
    } elseif ($Node.Security -eq "reality") {
        $StreamSettings["realitySettings"] = @{ serverName = $Node.Sni; fingerprint = $Node.Fp; publicKey = $Node.Pbk; shortId = $Node.Sid }
    }
    if ($Node.Type -eq "ws") {
        $WsSettings = @{ path = $Node.Path }
        if ($Node.HostHeader) { $WsSettings["host"] = $Node.HostHeader }
        $StreamSettings["wsSettings"] = $WsSettings
    } elseif ($Node.Type -eq "grpc") {
        $StreamSettings["grpcSettings"] = @{ serviceName = $Node.Path }
    } elseif ($Node.Type -eq "xhttp" -or $Node.Type -eq "splithttp") {
        $XhttpSettings = @{ path = $Node.Path }
        if ($Node.HostHeader) { $XhttpSettings["host"] = $Node.HostHeader }
        $StreamSettings["xhttpSettings"] = $XhttpSettings
    } elseif ($Node.Type -eq "httpupgrade") {
        $HuSettings = @{ path = $Node.Path }
        if ($Node.HostHeader) { $HuSettings["host"] = $Node.HostHeader }
        $StreamSettings["httpupgradeSettings"] = $HuSettings
    }
    $User = @{ id = $Node.Uuid; encryption = "none" }
    if ($Node.Flow) { $User["flow"] = $Node.Flow }
    $Inbounds = @(@{ port = $SocksPort; listen = "127.0.0.1"; protocol = "socks"; settings = @{ udp = $true } })
    if ($HttpPort -gt 0) { $Inbounds += @{ port = $HttpPort; listen = "127.0.0.1"; protocol = "http" } }
    $Config = @{
        log = @{ loglevel = "none" }; inbounds = $Inbounds
        outbounds = @(@{
            protocol = "vless"
            settings = @{ vnext = @(@{ address = $Node.Host; port = $Node.Port; users = @($User) }) }
            streamSettings = $StreamSettings
        })
    }
    return ($Config | ConvertTo-Json -Depth 10)
}

function Fetch-FromSourceList {
    param([string[]]$UrlList, [string]$Label = "Источники", [bool]$Silent = $false)
    if ($UrlList.Count -eq 0) { return @() }
    $RawLinks = New-Object System.Collections.Generic.HashSet[string]
    for ($s = 0; $s -lt $UrlList.Count; $s++) {
        $Url = $UrlList[$s]
        if (-not $Silent) {
            Show-ConsoleBar -Title $Label -Current ($s + 1) -Total $UrlList.Count -Extra "Скачано ссылок: $($RawLinks.Count) шт."
        }
        try {
            $Response = Invoke-WebRequest -Uri $Url -TimeoutSec 8 -UseBasicParsing
            $Content = $Response.Content.Trim()
            if ($Content -notmatch "vless://") {
                try { $Bytes = [System.Convert]::FromBase64String($Content); $Content = [System.Text.Encoding]::UTF8.GetString($Bytes) } catch {}
            }
            $MatchesFound = [regex]::Matches($Content, "vless://[^\s""'<>]+")
            foreach ($M in $MatchesFound) { [void]$RawLinks.Add($M.Value) }
        } catch {}
    }
    if (-not $Silent) { 
        Show-ConsoleBar -Title $Label -Current $UrlList.Count -Total $UrlList.Count -Extra "Скачивание завершено: $($RawLinks.Count) шт."
        Write-Host "" 
    }
    $LinksArray = New-Object string[] $RawLinks.Count
    $RawLinks.CopyTo($LinksArray)
    return @(Filter-LinksIn10Threads -LinksArray $LinksArray -Silent $Silent)
}

function Test-TcpBatch {
    param($Batch)
    $Alive = @(); $Tasks = @()
    foreach ($Node in $Batch) {
        $Client = New-Object System.Net.Sockets.TcpClient
        $Sw = [System.Diagnostics.Stopwatch]::StartNew()
        $ConnectTask = $Client.ConnectAsync($Node.Host, $Node.Port)
        $Tasks += [PSCustomObject]@{ Node = $Node; Client = $Client; Task = $ConnectTask; Sw = $Sw }
    }
    Start-Sleep -Milliseconds 850
    foreach ($T in $Tasks) {
        if ($T.Task.IsCompleted -and $T.Client.Connected) {
            $T.Sw.Stop(); $T.Node.TcpPing = $T.Sw.ElapsedMilliseconds; $Alive += $T.Node
        }
        $T.Client.Close(); $T.Client.Dispose()
    }
    return @($Alive | Sort-Object TcpPing)
}

# Параллельная проверка 10 кандидатов через Xray
function Test-ParallelNodesXray {
    param($NodesBatch, [bool]$Visual = $false, [int]$ProcessedCount = 0, [int]$TotalCount = 1)
    $Workers = @(); $Working = @(); $ThreadStates = @()
    for ($t = 0; $t -lt $ParallelXrayWorkers; $t++) {
        if ($t -lt $NodesBatch.Count) {
            $Node = $NodesBatch[$t]
            $ThreadStates += [PSCustomObject]@{ Port = $BaseTestPort + $t; Status = "RUN"; Text = "Запуск Xray -> $($Node.Host):$($Node.Port)..." }
        } else {
            $ThreadStates += [PSCustomObject]@{ Port = $BaseTestPort + $t; Status = "IDLE"; Text = "Ожидание задачи..." }
        }
    }
    if ($Visual) {
        Update-SearchTable -ProcessedCount $ProcessedCount -TotalCount $TotalCount -ThreadStates $ThreadStates -HeaderPrefix "10-ПОТОЧНЫЙ XRAY "
    }
    for ($idx = 0; $idx -lt $NodesBatch.Count; $idx++) {
        $Node = $NodesBatch[$idx]; $Port = $BaseTestPort + $idx
        $CfgPath = Join-Path $PSScriptRoot "temp_test_$idx.json"
        $JsonConfig = Build-XrayConfig -Node $Node -SocksPort $Port
        [System.IO.File]::WriteAllText($CfgPath, $JsonConfig)
        $Proc = Start-Process -FilePath $XrayPath -ArgumentList "-c `"$CfgPath`"" -WindowStyle Hidden -PassThru
        $Workers += [PSCustomObject]@{ Index = $idx; Node = $Node; Port = $Port; CfgPath = $CfgPath; Proc = $Proc }
    }
    Start-Sleep -Milliseconds 950
    try {
        $CurlTasks = @()
        foreach ($W in $Workers) {
            if (-not $W.Proc.HasExited) {
                $OutFile = Join-Path $PSScriptRoot "temp_curl_$($W.Port).txt"
                if (Test-Path $OutFile) { Remove-Item $OutFile -Force }
                $ThreadStates[$W.Index].Text = "Тест трафика -> $($W.Node.Host):$($W.Node.Port)..."
                $Sw = [System.Diagnostics.Stopwatch]::StartNew()
                $CurlProc = Start-Process -FilePath "curl.exe" -ArgumentList "-s -o NUL -w `"%{http_code}`" --socks5-hostname 127.0.0.1:$($W.Port) --max-time 3.5 http://www.gstatic.com/generate_204" -RedirectStandardOutput $OutFile -WindowStyle Hidden -PassThru
                $CurlTasks += [PSCustomObject]@{ Worker = $W; Curl = $CurlProc; OutFile = $OutFile; Sw = $Sw; Done = $false }
            } else {
                $ThreadStates[$W.Index].Status = "FAIL"
                $ThreadStates[$W.Index].Text = "Битый ключ (отклонен ядром) -> $($W.Node.Host)"
            }
        }
        if ($Visual) {
            Update-SearchTable -ProcessedCount $ProcessedCount -TotalCount $TotalCount -ThreadStates $ThreadStates -HeaderPrefix "10-ПОТОЧНЫЙ XRAY "
        }
        $Deadline = (Get-Date).AddMilliseconds(3800)
        while ((Get-Date) -lt $Deadline) {
            $AllDone = $true; $AnyChanged = $false
            foreach ($CT in $CurlTasks) {
                if (-not $CT.Done) {
                    if ($CT.Curl.HasExited) {
                        $CT.Done = $true; $AnyChanged = $true
                        if ($CT.Sw.IsRunning) { $CT.Sw.Stop() }
                        $Code = ""
                        if (Test-Path $CT.OutFile) { $Code = (Get-Content $CT.OutFile -Raw).Trim(); Remove-Item $CT.OutFile -Force }
                        if ($Code -eq "204") {
                            $Ms = $CT.Sw.ElapsedMilliseconds; $CT.Worker.Node.RealPing = $Ms; $Working += $CT.Worker.Node
                            $ThreadStates[$CT.Worker.Index].Status = "OK"
                            $ThreadStates[$CT.Worker.Index].Text = "[УСПЕХ] $($CT.Worker.Node.Host):$($CT.Worker.Node.Port) -> ${Ms}мс"
                        } else {
                            $ThreadStates[$CT.Worker.Index].Status = "FAIL"
                            $ThreadStates[$CT.Worker.Index].Text = "[НЕТ ОТВЕТА] $($CT.Worker.Node.Host):$($CT.Worker.Node.Port)"
                        }
                    } else { $AllDone = $false }
                }
            }
            if ($Visual -and $AnyChanged) {
                Update-SearchTable -ProcessedCount $ProcessedCount -TotalCount $TotalCount -ThreadStates $ThreadStates -HeaderPrefix "10-ПОТОЧНЫЙ XRAY "
            }
            if ($AllDone) { break }
            Start-Sleep -Milliseconds 70
        }
        foreach ($CT in $CurlTasks) {
            if (-not $CT.Done) {
                if (-not $CT.Curl.HasExited) { $CT.Curl.Kill() }
                if ($CT.Sw.IsRunning) { $CT.Sw.Stop() }
                if (Test-Path $CT.OutFile) { Remove-Item $CT.OutFile -Force }
                $ThreadStates[$CT.Worker.Index].Status = "FAIL"
                $ThreadStates[$CT.Worker.Index].Text = "[ТАЙМАУТ >3.5с] $($CT.Worker.Node.Host):$($CT.Worker.Node.Port)"
            }
        }
        if ($Visual) {
            Update-SearchTable -ProcessedCount $ProcessedCount -TotalCount $TotalCount -ThreadStates $ThreadStates -HeaderPrefix "10-ПОТОЧНЫЙ XRAY "
            Start-Sleep -Milliseconds 250
        }
    } finally {
        foreach ($W in $Workers) {
            if ($W.Proc -and (-not $W.Proc.HasExited)) { $W.Proc.Kill() }
            if (Test-Path $W.CfgPath) { Remove-Item $W.CfgPath -Force }
        }
    }
    return @($Working | Sort-Object RealPing)
}

function Start-ActiveVpn {
    param($Node, $CurrentProcess)
    if ($CurrentProcess -and (-not $CurrentProcess.HasExited)) {
        $CurrentProcess.Kill(); $CurrentProcess.WaitForExit(1000)
    }
    $ActiveConfigPath = Join-Path $PSScriptRoot "active_config.json"
    $FinalJson = Build-XrayConfig -Node $Node -SocksPort $RunSocksPort -HttpPort $RunHttpPort
    [System.IO.File]::WriteAllText($ActiveConfigPath, $FinalJson)
    $NewProc = Start-Process -FilePath $XrayPath -ArgumentList "-c `"$ActiveConfigPath`"" -WindowStyle Hidden -PassThru
    Start-Sleep -Milliseconds 450
    return $NewProc
}

# Проверка доступности заблокированных сайтов через текущий VPN-туннель
function Test-BlockedSites {
    param([hashtable]$SitesStatus)
    foreach ($Site in $BlockedSites) {
        $Key = $Site.Host
        $Sw = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            $Code = & curl.exe -s -o NUL -w "%{http_code}" --socks5-hostname "127.0.0.1:$RunSocksPort" --max-time 3 $Site.Url 2>$null
            $Sw.Stop()
            $CodeInt = 0
            if ($Code -match "^\d+$") { $CodeInt = [int]$Code }
            $Ok = ($CodeInt -ge 200 -and $CodeInt -lt 400)
            $SitesStatus[$Key] = @{ Ok = $Ok; Code = $CodeInt; Ping = $Sw.ElapsedMilliseconds }
        } catch {
            $Sw.Stop()
            $SitesStatus[$Key] = @{ Ok = $false; Code = 0; Ping = $Sw.ElapsedMilliseconds }
        }
    }
    return $SitesStatus
}

# === СТАРТ ПРОГРАММЫ ===
# Увеличиваем буфер консоли, чтобы таблицы не сдвигались
try {
    $buf = [Console]::BufferHeight
    if ($buf -lt 200) { [Console]::SetBufferSize(120, 300) }
} catch {}

Clear-Host

# Инициализация пустых таблиц (чтобы сразу занять место)
$EmptyThreadStates = @()
for ($t = 0; $t -lt $ParallelXrayWorkers; $t++) {
    $EmptyThreadStates += [PSCustomObject]@{ Port = $BaseTestPort + $t; Status = "IDLE"; Text = "Ожидание инициализации..." }
}
$EmptySitesStatus = @{}
foreach ($Site in $BlockedSites) { $EmptySitesStatus[$Site.Host] = $null }

Update-InfoTable -CurrentNode $null -PoolCount 0 -RawCursor 0 -TotalNodes 0 -IsScanning $false -StartTime $null
Update-SearchTable -ProcessedCount 0 -TotalCount 0 -ThreadStates $EmptyThreadStates -HeaderPrefix "10-ПОТОЧНЫЙ ПОИСК"
Update-BlockedSitesTable -CurrentNode $null -SitesStatus $EmptySitesStatus

# Перемещаем курсор в зону лога
try { [Console]::SetCursorPosition(0, $LogRow) } catch {}
Write-Host ""

Ensure-XrayCore

# Перемещаем курсор обратно в зону лога после Ensure-XrayCore
try { [Console]::SetCursorPosition(0, $LogRow) } catch {}
Write-Host "[Этап 1/2] Загрузка и 10-поточная фильтрация отборных списков для РФ..." -ForegroundColor Yellow

$PriorityNodes = @(Fetch-FromSourceList -UrlList $PrioritySources -Label "РФ-база  " -Silent $false)

if ($PriorityNodes.Count -eq 0) {
    $DiscoveredUrls = @(Discover-FreshGithubSources -Silent $false)
    if ($DiscoveredUrls.Count -gt 0) {
        $PrioritySources = @($PrioritySources + $DiscoveredUrls)
        $PriorityNodes = @(Fetch-FromSourceList -UrlList $DiscoveredUrls -Label "Авто-РФ  " -Silent $false)
    }
}

try { [Console]::SetCursorPosition(0, $LogRow) } catch {}
Write-Host "[Этап 2/2] Многопоточный поиск первого живого канала (10 потоков одновременно):" -ForegroundColor Yellow

$ServerPool = @(); $TcpQueue = @(); $AllRawNodes = @($PriorityNodes); $RawCursor = 0
$FallbackStage = 0

while ($ServerPool.Count -eq 0) {
    while ($RawCursor -lt $AllRawNodes.Count -and $ServerPool.Count -eq 0) {
        $End = [Math]::Min($RawCursor + $TcpBatchSize - 1, $AllRawNodes.Count - 1)
        $Batch = $AllRawNodes[$RawCursor..$End]; $RawCursor = $End + 1
        
        $TcpStates = @()
        for ($t = 0; $t -lt $ParallelXrayWorkers; $t++) {
            $Txt = if ($t -eq 0) { "TCP-пинг пачки из $($Batch.Count) серверов..." } else { "Ожидание результатов TCP..." }
            $TcpStates += [PSCustomObject]@{ Port = $BaseTestPort + $t; Status = "IDLE"; Text = $Txt }
        }
        Update-SearchTable -ProcessedCount $RawCursor -TotalCount $AllRawNodes.Count -ThreadStates $TcpStates -HeaderPrefix "10-ПОТОЧНЫЙ XRAY "
        
        $AliveInBatch = @(Test-TcpBatch -Batch $Batch)
        if ($AliveInBatch.Count -gt 0) {
            for ($j = 0; $j -lt $AliveInBatch.Count; $j += $ParallelXrayWorkers) {
                $SubEnd = [Math]::Min($j + $ParallelXrayWorkers - 1, $AliveInBatch.Count - 1)
                $SubBatch = @($AliveInBatch[$j..$SubEnd])
                $WorkingBatch = @(Test-ParallelNodesXray -NodesBatch $SubBatch -Visual $true -ProcessedCount $RawCursor -TotalCount $AllRawNodes.Count)
                if ($WorkingBatch.Count -gt 0) {
                    $ServerPool += $WorkingBatch
                    if ($SubEnd + 1 -lt $AliveInBatch.Count) { $TcpQueue += $AliveInBatch[($SubEnd + 1)..($AliveInBatch.Count - 1)] }
                    break
                }
            }
        }
    }
    if ($ServerPool.Count -gt 0) { break }
    
    if ($FallbackStage -eq 0) {
        $FallbackStage = 1
        try { [Console]::SetCursorPosition(0, $LogRow) } catch {}
        Write-Host "[Инфо] В РФ-списках живых не оказалось. Подключаю глобальные базы..." -ForegroundColor DarkYellow
        $FallbackNodes = @(Fetch-FromSourceList -UrlList $FallbackSources -Label "Резерв   " -Silent $false)
        if ($FallbackNodes.Count -gt 0) { $AllRawNodes = @($AllRawNodes + $FallbackNodes); continue }
    }
    if ($FallbackStage -eq 1) {
        $FallbackStage = 2
        try { [Console]::SetCursorPosition(0, $LogRow) } catch {}
        Write-Host "[Аварийный режим] Поиск свежих репозиториев в GitHub..." -ForegroundColor Magenta
        $DiscoveredUrls = @(Discover-FreshGithubSources -Silent $false)
        if ($DiscoveredUrls.Count -gt 0) {
            $FallbackSources = @($FallbackSources + $DiscoveredUrls)
            $ApiNodes = @(Fetch-FromSourceList -UrlList $DiscoveredUrls -Label "GitHubAPI" -Silent $false)
            if ($ApiNodes.Count -gt 0) { $AllRawNodes = @($AllRawNodes + $ApiNodes); continue }
        }
    }
    break
}

try { [Console]::SetCursorPosition(0, $LogRow) } catch {}
Write-Host ""
if ($ServerPool.Count -eq 0) {
    Write-Host "Ни один сервер не ответил. Проверьте интернет-соединение." -ForegroundColor Red
    Pause; exit
}

$ServerPool = @($ServerPool | Sort-Object RealPing)
$CurrentNode = $ServerPool[0]; $XrayProcess = $null; $FailCount = 0
$LastBgFullScan = Get-Date; $ConnectionStartTime = Get-Date
$IsBgScanning = ($RawCursor -lt $AllRawNodes.Count -or $TcpQueue.Count -gt 0)
$SitesStatus = @{}
foreach ($Site in $BlockedSites) { $SitesStatus[$Site.Host] = $null }
$LastSitesCheck = (Get-Date).AddSeconds(-$SitesCheckIntervalSec) # Первая проверка сразу

try {
    Set-WindowsProxy -Enable $true -ProxyServer "127.0.0.1:$RunHttpPort"
    $XrayProcess = Start-ActiveVpn -Node $CurrentNode -CurrentProcess $null
    $LastHealthCheck = Get-Date; $PingMs = $CurrentNode.RealPing
    
    while ($true) {
        $NowStr = (Get-Date).ToString("HH:mm:ss")
        
        # Обновление таблицы 1
        Update-InfoTable -CurrentNode $CurrentNode -PoolCount $ServerPool.Count -RawCursor $RawCursor -TotalNodes $AllRawNodes.Count -IsScanning $IsBgScanning -StartTime $ConnectionStartTime
        
        # 1. ФОНОВЫЙ ПАРАЛЛЕЛЬНЫЙ КОНВЕЙЕР
        if ($IsBgScanning) {
            if ($TcpQueue.Count -eq 0 -and $RawCursor -lt $AllRawNodes.Count) {
                $End = [Math]::Min($RawCursor + $TcpBatchSize - 1, $AllRawNodes.Count - 1)
                $Batch = $AllRawNodes[$RawCursor..$End]; $RawCursor = $End + 1
                $TcpQueue = @(Test-TcpBatch -Batch $Batch)
            }
            if ($TcpQueue.Count -gt 0) {
                $TakeCount = [Math]::Min($ParallelXrayWorkers, $TcpQueue.Count)
                $NextBatch = @($TcpQueue[0..($TakeCount - 1)])
                if ($TcpQueue.Count -gt $TakeCount) { $TcpQueue = @($TcpQueue[$TakeCount..($TcpQueue.Count - 1)]) } else { $TcpQueue = @() }
                $TestedList = @(Test-ParallelNodesXray -NodesBatch $NextBatch -Visual $true -ProcessedCount $RawCursor -TotalCount $AllRawNodes.Count)
                if ($TestedList.Count -gt 0) {
                    $ServerPool = @($ServerPool + $TestedList | Sort-Object RealPing)
                    if ($ServerPool.Count -gt 30) { $ServerPool = @($ServerPool | Select-Object -First 30) }
                    $BestNew = $TestedList[0]
                    if ($BestNew.RealPing -le ($CurrentNode.RealPing * (1 - $SwitchImprovementRatio)) -and $BestNew.Uri -ne $CurrentNode.Uri) {
                        $CurrentNode = $BestNew
                        $XrayProcess = Start-ActiveVpn -Node $CurrentNode -CurrentProcess $XrayProcess
                        $PingMs = $CurrentNode.RealPing; $ConnectionStartTime = Get-Date
                        try { [Console]::SetCursorPosition(0, $LogRow) } catch {}
                        Write-Host "[$NowStr] [АВТО-УЛУЧШЕНИЕ] Новый канал: $($CurrentNode.Host) ($($CurrentNode.RealPing) мс)" -ForegroundColor Cyan
                    }
                }
            }
            if ($RawCursor -ge $AllRawNodes.Count -and $TcpQueue.Count -eq 0) {
                $IsBgScanning = $false
                $BestInPool = $ServerPool[0]
                if ($BestInPool.Uri -ne $CurrentNode.Uri -and $BestInPool.RealPing -le ($CurrentNode.RealPing * (1 - $SwitchImprovementRatio))) {
                    $CurrentNode = $BestInPool
                    $XrayProcess = Start-ActiveVpn -Node $CurrentNode -CurrentProcess $XrayProcess
                    $PingMs = $CurrentNode.RealPing; $ConnectionStartTime = Get-Date
                }
            }
        } else {
            # Обновление таблицы 2 в режиме ожидания
            $IdleStates = @()
            for ($t = 0; $t -lt $ParallelXrayWorkers; $t++) {
                $IdleStates += [PSCustomObject]@{ Port = $BaseTestPort + $t; Status = "IDLE"; Text = "Ожидание... (база полностью проверена)" }
            }
            Update-SearchTable -ProcessedCount $AllRawNodes.Count -TotalCount $AllRawNodes.Count -ThreadStates $IdleStates -HeaderPrefix "10-ПОТОЧНЫЙ ПОИСК"
        }
        
        # 2. ПРОВЕРКА ЗДОРОВЬЯ АКТИВНОГО ТУННЕЛЯ
        if (((Get-Date) - $LastHealthCheck).TotalSeconds -ge $HealthCheckIntervalSec) {
            $LastHealthCheck = Get-Date
            if ($XrayProcess.HasExited) {
                $FailCount = $MaxFailsBeforeSwitch
            } else {
                $Sw = [System.Diagnostics.Stopwatch]::StartNew()
                $CurlOut = & curl.exe -s -o NUL -w "%{http_code}" --socks5-hostname "127.0.0.1:$RunSocksPort" --max-time 4 "http://www.gstatic.com/generate_204" 2>$null
                $Sw.Stop(); $PingMs = $Sw.ElapsedMilliseconds
                if ($CurlOut -eq "204" -and $PingMs -le $MaxPingThresholdMs) {
                    $FailCount = 0; $CurrentNode.RealPing = $PingMs
                } else { $FailCount++ }
            }
            if ($FailCount -ge $MaxFailsBeforeSwitch) {
                $FailCount = 0
                $ServerPool = @($ServerPool | Where-Object { $_.Uri -ne $CurrentNode.Uri })
                if ($ServerPool.Count -gt 0) {
                    $CurrentNode = $ServerPool[0]
                    $XrayProcess = Start-ActiveVpn -Node $CurrentNode -CurrentProcess $XrayProcess
                    $PingMs = $CurrentNode.RealPing; $ConnectionStartTime = Get-Date
                } else {
                    $FreshApiUrls = @(Discover-FreshGithubSources -Silent $true)
                    $AllRawNodes = @(Fetch-FromSourceList -UrlList ($PrioritySources + $FallbackSources + $FreshApiUrls) -Silent $true)
                    $RawCursor = 0; $TcpQueue = @(); $IsBgScanning = ($AllRawNodes.Count -gt 0); $LastBgFullScan = Get-Date
                }
            }
        }
        
        # 3. ПЛАНОВОЕ ОБНОВЛЕНИЕ БАЗЫ С GITHUB В ФОНЕ
        if (-not $IsBgScanning -and ((Get-Date) - $LastBgFullScan).TotalMinutes -ge $BgUpdateIntervalMin) {
            $FreshRaw = @(Fetch-FromSourceList -UrlList ($PrioritySources + $FallbackSources) -Silent $true)
            $LastBgFullScan = Get-Date
            if ($FreshRaw.Count -gt 0) {
                $AllRawNodes = $FreshRaw; $RawCursor = 0; $TcpQueue = @(); $IsBgScanning = $true
                $ServerPool = @($CurrentNode) + @($ServerPool | Where-Object { $_.Uri -ne $CurrentNode.Uri } | Select-Object -First 5)
            }
        }
        
        # 4. ПРОВЕРКА ДОСТУПНОСТИ ЗАБЛОКИРОВАННЫХ САЙТОВ
        if ($XrayProcess -and (-not $XrayProcess.HasExited) -and ((Get-Date) - $LastSitesCheck).TotalSeconds -ge $SitesCheckIntervalSec) {
            $LastSitesCheck = Get-Date
            $SitesStatus = Test-BlockedSites -SitesStatus $SitesStatus
        }
        Update-BlockedSitesTable -CurrentNode $CurrentNode -SitesStatus $SitesStatus
        
        if ($IsBgScanning) { Start-Sleep -Milliseconds 250 } else { Start-Sleep -Seconds 1 }
    }
} finally {
    Get-Process -Name "xray" -ErrorAction SilentlyContinue | Stop-Process -Force
    Set-ItemProperty -Path $RegPath -Name ProxyEnable -Value $Script:OrigProxyEnable
    if ($Script:OrigProxyServer) {
        Set-ItemProperty -Path $RegPath -Name ProxyServer -Value $Script:OrigProxyServer
    } else {
        Remove-ItemProperty -Path $RegPath -Name ProxyServer -ErrorAction SilentlyContinue
    }
    try { [Console]::SetCursorPosition(0, $LogRow + 2) } catch {}
    Write-Host "`n==========================================================" -ForegroundColor Green
    Write-Host " [OK] VPN остановлен. Все процессы Xray завершены." -ForegroundColor Green
    Write-Host " [OK] Системные настройки (прокси) восстановлены." -ForegroundColor Green
    Write-Host "==========================================================`n" -ForegroundColor Green
}