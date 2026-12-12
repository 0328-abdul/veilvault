param(
    [string]$tag = "v2.1.0"
)

Write-Host "Building Slim Release APKs..." -ForegroundColor Gold
flutter build apk --release --split-per-abi

Write-Host "Creating and Pushing Git Tag $tag..." -ForegroundColor Green
git tag $tag
git push origin $tag

Write-Host "Successfully triggered! GitHub Actions is now automatically publishing $tag to your GitHub Releases page!" -ForegroundColor Cyan
