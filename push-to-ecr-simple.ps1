param(
    [Parameter(Mandatory = $true)]
    [string]$Region,

    [Parameter(Mandatory = $true)]
    [string]$AccountId,

    [string]$Tag = "latest",

    [string]$Platform = "linux/amd64"
)

$ErrorActionPreference = "Stop"

$services = @(
    "api-gateway",
    "order-service",
    "inventory-service",
    "payment-service",
    "billing-service",
    "notification-service"
)

$registry = "$AccountId.dkr.ecr.$Region.amazonaws.com"

Write-Host "Logging in to ECR: $registry"
aws ecr get-login-password --region $Region | docker login --username AWS --password-stdin $registry

foreach ($service in $services) {
    $repoName = "ecommerce/$service"
    $remoteImage = "$registry/ecommerce/$service`:$Tag"
    $localImage = "${service}:$Tag"

    Write-Host "Checking repository: $repoName"
    aws ecr describe-repositories --repository-names $repoName --region $Region *> $null
    if ($LASTEXITCODE -ne 0) {
        Write-Host "Creating repository: $repoName"
        aws ecr create-repository --repository-name $repoName --region $Region *> $null
    }

    Write-Host "Building image: $localImage"
    docker build --platform $Platform -t $localImage "./$service"

    Write-Host "Tagging image: $remoteImage"
    docker tag $localImage $remoteImage

    Write-Host "Pushing image: $remoteImage"
    docker push $remoteImage
}

Write-Host "Done. All images pushed to ECR."
