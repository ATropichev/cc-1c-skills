# deploy-workspace.ps1 v1.0 — Деплой общих файлов воркспейса из канонической копии
# Source: https://github.com/Nikolay-Shirokov/cc-1c-skills
<#
.SYNOPSIS
    Копирует файлы из канонического каталога в корень воркспейса

.DESCRIPTION
    По мотиву switch.py: канонический каталог (например, приватный мета-репо)
    копируется рекурсивно «как есть» в целевой корень, кроме .git и манифеста.
    Манифест .cc-1c-workspace.json кладётся в -Target и используется -Undo,
    чтобы удалить только задеплоенное, не трогая чужие файлы.

.PARAMETER Source
    Канонический каталог (приватный мета-репо). Не нужен при -Undo.

.PARAMETER Target
    Корень воркспейса (куда деплоить).

.PARAMETER Check
    Только сравнить канонику с задеплоенным (дрифт), без записи.

.PARAMETER Undo
    Удалить файлы, перечисленные в манифесте.

.EXAMPLE
    .\deploy-workspace.ps1 -Source ..\.workspace -Target ..\
    .\deploy-workspace.ps1 -Source ..\.workspace -Target ..\ -Check
    .\deploy-workspace.ps1 -Target ..\ -Undo
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory=$false)]
    [string]$Source,

    [Parameter(Mandatory=$true)]
    [string]$Target,

    [Parameter(Mandatory=$false)]
    [switch]$Check,

    [Parameter(Mandatory=$false)]
    [switch]$Undo
)

$ManifestName = '.cc-1c-workspace.json'
$IgnoreName = '.deployignore'
$SkipNames = @('.git', $ManifestName, $IgnoreName)

function Read-Manifest([string]$dir) {
    $path = Join-Path $dir $ManifestName
    if (-not (Test-Path $path -PathType Leaf)) { return $null }
    try {
        $data = Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json
        if (-not ($data.files -is [array])) { return $null }
        return $data
    } catch { return $null }
}

function Get-DeployIgnore([string]$src) {
    # .deployignore в корне source: относительные пути (через / или \),
    # строка на запись; суффикс / = каталог-префикс; # = комментарий
    $path = Join-Path $src $IgnoreName
    if (-not (Test-Path $path -PathType Leaf)) { return @() }
    Get-Content $path -Encoding UTF8 | ForEach-Object { $_.Trim() } |
        Where-Object { $_ -and -not $_.StartsWith('#') } |
        ForEach-Object { $_ -replace '/', '\' }
}

function Get-SourceFiles([string]$src) {
    $ignore = Get-DeployIgnore $src
    Get-ChildItem $src -Recurse -File | Where-Object {
        $_.FullName -notmatch '\\\.git\\' -and $_.Name -notin $SkipNames
    } | ForEach-Object {
        $_.FullName.Substring($src.Length).TrimStart('\', '/')
    } | Where-Object {
        $rel = $_
        -not ($ignore | Where-Object {
            $rel -eq $_ -or ($_.EndsWith('\') -and $rel.StartsWith($_))
        })
    } | Sort-Object
}

function Fail([string]$msg) { Write-Host "Error: $msg" -ForegroundColor Red; exit 1 }

$Target = (Resolve-Path $Target -ErrorAction SilentlyContinue).Path
if (-not $Target) { Fail "Target not found: $Target" }

if ($Undo) {
    $m = Read-Manifest $Target
    if (-not $m) { Fail "No manifest at $Target" }
    $removed = 0
    foreach ($rel in $m.files) {
        $dst = Join-Path $Target $rel
        if (Test-Path $dst -PathType Leaf) {
            Remove-Item $dst -Force
            $removed++
            Write-Host "  - $rel"
            $d = Split-Path $dst -Parent
            while ($d -and $d -ne $Target -and (Test-Path $d) -and -not (Get-ChildItem $d -Force)) {
                Remove-Item $d -Force
                $d = Split-Path $d -Parent
            }
        }
    }
    Remove-Item (Join-Path $Target $ManifestName) -Force
    Write-Host "Undeployed $removed file(s)"
    exit 0
}

if (-not $Source) { Fail "--Source required (unless -Undo)" }
$Source = (Resolve-Path $Source -ErrorAction SilentlyContinue).Path
if (-not $Source) { Fail "Source not found: $Source" }

$files = Get-SourceFiles $Source
if (-not $files) { Write-Host "Source is empty: $Source"; exit 1 }

if ($Check) {
    $stale = @(); $missing = @()
    foreach ($rel in $files) {
        $dst = Join-Path $Target $rel
        if (-not (Test-Path $dst -PathType Leaf)) { $missing += $rel }
        elseif ((Get-FileHash (Join-Path $Source $rel)).Hash -ne (Get-FileHash $dst).Hash) { $stale += $rel }
    }
    $extra = @()
    $m = Read-Manifest $Target
    if ($m) { $extra = @($m.files | Where-Object { $_ -notin $files }) }
    if (-not $stale -and -not $missing -and -not $extra) {
        Write-Host "In sync: $($files.Count) file(s)"
        exit 0
    }
    $stale   | ForEach-Object { Write-Host "  DIFFERS : $_" }
    $missing | ForEach-Object { Write-Host "  MISSING : $_" }
    $extra   | ForEach-Object { Write-Host "  REMOVED from source (target copy orphan): $_" }
    exit 1
}

$written = @()
foreach ($rel in $files) {
    $src = Join-Path $Source $rel
    $dst = Join-Path $Target $rel
    $dstDir = Split-Path $dst -Parent
    if ($dstDir -and -not (Test-Path $dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }
    if (-not (Test-Path $dst -PathType Leaf) -or
        (Get-FileHash $src).Hash -ne (Get-FileHash $dst).Hash) {
        Copy-Item $src $dst -Force
        $written += $rel
    }
}

$manifest = @{ version = 1; source = $Source; files = @($files) }
$manifest | ConvertTo-Json -Depth 3 | Set-Content (Join-Path $Target $ManifestName) -Encoding UTF8

Write-Host "Deployed $($files.Count) file(s) -> $Target ($($written.Count) updated)"
$written | ForEach-Object { Write-Host "  ~ $_" }
exit 0
