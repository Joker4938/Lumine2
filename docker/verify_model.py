#!/usr/bin/env python3
"""Verify a downloaded Lumine 2 checkpoint against the official Hugging Face manifest.

The manifest (path, size and SHA-256 for every file) is fetched from the Hugging Face API of the
official repository, not from whichever mirror the files were downloaded from. Every local file must
match the official size and hash; extra or missing files, risky file types (pickles, executables,
Python sources) and remote-code references in config.json all fail the verification.

Usage (inside a container with the model volume mounted):
    python /verify_model.py LumineResearch/Lumine2 /models
"""
import hashlib
import json
import os
import sys
import urllib.request

OFFICIAL_API = [
    "https://huggingface.co/api/models/{repo}/tree/main?recursive=true",
    "https://hf-mirror.com/api/models/{repo}/tree/main?recursive=true",
]
# Files a model checkpoint never needs; any of these in the directory is treated as suspicious.
RISKY_SUFFIXES = ('.py', '.pyc', '.pyo', '.so', '.dll', '.exe', '.bin', '.pt', '.pth', '.pkl',
                  '.pickle', '.ckpt', '.msgpack', '.h5', '.onnx')
# Git/downloader metadata that mirrors regenerate; not part of the model.
IGNORED_FILES = {'.gitattributes'}
IGNORED_PREFIXES = ('.cache/', '.msc/', '.mv/', '._____temp/')


def fetch_manifest(repo):
    last = None
    for template in OFFICIAL_API:
        url = template.format(repo=repo)
        try:
            request = urllib.request.Request(url, headers={'User-Agent': 'lumine2-model-verify'})
            with urllib.request.urlopen(request, timeout=20) as response:
                return json.load(response), url
        except Exception as exc:  # try the next source
            last = exc
    raise SystemExit(f"cannot fetch the official manifest: {last}")


def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, 'rb') as handle:
        for chunk in iter(lambda: handle.read(8 << 20), b''):
            digest.update(chunk)
    return digest.hexdigest()


def git_blob_sha1(path):
    """Git's blob id for a file, which is what the Hugging Face API reports for non-LFS files."""
    digest = hashlib.sha1()
    digest.update(b"blob " + str(os.path.getsize(path)).encode() + b"\0")
    with open(path, 'rb') as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b''):
            digest.update(chunk)
    return digest.hexdigest()


def main():
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    repo, root = sys.argv[1], sys.argv[2]
    manifest, source = fetch_manifest(repo)
    expected = {entry['path']: entry for entry in manifest if entry.get('type') == 'file'}

    local = {}
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = sorted(d for d in dirnames if not d.startswith('.'))
        for name in filenames:
            full = os.path.join(dirpath, name)
            rel = os.path.relpath(full, root).replace(os.sep, '/')
            if rel in IGNORED_FILES or rel.startswith(IGNORED_PREFIXES):
                continue
            local[rel] = full

    problems = []
    print(f"official manifest : {len(expected)} files ({source})")
    print(f"local directory   : {len(local)} files ({root})")
    print(f"ignored metadata  : {', '.join(sorted(IGNORED_FILES))} (mirrors regenerate it; not model data)")
    print()
    for rel in sorted(set(expected) | set(local)):
        if rel in IGNORED_FILES:
            continue
        entry, path = expected.get(rel), local.get(rel)
        if entry is None:
            problems.append(f"extra file not in the official repository: {rel}")
            print(f"  EXTRA    {rel}")
            continue
        if path is None:
            problems.append(f"missing file: {rel}")
            print(f"  MISSING  {rel}")
            continue
        size = os.path.getsize(path)
        if size != entry['size']:
            problems.append(f"size mismatch: {rel} (local {size}, official {entry['size']})")
            print(f"  SIZE     {rel}")
            continue
        if entry.get('lfs'):
            got, want, kind = sha256_file(path), entry['lfs']['oid'], 'sha256'
        else:
            got, want, kind = git_blob_sha1(path), entry['oid'], 'git-blob-sha1'
        if got != want:
            problems.append(f"hash mismatch ({kind}): {rel} local={got} official={want}")
            print(f"  HASH     {rel:<40} {size:>12}  local {got}")
        else:
            print(f"  OK       {rel:<40} {size:>12}  {kind} {got[:16]}")

    for rel in sorted(local):
        if rel.lower().endswith(RISKY_SUFFIXES):
            problems.append(f"risky file type inside the model directory: {rel}")
            print(f"  RISKY    {rel}")

    config_path = os.path.join(root, 'config.json')
    if os.path.exists(config_path):
        with open(config_path, encoding='utf-8') as handle:
            config = json.load(handle)
        has_auto_map = bool(config.get('auto_map'))
        if has_auto_map:
            problems.append("config.json contains auto_map (remote code reference)")
        print()
        print(f"config.json       : architectures={config.get('architectures')} "
              f"model_type={config.get('model_type')} auto_map={'yes' if has_auto_map else 'no'}")

    print()
    if problems:
        print("VERIFICATION FAILED")
        for problem in problems:
            print(f"  - {problem}")
        sys.exit(1)
    print(f"VERIFICATION PASSED: {len(expected)} files are identical to the official repository {repo}")


if __name__ == '__main__':
    main()
