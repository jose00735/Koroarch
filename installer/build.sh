#!/bin/sh
# Builds the Windows program and its installer on Linux.
# Needs Rust with the target x86_64-pc-windows-gnu, mingw-w64, nsis and zip.
set -e
cd "$(dirname "$0")/.."
(cd app && cargo build --release --target x86_64-pc-windows-gnu)
T=${CARGO_TARGET_DIR:-$PWD/app/target}
mkdir -p dist
cd installer
makensis -V2 -DEXE="$T/x86_64-pc-windows-gnu/release/koroarch.exe" setup.nsi
V=$(cat ../kit/payload/arch/VERSION)
mv "Koroarch-$V-Setup.exe" ../dist/
cp README.txt ../dist/
cd ../dist && zip -q "Koroarch-$V-windows.zip" "Koroarch-$V-Setup.exe" README.txt && ls -l
