"""Writes a minimal 1.20.1 `level.dat`, so a benchmark world is only a seed.

A benchmark world has to be identical on every machine and must not be a player's own save. The game
fills in everything this file leaves out the first time it opens the world.
"""

import gzip
import os
import struct

DATA_VERSION = 3465  # 1.20.1


class Byte(int):
    pass


class Int(int):
    pass


class Long(int):
    pass


def _text(value):
    raw = value.encode('utf-8')
    return struct.pack('>H', len(raw)) + raw


def _payload(value):
    """(tag id, bytes) of one NBT value; plain Python types plus Byte/Int/Long."""
    if isinstance(value, (bool, Byte)):
        return 1, struct.pack('>b', int(value))
    if isinstance(value, Long):
        return 4, struct.pack('>q', value)
    if isinstance(value, int):
        return 3, struct.pack('>i', value)
    if isinstance(value, float):
        return 6, struct.pack('>d', value)
    if isinstance(value, str):
        return 8, _text(value)
    if isinstance(value, dict):
        out = b''
        for name, item in value.items():
            tag, body = _payload(item)
            out += struct.pack('>b', tag) + _text(name) + body
        return 10, out + b'\0'
    if isinstance(value, list):
        bodies = [_payload(item) for item in value]
        tag = bodies[0][0] if bodies else 0
        if any(t != tag for t, _ in bodies):
            raise ValueError('an NBT list holds one type')
        return 9, struct.pack('>bi', tag, len(bodies)) + b''.join(b for _, b in bodies)
    raise TypeError(type(value))


FLAT = {'type': 'minecraft:flat', 'settings': {
    'biome': 'minecraft:plains', 'features': Byte(0), 'lakes': Byte(0), 'structure_overrides': [],
    'layers': [{'block': 'minecraft:bedrock', 'height': 1}, {'block': 'minecraft:dirt', 'height': 2},
               {'block': 'minecraft:grass_block', 'height': 1}]}}


def write(folder, name, seed, spawn=(0, 120, 0), flat=False):
    dimensions = {
        'minecraft:overworld': {
            'type': 'minecraft:overworld',
            'generator': {'type': 'minecraft:noise', 'settings': 'minecraft:overworld',
                          'biome_source': {'type': 'minecraft:multi_noise', 'preset': 'minecraft:overworld'}}},
        'minecraft:the_nether': {
            'type': 'minecraft:the_nether',
            'generator': {'type': 'minecraft:noise', 'settings': 'minecraft:nether',
                          'biome_source': {'type': 'minecraft:multi_noise', 'preset': 'minecraft:nether'}}},
        'minecraft:the_end': {
            'type': 'minecraft:the_end',
            'generator': {'type': 'minecraft:noise', 'settings': 'minecraft:end',
                          'biome_source': {'type': 'minecraft:the_end'}}},
    }
    if flat:
        dimensions['minecraft:overworld']['generator'] = FLAT
    data = {
        'DataVersion': DATA_VERSION,
        'version': 19133,
        'Version': {'Id': DATA_VERSION, 'Name': '1.20.1', 'Series': 'main', 'Snapshot': Byte(0)},
        'LevelName': name,
        'GameType': 3,  # spectator
        'allowCommands': Byte(1),
        'hardcore': Byte(0),
        'Difficulty': Byte(0),
        'initialized': Byte(1),
        'SpawnX': spawn[0], 'SpawnY': spawn[1], 'SpawnZ': spawn[2],
        'Time': Long(6000), 'DayTime': Long(6000), 'LastPlayed': Long(0),
        'raining': Byte(0), 'thundering': Byte(0), 'clearWeatherTime': 1000000,
        'GameRules': {'doDaylightCycle': 'false', 'doWeatherCycle': 'false', 'doMobSpawning': 'false',
                      'spawnRadius': '0', 'randomTickSpeed': '0', 'doFireTick': 'false'},
        'DataPacks': {'Enabled': ['vanilla'], 'Disabled': []},
        'WorldGenSettings': {'seed': Long(seed), 'generate_features': Byte(1), 'bonus_chest': Byte(0),
                             'dimensions': dimensions},
    }
    os.makedirs(folder, exist_ok=True)
    tag, body = _payload({'Data': data})
    with gzip.open(os.path.join(folder, 'level.dat'), 'wb') as f:
        f.write(struct.pack('>b', tag) + _text('') + body)
