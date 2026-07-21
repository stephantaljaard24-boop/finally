$ErrorActionPreference = "Stop"

$ContainerName = "finally"
$ImageName = "finally"
$Port = 8000

$ProjectRoot = Split-Path $PSScriptRoot
Set-Location $ProjectRoot

# Host directory bind-mounted to /app/db so db/finally.db is visible on the host
$DbPath = Join-Path $ProjectRoot "db"
if (-not (Test-Path $DbPath)) { New-Item -ItemType Directory -Path $DbPath | Out-Null }

# Build if image doesn't exist or --build flag passed
$shouldBuild = $args -contains "--build"
if (-not $shouldBuild) {
    $imageExists = podman image inspect $ImageName 2>$null
    if (-not $imageExists) { $shouldBuild = $true }
}
if ($shouldBuild) {
    Write-Host "Building Podman image..."
    podman build -t $ImageName .
}

# Stop existing container if running
$running = podman ps -q -f "name=$ContainerName"
if ($running) {
    Write-Host "Stopping existing container..."
    podman stop $ContainerName | Out-Null
    podman rm $ContainerName | Out-Null
}

# Remove stopped container with same name
$stopped = podman ps -aq -f "name=$ContainerName"
if ($stopped) {
    podman rm $ContainerName | Out-Null
}

# Check for .env file
$envArgs = @()
if (Test-Path .env) {
    $envArgs = @("--env-file", ".env")
}

Write-Host "Starting FinAlly..."
podman run -d `
    --name $ContainerName `
    -p "${Port}:8000" `
    -v "${DbPath}:/app/db" `
    @envArgs `
    $ImageName

Write-Host ""
Write-Host "FinAlly is running at http://localhost:$Port"
Write-Host ""

# Open browser
Start-Process "http://localhost:$Port"
