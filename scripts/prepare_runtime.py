"""Stage pinned, official Windows embeddable Python and Pillow without installation."""
from __future__ import annotations

import argparse
import json
from pathlib import Path, PurePosixPath
import re
import stat
import struct
import subprocess
import zipfile

from release import checked_name, file_hash

# Verify updates from the official CPython files table and the exact PyPI wheel
# record. The script deliberately does not perform network downloads.
PYTHON = {
    "version": "3.14.11",
    "file": "python-3.14.11-embed-amd64.zip",
    "sha256": "52b9775fe08eb7344068fb2ea161482cd78fdccbbe921603271cd60aaaec5964",
    "origin": "https://www.python.org/downloads/release/python-31411/",
}
PILLOW = {
    "version": "13.0.0",
    "file": "pillow-13.0.0-cp314-cp314-win_amd64.whl",
    "sha256": "f7cbb7a64e7ec664775195e4f81923bc8a93d9451b963f844e59118f63147a7a",
    "origin": "https://pypi.org/project/pillow/13.0.0/#files",
    "license": "MIT-CMU and bundled notices; see the wheel's dist-info licenses.",
}
BINARY_SUFFIXES = {".exe", ".dll", ".pyd"}
WHEEL_ROOTS = {"pil", "pillow.libs", "pillow-13.0.0.dist-info"}


def check_artifact(path: Path, pin: dict[str, str]) -> None:
    if path.name.lower() != pin["file"] or file_hash(path) != pin["sha256"]:
        raise ValueError(f"official artifact name or SHA-256 mismatch: {path.name}")


def ensure_x64(data: bytes, name: str) -> None:
    if data[:2] != b"MZ" or len(data) < 64:
        raise ValueError(f"Windows executable header missing: {name}")
    offset = struct.unpack_from("<I", data, 60)[0]
    if data[offset:offset + 6] != b"PE\0\0\x64\x86":
        raise ValueError(f"expected an AMD64 PE binary: {name}")


def safe_files(archive: zipfile.ZipFile, wheel: bool):
    seen: set[str] = set()
    if len(archive.infolist()) > 3000 or sum(f.file_size for f in archive.infolist()) > 220 * 1024**2:
        raise ValueError("unexpected embedded archive size")
    for entry in archive.infolist():
        raw = entry.filename.rstrip("/")
        checked_name(raw)
        if entry.is_dir():
            continue
        key = raw.casefold()
        if key in seen or stat.S_IFMT(entry.external_attr >> 16) not in (0, stat.S_IFREG):
            raise ValueError(f"duplicate or linked runtime file: {raw}")
        seen.add(key)
        if wheel and key.split("/", 1)[0] not in WHEEL_ROOTS:
            raise ValueError(f"unexpected Pillow wheel member: {raw}")
        if not wheel and "/" in raw:
            raise ValueError(f"non-root entry in CPython embeddable ZIP: {raw}")
        data = archive.read(entry)
        if PurePosixPath(raw).suffix.lower() in BINARY_SUFFIXES:
            ensure_x64(data, raw)
        yield raw, data


def prepare(interpreter: Path, wheel: Path, output: Path) -> None:
    check_artifact(interpreter, PYTHON)
    check_artifact(wheel, PILLOW)
    with zipfile.ZipFile(interpreter) as python_zip, zipfile.ZipFile(wheel) as pillow_zip:
        python_files = dict(safe_files(python_zip, False))
        pillow_files = dict(safe_files(pillow_zip, True))
    if "LICENSE.txt" not in python_files or not any(
        name.casefold().startswith("pillow-13.0.0.dist-info/licenses/") and
        PurePosixPath(name).name.startswith("LICENSE") for name in pillow_files
    ):
        raise ValueError("missing CPython, Pillow or bundled license files")
    metadata = pillow_files["pillow-13.0.0.dist-info/WHEEL"].decode("utf-8")
    if not re.search(r"^Tag: cp314-cp314-win_amd64$", metadata, re.M):
        raise ValueError("Pillow wheel does not identify standard CPython 3.14 AMD64")
    pth = "python314._pth"
    config = python_files[pth].decode("utf-8")
    if any(not line.startswith("#") and line.strip() not in {"python314.zip", ".", ""}
           for line in config.splitlines()):
        raise ValueError("unrecognized baseline Python isolation configuration")
    python_files[pth] = (config.rstrip() + "\npackages\n").encode("utf-8")
    output.mkdir()
    for prefix, contents in ((output, python_files), (output / "packages", pillow_files)):
        for raw, data in contents.items():
            dest = prefix.joinpath(*PurePosixPath(raw).parts)
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_bytes(data)
    origin = {"python": PYTHON, "pillow": PILLOW,
              "modification": "Added the app-local packages entry to python314._pth only."}
    (output / "ORIGINS.json").write_text(json.dumps(origin, indent=2) + "\n", encoding="utf-8")
    result = subprocess.run(
        [str(output / "python.exe"), "-X", "utf8", "-B", "-c",
         "import json, struct, sys; from PIL import Image, __version__; "
         "assert Image.new('RGB', (1,1)).tobytes() == b'\\x00\\x00\\x00'; "
         "print(json.dumps(dict(python=sys.version.split()[0], "
         "pillow=__version__, bits=struct.calcsize('P')*8)))"],
        cwd=output, capture_output=True, text=True, timeout=12,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0), check=True,
    )
    observed = json.loads(result.stdout)
    if observed != {"python": PYTHON["version"], "pillow": PILLOW["version"], "bits": 64}:
        raise ValueError(f"embedded runtime identity mismatch: {observed}")
    print(result.stdout.strip())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--python-zip", required=True, type=Path)
    parser.add_argument("--pillow-wheel", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path, help="a new empty runtime directory")
    arguments = parser.parse_args()
    prepare(arguments.python_zip, arguments.pillow_wheel, arguments.output.absolute())
