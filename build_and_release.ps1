# PowerShell script to build Android APK and Windows executable, prepare for GitHub release
# Reads version from pubspec.yaml automatically

$ErrorActionPreference = "Stop"

Write-Host "Reading version from pubspec.yaml..." -ForegroundColor Cyan

# Read version from pubspec.yaml
$pubspecContent = Get-Content "pubspec.yaml" -Raw
if ($pubspecContent -match "version:\s*([^\s]+)") {
    # Drop the build number (+N): it is the Android versionCode, not part of the release name
    $version = ($matches[1].Trim() -split '\+')[0]
    Write-Host "Found version: $version" -ForegroundColor Green
} else {
    Write-Host "ERROR: Could not find version in pubspec.yaml" -ForegroundColor Red
    exit 1
}

# Create git tag (v prefix)
$tag = "v$version"

# Create output directory
if (-not (Test-Path "releases")) {
    New-Item -ItemType Directory -Path "releases" | Out-Null
}

$buildSuccess = @{
    Android = $false
    Windows = $false
}

# Build Android APK (arm64 only for smaller size; no Play Store)
Write-Host "`nBuilding Android APK (arm64) for version $version..." -ForegroundColor Cyan
flutter build apk --release --target-platform android-arm64

if ($LASTEXITCODE -eq 0) {
    $apkPath = "build\app\outputs\flutter-apk\app-release.apk"
    $outputApk = "releases\uptime-$version.apk"
    
    if (Test-Path $apkPath) {
        Copy-Item $apkPath $outputApk -Force
        $fileSize = (Get-Item $outputApk).Length / 1MB
        Write-Host "✓ APK built successfully: $outputApk" -ForegroundColor Green
        Write-Host "  File size: $([math]::Round($fileSize, 2)) MB" -ForegroundColor Gray
        $buildSuccess.Android = $true
    } else {
        Write-Host "WARNING: APK not found at $apkPath" -ForegroundColor Yellow
    }
} else {
    Write-Host "WARNING: Android APK build failed!" -ForegroundColor Yellow
}

# Build Windows executable
Write-Host "`nBuilding Windows executable for version $version..." -ForegroundColor Cyan
flutter build windows --release

