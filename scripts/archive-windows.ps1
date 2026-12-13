$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
[IO.Compression.ZipFile]::CreateFromDirectory(
  (Resolve-Path ./dist/Liuli-win32-x64).Path,
  (Join-Path $PWD 'Liuli-windows-x64.zip'),
  [IO.Compression.CompressionLevel]::Optimal,
  $true,
  [Text.Encoding]::UTF8)
