<#
.SYNOPSIS
    Idempotent local build and deploy script for Objective-C ISO 8583 Server on Windows.

.DESCRIPTION
    Pulls origin/main, protects any local uncommitted changes, configures an isolated
    non-interactive DOCKER_CONFIG (avoiding Windows Credential Manager logon-session
    errors over SSH), validates Docker Compose, builds iso8583-server:latest locally,
    deploys with existing volumes preserved, and checks the /health endpoint.
#>

[CmdletBinding()]
param(
    [string]$AppDir = $(if ($env:WINDOWS_APP_DIR) { $env:WINDOWS_APP_DIR } else { 'C:\apps\objective-c-iso8583-server' }),
    [string]$RepoUrl = $(if ($env:REPO_URL) { $env:REPO_URL } else { 'https://github.com/rafiqulrasel/iso8583server_objective_c.git' }),
    [string]$Branch = $(if ($env:DEPLOY_BRANCH) { $env:DEPLOY_BRANCH } else { 'main' })
)

$ErrorActionPreference = 'Stop'

function Invoke-Checked {
    param(
        [Parameter(Mandatory = $true)][string]$Label,
        [Parameter(Mandatory = $true)][scriptblock]$Command
    )
    & $Command
    if ($LASTEXITCODE -ne 0) {
        throw "$Label failed with exit code $LASTEXITCODE"
    }
}

function Get-EnvValue {
    param(
        [string]$Path,
        [string]$Key,
        [string]$DefaultValue
    )
    if (Test-Path $Path) {
        foreach ($line in Get-Content $Path) {
            if ($line -match "^\s*$([regex]::Escape($Key))\s*=(.*)$") {
                $val = $matches[1].Trim().Trim('"').Trim("'")
                if ($val.Length -gt 0) {
                    return $val
                }
            }
        }
    }
    return $DefaultValue
}

Write-Host "========================================================="
Write-Host " ISO 8583 Server - Windows Local Build & Deploy"
Write-Host " AppDir: $AppDir | Branch: $Branch"
Write-Host "========================================================="

# ------------------------------------------------------------------
# 1. Verify Git repository (clone on first run if missing)
# ------------------------------------------------------------------
Write-Host "`n=== [1/8] Verifying Git repository ==="
Invoke-Checked "git --version" { git --version }

if (-not (Test-Path (Join-Path $AppDir '.git'))) {
    if (Test-Path $AppDir) {
        $existing = @(Get-ChildItem -Force $AppDir)
        if ($existing.Count -gt 0) {
            throw "Deployment directory '$AppDir' exists and is not a Git repository."
        }
    } else {
        $parent = Split-Path -Parent $AppDir
        if ($parent -and -not (Test-Path $parent)) {
            New-Item -ItemType Directory -Force -Path $parent | Out-Null
        }
    }
    Write-Host "Cloning $RepoUrl ($Branch) into $AppDir..."
    Invoke-Checked "git clone" { git clone --branch $Branch $RepoUrl $AppDir }
}

Set-Location $AppDir
$insideRepo = (git rev-parse --is-inside-work-tree 2>$null)
if ($LASTEXITCODE -ne 0 -or $insideRepo.Trim() -ne 'true') {
    throw "'$AppDir' is not a valid Git working tree."
}

# ------------------------------------------------------------------
# 2. Fetch origin/main and safely reset working tree
# ------------------------------------------------------------------
Write-Host "`n=== [2/8] Fetching origin/$Branch and updating working tree ==="
Invoke-Checked "git fetch" { git fetch origin $Branch }

# Back up any tracked local modifications before resetting (never touches .env or data/)
$dirty = git status --porcelain --untracked-files=no
if ($dirty) {
    $stashName = "deploy-backup-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
    Write-Warning "Local tracked modifications detected; saving backup stash '$stashName'."
    Invoke-Checked "git stash push" { git stash push -m $stashName }
}

Invoke-Checked "git checkout $Branch" { git checkout $Branch }
Invoke-Checked "git reset --hard origin/$Branch" { git reset --hard "origin/$Branch" }

$commit = (git rev-parse --short HEAD).Trim()
Write-Host "Checked out commit: $commit"

