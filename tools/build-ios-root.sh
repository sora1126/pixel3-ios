#!/usr/bin/env bash
# Build a local HFS+ root image for iPhone X (D22AP) userland on macOS.
set -euo pipefail

[[ $# == 1 ]] || { echo "usage: bash $0 OUTPUT_DIRECTORY" >&2; exit 2; }
[[ $(uname -s) == Darwin ]] || { echo 'The image builder needs macOS disk-image and APFS tools.' >&2; exit 1; }
here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$1"
out=$(cd "$1" && pwd)
[[ ! -e $out/ios-root.img && ! -L $out/ios-root.img ]] || { echo 'Output image already exists.' >&2; exit 1; }

sw_vers
df -h "$out"
for tool in hdiutil newfs_hfs fsck_hfs rsync mkfile python3; do
	command -v "$tool" >/dev/null || { echo "Missing tool: $tool" >&2; exit 1; }
done
sudo -n true
# The extracted APFS files occupy about 7 GiB. The 16 GiB HFS+ image
# is initially sparse, but its copied files can take around 11 GiB.
free_kib=$(df -Pk "$out" | awk 'END {print $4}')
if (( free_kib < 18 * 1024 * 1024 )); then
	echo "Need at least 18 GiB of available scratch space; measured $free_kib KiB." >&2
	exit 1
fi

tmp=$(mktemp -d "$out/.inputs.XXXXXX")
trap 'rm -f "$tmp/restore.ipsw" "$tmp/OS.dmg" "$tmp/SystemOS.dmg" "$tmp/AppOS.dmg"; rmdir "$tmp"' EXIT

url='https://updates.cdn-apple.com/2025FallFCS/fullrestores/122-77006/1158E502-D76D-4226-AA06-ED5E30CD1111/iPhone10%2C3%2CiPhone10%2C6_16.7.16_20H392_Restore.ipsw'
sha='ece1194f7e233e9109c5790a8d23a4564a10a254e15ec5b09978a343265568fb'
echo 'Downloading iPhone X iOS 16.7.16 (20H392) from Apple CDN.'
curl --fail --silent --show-error --location --proto '=https' \
	--retry 3 --connect-timeout 20 --max-time 900 --output "$tmp/restore.ipsw" "$url"
(cd "$tmp" && printf '%s  restore.ipsw\n' "$sha" | shasum -a 256 -c -)

python3 - "$tmp" <<'PY'
import pathlib
import plistlib
import shutil
import sys
import zipfile

tmp = pathlib.Path(sys.argv[1])
entries = {
    'OS': ('087-86698-044.dmg', 'OS.dmg'),
    'Cryptex1,SystemOS': ('087-86593-047.dmg', 'SystemOS.dmg'),
    'Cryptex1,AppOS': ('087-86715-047.dmg', 'AppOS.dmg'),
}
with zipfile.ZipFile(tmp / 'restore.ipsw') as z:
    manifest = plistlib.loads(z.read('BuildManifest.plist'))
    if (manifest['ProductVersion'], manifest['ProductBuildVersion']) != ('16.7.16', '20H392'):
        sys.exit('Unexpected iOS version or build in BuildManifest.plist')
    if 'iPhone10,3' not in manifest['SupportedProductTypes']:
        sys.exit('This IPSW does not support iPhone10,3')
    boards = [identity['Manifest'] for identity in manifest['BuildIdentities']
              if identity['Info']['DeviceClass'].lower() == 'd22ap']
    for key, (member, filename) in entries.items():
        paths = {board[key]['Info']['Path'] for board in boards if key in board}
        if paths != {member}:
            sys.exit(f'Unexpected D22AP BuildManifest path for {key}: {sorted(paths)}')
        with z.open(member) as source, (tmp / filename).open('xb') as dest:
            shutil.copyfileobj(source, dest, 1024 * 1024)
        print(f'Extracted and CRC-checked {filename} ({z.getinfo(member).file_size} bytes)', flush=True)
PY
rm -f "$tmp/restore.ipsw"

sudo -n bash "$here/mkiosroot.sh" "$tmp/OS.dmg" "$tmp/SystemOS.dmg" "$tmp/AppOS.dmg" "$out/ios-root.img"
python3 - "$out/ios-root.img" <<'PY'
from pathlib import Path
import sys

image = Path(sys.argv[1])
with image.open('rb') as f:
    f.seek(1024)
    if f.read(2) != b'HX' or image.stat().st_size != 16 * 1024**3:
        sys.exit('Expected a 16 GiB raw case-sensitive HFS+ volume')
print(f'Validated HFSX header and image size: {image.stat().st_size} bytes')
PY
(cd "$out" && shasum -a 256 ios-root.img | tee ios-root.img.sha256)
