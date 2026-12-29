# Builds the two parts of VIbe Together that come from other GPL projects, from their own source at a fixed commit with
# our patches: the body editor (body/) and the VI:MP client (vimp/). Also fetches the two loaders' official releases,
# checked by SHA-256. Everything lands in work\out; needs git, Node, CMake and Visual Studio 2022 or newer (C++).
#   powershell -File tools/build-parts.ps1 [-Work work]
param([string]$Work = 'work')
$ErrorActionPreference = 'Stop'
$env:Path = "$env:SystemRoot\System32;$env:Path"  # Windows' own tar, not Git's
$root = Split-Path -Parent $PSScriptRoot
New-Item -ItemType Directory -Force $Work | Out-Null
$Work = (Resolve-Path $Work).Path
$out = "$Work\out"
New-Item -ItemType Directory -Force $out | Out-Null

$sources = @{
  editor    = 'https://github.com/Modmee/modmee-character-editor', 'adf2ce2b02f45a3603e844e7bc25e98005114464'
  vise      = 'https://github.com/letilav0/VISE', 'refs/tags/v0.5.2'  # the SDK header the editor is built on (ABI 1.6)
  vimp      = 'https://github.com/bcortezf/VI-MP', '6c962b44f683a419cb31d599f465f973ae53bb3c'
  vicehook  = 'https://github.com/ACDevkit/vicehook', 'a204bbbc2bf056a11dd3f5813e0d8736288297d9'  # as that VI:MP names it
}
$loaders = @(
  @('ViceHook-0.37.0-windows-x64.zip', 'https://github.com/0x000NULL/vicehook/releases/download/v0.37.0/ViceHook-0.37.0-windows-x64.zip', '462dfc678114650eea09d7da14a243538deab382b1a9a5778999b6f740312fe6'),
  @('VISE-Runner-Bundle-1.2.1-windows-x64.zip', 'https://github.com/letilav0/VISE/releases/download/v1.2.1/VISE-Runner-Bundle-1.2.1-windows-x64.zip', 'b874dc72a866b4664751e998f58dc87a9cf3fdd95afe233f6984e1f7f20348aa')
)

function Run([string]$what, [scriptblock]$do) {
  # Windows PowerShell takes a program's stderr for an error: only the exit code counts here
  $was = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  $said = & $do 2>&1 | ForEach-Object { "$_" }
  $code = $LASTEXITCODE; $ErrorActionPreference = $was
  if ($code) { $said | Select-Object -Last 40 | Out-Host; throw "$what failed ($code)" }
  Write-Host "$what done"
}
function Get-Source([string]$name) {
  $dir = "$Work\$name"
  if (Test-Path "$dir\.fetched") { return $dir }
  if (Test-Path $dir) { throw "$dir is there but not finished: remove it and start again" }
  $url, $ref = $sources[$name]
  Run "fetch $name" {
    git -c init.defaultBranch=main init -q $dir
    git -C $dir config core.autocrlf false
    git -C $dir fetch -q --depth 1 $url $ref
    if (!$LASTEXITCODE) { git -C $dir checkout -q FETCH_HEAD }
  }
  if ($name -eq 'editor') {
    Run 'patch the editor' { git -C $dir apply --unidiff-zero --whitespace=nowarn "$root\body\modmee.patch" }
    Copy-Item "$root\body\vibe_ext.inc" "$dir\source\src\"
    Run 'reword the editor' { node "$root\tools\neutral.mjs" fix "$dir\source" "$dir\plugins" "$dir\NOTICE.md" "$dir\NOTICE-Z-ROX.md" "$dir\NOTICE-wardrobe.md" }
  }
  if ($name -eq 'vimp') {
    Run 'patch VI:MP' { git -C $dir apply --whitespace=nowarn "$root\vimp\vimp-vibe.patch" }
    Copy-Item "$root\vimp\vimp_vibe.inc" "$dir\client\"
    Run 'reword VI:MP' { node "$root\tools\neutral.mjs" fix "$dir\server\src\prelude.lua" "$dir\server\src\prelude_compat.lua" "$dir\client" "$dir\THIRD_PARTY.md" }
  }
  New-Item "$dir\.fetched" | Out-Null
  return $dir
}

