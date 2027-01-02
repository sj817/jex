$ErrorActionPreference = "Stop"

$Repo = "sj817/jex"
$InstallDir = if ($env:JEX_HOME) { $env:JEX_HOME } else { Join-Path $HOME ".jex" }
$BinDir = Join-Path $InstallDir "bin"
$CurrentDir = Join-Path $InstallDir "current"

function Resolve-JexTag {
  if ($env:JEX_VERSION) {
    return $env:JEX_VERSION
  }
  $apiUrl = "https://api.github.com/repos/$Repo/releases?per_page=1"
  $headers = @{ Accept = "application/vnd.github+json" }
  $resp = Invoke-RestMethod -Uri $apiUrl -Headers $headers -Method Get
  if (-not $resp -or $resp.Count -eq 0 -or -not $resp[0].tag_name) {
    throw "jex install: failed to resolve latest release tag"
  }
  return [string]$resp[0].tag_name
}

if (-not [Environment]::Is64BitOperatingSystem) {
  throw "jex install: only 64-bit Windows is supported"
}

$Label = "windows-x64"
$Tag = Resolve-JexTag
$Pkg = "jex-$Tag-$Label"
$Archive = "$Pkg.zip"
$BaseUrl = "https://github.com/$Repo/releases/download/$Tag"

$TmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ("jex-install-" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $TmpDir | Out-Null

try {
  Write-Host "Installing Jex $Tag ($Label) into $InstallDir ..."
  $ArchivePath = Join-Path $TmpDir $Archive
  $SumsPath = Join-Path $TmpDir "SHA256SUMS.txt"

  Invoke-WebRequest -Uri "$BaseUrl/$Archive" -OutFile $ArchivePath -UseBasicParsing
  Invoke-WebRequest -Uri "$BaseUrl/SHA256SUMS.txt" -OutFile $SumsPath -UseBasicParsing

  $Expected = $null
  foreach ($line in Get-Content -Path $SumsPath) {
    $parts = ($line.Trim() -split 's+', 2)
    if ($parts.Count -eq 2 -and $parts[1].TrimStart('*') -eq $Archive) {
      $Expected = $parts[0].ToLowerInvariant()
      break
    }
  }
  if (-not $Expected) {
    throw "jex install: checksum entry missing for $Archive"
  }

  $Actual = (Get-FileHash -Path $ArchivePath -Algorithm SHA256).Hash.ToLowerInvariant()
  if ($Actual -ne $Expected) {
    throw "jex install: SHA256 mismatch for $Archive (expected $Expected, actual $Actual)"
  }

  New-Item -ItemType Directory -Force -Path $InstallDir, $BinDir | Out-Null
  Expand-Archive -Path $ArchivePath -DestinationPath $TmpDir -Force
  if (Test-Path $CurrentDir) {
    Remove-Item -Recurse -Force $CurrentDir
  }
  Move-Item -Path (Join-Path $TmpDir $Pkg) -Destination $CurrentDir

  $CmdPath = Join-Path $BinDir "jex.cmd"
  $CmdBody = "@echo off`r`nnode `"%~dp0..currentjex.ts`" %*`r`n"
  [System.IO.File]::WriteAllText($CmdPath, $CmdBody, [System.Text.Encoding]::ASCII)

  Write-Host "Installed Jex $Tag to $CurrentDir"
  Write-Host "Add $BinDir to your PATH to run 'jex' globally."
} finally {
  if (Test-Path $TmpDir) {
    Remove-Item -Recurse -Force $TmpDir
  }
}
