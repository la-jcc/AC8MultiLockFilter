"""Run the mock-game Lua tests in a Lua 5.4 interpreter.

    python -I tests/run_tests.py [path/to/lua.exe]

Without an argument it uses `lua54` or `lua` on PATH. The mod is copied to a temporary folder.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

repo = Path(__file__).resolve().parents[1]
lua = sys.argv[1] if len(sys.argv) > 1 else (shutil.which('lua54') or shutil.which('lua') or '')
if not lua:
    sys.exit('no Lua 5.4 interpreter: pass its path')
luac = Path(lua).with_name('luac.exe' if lua.lower().endswith('.exe') else 'luac')
with tempfile.TemporaryDirectory(prefix='multilock_') as folder:
    mod = Path(folder) / 'Mods/AC8MultiLockFilter'
    shutil.copytree(repo / 'multilockfilter', mod)
    runner = Path(folder) / 'run.lua'
    runner.write_text("MOD_ROOT=arg[1]\ndofile(arg[2])\n", encoding='utf-8')
    if luac.exists():
        for script in (mod / 'Scripts').glob('*.lua'):
            if subprocess.run([str(luac), '-p', str(script)]).returncode:
                sys.exit(1)
    result = subprocess.run([lua, str(runner), mod.as_posix(), str(repo / 'tests/harness.lua')])
    sys.exit(result.returncode)
