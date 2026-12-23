"""Turns a shaderpack folder or zip plus a profile name into an installed zip with that profile's options."""
import os
import re
import zipfile


def _properties(source):
    if os.path.isdir(source):
        with open(os.path.join(source, 'shaders', 'shaders.properties'), encoding='utf-8') as f:
            return f.read()
    with zipfile.ZipFile(source) as z:
        return z.read('shaders/shaders.properties').decode('utf-8')


def options(source, profile):
    """The option values a profile stands for, as Iris writes them to <pack>.txt."""
    values = {}
    if not profile:
        return values
    text = re.sub(r'\\\r?\n', ' ', _properties(source))
    line = re.search(rf'^\s*profile\.{re.escape(profile)}\s*=(.*)$', text, re.M)
    if not line:
        raise SystemExit(f'{source} has no profile {profile}')
    for word in line.group(1).split():
        if word.startswith('profile.'):
            values.update(options(source, word[8:]))
        elif '=' in word:
            values.update([word.split('=', 1)])
        else:
            values[word.lstrip('!')] = 'false' if word.startswith('!') else 'true'
    return values


def install(source, profile, folder, name, extra=()):
    """Writes <folder>/<name>.zip and <name>.zip.txt; returns the zip's file name."""
    os.makedirs(folder, exist_ok=True)
    target = os.path.join(folder, name + '.zip')
    with zipfile.ZipFile(target, 'w', zipfile.ZIP_DEFLATED) as out:
        if os.path.isdir(source):
            base = os.path.join(source, 'shaders')
            for d, _, files in os.walk(base):
                for f in files:
                    full = os.path.join(d, f)
                    out.write(full, 'shaders/' + os.path.relpath(full, base).replace(os.sep, '/'))
        else:
            with zipfile.ZipFile(source) as z:
                for item in z.infolist():
                    out.writestr(item, z.read(item))
    values = {**options(source, profile), **dict(e.split('=', 1) for e in extra)}
    with open(target + '.txt', 'w', encoding='utf-8') as f:
        f.writelines(f'{k}={v}\n' for k, v in values.items())
    return name + '.zip'