# ------------------------------------------------------------------
# 3. Preserve .env and persistent data directory
# ------------------------------------------------------------------
Write-Host "`n=== [3/8] Checking .env and persistent data directory ==="
$envPath = Join-Path $AppDir '.env'
$envExamplePath = Join-Path $AppDir '.env.example'

if (-not (Test-Path $envPath)) {
    if (Test-Path $envExamplePath) {
        Copy-Item -Path $envExamplePath -Destination $envPath
        Write-Host "Created .env from .env.example (please set RABBITMQ_PASSWORD in .env for production)."
    } else {
        throw "Missing .env and .env.example in $AppDir."
    }
} else {
    Write-Host "Preserving existing .env file."
}

$dataDir = Join-Path $AppDir 'data'
New-Item -ItemType Directory -Force -Path $dataDir | Out-Null

$serverPort = Get-EnvValue -Path $envPath -Key 'SERVER_PORT' -DefaultValue '8085'
Write-Host "Configured SERVER_PORT: $serverPort"

# ------------------------------------------------------------------
# 4. Isolated non-interactive DOCKER_CONFIG for SSH sessions
#    (Avoids Windows Credential Manager logon-session errors while
#     allowing anonymous pulls of public images like ubuntu:24.04)
# ------------------------------------------------------------------
Write-Host "`n=== [4/8] Configuring isolated non-interactive DOCKER_CONFIG ==="
$origDockerDir = if ($env:DOCKER_CONFIG) { $env:DOCKER_CONFIG } else { Join-Path $env:USERPROFILE '.docker' }
$origConfigPath = Join-Path $origDockerDir 'config.json'
$origConfig = $null

if (Test-Path $origConfigPath) {
    Write-Host "Found existing Docker config: $origConfigPath (will NOT be modified)"
    try {
        $origConfig = Get-Content $origConfigPath -Raw | ConvertFrom-Json
        if ($origConfig.PSObject.Properties['credsStore']) {
            Write-Host "Host credsStore: $($origConfig.credsStore) (excluded in SSH deploy session)"
        }
        if ($origConfig.PSObject.Properties['credHelpers']) {
            $helperNames = @($origConfig.credHelpers.PSObject.Properties | ForEach-Object { $_.Name })
            Write-Host "Host credHelpers registries: $($helperNames -join ', ')"
        }
    } catch {
        Write-Warning "Could not parse $origConfigPath; continuing with clean deploy config."
    }
}