# The loaders, as their authors publish them
foreach ($l in $loaders) {
  $to = "$Work\$($l[0])"
  if (!(Test-Path $to)) {
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest $l[1] -OutFile "$to.part" -UseBasicParsing
    Move-Item "$to.part" $to
  }
  if ((Get-FileHash $to -Algorithm SHA256).Hash.ToLower() -ne $l[2]) { throw "$($l[0]): wrong SHA-256" }
  Write-Host "$($l[0]) checked"
}

# The body editor. /d1trimfile: no folder of the PC that built it in the DLL.
$editor = Get-Source editor
$vise = Get-Source vise
Run 'configure the editor' { cmake -S "$editor\source" -B "$Work\b-editor" -A x64 "-DVISE_SDK=$vise/sdk/include" "-DCMAKE_CXX_FLAGS=/DWIN32 /D_WINDOWS /EHsc /d1trimfile:$editor" }
Run 'build the editor' { cmake --build "$Work\b-editor" --config Release -- '-m' '-v:m' '-nologo' }

# VI:MP's client, against the ViceHook its own release is built with
$vimp = Get-Source vimp
$vh = Get-Source vicehook
if (!(Test-Path "$vh\.patched")) {
  foreach ($p in Get-ChildItem "$vimp\third_party\vicehook-patches\*.patch" | Sort-Object Name) {
    Run "patch $($p.Name)" { git -C $vh apply --whitespace=nowarn $p.FullName }
  }
  New-Item "$vh\.patched" | Out-Null
}
Run 'fetch the voice library' { & "$vimp\tools\fetch-opus.ps1"; $global:LASTEXITCODE = 0 }
Run 'configure ViceHook' { cmake -S $vh -B "$Work\b-vicehook" -A x64 }
Run 'build ViceHook' { cmake --build "$Work\b-vicehook" --config Release --target ViceHook -- '-m' '-v:m' '-nologo' }
New-Item -ItemType Directory -Force "$vh\build\Release" | Out-Null
Copy-Item "$Work\b-vicehook\Release\ViceHook.lib" "$vh\build\Release\"
Run 'configure VI:MP' { cmake -S "$vimp\client" -B "$Work\b-vimp" -A x64 "-DVICEHOOK_DIR=$vh" "-DCMAKE_C_FLAGS=/DWIN32 /D_WINDOWS /d1trimfile:$vimp" "-DCMAKE_CXX_FLAGS=/DWIN32 /D_WINDOWS /EHsc /d1trimfile:$vimp" }
Run 'build VI:MP' { cmake --build "$Work\b-vimp" --config Release --target vimp -- '-m' '-v:m' '-nologo' }

New-Item -ItemType Directory -Force "$out\editor\modmee_core", "$out\vimp" | Out-Null
Copy-Item "$Work\b-editor\Release\modmee.asi", "$editor\plugins\*" "$out\editor\"
Copy-Item "$Work\b-editor\Release\modmee_core.dll" "$out\editor\modmee_core\"
Copy-Item "$Work\b-vimp\Release\vimp.asi" "$out\vimp\"
# The client's own settings, with no server until the app asks for one
$ini = [IO.File]::ReadAllText("$vimp\client\vimp.ini.example")
$none = $ini -replace '(?m)^server=127\.0\.0\.1:7788', 'server=none'
if ($none -eq $ini) { throw 'vimp.ini.example has no server line to change' }
[IO.File]::WriteAllText("$out\vimp\vimp.ini", $none)
Run 'reword the settings' { node "$root\tools\neutral.mjs" fix "$out" }
Write-Host "parts are in $out"
