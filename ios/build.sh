set -euo pipefail
export LC_ALL=en_US.UTF-8
xcodebuild -version
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
version=$(xcrun --sdk iphoneos --show-sdk-version)
[[ ${version%%.*} -ge 26 ]]
stage=$(mktemp -d)
app="$stage/Payload/QQBotConsole.app"
mkdir -p "$app" dist
xcrun --sdk iphoneos swiftc -sdk "$sdk" -target arm64-apple-ios26.0 -swift-version 5 -parse-as-library -O -module-name QQBotConsole ios/ConsoleKit/*.swift -o "$app/QQBotConsole"
xcrun --sdk iphoneos actool ios/AppAssets.xcassets --compile "$app" --platform iphoneos --minimum-deployment-target 26.0 --app-icon AppIcon --output-partial-info-plist "$stage/asset-info.plist"
python3 - "$app" "$stage/asset-info.plist" <<'PY'
import os, pathlib, plistlib, sys
p = pathlib.Path(sys.argv[1])
info = dict(CFBundleIdentifier='com.zerolost.qqbotconsole',CFBundleExecutable='QQBotConsole',CFBundleName='QQBotConsole',CFBundleDisplayName='群图投递',CFBundlePackageType='APPL',CFBundleInfoDictionaryVersion='6.0',CFBundleShortVersionString='2.0',CFBundleVersion=os.environ.get('GITHUB_RUN_NUMBER','2'),MinimumOSVersion='26.0',LSRequiresIPhoneOS=True,CFBundleSupportedPlatforms=['iPhoneOS'],UIDeviceFamily=[1],UILaunchScreen={},UIApplicationSceneManifest={'UIApplicationSupportsMultipleScenes':False},UISupportedInterfaceOrientations=['UIInterfaceOrientationPortrait','UIInterfaceOrientationLandscapeLeft','UIInterfaceOrientationLandscapeRight'])
partial = pathlib.Path(sys.argv[2])
if partial.exists(): info.update(plistlib.loads(partial.read_bytes()))
(p/'Info.plist').write_bytes(plistlib.dumps(info))
PY
plutil -lint "$app/Info.plist"
xcrun lipo "$app/QQBotConsole" -verify_arch arm64
xcrun vtool -show-build "$app/QQBotConsole"
output="$PWD/dist/QQBotConsole-2.0.ipa"
(cd "$stage" && /usr/bin/zip -qr "$output" Payload)
/usr/bin/unzip -t "$output"
(cd dist && shasum -a 256 QQBotConsole-2.0.ipa | tee QQBotConsole-2.0.ipa.sha256)
