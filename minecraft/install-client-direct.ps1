[CmdletBinding()]
param(
  [ValidateSet('SK','Lunar')][string]$Launcher='SK',
  [switch]$Shaders,
  [switch]$PerformanceOnly,
  [switch]$NoProfile,
  [switch]$SelfTest
)
$ErrorActionPreference='Stop'
$game='26.4.1'
$utf8=New-Object System.Text.UTF8Encoding($false)
$generatorUri='https://raw.githubusercontent.com/LoDGG/sh/474532ad2e6f7e2567fd246d8bb45a38f4319f41/minecraft/create-client-pack.ps1'
function Read-Pack([string]$Path) {
  Add-Type -AssemblyName System.IO.Compression
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  $zip=[IO.Compression.ZipFile]::OpenRead($Path)
  try {
    $entry=$zip.GetEntry('modrinth.index.json')
    if (-not $entry) {throw 'Missing modpack manifest'}
    $reader=[IO.StreamReader]::new($entry.Open())
    try {$reader.ReadToEnd() | ConvertFrom-Json} finally {$reader.Dispose()}
  } finally {$zip.Dispose()}
}
function Test-Manifest($Index) {
  $ver=$Index.dependencies.'fabric-loader'
  if ($Index.formatVersion -ne 1 -or $Index.game -ne 'minecraft' -or
      $Index.dependencies.minecraft -ne $game -or $ver -isnot [string] -or
      $ver -notmatch '^[0-9]+[.][0-9]+[.][0-9]+$') {
    throw 'Invalid manifest: Fabric Loader must be ONE version string.'
  }
  $paths=@{}
  if (@($Index.files).Count -lt 1) {throw 'Empty modpack'}
  foreach ($f in $Index.files) {
    if ($f.path -notmatch '^(mods|resourcepacks|shaderpacks)/[^/\\:<>|?*"]+$' -or
        $f.path -match '/[.][.]?$' -or $paths.ContainsKey($f.path)) {throw 'Invalid or duplicate file path'}
    $paths[$f.path]=$true
    if ($f.hashes.sha512 -notmatch '^[0-9a-fA-F]{128}$' -or
        $f.hashes.sha1 -notmatch '^[0-9a-fA-F]{40}$') {throw 'Invalid download hash'}
    $url=[uri]$f.downloads[0]
    if ($url.Scheme -ne 'https' -or $url.Host -ne 'cdn.modrinth.com') {throw 'Unexpected download host'}
  }
}
function Test-FileHashMatch([string]$Path,[string]$Hash) {
  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {return $false}
  return (Get-FileHash -LiteralPath $Path -Algorithm SHA512).Hash -eq $Hash
}
function Test-Instance([string]$Path,$Index) {
  if (-not (Test-Path -LiteralPath $Path -PathType Container)) {return $false}
  $expected=@{}
  foreach ($f in $Index.files) {
    if (-not (Test-FileHashMatch (Join-Path $Path $f.path) $f.hashes.sha512)) {return $false}
    if ($f.path -like 'mods/*') {$expected[[IO.Path]::GetFileName($f.path)]=$true}
  }
  $mods=Join-Path $Path 'mods'
  if (Test-Path -LiteralPath $mods) {
    foreach ($f in (Get-ChildItem -LiteralPath $mods -Filter '*.jar' -File)) {
      if (-not $expected.ContainsKey($f.Name)) {return $false}
    }
  }
  return $true
}
function Install-SKProfile([string]$GameDir,[string]$LoaderVersion,[string]$Flavour,[string]$Temp) {
  # SKloader officially accepts profiles created by the vanilla Fabric installer.
  # Only touch the standard launcher profile file if it already exists and has
  # the expected schema. No guessed Lunar/SK private settings changes.
  $minecraft=Join-Path $env:APPDATA '.minecraft'
  $profilePath=Join-Path $minecraft 'launcher_profiles.json'
  if (-not (Test-Path -LiteralPath $profilePath -PathType Leaf)) {throw 'Standard launcher_profiles.json not found'}
  if (Get-Process -Name 'SKlauncher*','MinecraftLauncher*' -ErrorAction SilentlyContinue) {throw 'Close the launcher before creating a profile'}
  $originalHash=(Get-FileHash -LiteralPath $profilePath -Algorithm SHA256).Hash
  $doc=[IO.File]::ReadAllText($profilePath) | ConvertFrom-Json
  if ($null -eq $doc.profiles -or $doc.profiles -isnot [pscustomobject]) {throw 'Unrecognised launcher profiles structure'}
  $id="fabric-loader-$LoaderVersion-$game"
  $versions=Join-Path $minecraft 'versions'
  $versionDir=Join-Path $versions $id
  $jsonPath=Join-Path $versionDir "$id.json"
  if (Test-Path -LiteralPath $versionDir) {
    if (-not (Test-Path -LiteralPath $jsonPath -PathType Leaf)) {throw 'Existing Fabric version directory is incomplete'}
    $v=[IO.File]::ReadAllText($jsonPath) | ConvertFrom-Json
    if ($v.id -ne $id -or $v.inheritsFrom -ne $game) {throw 'Existing Fabric metadata does not match'}
  } else {
    $bundle=Join-Path $Temp 'fabric-profile.zip'
    $headers=@{'User-Agent'='MinecraftVanillaPlus/1.0'}
    $uri="https://meta.fabricmc.net/v2/versions/loader/$game/$LoaderVersion/profile/zip"
    Invoke-WebRequest -UseBasicParsing -Uri $uri -Headers $headers -OutFile $bundle -TimeoutSec 90
    $draft=Join-Path $Temp 'fabric-profile'
    New-Item -ItemType Directory -Path $draft | Out-Null
    $zip=[IO.Compression.ZipFile]::OpenRead($bundle)
    try {
      $jsonEntry=@($zip.Entries | Where-Object { $_.Name -eq "$id.json" })
      if ($jsonEntry.Count -ne 1) {throw 'Official Fabric profile ZIP has unexpected layout'}
      $reader=[IO.StreamReader]::new($jsonEntry[0].Open())
      try {$vtext=$reader.ReadToEnd()} finally {$reader.Dispose()}
      $v=$vtext | ConvertFrom-Json
      if ($v.id -ne $id -or $v.inheritsFrom -ne $game) {throw 'Official Fabric profile does not match requested version'}
      [IO.File]::WriteAllText((Join-Path $draft "$id.json"),$vtext,$utf8)
      $jarEntry=@($zip.Entries | Where-Object { $_.Name -eq "$id.jar" })
      if ($jarEntry.Count -gt 1) {throw 'Unexpected duplicate profile JAR'}
      if ($jarEntry.Count -eq 1) {
        [IO.Compression.ZipFileExtensions]::ExtractToFile($jarEntry[0],(Join-Path $draft "$id.jar"),$false)
      }
    } finally {$zip.Dispose()}
    New-Item -ItemType Directory -Force -Path $versions | Out-Null
    Move-Item -LiteralPath $draft -Destination $versionDir
  }
  $name="Minecraft Vanilla Plus - $Flavour"
  foreach ($p in $doc.profiles.PSObject.Properties) {
    if ($p.Value.name -eq $name -and $p.Value.gameDir -eq $GameDir -and $p.Value.lastVersionId -eq $id) {
      Write-Host "Existing launcher profile: $name"
      return
    }
  }
  $key=[guid]::NewGuid().ToString('N')
  $date=[DateTime]::UtcNow.ToString('o')
  $profile=[pscustomobject]@{name=$name;type='custom';lastVersionId=$id;gameDir=$GameDir;created=$date;lastUsed=$date;icon='Grass'}
  $doc.profiles | Add-Member -NotePropertyName $key -NotePropertyValue $profile
  $updated=$doc | ConvertTo-Json -Depth 100
  $check=$updated | ConvertFrom-Json
  if ($check.profiles.PSObject.Properties[$key].Value.gameDir -ne $GameDir) {throw 'Profile serialization failed'}
  if ((Get-FileHash -LiteralPath $profilePath -Algorithm SHA256).Hash -ne $originalHash) {throw 'Launcher profile file changed while preparing'}
  $suffix=[guid]::NewGuid().ToString('N')
  $pending="$profilePath.$suffix.tmp"
  $backup="$profilePath.$suffix.bak"
  try {
    [IO.File]::WriteAllText($pending,$updated,$utf8)
    [IO.File]::Replace($pending,$profilePath,$backup)
  } finally {if (Test-Path -LiteralPath $pending) {Remove-Item -LiteralPath $pending -Force}}
  Write-Host "Launcher profile created: $name"
  Write-Host "Open SKlauncher and select this installation. Existing profiles preserved."
}
if ($SelfTest) {
  $fixture=[pscustomobject]@{
    formatVersion=1; game='minecraft'; dependencies=[pscustomobject]@{minecraft=$game;'fabric-loader'='0.20.1'}
    files=@([pscustomobject]@{path='mods/test.jar';hashes=[pscustomobject]@{sha512=('a'*128);sha1=('b'*40)};downloads=@('https://cdn.modrinth.com/data/test.jar')})
  }
  Test-Manifest $fixture
  $fixture.dependencies.'fabric-loader'=@('0.20.1','0.20.0')
  $rejected=$false
  try {Test-Manifest $fixture} catch {$rejected=$true}
  if (-not $rejected) {throw 'Self-test failed: accepted array of loaders'}
  Write-Host 'Self-test passed: single Fabric loader accepted, array rejected.'
  return
}
if ($Shaders -and $PerformanceOnly) {throw 'Choose either Shaders or PerformanceOnly'}
$flavour=if($Shaders){'Shaders'}elseif($PerformanceOnly){'Performance'}else{'Leger'}
$download=Join-Path $env:USERPROFILE 'Downloads'
if (-not (Test-Path -LiteralPath $download)) {$download=$env:USERPROFILE}
$pack=Join-Path $download "Aventure-a-deux-$game-$flavour.mrpack"
$root=Join-Path $env:APPDATA 'MinecraftVanillaPlus'
New-Item -ItemType Directory -Force -Path $root | Out-Null
$temp=Join-Path $root ([guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $temp | Out-Null
try {
  $generator=Join-Path $temp 'generator.ps1'
  Invoke-WebRequest -UseBasicParsing -Uri $generatorUri -OutFile $generator -TimeoutSec 90
  $tokens=$null; $errors=$null
  [void][System.Management.Automation.Language.Parser]::ParseFile($generator,[ref]$tokens,[ref]$errors)
  if ($errors.Count -gt 0) {throw "Generator syntax error: $($errors[0].Message)"}
  & $generator -Shaders:$Shaders -PerformanceOnly:$PerformanceOnly
  $index=Read-Pack $pack
  Test-Manifest $index
  $loaderVersion=$index.dependencies.'fabric-loader'
  Write-Host "Validated: Minecraft $game / Fabric Loader $loaderVersion"
  if ($Launcher -eq 'Lunar') {
    Write-Host "Modpack: $pack"
    Write-Host 'Lunar: Versions > Modpacks. Drag this file into Lunar and install as a separate modpack.'
    try {Start-Process explorer.exe -ArgumentList ('/select,"'+$pack+'"')} catch {Write-Warning 'Open Downloads manually.'}
    return
  }
  # Reuse the already downloaded files if intact; never replace saves, mods
  # added by the user or a different instance.
  $base=Join-Path $root "$game-$flavour"
  $target=$base
  if (Test-Instance $base $index) {
    Write-Host 'Existing verified game directory reused.'
  } else {
    if (Test-Path -LiteralPath $base) {
      $target=Join-Path $root ("$game-$flavour-"+[DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss')+'-'+[guid]::NewGuid().ToString('N').Substring(0,6))
    }
    $stage=Join-Path $temp 'game'
    New-Item -ItemType Directory -Path $stage | Out-Null
    foreach ($f in $index.files) {
      $dest=Join-Path $stage $f.path
      New-Item -ItemType Directory -Force -Path (Split-Path $dest) | Out-Null
      $local=Join-Path $base $f.path
      if (Test-FileHashMatch $local $f.hashes.sha512) {Copy-Item -LiteralPath $local -Destination $dest}
      else {Invoke-WebRequest -UseBasicParsing -Uri $f.downloads[0] -OutFile $dest -TimeoutSec 180}
      if (-not (Test-FileHashMatch $dest $f.hashes.sha512)) {throw "Hash mismatch: $($f.path)"}
      Write-Host "Verified: $($f.path)"
    }
    if (-not (Test-Instance $stage $index)) {throw 'Staged game directory verification failed'}
    [IO.File]::WriteAllText((Join-Path $stage 'pack-manifest.json'),($index | ConvertTo-Json -Depth 20),$utf8)
    Move-Item -LiteralPath $stage -Destination $target
  }
  Write-Host "Game directory: $target"
  Write-Host "Minecraft: $game / Fabric Loader: $loaderVersion"
  try {Set-Clipboard -Value $target} catch {Write-Warning 'Copy game directory manually if necessary.'}
  if (-not $NoProfile) {
    try {Install-SKProfile $target $loaderVersion $flavour $temp; return}
    catch {Write-Warning "Automatic profile not created: $_"}
  }
  Write-Host 'SKlauncher fallback: New installation > Fabric; select the versions above. Paste the game directory and save.'
  Write-Host 'All downloaded files remain available; no reinstall needed.'
} finally {if (Test-Path -LiteralPath $temp) {Remove-Item -LiteralPath $temp -Recurse -Force}}
