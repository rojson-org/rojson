"""Writes THIRD-PARTY-LICENSES.txt for the packages that ship compiled Rust code.

python tools/third_party_licenses.py           writes the files
python tools/third_party_licenses.py --check   fails if a file is out of date
"""

import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PACKAGES = {
    "packages/python/Cargo.toml": "packages/python/THIRD-PARTY-LICENSES.txt",
    "packages/php-ext/core/Cargo.toml": "packages/php-ext/THIRD-PARTY-LICENSES.txt",
}
ACCEPTED = {"MIT", "Apache-2.0", "Zlib"}
VENDORED = {
    "libdeflate-sys": [("libdeflate", "libdeflate", "https://github.com/ebiggers/libdeflate")],
    "libmimalloc-sys": [("c_src/mimalloc/v3", "mimalloc", "https://github.com/microsoft/mimalloc")],
}
FILE_NAMES = ["LICENSE-MIT", "LICENSE", "LICENSE.txt", "LICENSE.md", "COPYING"]
RULE = "=" * 78


def cargo(command, manifest, *options):
    line = ["cargo", command, "--locked", "--manifest-path", str(ROOT / manifest), *options]
    return subprocess.run(line, check=True, capture_output=True, text=True).stdout


def license_text(folder):
    for name in FILE_NAMES:
        if (folder / name).is_file():
            return (folder / name).read_text(encoding="utf-8").strip()
    raise SystemExit(f"{folder}: no license file")


def standard_library():
    root = subprocess.run(["rustc", "--print", "sysroot"], check=True, capture_output=True, text=True).stdout.strip()
    text = (Path(root) / "share/doc/rust/licenses/MIT.txt").read_text(encoding="utf-8").strip()
    text = text.replace("Copyright (c) <year> <copyright holders>", "Copyright (c) The Rust Project Contributors")
    return "Rust standard library", "MIT OR Apache-2.0", "https://github.com/rust-lang/rust", text


def components(manifest):
    tree = cargo("tree", manifest, "--edges", "normal,no-proc-macro", "--target", "all", "--prefix", "none", "--format", "{p}")
    used = {tuple(line.split()[:2]) for line in tree.splitlines() if line.strip()}
    for package in json.loads(cargo("metadata", manifest, "--format-version", "1"))["packages"]:
        if package["source"] is None or (package["name"], "v" + package["version"]) not in used:
            continue
        choices = package["license"].replace("/", " OR ").split(" OR ")
        if not ACCEPTED.intersection(choice.strip() for choice in choices):
            raise SystemExit(f"{package['name']}: check the license {package['license']}")
        folder = Path(package["manifest_path"]).parent
        title = f"{package['name']} {package['version']}"
        yield title, package["license"], package["repository"], license_text(folder)
        for path, name, address in VENDORED.get(package["name"], []):
            yield f"{name}, inside {title}", "MIT", address, license_text(folder / path)


def notice(manifest):
    parts = ["The compiled files of this package include the software below, under these licenses."]
    for title, license_name, address, text in [*components(manifest), standard_library()]:
        parts.append(f"{RULE}\n{title}\nLicense: {license_name}\n{address}\n{RULE}\n\n{text}")
    return "\n\n".join(parts) + "\n"


def main():
    check, outdated = "--check" in sys.argv, []
    for manifest, target in PACKAGES.items():
        text, path = notice(manifest), ROOT / target
        if check and (not path.exists() or path.read_text(encoding="utf-8") != text):
            outdated.append(target)
        elif not check:
            path.write_text(text, encoding="utf-8")
            print(target)
    if outdated:
        raise SystemExit("Out of date: " + ", ".join(outdated))


main()
