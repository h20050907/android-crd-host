$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$jre = 'C:\Program Files (x86)\Java\jre-1.8\bin'
$utils = (Resolve-Path (Join-Path $PSScriptRoot '..\mix4-ios-theme')).Path
$sdkJar = (Resolve-Path (Join-Path $PSScriptRoot '..\mix4-codex-gui\android-sdk.jar')).Path
$python = 'C:\Users\h2005\.cache\codex-runtimes\codex-primary-runtime\dependencies\python\python.exe'

Push-Location $PSScriptRoot
try {
    Remove-Item -Recurse -Force .\classes -ErrorAction SilentlyContinue
    Remove-Item -Force .\compiled-res.zip, .\crd-unsigned.apk, .\crd-dex.zip, .\MIX4-CRD.apk -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force -Path .\classes | Out-Null

    & "$utils\prebuilt\windows\aapt2_64.exe" compile --dir .\res -o .\compiled-res.zip
    & "$utils\prebuilt\windows\aapt2_64.exe" link -I $sdkJar --manifest .\AndroidManifest.xml --java .\src -o .\crd-unsigned.apk .\compiled-res.zip

    $sources = @(Get-ChildItem .\src -Recurse -Filter '*.java' | Select-Object -ExpandProperty FullName)
    & "$jre\java.exe" -jar "$utils\ecj.jar" -encoding UTF-8 -proc:none -source 8 -target 8 -classpath $sdkJar -d .\classes @sources

    $classes = @(Get-ChildItem .\classes -Recurse -Filter '*.class' | Select-Object -ExpandProperty FullName)
    & "$jre\java.exe" -cp "$utils\r8.jar" com.android.tools.r8.D8 --lib $sdkJar --min-api 26 --output .\crd-dex.zip @classes

    @'
from zipfile import ZIP_DEFLATED, ZipFile
with ZipFile("crd-unsigned.apk", "a", ZIP_DEFLATED, compresslevel=5) as apk, ZipFile("crd-dex.zip") as code:
    apk.writestr("classes.dex", code.read("classes.dex"))
'@ | & $python -

    & "$jre\java.exe" -cp "$utils\apksig.jar;$utils\signer-classes" SignApk "$utils\rotation-key.p12" .\crd-unsigned.apk .\MIX4-CRD.apk
    Get-Item .\MIX4-CRD.apk | Select-Object Name, Length
} finally {
    Pop-Location
}
