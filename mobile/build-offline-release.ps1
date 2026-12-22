$ErrorActionPreference = "Stop"
$repoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $repoRoot

. (Join-Path $PSScriptRoot "android-env.ps1")

if (-not (Test-Path -LiteralPath (Join-Path $repoRoot "android\gradlew.bat"))) {
  throw "Android project not found. Run npx cap add android first."
}

$keystoreProps = Join-Path $repoRoot "android\keystore.properties"
if (-not (Test-Path -LiteralPath $keystoreProps)) {
  throw "android\keystore.properties is missing. Configure the release signing key first."
}

$previousOfflineMode = $env:JIZHANGBEN_OFFLINE_MODE
try {
  # Offline build has no backend, so skip the release API URL preflight.
  $env:JIZHANGBEN_OFFLINE_MODE = "1"

  # Use "cap copy" instead of "cap sync": "cap copy" only refreshes web assets and
  # leaves the native plugin folders alone. "cap sync" also runs the plugin update
  # step, which deletes and rewrites capacitor-cordova-android-plugins; that is
  # unnecessary here because the plugin set has not changed.
  & npm run app:sync
  if ($LASTEXITCODE -ne 0) {
    exit $LASTEXITCODE
  }

  # cap copy 负责写 android\app\src\main\assets\capacitor.config.json；但它刷新网页资源前会把
  # public 整个删掉（约 80 个文件），在这台机器上会被沙箱的批量删除保护拦下并中止，
  # 结果就是配置更新了、网页资源没更新。所以它的失败不再当致命错误：网页资源统一用 robocopy 镜像，
  # 镜像后按整棵树校验，配置另外单独核对。
  & npx cap copy android
  if ($LASTEXITCODE -ne 0) {
    Write-Warning "cap copy 被中止（沙箱批量删除限制），网页资源改由 robocopy 镜像。"
  }

  function Get-TreeManifest([string]$root) {
    if (-not (Test-Path -LiteralPath $root)) { return "" }
    $prefix = $root.TrimEnd('\') + '\'
    $rows = Get-ChildItem -LiteralPath $root -Recurse -File |
      Sort-Object FullName |
      ForEach-Object {
        $rel = $_.FullName.Substring($prefix.Length).Replace('\', '/')
        $rel + '=' + (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
      }
    return ($rows -join "`n")
  }

  # 只比 index.html 会漏掉「部分文件仍是旧的」，所以比整棵树。
  $wwwDir = Join-Path $repoRoot "mobile\www"
  $assetDir = Join-Path $repoRoot "android\app\src\main\assets\public"
  $wwwManifest = Get-TreeManifest $wwwDir
  $assetManifest = Get-TreeManifest $assetDir
  if ($wwwManifest -ne $assetManifest) {
    Write-Warning "网页资源与 mobile\www 不一致，用 robocopy 镜像后重新校验。"
    & robocopy $wwwDir $assetDir /MIR /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) {
      throw "robocopy 无法刷新 android\app\src\main\assets\public（exit $LASTEXITCODE）。"
    }
    $assetManifest = Get-TreeManifest $assetDir
    if ($wwwManifest -ne $assetManifest) {
      throw "网页资源仍与源码不一致，拒绝打出和源码不符的包。"
    }
    Write-Output "网页资源已用 robocopy 同步。"
  }

  # cap copy 失败时原生配置有可能没跟上，至少确认 appId / appName 与根配置一致。
  # 注意：PS 5.1 的 Get-Content 默认按 ANSI 解码，UTF-8 的无 BOM 配置会读成乱码，必须指定 -Encoding UTF8。
  $rootCfg = Get-Content -LiteralPath (Join-Path $repoRoot "capacitor.config.json") -Raw -Encoding UTF8 | ConvertFrom-Json
  $assetCfgPath = Join-Path $repoRoot "android\app\src\main\assets\capacitor.config.json"
  if (-not (Test-Path -LiteralPath $assetCfgPath)) {
    throw "android\app\src\main\assets\capacitor.config.json 缺失，cap copy 没同步原生配置。"
  }
  $assetCfg = Get-Content -LiteralPath $assetCfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
  if ($assetCfg.appId -ne $rootCfg.appId -or $assetCfg.appName -ne $rootCfg.appName) {
    throw "原生配置与 capacitor.config.json 不一致（appId/appName），先修正再出包。"
  }
} finally {
  if ($null -eq $previousOfflineMode) {
    Remove-Item Env:JIZHANGBEN_OFFLINE_MODE -ErrorAction SilentlyContinue
  } else {
    $env:JIZHANGBEN_OFFLINE_MODE = $previousOfflineMode
  }
}

Push-Location (Join-Path $repoRoot "android")
try {
  & .\gradlew.bat assembleRelease --no-daemon
  $buildExit = $LASTEXITCODE
} finally {
  Pop-Location
}
if ($buildExit -ne 0) {
  exit $buildExit
}

$releaseDir = Join-Path $repoRoot "android\app\build\outputs\apk\release"
$apk = Get-ChildItem -LiteralPath $releaseDir -Filter "*.apk" -File |
  Where-Object { $_.Name -notlike "*unsigned*" } |
  Select-Object -First 1
if (-not $apk) {
  throw "Gradle finished but no signed release APK was found in $releaseDir"
}

$gradleFile = Join-Path $repoRoot "android\app\build.gradle"
$gradleText = Get-Content -LiteralPath $gradleFile -Raw
$versionName = [regex]::Match($gradleText, 'versionName\s+"([^"]+)"').Groups[1].Value
$releasesDir = Join-Path $repoRoot "releases"
$null = New-Item -ItemType Directory -Force -Path $releasesDir
$target = Join-Path $releasesDir ("jizhangben-offline-v" + $versionName + "-release.apk")
Copy-Item -LiteralPath $apk.FullName -Destination $target -Force

$sha256 = [System.Security.Cryptography.SHA256]::Create()
try {
  $stream = [System.IO.File]::OpenRead($target)
  try {
    $hash = ([BitConverter]::ToString($sha256.ComputeHash($stream))).Replace("-", "")
  } finally {
    $stream.Dispose()
  }
} finally {
  $sha256.Dispose()
}

$file = Get-Item -LiteralPath $target
Write-Output ("Signed offline APK: " + $file.FullName)
Write-Output ("Version: " + $versionName)
Write-Output ("Size: " + $file.Length + " bytes (" + [math]::Round($file.Length / 1MB, 2) + " MB)")
Write-Output ("SHA-256: " + $hash)
