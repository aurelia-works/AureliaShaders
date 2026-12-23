"""Keeps one bench game open and feeds it harness scripts.

    python tools/ingame/session.py start  --world nat|station|PATH [--mod JAR ...] [--rd 12] [--size 1920x1080]
    python tools/ingame/session.py pack   --source DIR|ZIP --profile NAME --name NAME [--set OPTION=VALUE ...]
    python tools/ingame/session.py run    script.txt [--measure] [--timeout SECONDS]
    python tools/ingame/session.py stop

`RADIANCE_HOME` (default ~/radiance/run) holds the cache, worlds, game folder and results; nothing is written
to a player's instance. Worlds are copied before they are opened. `--measure` waits for, then holds, the
machine's shared measuring lock (RADIANCE_LOCK) so two benchmarks never run at once.
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import game  # noqa: E402
import level  # noqa: E402
import packs  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
HOME = os.environ.get('RADIANCE_HOME', os.path.expanduser('~/radiance/run'))
LOCK = os.environ.get('RADIANCE_LOCK', os.path.expanduser('~/aurelia-lod/out/horizon/MEASURING'))
CACHE = os.path.join(HOME, 'cache')
MODS = {'1.20.1': [('sodium', 'mc1.20.1-0.5.13-fabric'), ('iris', '1.7.6+1.20.1'), ('indium', '1.0.36+mc1.20.1'), ('fabric-api', '0.92.7+1.20.1')],
        '1.20.4': [('sodium', 'mc1.20.4-0.5.8'), ('iris', '1.7.2+1.20.4'), ('indium', '1.0.30+mc1.20.4'), ('fabric-api', '0.97.2+1.20.4')]}
OPTIONS = {
    'enableVsync': 'false', 'maxFps': '260', 'fov': '0.0', 'gamma': '0.5', 'graphicsMode': '1', 'ao': 'true',
    'biomeBlendRadius': '2', 'renderClouds': '"true"', 'pauseOnLostFocus': 'false', 'bobView': 'false',
    'fullscreen': 'false', 'guiScale': '2', 'particles': '0', 'mipmapLevels': '4', 'entityShadows': 'true',
    'simulationDistance': '5', 'soundCategory_master': '0.0', 'tutorialStep': 'none', 'onboardAccessibility': 'false',
    'skipMultiplayerWarning': 'true', 'joinedFirstServer': 'true', 'telemetryOptInExtra': 'false',
}


def folder(mc):
    return os.path.join(HOME, f'game-{mc}')


def state():
    with open(os.path.join(HOME, 'session.json'), encoding='utf-8') as f:
        return json.load(f)


def world(name):
    if name in ('nat', 'station'):
        path = os.path.join(HOME, 'worlds', name)
        if not os.path.isfile(os.path.join(path, 'level.dat')):
            level.write(path, name, 20261223, spawn=(0, -40, 0) if name == 'station' else (0, 120, 0), flat=name == 'station')
        return path
    if not os.path.isfile(os.path.join(name, 'level.dat')):
        raise SystemExit(f'{name} is not a save folder')
    return name


def start(a):
    if os.path.exists(os.path.join(HOME, 'session.json')):
        raise SystemExit('a session is already recorded; stop it first')
    if lock_holder() not in (None, 'us'):
        raise SystemExit(f'the machine is measuring for someone else: {lock_holder()}')
    here, target = folder(a.mc), os.path.join(folder(a.mc), 'saves', 'BENCH')
    for d in ('mods', 'saves', 'radiance/queue'):
        shutil.rmtree(os.path.join(here, d), ignore_errors=True)
        os.makedirs(os.path.join(here, d))
    shutil.copytree(world(a.world), target, ignore=shutil.ignore_patterns('session.lock'))
    jars = [game.modrinth(CACHE, a.mc, *m) for m in MODS[a.mc]] + a.mod
    jars.append(os.path.join(HERE, 'harness', 'build', 'libs', 'radiance-harness-1.jar'))
    for jar in jars:
        shutil.copy2(jar, os.path.join(here, 'mods'))
    os.makedirs(os.path.join(here, 'config'), exist_ok=True)
    os.makedirs(os.path.join(here, 'shaderpacks'), exist_ok=True)
    with open(os.path.join(here, 'config', 'iris.properties'), 'w') as f:
        f.write('enableShaders=false\ndisableUpdateMessage=true\n')
    with open(os.path.join(here, 'options.txt'), 'w', encoding='utf-8') as f:
        f.writelines(f'{k}:{v}\n' for k, v in {**OPTIONS, 'renderDistance': str(a.rd)}.items())
    width, height = map(int, a.size.split('x'))
    log = os.path.join(HOME, 'game.log')
    proc = game.launch(CACHE, here, a.mc, 'BENCH', log, a.heap, width, height, a.jvm)
    with open(os.path.join(HOME, 'session.json'), 'w', encoding='utf-8') as f:
        json.dump({'pid': proc.pid, 'mc': a.mc, 'world': a.world, 'rd': a.rd, 'size': a.size, 'heap': a.heap,
                   'mods': sorted(os.path.basename(j) for j in jars)}, f, indent=1)
    end = time.time() + a.timeout
    while time.time() < end:
        if proc.poll() is not None:
            os.remove(os.path.join(HOME, 'session.json'))
            raise SystemExit(f'the game exited with {proc.returncode}; see {log}')
        with open(log, encoding='utf-8', errors='replace') as f:
            if 'joined the game' in f.read():
                time.sleep(3)
                game._hide(proc.pid)
                print('ready, pid', proc.pid)
                return
        time.sleep(1)
    raise SystemExit('the world did not open in time; the game is still running')


def alive(pid):
    import psutil
    return psutil.pid_exists(pid) and 'java' in psutil.Process(pid).name().lower()


def lock_holder():
    """Who holds the shared measuring lock: None, 'us' or their label."""
    try:
        with open(LOCK, encoding='utf-8') as f:
            label = f.read().strip()
    except FileNotFoundError:
        return None
    return 'us' if label.startswith('radiance') else label or 'unknown'


def take_lock(label, timeout=1800):
    if not os.path.isdir(os.path.dirname(LOCK)):
        return False
    if lock_holder() == 'us':
        return False  # the caller took it for the whole session
    end = time.time() + timeout
    while True:
        try:
            with open(LOCK, 'x', encoding='utf-8') as f:
                f.write(label + '\n')
            return True
        except FileExistsError:
            if time.time() > end:
                raise SystemExit(f'{LOCK} is still held by another benchmark')
            time.sleep(5)


def sample(pid, rows, stop):
    import psutil
    proc = psutil.Process(pid)
    psutil.cpu_percent()
    proc.cpu_percent()
    while not stop.wait(1.0):
        row = {'t': time.time(), 'cpuAll': psutil.cpu_percent(), 'cpuGame': proc.cpu_percent() / psutil.cpu_count(),
               'rssMiB': proc.memory_info().rss >> 20}
        try:
            out = subprocess.run(['nvidia-smi', '--query-gpu=utilization.gpu,memory.used,clocks.gr,power.draw', '--format=csv,noheader,nounits'],
                                 capture_output=True, text=True, timeout=5).stdout.split(',')
            row.update(gpu=float(out[0]), vramMiB=float(out[1]), clock=float(out[2]), watts=float(out[3]))
        except (OSError, ValueError, IndexError, subprocess.SubprocessError):
            pass
        rows.append(row)


def vram(pid):
    """The game's own dedicated GPU memory in MiB, from Windows' per-process counter; None elsewhere."""
    if os.name != 'nt':
        return None
    query = f"(Get-Counter '\\GPU Process Memory(pid_{pid}_*)\\Dedicated Usage').CounterSamples | Measure-Object CookedValue -Sum | % Sum"
    out = subprocess.run(['powershell', '-NoProfile', '-Command', query], capture_output=True, text=True).stdout.strip()
    try:
        return round(float(out) / 2 ** 20)
    except ValueError:
        return None


def run(a):
    s = state()
    here = folder(s['mc'])
    name = f'{time.time_ns()}.txt'
    queue = os.path.join(here, 'radiance', 'queue')
    locked = take_lock('radiance bench') if a.measure else False
    rows, stop = [], threading.Event()
    try:
        if a.measure:
            threading.Thread(target=sample, args=(s['pid'], rows, stop), daemon=True).start()
        shutil.copyfile(a.script, os.path.join(queue, name + '.part'))
        os.replace(os.path.join(queue, name + '.part'), os.path.join(queue, name))
        end = time.time() + a.timeout
        while time.time() < end:
            if os.path.exists(os.path.join(queue, name + '.done')):
                stop.set()
                if a.measure:
                    label = a.label or os.path.splitext(os.path.basename(a.script))[0]
                    with open(os.path.join(here, 'radiance', 'out', label + '.usage.json'), 'w') as f:
                        json.dump({'session': s, 'vramGameMiB': vram(s['pid']), 'rows': rows}, f)
                return
            if os.path.exists(os.path.join(queue, name + '.failed')):
                raise SystemExit('the script failed; see ' + os.path.join(HOME, 'game.log'))
            if not alive(s['pid']):
                raise SystemExit('the game has gone; see ' + os.path.join(HOME, 'game.log'))
            time.sleep(0.25)
        raise SystemExit('timed out')
    finally:
        stop.set()
        if locked:
            os.remove(LOCK)


def stop(_):
    import psutil
    s = state()
    if alive(s['pid']):
        proc = psutil.Process(s['pid'])
        path = os.path.join(folder(s['mc']), 'radiance', 'queue', 'zz-quit.txt')
        with open(path, 'w') as f:
            f.write('quit\n')
        try:
            proc.wait(40)
        except psutil.TimeoutExpired:
            proc.terminate()  # our own process, recorded by start
    os.remove(os.path.join(HOME, 'session.json'))


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(required=True)
    c = sub.add_parser('start')
    c.add_argument('--world', default='nat')
    c.add_argument('--mc', default='1.20.1')
    c.add_argument('--mod', action='append', default=[])
    c.add_argument('--jvm', action='append', default=[])
    c.add_argument('--rd', type=int, default=12)
    c.add_argument('--heap', default='4G')
    c.add_argument('--size', default='1920x1080')
    c.add_argument('--timeout', type=int, default=240)
    c.set_defaults(go=start)
    c = sub.add_parser('pack')
    c.add_argument('--source', required=True)
    c.add_argument('--profile')
    c.add_argument('--name', required=True)
    c.add_argument('--mc', default='1.20.1')
    c.add_argument('--set', action='append', default=[])
    c.set_defaults(go=lambda a: print(packs.install(a.source, a.profile, os.path.join(folder(a.mc), 'shaderpacks'), a.name, a.set)))
    c = sub.add_parser('run')
    c.add_argument('script')
    c.add_argument('--measure', action='store_true')
    c.add_argument('--label', help='name of the usage file --measure writes')
    c.add_argument('--timeout', type=int, default=600)
    c.set_defaults(go=run)
    c = sub.add_parser('stop')
    c.set_defaults(go=stop)
    a = p.parse_args()
    a.go(a)


if __name__ == '__main__':
    main()
