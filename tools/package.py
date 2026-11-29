"""Build dist/AC8MultiLockFilter-<version>.zip (and a .sha256 file) from this source tree.

    python -I tools/package.py

The version comes from multilockfilter/Scripts/main.lua. An existing ZIP of the same name is never
overwritten.
"""
from pathlib import Path
import hashlib
import re
import sys
import zipfile

repo = Path(__file__).resolve().parents[1]
mod = repo / 'multilockfilter'
version = re.search(r"local VERSION = '([^']+)'", (mod / 'Scripts/main.lua').read_text(encoding='utf-8')).group(1)
dist = repo / 'dist'
target = dist / f'AC8MultiLockFilter-{version}.zip'
if target.exists():
    sys.exit(f'already exists: {target}')

files = [(f, 'Scripts/' + f.name) for f in sorted((mod / 'Scripts').glob('*.lua'))]
files += [(mod / 'config.ini', 'config.ini'), (mod / 'enabled.txt', 'enabled.txt'),
          (repo / 'README.md', 'README.md'), (repo / 'README.ko.md', 'README.ko.md'),
          (repo / 'LICENSE', 'LICENSE.txt')]
dist.mkdir(exist_ok=True)
with zipfile.ZipFile(target, 'w', zipfile.ZIP_DEFLATED) as z:
    for src, name in files:
        z.write(src, 'AC8MultiLockFilter/' + name)
digest = hashlib.sha256(target.read_bytes()).hexdigest().upper()
target.with_name(target.name + '.sha256').write_text(f'{digest}  {target.name}\n', encoding='ascii', newline='\n')
print(f'Built {target} ({len(files)} files, {target.stat().st_size} bytes, SHA256 {digest})')
