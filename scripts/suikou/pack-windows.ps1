# 隨口 Windows 版：打包、簽更新說明，要的話上傳到 GitHub（docs/dictation.md §13）
#   powershell -ExecutionPolicy Bypass -File scripts/suikou/pack-windows.ps1 -Whisper build\whisper-x64 [-Arch x64] [-Publish]
# - 版本號讀 scripts/suikou/VERSION（同 Mac）；安裝的 id 是 SuikouApp（pack.ps1）
# - 更新金鑰的私鑰從這台的認證管理員讀（update-key-store.ps1），只放在這次執行的環境變數，打包完就清掉
# - 不加 -Publish：只打包到 dist\suikou-win-<架構>，驗過簽章後列出要上傳的檔案
# - 加 -Publish：上傳到 chung223/Suikou 的 suikou-v<版本>（要使用者同意才加）
#     Mac 已經發了同一版（scripts/suikou/release.sh 建的 Release）→ 檔案加進去，不動「最新版」
#     還沒有 → 建 Windows 自己的 Release，--latest=false（Mac 的 Sparkle 只看「最新版」裡的 appcast.xml）
#   Mac 的 release.sh 遇到標籤已經存在會停下來：同一版要 Mac 先發、Windows 再加
param(
    [Parameter(Mandatory)][string]$Whisper,
    [ValidateSet('x64', 'arm64')][string]$Arch = 'x64',
    [switch]$Publish
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$version = (Get-Content (Join-Path $root 'scripts\suikou\VERSION') -Raw).Trim()
$repo = 'chung223/Suikou'
$tag = "suikou-v$version"
$out = Join-Path $root "dist\suikou-win-$Arch"
Write-Host "隨口 Windows $version（$Arch）→ $out"

. (Join-Path $PSScriptRoot 'update-key-store.ps1')
$env:SHIYIN_UPDATE_KEY = Get-SuikouUpdateKey
try {
    & (Join-Path $root 'scripts\windows\pack.ps1') -Version $version -Arch $Arch -Whisper $Whisper -Out $out
}
finally {
    Remove-Item Env:SHIYIN_UPDATE_KEY -ErrorAction SilentlyContinue
}

# 用 app 裡的公鑰（Brand.cs 的 UpdatePublicKey）驗一次：私鑰和公鑰對不上，裝好的隨口會拒絕這個更新
$manifest = Join-Path $out "shiyin-update-win-$Arch.json"
if (-not (Test-Path "$manifest.sig")) { throw '更新說明沒有簽章' }
$brand = Get-Content (Join-Path $root 'windows\src\Shiyin.Core\Suikou\Brand.cs') -Raw
$publicKey = [regex]::Match($brand, '-----BEGIN PUBLIC KEY-----[\s\S]*?-----END PUBLIC KEY-----').Value -replace '(?m)^\s+', ''
$publicFile = Join-Path ([System.IO.Path]::GetTempPath()) 'suikou-update-public.pem'
Set-Content -Path $publicFile -Value $publicKey -Encoding ascii
dotnet run (Join-Path $root 'scripts\windows\update-key.cs') -- verify $manifest $publicFile
if ($LASTEXITCODE -ne 0) { throw '簽章和 app 裡的公鑰對不上' }

$files = @(Get-ChildItem $out -File | ForEach-Object { $_.FullName })
Write-Host '要上傳的檔案：'
$files | ForEach-Object { Write-Host "  $(Split-Path -Leaf $_)" }
if (-not $Publish) { Write-Host "沒有加 -Publish，沒有上傳（標籤 $tag）"; exit 0 }

gh release view $tag --repo $repo *> $null
if ($LASTEXITCODE -eq 0) {
    gh release upload $tag --repo $repo --clobber @files
    if ($LASTEXITCODE -ne 0) { throw 'gh release upload 失敗' }
    Write-Host "已加進 $repo 的 $tag（沒有動「最新版」）"
} else {
    $notes = Join-Path $root "docs\suikou-releases\$version.md"
    if (-not (Test-Path $notes)) { throw "沒有更新說明 $notes" }
    gh release create $tag --repo $repo --title "隨口 $version" --notes-file $notes --latest=false @files
    if ($LASTEXITCODE -ne 0) { throw 'gh release create 失敗' }
    Write-Host "已建 $repo 的 $tag（Windows 自己的，不是最新版）"
}
