# build-publish.ps1
# 一键发布编排：前端构建 -> PyInstaller 打包 -> 发布 zip -> 定位资产/推导版本 -> 发布 GitHub Releases。
# 全部参数来自 script/config.json 的 github_release 块，脚本内零硬编码（项目名/路径/版本/repo 均由配置驱动）。
# 安全演练：设置 GH_DRY_RUN=1 只打印将要执行的动作，不触碰 GitHub。
param(
    [switch]$SkipBuild,
    [string]$Asset = '',
    [string]$Version = '',
    [string]$Notes = '',
    # 吸收入口 bat 透传的杂散参数（如 nopause 标志）
    [Parameter(ValueFromRemainingArguments = $true)][string[]]$ExtraArgs = @()
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Stop'

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
$root      = Split-Path -Parent $ScriptDir
$cfgPath   = Join-Path $ScriptDir 'config.json'

function Write-Step($n, $total, $m) { Write-Host ("[" + $n + "/" + $total + "] " + $m) -ForegroundColor Cyan }
function Write-Ok($m)   { Write-Host ("  [OK] " + $m) -ForegroundColor Green }
function Write-Warn($m) { Write-Host ("  [!]  " + $m) -ForegroundColor Yellow }
function Fail($m) { Write-Host ("[失败] " + $m) -ForegroundColor Red; exit 1 }

# ---- 0) 读取配置 ----
if (-not (Test-Path $cfgPath)) { Fail ("找不到 config.json: " + $cfgPath) }
$cfg = Get-Content $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
$gh  = $cfg.github_release
if (-not $gh) { Fail "config.json 缺少 github_release 配置块" }
$projName = $cfg.project.name
$exeName  = $cfg.build.exe_name
$total = 6

# 注入配置声明的环境变量（如 pip 镜像）
if ($gh.mirror_env) {
    $gh.mirror_env.PSObject.Properties | ForEach-Object {
        [Environment]::SetEnvironmentVariable($_.Name, $_.Value, 'Process')
    }
}

# ---- Python 定位（复用 runtime.python_candidates，禁止硬编码解释器路径）----
function Resolve-PythonExe($rt) {
    $minMaj = [int]$rt.python_min_version[0]; $minMin = [int]$rt.python_min_version[1]
    foreach ($cand in $rt.python_candidates) {
        $p = [System.Environment]::ExpandEnvironmentVariables($cand)
        $resolved = $null
        if (Test-Path $p) { $resolved = $p }
        else { try { $resolved = (Get-Command $p -ErrorAction SilentlyContinue).Source } catch {} }
        if (-not $resolved) { continue }
        try {
            $v = & $resolved -c "import sys;print('%d.%d'%sys.version_info[:2])" 2>$null
            if ($v -match '^(\d+)\.(\d+)$') {
                if (([int]$Matches[1] -gt $minMaj) -or ([int]$Matches[1] -eq $minMaj -and [int]$Matches[2] -ge $minMin)) {
                    return $resolved
                }
            }
        } catch {}
    }
    return $null
}

Write-Step 1 $total "读取配置并定位 Python 解释器"
$py = Resolve-PythonExe $cfg.runtime
if (-not $py) { Fail ("未找到满足条件的 Python（>= " + ($cfg.runtime.python_min_version -join '.') + "），请检查 config.runtime.python_candidates") }
Write-Ok ("Python: " + $py)
$dryRun = -not [string]::IsNullOrWhiteSpace($env:GH_DRY_RUN)
if ($dryRun) { Write-Warn "DRY-RUN 模式（GH_DRY_RUN 已设置）：不会向 GitHub 发布任何内容" }

# ---- 1) 构建（前端 + PyInstaller 打包，build_package 内部已含前端同步）----
if ($SkipBuild) {
    Write-Step 2 $total "跳过构建（-SkipBuild，使用现有 dist 产物）"
} else {
    Write-Step 2 $total "构建打包（前端 minify + PyInstaller 单文件 exe，预计 1-3 分钟）"
    & (Join-Path $ScriptDir 'build_package.ps1')
    if ($LASTEXITCODE -ne 0) { Fail "构建打包失败（build_package.ps1 返回 $LASTEXITCODE）" }
}

# ---- 2) 发布 zip ----
Write-Step 3 $total "生成发布包（build_release.ps1）"
& (Join-Path $ScriptDir 'build_release.ps1')
if ($LASTEXITCODE -ne 0) { Fail "发布包生成失败（build_release.ps1 返回 $LASTEXITCODE）" }

# ---- 3) 定位资产（glob + 最新 + 排除词，跨架构筛选）----
Write-Step 4 $total "定位发布资产 + 推导版本 + 准备说明文件"
$acfg = $gh.asset
$assetDir = Join-Path $root $acfg.dir
$candidates = @(Get-ChildItem -Path $assetDir -Filter $acfg.glob -File -ErrorAction SilentlyContinue)
if ($acfg.exclude_patterns) {
    $candidates = @($candidates | Where-Object {
        $n = $_.Name.ToLower()
        -not ($acfg.exclude_patterns | Where-Object { $n.Contains($_.ToLower()) }).Count
    })
}
if (-not $Asset -and $candidates.Count -eq 0) { Fail ("未在 " + $assetDir + " 找到匹配 " + $acfg.glob + " 的资产") }
if (-not $Asset) { $Asset = ($candidates | Sort-Object LastWriteTime -Descending | Select-Object -First 1).FullName }
# bat 透传的杂散标志可能被位置绑定误吞为 -Asset；仅接受真实存在的 zip，否则回退自动发现
if (-not (($Asset -like '*.zip') -and (Test-Path $Asset))) {
    if ($Asset) { Write-Warn ("忽略无效资产参数（疑似入口透传的杂散标志）: " + $Asset) }
    if ($candidates.Count -eq 0) { Fail ("未在 " + $assetDir + " 找到匹配 " + $acfg.glob + " 的资产") }
    $Asset = ($candidates | Sort-Object LastWriteTime -Descending | Select-Object -First 1).FullName
}
$Asset = (Resolve-Path $Asset).Path
Write-Ok ("资产: " + $Asset)

# 版本推导：-Version > GH_TAG > 文件名 name_pattern > version_file > git_describe > fallback(date)
$ver = $Version
if (-not $ver) { $ver = $env:GH_TAG }
if (-not $ver -and $acfg.name_pattern) {
    $m = [regex]::Match([System.IO.Path]::GetFileName($Asset), $acfg.name_pattern)
    if ($m.Success -and $m.Groups['ver'].Success) { $ver = $m.Groups['ver'].Value }
}
if (-not $ver -and $gh.tag) {
    $tcfg = $gh.tag
    if ($tcfg.version_file_candidates) {
        $rex = $tcfg.version_regex
        foreach ($vf in $tcfg.version_file_candidates) {
            $p = Join-Path $root $vf
            if (Test-Path $p) {
                $m = [regex]::Match((Get-Content $p -Raw -Encoding UTF8), $rex)
                if ($m.Success) { $ver = $m.Groups[1].Value; break }
            }
        }
    }
    if (-not $ver) {
        # cmd 包裹重定向：PS 5.1 下原生命令 stderr + ErrorActionPreference=Stop 会抛终止错误
        $d = (& cmd /c "git -C `"$root`" describe --tags --abbrev=0 2>nul")
        if ($d) { $ver = ("$d" -split "`r?`n")[0].Trim() }
    }
    if (-not $ver -and $tcfg.fallback -eq 'date') { $ver = (Get-Date).ToString('yyyyMMdd') }
}
if (-not $ver) { Fail "无法推导版本号（文件名/版本文件/git tag 均无，且未配置 fallback）" }
Write-Ok ("版本/标签: " + $ver)

# 显示名：<PREFIX>-<VER>-release.zip 模板（占位符由配置提供）
$assetBase = [System.IO.Path]::GetFileNameWithoutExtension($Asset)
$prefix = $assetBase
if ($acfg.name_pattern) {
    $m = [regex]::Match([System.IO.Path]::GetFileName($Asset), $acfg.name_pattern)
    if ($m.Success -and $m.Groups['prefix'].Success) { $prefix = $m.Groups['prefix'].Value }
}
$displayName = $acfg.publish_copy_pattern
if ($displayName) {
    $displayName = $displayName.Replace('<PREFIX>', $prefix)
    $displayName = $displayName.Replace('<VER>', $ver)
    $displayName = $displayName.Replace('<NAME>', $assetBase)
    $displayName = $displayName.Replace('<BASE>', $assetBase)
    $displayName = $displayName.Replace('<EXT>', [System.IO.Path]::GetExtension($Asset).TrimStart('.'))
} else {
    $displayName = [System.IO.Path]::GetFileName($Asset)
}

# 配置声明需重命名时，把资产拷为带版本号的发布副本（原产物名不破）
$publishAsset = $Asset
if ($acfg.rename_for_publish -and $displayName -ne [System.IO.Path]::GetFileName($Asset)) {
    $publishAsset = Join-Path ([System.IO.Path]::GetDirectoryName($Asset)) $displayName
    Copy-Item -Path $Asset -Destination $publishAsset -Force
    Write-Ok ("发布副本: " + $publishAsset)
}

# 说明文件：notes.dir/template -> auto_fallback 存在即用 -> git log 自动生成
$ncfg = $gh.notes
$notesDir = Join-Path $root $ncfg.dir
$notesPath = $Notes
$findNotes = {
    param($pat)
    if (-not $pat) { return '' }
    $p = Join-Path $notesDir ($pat.Replace('<VER>', $ver))
    if (Test-Path $p) { return $p }
    return ''
}
if (-not $notesPath) { $notesPath = & $findNotes $ncfg.template }
if (-not $notesPath) { $notesPath = & $findNotes $ncfg.auto_fallback }
if (-not $notesPath) {
    $autoPat = if ($ncfg.auto_fallback) { $ncfg.auto_fallback } else { 'release-notes-<VER>.auto.md' }
    $notesPath = Join-Path $notesDir ($autoPat.Replace('<VER>', $ver))
    $title = if ($ncfg.title) { $ncfg.title.Replace('<VER>', $ver) } else { $projName + ' ' + $ver }
    $logLines = (& cmd /c "git -C `"$root`" log --no-merges --oneline -20 2>nul") -join "`n"
    $md = "# $title`n`n自动生成的发布说明（基于 git 提交记录），正式发布前请替换为正式说明。`n`n$logLines`n"
    [System.IO.File]::WriteAllText($notesPath, $md, [System.Text.UTF8Encoding]::new($false))
    Write-Warn ("未找到正式说明，已用 git log 自动生成: " + $notesPath)
}
Write-Ok ("说明文件: " + $notesPath)

# ---- 4) token 预检（仅真实发布时）----
if (-not $dryRun) {
    $token = $env:GH_TOKEN
    if ([string]::IsNullOrWhiteSpace($token)) {
        foreach ($ep in @((Join-Path $root '.env'), (Join-Path $ScriptDir '.env'))) {
            if (Test-Path $ep) {
                $line = Get-Content $ep -Encoding UTF8 | Where-Object { $_ -match '^\s*GH_TOKEN\s*=' } | Select-Object -First 1
                if ($line) { $token = ($line -replace '^\s*GH_TOKEN\s*=\s*', '').Trim().Trim('"', "'"); break }
            }
        }
    }
    if ([string]::IsNullOrWhiteSpace($token)) {
        # git 凭据库兜底（CMD 无 printf，用管道喂 git credential fill）
        try {
            $cred = ('protocol=https','host=github.com','') -join "`n" | & git credential fill 2>$null
            $line = $cred | Where-Object { $_ -match '^password=' } | Select-Object -First 1
            if ($line) { $token = $line.Substring('password='.Length).Trim() }
        } catch {}
    }
    if ([string]::IsNullOrWhiteSpace($token)) {
        Fail "未取到 GitHub 凭据：请设置 GH_TOKEN 环境变量，或在仓库根 .env 写入 GH_TOKEN=...（.env 已被 .gitignore 忽略），或配置 git 凭据库"
    }
    Write-Ok "GitHub 凭据就绪（长度 $($token.Length)，不回显）"
}

# ---- 5) 发布 ----
Write-Step 5 $total ("发布到 GitHub Releases" + $(if ($dryRun) { '（DRY-RUN）' } else { '' }))
if ($env:GH_TAG) { } else { $env:GH_TAG = $ver }
$publishPy = Join-Path $root $gh.publish_py
$configArg = Join-Path $root $gh.config_path
if (-not (Test-Path $publishPy)) { Fail "未找到发布器脚本: $publishPy" }
& $py $publishPy --config $configArg --asset $publishAsset --version $ver --display-name $displayName
if ($LASTEXITCODE -ne 0) { Fail "发布失败（publish-release.py 返回 $LASTEXITCODE）" }

# ---- 6) 收口 ----
Write-Step 6 $total "完成"
Write-Host ""
Write-Host "[完成] 一键发布流程结束" -ForegroundColor Green
Write-Host ("  资产  : " + $publishAsset)
if ($dryRun) {
    Write-Host "  模式  : DRY-RUN（未发布）。清除 GH_DRY_RUN 后重跑即可真正发布。" -ForegroundColor Yellow
} else {
    Write-Host ("  Release: https://github.com/" + $gh.repo + "/releases/tag/" + $ver) -ForegroundColor Cyan
}
exit 0
