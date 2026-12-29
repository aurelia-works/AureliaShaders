"""The shader pack verifier checks contents, not just names; no install or GL needed."""
import tempfile
import zipfile
from pathlib import Path

from install_shaderpack import build, verify


def main() -> None:
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        sources = {
            "shaders/shaders.properties": "profile.BALANCED=",
            "shaders/lib/options.glsl": "#define OPTION 1",
            "shaders/test.vsh": "void main(){}",
            "shaders/test.fsh": "void main(){}",
            "LICENSE": "license",
        }
        for name, data in sources.items():
            path = root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(data)
        pack = root / "pack.zip"
        build(root, pack)
        assert verify(pack, root) == []
        with zipfile.ZipFile(pack) as archive:
            entries = {name: archive.read(name) for name in archive.namelist()}

        # A stale option file has correct names and CRC, but must not verify.
        stale = dict(entries, **{"shaders/lib/options.glsl": b"#define OPTION 0"})
        with zipfile.ZipFile(pack, "w") as archive:
            for name, data in stale.items():
                archive.writestr(name, data)
        assert any("shaders/lib/options.glsl" in problem for problem in verify(pack, root))

        # The manifest intentionally excludes caches during packaging.
        cache = root / "shaders/lib/__pycache__/ignored.pyc"
        cache.parent.mkdir()
        cache.write_bytes(b"not a shader")
        build(root, pack)
        assert verify(pack, root) == []

        # Duplicate paths are ambiguous; an additional file is not from this tree.
        with zipfile.ZipFile(pack, "a") as archive:
            archive.writestr("shaders/lib/options.glsl", entries["shaders/lib/options.glsl"])
            archive.writestr("shaders/unexpected.txt", "unknown")
        problems = verify(pack, root)
        assert any("duplicate" in problem for problem in problems)
        assert any("shaders/unexpected.txt" in problem for problem in problems)
    print("PASS: clean, stale-content, ignored-cache, duplicate and foreign-entry cases")


if __name__ == "__main__":
    main()
