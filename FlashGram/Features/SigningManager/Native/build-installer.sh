#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")"
version=0.1.68
checksum=c9eccdd1942de756d746a2569d93302774ab0eff1cff314ec8118f768b3d8dc7
source_url="https://github.com/jkcoxson/idevice/releases/download/v$version/idevice-xcframework-v$version.zip"
output="$PWD/build/ios_arm64"
fingerprint="$(
    {
        shasum -a 256 build-installer.sh DeviceInstaller.c Installer-Info.plist IDevice-LICENSE.txt
        xcodebuild -version
        xcrun --sdk iphoneos --show-sdk-version
    } | shasum -a 256 | cut -d' ' -f1
)"
if [ "$#" -eq 0 ] && [ -s "$output/GGDeviceInstaller.framework.zip" ] &&
    [ -f "$output/.fingerprint" ] && [ "$(cat "$output/.fingerprint")" = "$fingerprint" ]; then
    echo "GGDeviceInstaller.framework.zip: up to date"
    exit 0
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

if [ "$#" -eq 0 ]; then
    archive="$work/idevice.zip"
    curl --fail --location --silent --show-error --retry 2 --output "$archive" "$source_url"
else
    archive="$1"
fi
printf '%s  %s\n' "$checksum" "$archive" | shasum -a 256 --check --status

slice=swift/IDevice.xcframework/ios-arm64
unzip -p "$archive" "$slice/Headers/idevice.h" > "$work/idevice.h"
unzip -p "$archive" "$slice/libidevice_ffi.a" > "$work/libidevice_ffi.a"
framework="$work/GGDeviceInstaller.framework"
mkdir -p "$framework"

xcrun --sdk iphoneos clang -target arm64-apple-ios17.0 -isysroot "$(xcrun --sdk iphoneos --show-sdk-path)" \
    -dynamiclib -O2 -Wl,-dead_strip -Wl,-exported_symbol,_gg_device_validate_pairing \
    -Wl,-exported_symbol,_gg_device_install_ipa -Wl,-exported_symbol,_gg_device_is_installed \
    -Wl,-exported_symbol,_gg_device_resolve_udid -Wl,-exported_symbol,_gg_device_tunnel_is_up \
    -install_name @rpath/GGDeviceInstaller.framework/GGDeviceInstaller \
    -I "$work" DeviceInstaller.c "$work/libidevice_ffi.a" \
    -framework Security -framework Foundation -framework CoreFoundation -lz -lresolv \
    -o "$framework/GGDeviceInstaller"
xcrun strip -x "$framework/GGDeviceInstaller"
cp Installer-Info.plist "$framework/Info.plist"
cp IDevice-LICENSE.txt "$framework/IDevice-LICENSE.txt"

mkdir -p "$output"
ditto -c -k --keepParent "$framework" "$work/GGDeviceInstaller.framework.zip"
mv "$work/GGDeviceInstaller.framework.zip" "$output/GGDeviceInstaller.framework.zip"
printf '%s\n' "$fingerprint" > "$output/.fingerprint"
printf '%s\n' "$output/GGDeviceInstaller.framework.zip"
