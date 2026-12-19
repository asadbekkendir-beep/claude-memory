# Ставит и удаляет плагины, навыки и программы для Claude Code по списку manifest.txt (Windows).
#
#   .\setup.ps1 install              – поставить всё из manifest.txt
#   .\setup.ps1 install NAME ...     – поставить только эти пункты
#   .\setup.ps1 uninstall NAME ...   – удалить эти пункты
#   .\setup.ps1 list                 – показать список и что уже стоит
#
# Если PowerShell не даёт запускать скрипты:
#   powershell -ExecutionPolicy Bypass -File .\setup.ps1 install
# Нужны: git, Claude Code (команда claude), Python. ffmpeg и uv ставятся через winget.

param(
  [Parameter(Position = 0)][string]$Command = "help",
  [Parameter(Position = 1, ValueFromRemainingArguments = $true)][string[]]$Names = @()
)

$ErrorActionPreference = "Continue"
$RepoDir   = $PSScriptRoot
$Manifest  = Join-Path $RepoDir "manifest.txt"
$SkillsDir = Join-Path $HOME ".claude\skills"
$StateDir  = Join-Path $HOME ".claude\claude-setup"
$CacheDir  = Join-Path $env:TEMP "claude-setup-src"
$script:Ok = @(); $script:Failed = @(); $script:Skipped = @()

# uv-программы ставятся сюда; добавляем в PATH текущего окна
$uvBin = Join-Path $HOME ".local\bin"
if ($env:Path -notlike "*$uvBin*") { $env:Path = "$uvBin;$env:Path" }

function Say($m)  { Write-Host "==> $m" -ForegroundColor Cyan }
function Warn($m) { Write-Host "!!  $m" -ForegroundColor Yellow }
function Have($c) { [bool](Get-Command $c -ErrorAction SilentlyContinue) }
function Py {
  if (Have "python") { return "python" }
  if (Have "py") { return "py" }
  return $null
}

function Get-Entries {
  foreach ($raw in Get-Content $Manifest -Encoding UTF8) {
    $line = ($raw -replace "#.*$", "").Trim()
    if (-not $line) { continue }
    $p = $line -split "\s+", 4
    [pscustomobject]@{
      Type   = $p[0]
      Name   = $p[1]
      Source = $(if ($p.Count -gt 2) { $p[2] } else { "-" })
      Post   = $(if ($p.Count -gt 3) { $p[3] } else { "" })
    }
  }
}

function Find-Entries($n) {
  Get-Entries | Where-Object {
    $_.Name -eq $n -or $_.Name.StartsWith("$n@") -or
    ($_.Type -eq "plugin" -and ($_.Name -split "@")[-1] -eq $n)
  }
}

function Fetch-Repo($repo) {
  $dir = Join-Path $CacheDir ($repo -replace "/", "_")
  New-Item -ItemType Directory -Force $CacheDir | Out-Null
  if (Test-Path (Join-Path $dir ".git")) {
    git -C $dir pull -q --ff-only 2>$null | Out-Null
  } else {
    git clone -q --depth 1 "https://github.com/$repo.git" $dir 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) { return $null }
  }
  return $dir
}

function Put-Skill($src, $owner) {
  if (-not (Test-Path (Join-Path $src "SKILL.md"))) { return }
  $n = Split-Path $src -Leaf
  $dst = Join-Path $SkillsDir $n
  if (Test-Path $dst) { Remove-Item -Recurse -Force $dst }
  Copy-Item -Recurse $src $dst
  Add-Content -Path (Join-Path $StateDir "$owner.list") -Value $n -Encoding UTF8
}

function Ensure-Uv {
  if (Have "uv") { return $true }
  Warn "uv не найден — ставлю через winget"
  winget install --id astral-sh.uv -e --silent --accept-package-agreements --accept-source-agreements | Out-Null
  $env:Path = [Environment]::GetEnvironmentVariable("Path", "User") + ";" + $env:Path
  return (Have "uv")
}

# Программа с окном, установленная в Windows (ищем в списке «Приложения»)
function Get-DesktopApp($name) {
  Get-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*",
                   "HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*",
                   "HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*" -ErrorAction SilentlyContinue |
    Where-Object { $_.DisplayName -and (($_.DisplayName -replace "[^A-Za-z0-9]", "") -eq ($name -replace "[^A-Za-z0-9]", "")) } |
    Select-Object -First 1   # «Stirling PDF» = «stirling-pdf»: сравниваем без пробелов и дефисов
}

