"""A self-contained Minecraft + Fabric client for the in-game bench: own folder, own worlds, no launcher.

Nothing here opens or changes a player's instance. Mojang's files are checked against their published SHA-1;
Modrinth's against the SHA-512 its API gives. The window is moved off-screen (it keeps rendering at full
size) and only the process started here is ever stopped. The launch recipe follows Aurelia LOD's
tools/horizon/localgame.py.
"""
import ctypes
import hashlib
import json
import os
import platform
import shutil
import subprocess
import threading
import time
import urllib.parse
import urllib.request

LOADER = '0.20.1'
MANIFEST = 'https://piston-meta.mojang.com/mc/game/version_manifest_v2.json'
OS_NAME = {'Windows': 'windows', 'Darwin': 'osx', 'Linux': 'linux'}[platform.system()]
AGENT = {'User-Agent': 'shaderpack-bench/1'}


def digest(path, kind='sha1'):
    h = hashlib.new(kind)
    with open(path, 'rb') as f:
        for block in iter(lambda: f.read(1 << 20), b''):
            h.update(block)
    return h.hexdigest()


def fetch(url, path, want=None, kind='sha1'):
    if os.path.isfile(path) and (want is None or digest(path, kind) == want):
        return path
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with urllib.request.urlopen(urllib.request.Request(url, headers=AGENT), timeout=120) as r, open(path + '.part', 'wb') as f:
        shutil.copyfileobj(r, f)
    if want is not None and digest(path + '.part', kind) != want:
        os.remove(path + '.part')
        raise SystemExit(f'checksum mismatch for {url}')
    os.replace(path + '.part', path)
    return path


def read_json(path):
    with open(path, encoding='utf-8') as f:
        return json.load(f)


def _allowed(library):
    rules = library.get('rules')
    ok = not rules
    for rule in rules or ():
        if rule.get('os', {}).get('name') in (None, OS_NAME):
            ok = rule['action'] == 'allow'
    return ok


def install(cache, mc):
    """Downloads what is missing; returns (classpath, main class, assets folder, asset index)."""
    manifest = read_json(fetch(MANIFEST, os.path.join(cache, 'manifest.json')))
    entry = next(v for v in manifest['versions'] if v['id'] == mc)
    info = read_json(fetch(entry['url'], os.path.join(cache, f'{mc}.json'), entry['sha1']))
    fabric = read_json(fetch(f'https://meta.fabricmc.net/v2/versions/loader/{mc}/{LOADER}/profile/json',
                             os.path.join(cache, f'fabric-{LOADER}-{mc}.json')))
    libs, path, seen = os.path.join(cache, 'libraries'), [], set()
    for library in fabric['libraries']:  # first: Fabric's ASM must win over Minecraft's
        group, artifact, version = library['name'].split(':')[:3]
        relative = f"{group.replace('.', '/')}/{artifact}/{version}/{artifact}-{version}.jar"
        seen.add(f'{group}:{artifact}')
        path.append(fetch(library['url'].rstrip('/') + '/' + relative, os.path.join(libs, relative)))
    for library in info['libraries']:
        artifact = library.get('downloads', {}).get('artifact')
        if artifact and _allowed(library) and ':'.join(library['name'].split(':')[:2]) not in seen:
            path.append(fetch(artifact['url'], os.path.join(libs, artifact['path']), artifact['sha1']))
    client = info['downloads']['client']
    path.append(fetch(client['url'], os.path.join(cache, f'{mc}-client.jar'), client['sha1']))
    assets, index = os.path.join(cache, 'assets'), info['assetIndex']
    objects = read_json(fetch(index['url'], os.path.join(assets, 'indexes', index['id'] + '.json'), index['sha1']))
    for item in objects['objects'].values():
        name = f"{item['hash'][:2]}/{item['hash']}"
        target = os.path.join(assets, 'objects', name)
        if not (os.path.isfile(target) and os.path.getsize(target) == item['size']):
            fetch('https://resources.download.minecraft.net/' + name, target, item['hash'])
    return path, fabric['mainClass'], assets, index['id']


def modrinth(cache, mc, project, version):
    """One mod jar by project slug and exact version number."""
    query = urllib.parse.urlencode({'loaders': '["fabric"]', 'game_versions': f'["{mc}"]'})
    listing = fetch(f'https://api.modrinth.com/v2/project/{project}/version?{query}',
                    os.path.join(cache, 'mods', f'{project}-{mc}.json'))
    found = next((v for v in read_json(listing) if v['version_number'] == version), None)
    if found is None:
        raise SystemExit(f"{project} {version} is not listed for {mc}: "
                         + ', '.join(v['version_number'] for v in read_json(listing)[:8]))
    file = next((f for f in found['files'] if f['primary']), found['files'][0])
    return fetch(file['url'], os.path.join(cache, 'mods', mc, file['filename']), file['hashes']['sha512'], 'sha512')


def _hide(pid):
    from ctypes import wintypes
    user, found = ctypes.windll.user32, []

    @ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)
    def visit(window, _):
        owner = wintypes.DWORD()
        user.GetWindowThreadProcessId(window, ctypes.byref(owner))
        if owner.value == pid and user.IsWindowVisible(window):
            found.append(window)
        return True

    user.EnumWindows(visit, 0)
    user.SetWindowPos.argtypes = [wintypes.HWND, wintypes.HWND] + [ctypes.c_int] * 4 + [wintypes.UINT]
    user.GetWindowLongW.argtypes = [wintypes.HWND, ctypes.c_int]
    user.SetWindowLongW.argtypes = [wintypes.HWND, ctypes.c_int, ctypes.c_long]
    for window in found:
        style = user.GetWindowLongW(window, -20)
        user.SetWindowLongW(window, -20, (style | 0x80 | 0x08000000) & ~0x40000)  # no taskbar entry, no focus
        user.SetWindowPos(window, None, -32000, -32000, 0, 0, 0x0001 | 0x0004 | 0x0010)
    return len(found)


def hide(game, seconds=240):
    if os.name != 'nt':
        return

    def loop():
        end = time.time() + seconds
        while time.time() < end and game.poll() is None and not _hide(game.pid):
            time.sleep(0.02)

    threading.Thread(target=loop, daemon=True).start()


def launch(cache, folder, mc, world, log, heap='4G', width=1920, height=1080, jvm=()):
    path, main, assets, index = install(cache, mc)
    java = os.path.join(os.environ['JAVA_HOME'], 'bin', 'java') if os.environ.get('JAVA_HOME') else 'java'
    args = [java, f'-Xmx{heap}', '-XX:+UseG1GC', '-XX:MaxGCPauseMillis=25', '-Dfile.encoding=UTF-8',
            '-Dfabric.log.disableAnsi=true', *(['-XstartOnFirstThread'] if OS_NAME == 'osx' else []), *jvm,
            '-cp', os.pathsep.join(path), main, '--username', 'Bench', '--uuid', '0' * 31 + '1', '--accessToken', '0',
            '--userType', 'legacy', '--version', mc, '--versionType', 'bench', '--gameDir', folder,
            '--assetsDir', assets, '--assetIndex', index, '--width', str(width), '--height', str(height),
            '--quickPlaySingleplayer', world]
    game = subprocess.Popen(args, cwd=folder, stdout=open(log, 'wb'), stderr=subprocess.STDOUT)
    hide(game)
    return game
