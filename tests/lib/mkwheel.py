"""mkwheel.py <out dir> <name> <version> — writes a minimal pure-Python wheel offline, for the tests of the
hash-pinned Python tools (tests/supply-tools.sh). The package has one console script, <name>, that prints
"<name> <version>". Prints the wheel's path.
"""

import base64
import hashlib
import sys
import zipfile
from pathlib import Path


def record_line(path: str, data: bytes) -> str:
    digest = (
        base64.urlsafe_b64encode(hashlib.sha256(data).digest()).rstrip(b"=").decode()
    )
    return f"{path},sha256={digest},{len(data)}"


def main() -> None:
    out, name, version = Path(sys.argv[1]), sys.argv[2], sys.argv[3]
    mod = name.replace("-", "_")
    dist = f"{mod}-{version}.dist-info"
    files = {
        f"{mod}/__init__.py": f'def main():\n    print("{name} {version}")\n'.encode(),
        f"{dist}/METADATA": f"Metadata-Version: 2.1\nName: {name}\nVersion: {version}\n".encode(),
        f"{dist}/WHEEL": b"Wheel-Version: 1.0\nGenerator: mkwheel\nRoot-Is-Purelib: true\nTag: py3-none-any\n",
        f"{dist}/entry_points.txt": f"[console_scripts]\n{name} = {mod}:main\n".encode(),
    }
    record = [record_line(p, d) for p, d in files.items()] + [f"{dist}/RECORD,,"]
    files[f"{dist}/RECORD"] = ("\n".join(record) + "\n").encode()
    out.mkdir(parents=True, exist_ok=True)
    whl = out / f"{mod}-{version}-py3-none-any.whl"
    with zipfile.ZipFile(whl, "w", zipfile.ZIP_DEFLATED) as z:
        for p, d in files.items():
            z.writestr(p, d)
    print(whl)


if __name__ == "__main__":
    main()
