# Windows CI entrypoint for the pinned MiniBlink 132 x64 DLL, not the MiniElectron executable.
param(
    [Parameter(Mandatory)][string]$Source,
    [Parameter(Mandatory)][string]$NasmRules,
    [Parameter(Mandatory)][string]$LogDirectory
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path -LiteralPath $Source).Path
$rules = (Resolve-Path -LiteralPath $NasmRules).Path
$logs = (New-Item -ItemType Directory -Path $LogDirectory -Force).FullName
$solution = Join-Path $root 'build/miniblink132.sln'
$sourcePatch = Join-Path $PSScriptRoot 'miniblink-patches/0001-script-frame-lifetime.patch'
& git -C $root apply $sourcePatch
if ($LASTEXITCODE -ne 0) { throw 'MiniBlink script frame patch could not be applied' }
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
$vs = & $vswhere -latest -products '*' -requires Microsoft.Component.MSBuild -property installationPath | Select-Object -First 1
if (-not $vs) { throw 'MSBuild not found' }
$msbuild = Join-Path $vs 'MSBuild/Current/Bin/amd64/MSBuild.exe'
$llvm = @((Join-Path $vs 'VC/Tools/Llvm/x64'), (Join-Path $env:ProgramFiles 'LLVM')) | Where-Object { Test-Path (Join-Path $_ 'bin/clang-cl.exe') } | Select-Object -First 1
if (-not $llvm) { throw 'ClangCL not found' }
$llvmVersion = Get-ChildItem -LiteralPath (Join-Path $llvm 'lib/clang') -Directory | Where-Object { $_.Name -match '^\d+(\.\d+)*$' } | Sort-Object { [version]($_.Name -replace '^(\d+)$','$1.0') } -Descending | Select-Object -First 1 -ExpandProperty Name
if (-not $llvmVersion) { throw "Clang resource directory not found under $llvm" }
$nasm = Get-Command nasm.exe -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source
if (-not $nasm) {
    choco install nasm -y --no-progress
    if ($LASTEXITCODE -ne 0) { throw 'NASM install failed' }
    $nasm = @((Join-Path $env:ProgramFiles 'NASM/nasm.exe'), (Join-Path ${env:ProgramFiles(x86)} 'NASM/nasm.exe')) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
}
if (-not $nasm) { throw 'NASM not found' }
$nasmDir = Split-Path -Parent $nasm

# The upstream project points at a VS2015-era system path. Use the pinned rules in the job workspace instead.
$util = Join-Path $root 'build/util/util.vcxproj'
$xml = [IO.File]::ReadAllText($util)
foreach ($ext in 'props','targets') {
    $old = '$(ProgramFiles) (x86)\MSBuild\Microsoft.Cpp\v4.0\V140\BuildCustomizations\nasm.' + $ext
    if (-not $xml.Contains($old)) { throw "Upstream NASM import changed: $ext" }
    $xml = $xml.Replace($old, '$(JisuNasmRules)\nasm.' + $ext)
}
[IO.File]::WriteAllText($util,$xml)

