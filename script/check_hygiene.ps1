# check_hygiene.ps1
# 工作空间卫生自检：确认构建工具、中间产物、构建产物没有重新渗入仓库。
# 所有阈值与名单来自 script/config.json 的 hygiene 段，脚本内无硬编码。
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Stop'

$ScriptDir  = Split-Path -Parent $MyInvocation.MyCommand.Definition
$ConfigPath = Join-Path $ScriptDir 'config.json'
if (-not (Test-Path $ConfigPath)) { Write-Host "未找到 config.json：$ConfigPath" -ForegroundColor Red; exit 2 }

$cfg = Get-Content $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
$hy  = $cfg.hygiene
if (-not $hy -or -not $hy.enabled) { Write-Host "[跳过] hygiene 未启用" -ForegroundColor Yellow; exit 0 }

$root     = Split-Path -Parent $ScriptDir
$rootFull = [System.IO.Path]::GetFullPath($root)
$fail     = New-Object System.Collections.ArrayList

# 1) 仓库内不得出现本地构建工具 / 依赖目录
foreach ($d in $hy.forbid_dirs) {
    $p = Join-Path $root $d
    if (Test-Path $p) { [void]$fail.Add("存在本地构建工具或者依赖目录：$d（应装在仓库外的公共工具区）") }
}

# 2) PyInstaller 的 workpath/specpath 必须落在仓库外
$workFull = [System.IO.Path]::GetFullPath((Join-Path $root $cfg.build.work_dir))
if ($workFull.StartsWith($rootFull, [System.StringComparison]::OrdinalIgnoreCase)) {
    [void]$fail.Add("build.work_dir 位于仓库内：$workFull（应指向仓库外的公共缓存）")
}

# 3) .git 体积阈值（历史里混入大产物时会被触发）
$gitDir = Join-Path $root '.git'
if (Test-Path $gitDir) {
    $sum = (Get-ChildItem $gitDir -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
    $mb  = [math]::Round($sum / 1MB, 1)
    if ($mb -gt [double]$hy.max_git_mb) {
        [void]$fail.Add(".git 体积 ${mb}MB 超过阈值 $($hy.max_git_mb)MB（历史中又混入了大文件）")
    }
}

# 4) 构建产物不得被 git 跟踪
Push-Location $root
try {
    foreach ($g in $hy.forbid_tracked_globs) {
        $tracked = @(git ls-files -- $g 2>$null)
        if ($tracked.Count -gt 0) {
            [void]$fail.Add("构建产物被 git 跟踪：$($tracked -join ', ')（应 git rm --cached 并加入 .gitignore）")
        }
    }
} finally { Pop-Location }

if ($fail.Count -gt 0) {
    Write-Host "====== 工作空间卫生检查未通过 ======" -ForegroundColor Red
    foreach ($f in $fail) { Write-Host ("  [FAIL] " + $f) -ForegroundColor Red }
    exit 9
}
Write-Host "[OK] 工作空间卫生检查通过（无本地构建工具、中间产物在仓库外、.git 体积与跟踪状态正常）" -ForegroundColor Green
exit 0
