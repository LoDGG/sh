param([switch]$Shaders, [switch]$PerformanceOnly)
if ($Shaders -and $PerformanceOnly) { throw 'Choose either -Shaders or -PerformanceOnly.' }
$ErrorActionPreference = 'Stop'
$Game = '26.4.1'
$Api = 'https://api.modrinth.com/v2'
$Headers = @{'User-Agent'='LoDGG-sh-minecraft/1.0 (github.com/LoDGG/sh)'}
$Selected = @{}
$Files = @{}
function Get-Json([string]$Uri) {
  (Invoke-WebRequest -UseBasicParsing -Uri $Uri -Headers $Headers -TimeoutSec 60).Content | ConvertFrom-Json
}
function Find-Version([string]$Project,[string]$Loader) {
  foreach ($g in @($Game,'26.4')) {
    $qg = [uri]::EscapeDataString(('["'+$g+'"]'))
    $ql = [uri]::EscapeDataString(('["'+$Loader+'"]'))
    $versions = @(Get-Json "$Api/project/$Project/version?loaders=$ql&game_versions=$qg") | ForEach-Object { $_ }
    $v = $versions | Where-Object { $_.version_type -eq 'release' } | Sort-Object date_published -Descending | Select-Object -First 1
    if ($v) { return $v }
  }
  throw "No compatible release for $Project / $Loader"
}
function Add-Version($V,[string]$Loader,[string]$Folder) {
  if (@($V).Count -ne 1 -or @($V.id).Count -ne 1 -or @($V.project_id).Count -ne 1) { throw "Expected one version object" }
  $id = [string]$V.project_id
  if ($Selected.ContainsKey($id)) {
    if ($Selected[$id] -ne $V.id) { throw "Incompatible dependency versions for $id" }
    return
  }
  if ($V.loaders -notcontains $Loader -or (($V.game_versions -notcontains $Game) -and ($V.game_versions -notcontains '26.4'))) {
    throw "Unsupported dependency $($V.name)"
  }
  $ext = if ($Folder -eq 'mods') { '.jar' } else { '.zip' }
  $candidates = @($V.files | Where-Object { $_.filename.EndsWith($ext,[StringComparison]::OrdinalIgnoreCase) })
  $file = $candidates | Where-Object primary | Select-Object -First 1
  if (-not $file -and $candidates.Count -eq 1) { $file = $candidates[0] }
  if (-not $file) { throw "No unambiguous file for $($V.name)" }
  if (([uri]$file.url).Scheme -ne 'https' -or ([uri]$file.url).Host -ne 'cdn.modrinth.com') { throw 'Unexpected download host' }
  $fn = $file.filename
  if ([IO.Path]::GetFileName($fn) -ne $fn -or $fn -match '[/\\]') { throw 'Unsafe filename' }
  $path = "$Folder/$fn"
  if ($Files.ContainsKey($path)) { throw "Duplicate file: $path" }
  if (-not $file.hashes.sha1 -or -not $file.hashes.sha512) { throw "Missing hashes: $fn" }
  $Selected[$id] = $V.id
  $Files[$path] = @{
    path=$path; hashes=@{sha1=$file.hashes.sha1;sha512=$file.hashes.sha512}
    downloads=@($file.url); fileSize=[long]$file.size
    env=@{client='required';server='unsupported'}
  }
  foreach ($d in @($V.dependencies | Where-Object { $_.dependency_type -eq 'required' })) {
    # Required dependencies of Fabric mods are Fabric mods. Resource packs
    # or shaders may depend on Fabric mods as well.
    if ($d.version_id) {
      $dep = Get-Json "$Api/version/$($d.version_id)"
      if ($dep.loaders -contains 'fabric') { Add-Version $dep 'fabric' 'mods' }
      elseif ($dep.loaders -contains 'minecraft') { Add-Version $dep 'minecraft' 'resourcepacks' }
      elseif ($dep.loaders -contains 'iris') { Add-Version $dep 'iris' 'shaderpacks' }
      else { throw "Unsupported dependency: $($dep.name)" }
    } elseif ($d.project_id) {
      if ($Selected.ContainsKey([string]$d.project_id)) { continue }
      Add-Version (Find-Version $d.project_id 'fabric') 'fabric' 'mods'
    } else { throw "External dependency for $($V.name) needs manual review" }
  }
  Write-Host "Included: $($V.name)"
}
function Add-Project([string]$Slug,[string]$Loader,[string]$Folder) {
  $project = Get-Json "$Api/project/$Slug"
  if ($Selected.ContainsKey([string]$project.id)) { return }
  Add-Version (Find-Version $Slug $Loader) $Loader $Folder
}
function Optional-Group([string]$Name,[scriptblock]$Action) {
  $oldS = $Selected.Clone(); $oldF = $Files.Clone()
  try { & $Action }
  catch {
    $Selected.Clear(); foreach($k in $oldS.Keys){$Selected[$k]=$oldS[$k]}
    $Files.Clear(); foreach($k in $oldF.Keys){$Files[$k]=$oldF[$k]}
    Write-Warning "$Name omitted: $_"
  }
}
# Separate new Fabric modpack, not a modification of an existing installation.
# Resolve Iris first so its explicitly pinned Sodium dependency takes precedence.
if ($Shaders) {
  Optional-Group 'Complementary Reimagined' {
    Add-Project 'iris' 'fabric' 'mods'
    Add-Project 'complementary-reimagined' 'iris' 'shaderpacks'
  }
}
Add-Project 'sodium' 'fabric' 'mods'
Optional-Group 'EntityCulling' {
  Add-Project 'entityculling' 'fabric' 'mods'
}
Optional-Group 'FerriteCore' {
  Add-Project 'ferrite-core' 'fabric' 'mods'
}
Optional-Group 'ImmediatelyFast' {
  Add-Project 'immediatelyfast' 'fabric' 'mods'
}
if (-not $PerformanceOnly) {
  Optional-Group 'Fresh Animations' {
    Add-Project 'fabric-api' 'fabric' 'mods'
    Add-Project 'entity-model-features' 'fabric' 'mods'
    Add-Project 'entitytexturefeatures' 'fabric' 'mods'
    Add-Project 'fresh-animations' 'minecraft' 'resourcepacks'
  }
  Optional-Group 'AmbientSounds' {
    Add-Project 'ambientsounds' 'fabric' 'mods'
  }
}
$loader = @(Get-Json "https://meta.fabricmc.net/v2/versions/loader/$Game") | ForEach-Object { $_ } | Where-Object { $_.loader.stable -eq $true } | Select-Object -First 1
if (@($loader.loader.version).Count -ne 1 -or [string]$loader.loader.version -notmatch '^[0-9]+\.[0-9]+\.[0-9]+
if (-not $loader) { throw 'No stable Fabric loader found' }
$flavour = if ($Shaders) { 'Shaders' } elseif ($PerformanceOnly) { 'Performance' } else { 'Leger' }
$index = @{
  formatVersion=1; game='minecraft'; versionId="$Game-$flavour-4"
  name="Minecraft Vanilla Plus - $flavour"; summary='Client Fabric, immersion et performances'
  files=@($Files.Values | Sort-Object path)
  dependencies=@{minecraft=$Game;'fabric-loader'=$loader.loader.version}
}
$dir = Join-Path $env:USERPROFILE 'Downloads'
if (-not (Test-Path $dir)) { $dir = $env:USERPROFILE }
$target = Join-Path $dir "Aventure-a-deux-$Game-$flavour.mrpack"
$tmp = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
New-Item -ItemType Directory -Path $tmp | Out-Null
try {
  $json = $index | ConvertTo-Json -Depth 20
  [IO.File]::WriteAllText((Join-Path $tmp 'modrinth.index.json'),$json,(New-Object System.Text.UTF8Encoding($false)))
  Add-Type -AssemblyName System.IO.Compression
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  $packed = Join-Path $tmp 'pack.zip'
  $zip = [IO.Compression.ZipFile]::Open($packed,[IO.Compression.ZipArchiveMode]::Create)
  try {
    [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip,(Join-Path $tmp 'modrinth.index.json'),'modrinth.index.json') | Out-Null
  } finally { $zip.Dispose() }
  Move-Item -LiteralPath $packed -Destination $target -Force
  Write-Host "Modpack ready: $target"
  Write-Host 'Import as a separate Fabric instance in a launcher supporting .mrpack. Do not merge with a bundled Lunar mod set.'
  Write-Host 'Enable Fresh Animations in Resource Packs when included.'
  if ($Shaders) { Write-Host 'Shaders are optional; enable them in Video Settings only if FPS remain good.' }
} finally { Remove-Item -LiteralPath $tmp -Recurse -Force }
) { throw "Invalid Fabric loader selection" }
if (-not $loader) { throw 'No stable Fabric loader found' }
$flavour = if ($Shaders) { 'Shaders' } elseif ($PerformanceOnly) { 'Performance' } else { 'Leger' }
$index = @{
  formatVersion=1; game='minecraft'; versionId="$Game-$flavour-3"
  name="Minecraft Vanilla Plus - $flavour"; summary='Client Fabric, immersion et performances'
  files=@($Files.Values | Sort-Object path)
  dependencies=@{minecraft=$Game;'fabric-loader'=$loader.loader.version}
}
$dir = Join-Path $env:USERPROFILE 'Downloads'
if (-not (Test-Path $dir)) { $dir = $env:USERPROFILE }
$target = Join-Path $dir "Aventure-a-deux-$Game-$flavour.mrpack"
$tmp = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
New-Item -ItemType Directory -Path $tmp | Out-Null
try {
  $json = $index | ConvertTo-Json -Depth 20
  [IO.File]::WriteAllText((Join-Path $tmp 'modrinth.index.json'),$json,(New-Object System.Text.UTF8Encoding($false)))
  Add-Type -AssemblyName System.IO.Compression
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  $packed = Join-Path $tmp 'pack.zip'
  $zip = [IO.Compression.ZipFile]::Open($packed,[IO.Compression.ZipArchiveMode]::Create)
  try {
    [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip,(Join-Path $tmp 'modrinth.index.json'),'modrinth.index.json') | Out-Null
  } finally { $zip.Dispose() }
  Move-Item -LiteralPath $packed -Destination $target -Force
  Write-Host "Modpack ready: $target"
  Write-Host 'Import as a separate Fabric instance in a launcher supporting .mrpack. Do not merge with a bundled Lunar mod set.'
  Write-Host 'Enable Fresh Animations in Resource Packs when included.'
  if ($Shaders) { Write-Host 'Shaders are optional; enable them in Video Settings only if FPS remain good.' }
} finally { Remove-Item -LiteralPath $tmp -Recurse -Force }