# LLVM 19/20's Windows intrin.h declares _xend, conflicting with rtmintrin.h.
# This Skia target-selection header needs SSE/AVX intrinsics, not RTM.
$skOpts = Join-Path $root 'third_party/skia/src/opts/SkOpts_SetTarget.h'
$skText = [IO.File]::ReadAllText($skOpts)
$include = '#include <immintrin.h>'
if (($skText.Split("`n") | Where-Object { $_.Trim() -eq $include } | Measure-Object).Count -ne 1) { throw 'Upstream Skia intrinsic include changed' }
$skText = $skText.Replace($include, @'
#if __clang_major__ == 19 || __clang_major__ == 20
#pragma push_macro("__RTMINTRIN_H")
#ifndef __RTMINTRIN_H
#define __RTMINTRIN_H
#endif
#endif
#include <immintrin.h>
#if __clang_major__ == 19 || __clang_major__ == 20
#pragma pop_macro("__RTMINTRIN_H")
#endif
'@)
[IO.File]::WriteAllText($skOpts,$skText)

# This header declares std::optional<std::string> and needs the complete type.
$dwrite = Join-Path $root 'ui/gfx/win/direct_write.h'
$dwriteText = [IO.File]::ReadAllText($dwrite)
if (-not $dwriteText.Contains('#include <string_view>')) { throw 'Upstream DirectWrite includes changed' }
if (-not $dwriteText.Contains('#include <string>')) {
    [IO.File]::WriteAllText($dwrite, $dwriteText.Replace('#include <string_view>', "#include <string>`n#include <string_view>"))
}

# Use the bundled V8 Windows x64 stack scanner, as upstream V8 does.
# The MiniBlink project instead feeds an AT&T assembly block to clang-cl.
$v8 = Join-Path $root 'build/v8/v8_1.vcxproj'
$v8Text = [IO.File]::ReadAllText($v8)
$stack = '..\..\v8\src\heap\base\asm\x64\push_registers_asm_x64.cc'
$stackItem = '<ClCompile Include="' + $stack + '" />'
$masmStack = '..\..\v8\src\heap\base\asm\x64\push_registers_masm.asm'
if (-not $v8Text.Contains($stackItem) -or -not (Test-Path -LiteralPath (Join-Path (Split-Path -Parent $v8) $masmStack))) { throw 'Upstream V8 stack scanner layout changed' }
$v8Text = $v8Text.Replace($stackItem, @'
<ClCompile Include="..\..\v8\src\heap\base\asm\x64\push_registers_asm_x64.cc" Condition="'$(Platform)' != 'x64'" />
    <MASM Include="..\..\v8\src\heap\base\asm\x64\push_registers_masm.asm" Condition="'$(Platform)' == 'x64'" />
'@)
foreach ($extension in @{ ExtensionSettings = 'props'; ExtensionTargets = 'targets' }.GetEnumerator()) {
    $label = '<ImportGroup Label="' + $extension.Key + '">'
    if (-not $v8Text.Contains($label)) { throw "Upstream V8 project import group changed: $($extension.Key)" }
    $import = '<Import Project="$(VCTargetsPath)\BuildCustomizations\masm.' + $extension.Value + '" Condition="&apos;$(Platform)&apos; == &apos;x64&apos;" />'
    $v8Text = $v8Text.Replace($label, "$label`n    $import")
}
[IO.File]::WriteAllText($v8, $v8Text)

# Supply libwebp's generated Windows config, which upstream does not track.
$webp = Join-Path $root 'third_party/libwebp/src/src/webp/config.h'
if (-not (Test-Path -LiteralPath $webp)) {
    [IO.File]::WriteAllText($webp, @'
#ifndef WEBP_CONFIG_H_
#define WEBP_CONFIG_H_
#define HAVE_BUILTIN_BSWAP16 1
#define HAVE_BUILTIN_BSWAP32 1
#define HAVE_BUILTIN_BSWAP64 1
#define HAVE_INTTYPES_H 1
#define HAVE_MEMORY_H 1
#define HAVE_STDINT_H 1
#define HAVE_STDLIB_H 1
#define HAVE_STRING_H 1
#define HAVE_SYS_STAT_H 1
#define HAVE_SYS_TYPES_H 1
#define STDC_HEADERS 1
#define WEBP_HAVE_JPEG 1
#define WEBP_HAVE_PNG 1
#endif
'@)
}

# Strip references to project files absent from upstream before MSBuild reads the solution.
# They are unrelated to the DLL (e.g. the sample WebDriver executable), not skipped compilation errors.
$sln = [IO.File]::ReadAllText($solution)
$absent = @([regex]::Matches($sln, '(?m)^Project\("[^"\r\n]+"\) = "[^"]+", "([^"\r\n]+\.vcxproj)", "(\{[^}]+\})"\r?$') | Where-Object {
    -not (Test-Path -LiteralPath (Join-Path (Split-Path -Parent $solution) $_.Groups[1].Value))
})
foreach ($m in $absent) {
    $id = [regex]::Escape($m.Groups[2].Value)
    $sln = [regex]::Replace($sln, '(?ms)^' + [regex]::Escape($m.Value.TrimEnd("`r")) + '\r?\n.*?^EndProject\r?\n','')
    $sln = [regex]::Replace($sln, '(?m)^\s*' + $id + '[^\r\n]*\r?\n','')
}
[IO.File]::WriteAllText($solution,$sln)

# MSBuild uses linker paths rather than project references for several of these libraries.
# Explicitly build those targets before the DLL and omit the old GUI sample and MiniElectron.
$targets = 'skia;blink\chromium;util\icu;util\harfbuzz;util\util;util\openssl;v8\v8_1;v8\v8_2;v8\v8_3;v8\v8_gen_x64_1;v8\v8_gen_x64_2;v8\v8_gen_x64_3;v8\v8_gin;blink\gen_1;blink\mb_platform;blink\miniblink132;maindll'
& $msbuild $solution "/t:$targets" /p:Configuration=Release /p:Platform=x64 /p:PreferredToolArchitecture=x64 /p:WindowsTargetPlatformVersion=10.0 "/p:LLVMInstallDir=$llvm" "/p:LLVMToolsVersion=$llvmVersion" "/p:JisuNasmRules=$rules" "/p:NasmPath=$nasmDir" /m /v:minimal "/bl:$logs/build.binlog" "/flp:logfile=$logs/build-errors.log;errorsonly"
$buildExit = $LASTEXITCODE
if ($buildExit -ne 0) {
    $summary = Join-Path $logs 'build-errors.log'
    if (Test-Path -LiteralPath $summary) { Get-Content -LiteralPath $summary -Tail 30 }
    throw "MiniBlink MSBuild failed: $buildExit"
}
$dll = Get-Item -LiteralPath (Join-Path $root 'out/win_Release_x64/mb132_x64.dll')
[ordered]@{ source = (git -C $root rev-parse HEAD); source_patch_sha256 = (Get-FileHash -LiteralPath $sourcePatch).Hash; ci_commit = $env:GITHUB_SHA; build_path = $dll.FullName; file = $dll.Name; bytes = $dll.Length; sha256 = (Get-FileHash -LiteralPath $dll.FullName).Hash } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $dll.DirectoryName 'source-build.json')