function Test-Installed($e) {
  switch ($e.Type) {
    "marketplace" { return [bool]((claude plugin marketplace list 2>$null) -match "> $([regex]::Escape($e.Name))$") }
    "plugin"      { return [bool]((claude plugin list 2>$null) -match "> $([regex]::Escape($e.Name))$") }
    "mcp"         { claude mcp get $e.Name 2>$null | Out-Null; return ($LASTEXITCODE -eq 0) }
    { $_ -in "skills", "skill", "local-skill" } {
                    $l = Join-Path $StateDir "$($e.Name).list"
                    return ((Test-Path $l) -and (Get-Item $l).Length -gt 0) -or (Test-Path (Join-Path $SkillsDir $e.Name)) }
    "uvtool"      { return (Have "uv") -and [bool]((uv tool list 2>$null) -match "^$([regex]::Escape($e.Name)) ") }
    "pip"         { $py = Py; if (-not $py) { return $false }; & $py -m pip show -q $e.Name 2>$null | Out-Null; return ($LASTEXITCODE -eq 0) }
    "ffmpeg"      { return (Have "ffmpeg") }
    "app"         { return (Test-Path (Join-Path $HOME $e.Name)) }
    "desktop"     { return [bool](Get-DesktopApp $e.Name) }
  }
  return $false
}