$deployDockerDir = Join-Path $env:TEMP ("iso8583-docker-config-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $deployDockerDir | Out-Null

# Keep CLI plugins (compose, buildx) discoverable inside the isolated config.
$pluginDirs = @(
    (Join-Path $origDockerDir 'cli-plugins'),
    (Join-Path $env:USERPROFILE '.docker\cli-plugins'),
    'C:\Program Files\Docker\Docker\resources\cli-plugins',
    'C:\ProgramData\DockerDesktop\cli-plugins'
) | Select-Object -Unique | Where-Object { Test-Path $_ }

# Create a minimal anonymous Docker credential helper (official Docker credential
# protocol) inside the isolated temp dir so non-interactive SSH sessions never
# invoke Windows Credential Manager (docker-credential-desktop.exe / wincred),
# while keeping TLS enabled and public pulls anonymous.
$anonHelperPath = Join-Path $deployDockerDir 'docker-credential-anon.cmd'
$anonHelperContent = @'
@echo off
if /I "%~1"=="list" (
  echo {}
  exit /b 0
)
if /I "%~1"=="get" (
  echo credentials not found in native keychain
  exit /b 1
)
exit /b 0
'@
Set-Content -Path $anonHelperPath -Value $anonHelperContent -Encoding ascii

$deployConfig = @{
    credsStore = 'anon'
}
if ($pluginDirs.Count -gt 0) {
    $deployConfig['cliPluginsExtraDirs'] = @($pluginDirs)
}

# Preserve daemon context (e.g. desktop-linux) without copying interactive credentials.
if ($origConfig -and $origConfig.PSObject.Properties['currentContext'] -and $origConfig.currentContext) {
    $deployConfig['currentContext'] = $origConfig.currentContext
    Write-Host "Using Docker context: $($origConfig.currentContext)"
}

$interactiveHelpers = @('desktop', 'wincred')
if ($origConfig -and $origConfig.PSObject.Properties['credHelpers']) {
    $safeHelpers = @{}
    foreach ($prop in $origConfig.credHelpers.PSObject.Properties) {
        if ($interactiveHelpers -notcontains ([string]$prop.Value).ToLowerInvariant()) {
            $safeHelpers[$prop.Name] = $prop.Value
        }
    }
    if ($safeHelpers.Count -gt 0) {
        $deployConfig['credHelpers'] = $safeHelpers
    }
}

$origContextsDir = Join-Path $origDockerDir 'contexts'
if (Test-Path $origContextsDir) {
    Copy-Item -Path $origContextsDir -Destination (Join-Path $deployDockerDir 'contexts') -Recurse -Force
}

$deployConfig | ConvertTo-Json -Depth 10 | Set-Content -Path (Join-Path $deployDockerDir 'config.json') -Encoding ascii

$prevDockerConfig = $env:DOCKER_CONFIG
$prevComposeBake = $env:COMPOSE_BAKE
$prevPath = $env:PATH
$env:DOCKER_CONFIG = $deployDockerDir
$env:COMPOSE_BAKE = 'false'
$env:PATH = "$deployDockerDir;$env:PATH"

try {
    # --------------------------------------------------------------
    # 5. Verify Docker daemon & validate docker-compose.yml
    # --------------------------------------------------------------
    Write-Host "`n=== [5/8] Verifying Docker daemon & Compose configuration ==="
    Invoke-Checked "docker version" { docker version }
    Invoke-Checked "docker info" { docker info | Out-Null }
    Invoke-Checked "docker compose config" { docker compose config | Out-Null }

    # --------------------------------------------------------------
    # 6. Build application image locally (no pull of app image)
    # --------------------------------------------------------------
    # Pre-pull public base image anonymously using the isolated DOCKER_CONFIG
    # so BuildKit finds it locally without calling Windows Credential Manager.
    Write-Host "`n=== [6/8] Building iso8583-server:latest locally ==="
    Invoke-Checked "docker pull ubuntu:24.04" { docker pull ubuntu:24.04 }
    Invoke-Checked "docker build --progress=plain -t iso8583-server:latest ." {
        docker build --progress=plain -t iso8583-server:latest .
    }

    # --------------------------------------------------------------
    # 7. Deploy with existing volumes preserved
    # --------------------------------------------------------------
    Write-Host "`n=== [7/8] Deploying containers (preserving volumes) ==="
    Invoke-Checked "docker compose up -d --no-build" { docker compose up -d --no-build }

    # --------------------------------------------------------------
    # 8. Verify container status and /health endpoint
    # --------------------------------------------------------------
    Write-Host "`n=== [8/8] Verifying container status and health check ==="
    Invoke-Checked "docker compose ps" { docker compose ps }

    $healthUrl = "http://localhost:$serverPort/health"
    $healthy = $false
    for ($i = 1; $i -le 20; $i++) {
        try {
            $resp = Invoke-RestMethod -Uri $healthUrl -Method Get -TimeoutSec 5
            Write-Host "Health check PASSED on attempt ${i}: $($resp | ConvertTo-Json -Compress)"
            $healthy = $true
            break
        } catch {
            Write-Host "Attempt $i/20 not ready yet: $($_.Exception.Message)"
            Start-Sleep -Seconds 3
        }
    }

    if (-not $healthy) {
        Write-Host "`n=== Container logs (last 100 lines) ==="
        docker compose ps
        docker compose logs --tail=100
        throw "Health check failed on $healthUrl"
    }

    Write-Host "`nDeployment succeeded: $commit is live on port $serverPort."
} finally {
    $env:DOCKER_CONFIG = $prevDockerConfig
    $env:COMPOSE_BAKE = $prevComposeBake
    $env:PATH = $prevPath
    if (Test-Path $deployDockerDir) {
        Remove-Item -Path $deployDockerDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
