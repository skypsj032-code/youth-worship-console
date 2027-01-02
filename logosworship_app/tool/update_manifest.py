"""Build public update metadata from an already signed APK."""
import argparse
import hashlib
import json
from pathlib import Path
import re

VERSION = r"[0-9]+(?:\.[0-9]+)+"
REPO = "skypsj032-code/youth-worship-console"
PRIVATE = re.compile(
    r"(?:secret|password|token|keystore|bearer|api[-_ ]?key|비밀번호|인증\s*키)"
    r"|(?:gh[pousr]_|github_pat_|AKIA[A-Z0-9]{16}|-----BEGIN)"
    r"|(?:[A-Za-z]:[/\\]|[/\\]{2}|(?:^|\s)/\w|(?:\.{1,2})[/\\]|[/\\])"
    r"|(?:\.(?:jks|p12|pem|keystore|env)\b|\b(?:localhost|internal|private)\b)"
    r"|(?:[A-Za-z0-9_+=-]{32,}|[\x00-\x1f<>])",
    re.IGNORECASE,
)

def check_notes(notes):
    if not isinstance(notes, list) or not notes:
        raise ValueError("Missing public release notes")
    if any(not isinstance(note, str) or not note.strip() or PRIVATE.search(note) for note in notes):
        raise ValueError("Unsafe public release notes")
    return list(dict.fromkeys(note.strip() for note in notes))

def version_from_pubspec(text):
    matches = re.findall(r"^version:[ \t]+(" + VERSION + r")\+([1-9][0-9]*)[ \t]*$", text, re.M)
    if len(matches) != 1 or len(re.findall(r"^version\s*:", text, re.M)) != 1:
        raise ValueError("Expected one numeric Flutter version")
    name, code = matches[0]
    if int(code) > 2100000000:
        raise ValueError("Android versionCode out of range")
    return name, int(code)

def parse_notes(text):
    # Deliberately accept only a literal map of quoted, single-line public text.
    match = re.fullmatch(r"\s*const\s+Map<String,\s*List<String>>\s+kReleaseNotes\s*=\s*\{(.*)\};\s*", text, re.S)
    if not match:
        raise ValueError("Expected literal kReleaseNotes map")
    rest = match[1].strip()
    result = {}
    while rest:
        entry = re.match(r"'(" + VERSION + r")'\s*:\s*\[((?:\s*'[^'\\$\r\n]*'\s*,)*\s*)\]\s*,", rest)
        if not entry or entry[1] in result:
            raise ValueError("Invalid release notes literal")
        result[entry[1]] = check_notes(re.findall(r"'([^']*)'", entry[2]))
        rest = rest[entry.end():].strip()
    return result

def generate(root, apk):
    app = root / "logosworship_app"
    name, code = version_from_pubspec((app / "pubspec.yaml").read_text(encoding="utf-8"))
    notes = parse_notes((app / "lib/core/release_notes.dart").read_text(encoding="utf-8"))
    if name not in notes:
        raise ValueError("Add public notes for the current version")
    manifest = root / "docs/update.json"
    old = json.loads(manifest.read_text(encoding="utf-8")) if manifest.exists() else {}
    if old.get("versionCode", 0) > code or (
        old.get("versionCode") == code and old.get("versionName") != name
    ):
        raise ValueError("Version must not go backwards or reuse another version code")
    history = {}
    for entry in old.get("changelog", []):
        version = entry["version"]
        if not isinstance(version, str) or not re.fullmatch(VERSION, version):
            raise ValueError("Invalid history version")
        history[version] = check_notes(entry["changes"])
    history.update(notes)
    def parts(value):
        return tuple(map(int, value.split(".")))
    digest = hashlib.sha256()
    with apk.open("rb") as stream:
        if stream.read(4) != b"PK\x03\x04":
            raise ValueError("Invalid APK header")
        stream.seek(0)
        while chunk := stream.read(1024 * 1024):
            digest.update(chunk)
    sha = digest.hexdigest()
    if old.get("versionCode") == code and old.get("sha256") not in (None, "", sha):
        raise ValueError("A changed APK requires a new versionCode")
    asset = f"LogosWorship-{name}.apk"
    data = {
        "versionName": name, "versionCode": code, "driveFileId": "",
        "downloadUrl": f"https://github.com/{REPO}/releases/download/v{name}/{asset}",
        "sha256": sha, "notes": notes[name],
        "changelog": [
            {"version": v, "changes": history[v]}
            for v in sorted(history, key=parts, reverse=True) if parts(v) <= parts(name)
        ],
    }
    markdown = f"## LogosWorship v{name}\n\n" + "".join(f"- {line}\n" for line in notes[name])
    markdown += f"\nAPK: {asset}\n\nSHA-256: {sha}\n"
    return manifest, data, markdown

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--repo-root", type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument("--apk", type=Path, required=True)
    parser.add_argument("--release-notes-out", type=Path, required=True)
    args = parser.parse_args()
    try:
        path, data, markdown = generate(args.repo_root, args.apk)
        args.release_notes_out.write_text(markdown, encoding="utf-8")
        path.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    except (OSError, ValueError, TypeError, AttributeError, KeyError):
        parser.exit(1, "Update manifest generation blocked: verify APK, version and public notes.\n")

if __name__ == "__main__":
    main()