function Install-One($e) {
  New-Item -ItemType Directory -Force $SkillsDir, $StateDir | Out-Null
  $post = $e.Post
  switch ($e.Type) {
    "marketplace" {
      claude plugin marketplace add $e.Source 2>&1 | Out-Null
      if (-not (Test-Installed $e)) { return $false } }
    "plugin" {
      $out = (claude plugin install $e.Name 2>&1) -join "`n"
      if ($out -match "already") { claude plugin update $e.Name 2>&1 | Out-Null }
      elseif ($out -notmatch "success") { return $false } }
    "mcp" {
      if (-not (Test-Installed $e)) { claude mcp add -s user --transport http $e.Name $e.Source 2>&1 | Out-Null }
      if (-not (Test-Installed $e)) { return $false } }
    "skills" {
      $dir = Fetch-Repo $e.Source; if (-not $dir) { return $false }
      Set-Content -Path (Join-Path $StateDir "$($e.Name).list") -Value $null
      Get-ChildItem (Join-Path $dir "skills") -Directory | ForEach-Object { Put-Skill $_.FullName $e.Name }
      if (-not (Test-Installed $e)) { return $false } }
    "skill" {
      $repo, $path = $e.Source -split ":", 2
      $dir = Join-Path $CacheDir ($repo -replace "/", "_")
      if (-not (Test-Path (Join-Path $dir ".git"))) {
        New-Item -ItemType Directory -Force $CacheDir | Out-Null
        git clone -q --depth 1 --filter=blob:none --sparse "https://github.com/$repo.git" $dir 2>$null | Out-Null
        if ($LASTEXITCODE -ne 0) { return $false }
      }
      git -C $dir sparse-checkout add $path 2>$null | Out-Null
      Set-Content -Path (Join-Path $StateDir "$($e.Name).list") -Value $null
      Put-Skill (Join-Path $dir ($path -replace "/", "\")) $e.Name
      if (-not (Test-Installed $e)) { return $false } }
    "local-skill" {
      Set-Content -Path (Join-Path $StateDir "$($e.Name).list") -Value $null
      Put-Skill (Join-Path $RepoDir ($e.Source -replace "/", "\")) $e.Name
      if (-not (Test-Installed $e)) { return $false } }
    "uvtool" {
      if (-not (Ensure-Uv)) { return $false }
      if ($e.Source -eq "-") { uv tool install -q $e.Name 2>&1 | Out-Null }
      else { uv tool install -q $e.Name --from $e.Source 2>&1 | Out-Null }
      if (-not (Test-Installed $e)) { return $false } }
    "pip" {
      $py = Py; if (-not $py) { Warn "Python не найден: winget install Python.Python.3.12"; return $false }
      $pkg = $(if ($e.Source -eq "-") { $e.Name } else { $e.Source })
      & $py -m pip install --user -q $pkg 2>&1 | Out-Null
      if ($LASTEXITCODE -ne 0) { return $false } }
    "ffmpeg" {
      if (-not (Have "ffmpeg")) {
        winget install --id Gyan.FFmpeg -e --silent --accept-package-agreements --accept-source-agreements | Out-Null
      }
      Warn "ffmpeg: откройте новое окно терминала, чтобы команда ffmpeg появилась в PATH" }
    "app" {
      $dir = Join-Path $HOME $e.Name
      if (Test-Path (Join-Path $dir ".git")) { $post = "" }   # уже стоит — не пересобираем
      else {
        git clone -q --depth 1 "https://github.com/$($e.Source).git" $dir 2>$null | Out-Null
        if ($LASTEXITCODE -ne 0) { return $false }
      } }
    "desktop" {
      if (Test-Installed $e) { return $true }   # уже стоит (обновляется самой программой)
      $repo, $pat = $e.Source -split ":", 2
      try {
        $rel = Invoke-RestMethod "https://api.github.com/repos/$repo/releases/latest" -Headers @{ "User-Agent" = "claude-setup" }
      } catch { Warn "не удалось открыть релизы $repo"; return $false }
      $a = $rel.assets | Where-Object { $_.name -like $pat } | Select-Object -First 1
      if (-not $a) { Warn "в релизе $repo нет файла $pat"; return $false }
      $f = Join-Path $env:TEMP $a.name
      Invoke-WebRequest $a.browser_download_url -OutFile $f -UseBasicParsing
      Say "устанавливаю $($a.name)"
      if ($f -like "*.msi") { Start-Process msiexec.exe -ArgumentList "/i", "`"$f`"", "/passive", "/norestart" -Wait }
      else { Start-Process $f -ArgumentList "/SILENT", "/SUPPRESSMSGBOXES", "/NORESTART" -Wait }
      Remove-Item -Force $f -ErrorAction SilentlyContinue
      if (-not (Test-Installed $e)) { return $false } }
    default { Warn "неизвестный тип '$($e.Type)' у '$($e.Name)'"; return $false }
  }
  if ($post) {
    $where = $(if ($e.Type -eq "app") { Join-Path $HOME $e.Name } else { $PWD.Path })
    Push-Location $where; cmd /c $post 2>&1 | Out-Null; Pop-Location
  }
  return $true
}

function Uninstall-One($e) {
  if (-not (Test-Installed $e)) { return $true }   # уже не стоит
  switch ($e.Type) {
    "marketplace" { claude plugin marketplace remove $e.Name 2>&1 | Out-Null }
    "plugin"      { claude plugin uninstall $e.Name 2>&1 | Out-Null }
    "mcp"         { claude mcp remove -s user $e.Name 2>&1 | Out-Null }
    { $_ -in "skills", "skill", "local-skill" } {
      $l = Join-Path $StateDir "$($e.Name).list"
      if (Test-Path $l) {
        Get-Content $l | Where-Object { $_ } | ForEach-Object {
          $d = Join-Path $SkillsDir $_; if (Test-Path $d) { Remove-Item -Recurse -Force $d } }
        Remove-Item -Force $l
      } else {
        $d = Join-Path $SkillsDir $e.Name; if (Test-Path $d) { Remove-Item -Recurse -Force $d }
      } }
    "uvtool"      { uv tool uninstall $e.Name 2>&1 | Out-Null }
    "pip"         { $py = Py; & $py -m pip uninstall -y -q $e.Name 2>&1 | Out-Null }
    "ffmpeg"      { winget uninstall --id Gyan.FFmpeg -e --silent | Out-Null }
    "app"         { Remove-Item -Recurse -Force (Join-Path $HOME $e.Name) }
    "desktop"     { $u = (Get-DesktopApp $e.Name).UninstallString
                    $flags = $(if ($u -match "msiexec") { "/passive /norestart" } else { "/VERYSILENT /SUPPRESSMSGBOXES" })
                    if ($u) { Start-Process cmd -ArgumentList "/c", "$u $flags" -Wait } }
  }
  return -not (Test-Installed $e)
}

function Run-On($action, $names) {
  $list = @()
  if ($names.Count -eq 0) { $list = @(Get-Entries) }
  else {
    foreach ($n in $names) {
      $found = @(Find-Entries $n)
      if ($found.Count -eq 0) { $script:Skipped += $n }
      foreach ($f in $found) { if (-not ($list | Where-Object { $_.Name -eq $f.Name -and $_.Type -eq $f.Type })) { $list += $f } }
    }
  }
  if ($action -eq "uninstall") { [array]::Reverse($list) }   # сначала плагины, потом маркетплейсы
  foreach ($e in $list) {
    Say "${action}: $($e.Name) ($($e.Type))"
    $ok = $(if ($action -eq "install") { Install-One $e } else { Uninstall-One $e })
    if ($ok) { $script:Ok += $e.Name } else { $script:Failed += $e.Name; Warn "$($e.Name): ошибка" }
  }
  Write-Host ""
  if ($script:Ok.Count)      { Say  "готово ($($script:Ok.Count)): $($script:Ok -join ' ')" }
  if ($script:Skipped.Count) { Warn "нет в manifest.txt: $($script:Skipped -join ' ')" }
  if ($script:Failed.Count)  { Warn "не получилось ($($script:Failed.Count)): $($script:Failed -join ' ')" }
  Write-Host "Перезапустите Claude Code, чтобы новые плагины и навыки появились."
}

switch ($Command) {
  "install"   { Run-On "install" $Names }
  "uninstall" { if ($Names.Count -eq 0) { Warn "укажите, что удалить: .\setup.ps1 uninstall ИМЯ"; exit 1 }
                Run-On "uninstall" $Names }
  "list"      { foreach ($e in Get-Entries) {
                  $mark = $(if (Test-Installed $e) { "[x]" } else { "[ ]" })
                  "{0} {1,-12} {2}" -f $mark, $e.Type, $e.Name } }
  default     { Get-Content $PSCommandPath -TotalCount 10 | ForEach-Object { $_ -replace "^# ?", "" } }
}
