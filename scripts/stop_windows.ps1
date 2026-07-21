$ErrorActionPreference = "Stop"

$ContainerName = "finally"

$running = podman ps -q -f "name=$ContainerName"
if ($running) {
    Write-Host "Stopping FinAlly..."
    podman stop $ContainerName | Out-Null
    podman rm $ContainerName | Out-Null
    Write-Host "FinAlly stopped."
} else {
    $stopped = podman ps -aq -f "name=$ContainerName"
    if ($stopped) {
        Write-Host "Removing stopped container..."
        podman rm $ContainerName | Out-Null
        Write-Host "Done."
    } else {
        Write-Host "FinAlly is not running."
    }
}