if ($LASTEXITCODE -eq 0) {
    $windowsBuildPath = "build\windows\x64\runner\Release"
    $exePath = "$windowsBuildPath\uptime.exe"
    $outputZip = "releases\uptime-windows-$version.zip"
    
    if (Test-Path $windowsBuildPath) {
        # Code signing (optional)
        # Set environment variables to configure signing:
        #   $env:WINDOWS_SIGN_CERT_PATH = "path\to\certificate.pfx"
        #   $env:WINDOWS_SIGN_CERT_PASSWORD = "password"
        #   OR
        #   $env:WINDOWS_SIGN_CERT_THUMBPRINT = "thumbprint" (for certificate store)
        #   $env:WINDOWS_SIGN_CERT_STORE = "My" (optional, defaults to "My")
        
        if (Test-Path $exePath) {
            $shouldSign = $false
            $signMethod = $null
            
            # Check for PFX certificate file
            if ($env:WINDOWS_SIGN_CERT_PATH -and (Test-Path $env:WINDOWS_SIGN_CERT_PATH)) {
                $shouldSign = $true
                $signMethod = "pfx"
            }
            # Check for certificate store thumbprint
            elseif ($env:WINDOWS_SIGN_CERT_THUMBPRINT) {
                $shouldSign = $true
                $signMethod = "store"
            }
            
            if ($shouldSign) {
                Write-Host "Signing Windows executable..." -ForegroundColor Cyan
                
                # Find signtool.exe (usually in Windows SDK)
                $signtool = $null
                $sdkPaths = @(
                    "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\signtool.exe",
                    "${env:ProgramFiles}\Windows Kits\10\bin\*\x64\signtool.exe"
                )
                
                foreach ($path in $sdkPaths) {
                    $found = Get-ChildItem -Path $path -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
                    if ($found) {
                        $signtool = $found.FullName
                        break
                    }
                }
                
                if (-not $signtool) {
                    Write-Host "WARNING: signtool.exe not found. Skipping code signing." -ForegroundColor Yellow
                    Write-Host "  Install Windows SDK or provide path to signtool.exe" -ForegroundColor Gray
                } else {
                    try {
                        if ($signMethod -eq "pfx") {
                            $certPassword = $env:WINDOWS_SIGN_CERT_PASSWORD
                            if (-not $certPassword) {
                                Write-Host "WARNING: WINDOWS_SIGN_CERT_PASSWORD not set. Skipping code signing." -ForegroundColor Yellow
                            } else {
                                # Sign with PFX file
                                $signArgs = @(
                                    "sign",
                                    "/f", $env:WINDOWS_SIGN_CERT_PATH,
                                    "/p", $certPassword,
                                    "/tr", "http://timestamp.digicert.com",
                                    "/td", "sha256",
                                    "/fd", "sha256",
                                    "`"$exePath`""
                                )
                                & $signtool $signArgs
                                
                                if ($LASTEXITCODE -eq 0) {
                                    Write-Host "✓ Executable signed successfully" -ForegroundColor Green
                                } else {
                                    Write-Host "WARNING: Code signing failed (exit code: $LASTEXITCODE)" -ForegroundColor Yellow
                                }
                            }
                        } elseif ($signMethod -eq "store") {
                            $thumbprint = $env:WINDOWS_SIGN_CERT_THUMBPRINT
                            $store = if ($env:WINDOWS_SIGN_CERT_STORE) { $env:WINDOWS_SIGN_CERT_STORE } else { "My" }
                            
                            # Sign with certificate from store
                            $signArgs = @(
                                "sign",
                                "/sha1", $thumbprint,
                                "/tr", "http://timestamp.digicert.com",
                                "/td", "sha256",
                                "/fd", "sha256",
                                "`"$exePath`""
                            )
                            & $signtool $signArgs
                            
                            if ($LASTEXITCODE -eq 0) {
                                Write-Host "✓ Executable signed successfully" -ForegroundColor Green
                            } else {
                                Write-Host "WARNING: Code signing failed (exit code: $LASTEXITCODE)" -ForegroundColor Yellow
                            }
                        }
                    } catch {
                        Write-Host "WARNING: Error during code signing: $_" -ForegroundColor Yellow
                    }
                }
            } else {
                Write-Host "Note: Code signing skipped (no certificate configured)" -ForegroundColor Gray
                Write-Host "  To enable signing, set environment variables:" -ForegroundColor Gray
                Write-Host "    WINDOWS_SIGN_CERT_PATH and WINDOWS_SIGN_CERT_PASSWORD (for PFX file)" -ForegroundColor Gray
                Write-Host "    OR" -ForegroundColor Gray
                Write-Host "    WINDOWS_SIGN_CERT_THUMBPRINT (for certificate store)" -ForegroundColor Gray
            }
        }
        
        # Create a temporary directory for the Windows release
        $tempDir = "releases\temp-windows-$version"
        if (Test-Path $tempDir) {
            Remove-Item $tempDir -Recurse -Force
        }
        New-Item -ItemType Directory -Path $tempDir | Out-Null
        
        # Copy all files from the Release folder
        Copy-Item "$windowsBuildPath\*" -Destination $tempDir -Recurse -Force
        
        # Create ZIP file
        if (Test-Path $outputZip) {
            Remove-Item $outputZip -Force
        }
        Compress-Archive -Path "$tempDir\*" -DestinationPath $outputZip -Force
        
        # Clean up temp directory
        Remove-Item $tempDir -Recurse -Force
        
        $fileSize = (Get-Item $outputZip).Length / 1MB
        Write-Host "✓ Windows build packaged successfully: $outputZip" -ForegroundColor Green
        Write-Host "  File size: $([math]::Round($fileSize, 2)) MB" -ForegroundColor Gray
        Write-Host "  Note: Extract the ZIP and run uptime.exe" -ForegroundColor Gray
        $buildSuccess.Windows = $true
    } else {
        Write-Host "WARNING: Windows build not found at $windowsBuildPath" -ForegroundColor Yellow
    }
} else {
    Write-Host "WARNING: Windows build failed!" -ForegroundColor Yellow
}

# Summary
Write-Host "`n" + ("="*60) -ForegroundColor Cyan
Write-Host "Build Summary:" -ForegroundColor Yellow
Write-Host ("="*60) -ForegroundColor Cyan
if ($buildSuccess.Android) {
    Write-Host "✓ Android: releases\uptime-$version.apk" -ForegroundColor Green
} else {
    Write-Host "✗ Android: Build failed or skipped" -ForegroundColor Red
}
if ($buildSuccess.Windows) {
    Write-Host "✓ Windows: releases\uptime-windows-$version.zip" -ForegroundColor Green
} else {
    Write-Host "✗ Windows: Build failed or skipped" -ForegroundColor Red
}

if (-not ($buildSuccess.Android -or $buildSuccess.Windows)) {
    Write-Host "`nERROR: No builds succeeded!" -ForegroundColor Red
    exit 1
}

Write-Host "`n" + ("="*60) -ForegroundColor Cyan
Write-Host "Next steps:" -ForegroundColor Yellow
Write-Host ("="*60) -ForegroundColor Cyan
Write-Host ""
Write-Host "1. Create and push git tag:" -ForegroundColor White
Write-Host "   git tag $tag" -ForegroundColor Gray
Write-Host "   git push origin $tag" -ForegroundColor Gray
Write-Host ""
Write-Host "2. Create GitHub release:" -ForegroundColor White
Write-Host "   https://github.com/ROODAY/SitStandTimer/releases/new" -ForegroundColor Blue
Write-Host ""
Write-Host "   Release details:" -ForegroundColor White
Write-Host "   - Tag: $tag" -ForegroundColor Gray
Write-Host "   - Title: Uptime $version" -ForegroundColor Gray
Write-Host "   - Description: Alpha release - testing phase" -ForegroundColor Gray
Write-Host "   - ☑ Mark as pre-release" -ForegroundColor Gray
if ($buildSuccess.Android) {
    Write-Host "   - Upload: releases\uptime-$version.apk" -ForegroundColor Gray
}
if ($buildSuccess.Windows) {
    Write-Host "   - Upload: releases\uptime-windows-$version.zip" -ForegroundColor Gray
}
Write-Host ""
Write-Host "3. Share the release link with your testers!" -ForegroundColor White
Write-Host ""
