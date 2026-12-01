# Compile the native embedded host in CI against the same public MiniBlink header as the verified DLL.
param(
  [Parameter(Mandatory)][string]$EngineSource,
  [Parameter(Mandatory)][string]$EngineArtifact,
  [Parameter(Mandatory)][string]$Destination
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$engine = (Resolve-Path -LiteralPath $EngineSource).Path
$artifact = (Resolve-Path -LiteralPath $EngineArtifact).Path
$expected = '191f82c33fc0ff9ddaeedab90e6406a54a8e76c6'
$revision = & git -C $engine rev-parse HEAD
if ($LASTEXITCODE -ne 0 -or $revision -cne $expected) { throw 'Wrong MiniBlink header revision' }
$receipt = Get-Content -LiteralPath (Join-Path $artifact 'source-build.json') -Raw | ConvertFrom-Json
$dll = Get-Item -LiteralPath (Join-Path $artifact 'mb132_x64.dll')
if ($receipt.source -cne $expected -or $receipt.ci_commit -cne 'd740bee807a581f80ab85704aa038f3f40d39f98' -or
    $receipt.file -cne $dll.Name -or $receipt.bytes -ne $dll.Length -or
    $receipt.sha256 -ne (Get-FileHash -LiteralPath $dll.FullName -Algorithm SHA256).Hash) {
  throw 'MiniBlink DLL does not match the verified Windows build receipt'
}
$dist = (New-Item -ItemType Directory -Path $Destination -Force).FullName
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
$vcvars = & $vswhere -latest -products '*' -find 'VC/Auxiliary/Build/vcvars64.bat' | Select-Object -First 1
if (-not $vcvars) { throw 'MSVC is not installed' }
$hostExe = Join-Path $dist 'jisu-miniblink-host.exe'
$temp = (New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ("mbhost-" + [guid]::NewGuid().ToString('N')))).FullName
try {
  $batch = Join-Path $temp 'compile.cmd'
  Set-Content -LiteralPath $batch -Encoding ascii -Value @(
    '@echo off', ('call "{0}" >nul' -f $vcvars), 'if errorlevel 1 exit /b 1',
    ('cd /d "{0}"' -f $temp),
    ('cl /nologo /std:c++20 /utf-8 /EHsc /MT /O2 /DNOMINMAX /DWIN32_LEAN_AND_MEAN /DUNICODE /D_UNICODE /I"{0}\src" /I"{1}" "{0}\src\miniblink_engine.cpp" "{0}\tests\miniblink-host.cpp" /Fe"{2}" /link /SUBSYSTEM:WINDOWS user32.lib gdi32.lib comctl32.lib shell32.lib ole32.lib uuid.lib winhttp.lib' -f $root,$engine,$hostExe)
  )
  cmd.exe /d /c call $batch
  if ($LASTEXITCODE -ne 0) { throw "MiniBlink embedded host failed to compile: $LASTEXITCODE" }
} finally {
  Remove-Item -LiteralPath $temp -Recurse -Force
}
Copy-Item -LiteralPath $dll.FullName,(Join-Path $artifact 'source-build.json') -Destination $dist
Copy-Item -LiteralPath (Join-Path $engine 'LICENSE') -Destination (Join-Path $dist 'MiniBlink-LICENSE.txt')
$commit = & git -C $root rev-parse HEAD
if ($LASTEXITCODE -ne 0) { throw 'Could not determine host source revision' }
$files = foreach ($name in 'jisu-miniblink-host.exe','mb132_x64.dll') {
  $item = Get-Item -LiteralPath (Join-Path $dist $name)
  [ordered]@{ name = $name; path = $item.FullName; bytes = $item.Length; sha256 = (Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash }
}
[ordered]@{ commit = $commit; engine_source = $expected; engine_run = 46390998676; files = @($files) } |
  ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $dist 'host-build.json') -Encoding utf8
