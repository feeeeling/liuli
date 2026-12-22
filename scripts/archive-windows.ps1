$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem

$appDir = (Resolve-Path ./dist/Liuli-win32-x64).Path
$fullZip = Join-Path $PWD 'Liuli-windows-x64.zip'
if (Test-Path -LiteralPath $fullZip) { Remove-Item -LiteralPath $fullZip -Force }

[IO.Compression.ZipFile]::CreateFromDirectory(
  $appDir,
  $fullZip,
  [IO.Compression.CompressionLevel]::Optimal,
  $true,
  [Text.Encoding]::UTF8)

$pkg = Get-Content -LiteralPath (Join-Path $PWD 'desktop/package.json') -Raw | ConvertFrom-Json
$electronVer = [string]$pkg.devDependencies.electron
if ($electronVer -match '^[0-9]+\.[0-9]+\.[0-9]+') {
  $deltaStage = Join-Path ([IO.Path]::GetTempPath()) ("liuli-win-delta-" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
  $deltaRoot = Join-Path $deltaStage 'Liuli-win32-x64-delta'
  New-Item -ItemType Directory -Path $deltaRoot -Force | Out-Null
  try {
    Copy-Item -LiteralPath (Join-Path $appDir 'resources') -Destination (Join-Path $deltaRoot 'resources') -Recurse -Force
    foreach ($doc in @('LICENSE-Liuli.txt', '使用说明.txt')) {
      $docSrc = Join-Path $appDir $doc
      if (Test-Path -LiteralPath $docSrc) {
        Copy-Item -LiteralPath $docSrc -Destination (Join-Path $deltaRoot $doc) -Force
      }
    }
    Set-Content -LiteralPath (Join-Path $deltaRoot 'electron-version.txt') -Value $electronVer -NoNewline -Encoding UTF8
    $deltaZip = Join-Path $PWD "liuli-delta-windows-x64-electron-$electronVer.zip"
    if (Test-Path -LiteralPath $deltaZip) { Remove-Item -LiteralPath $deltaZip -Force }
    [IO.Compression.ZipFile]::CreateFromDirectory(
      $deltaRoot,
      $deltaZip,
      [IO.Compression.CompressionLevel]::Optimal,
      $false,
      [Text.Encoding]::UTF8)
  } finally {
    Remove-Item -LiteralPath $deltaStage -Recurse -Force -ErrorAction SilentlyContinue
  }
}
