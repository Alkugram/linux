#!/usr/bin/env python3
"""Writes the masked keys of a package (Sources/AlkuCore/BuiltInKeys.swift) from ~/.config/AlkuGram. Prints no key.

keys.py write FILE         makes FILE (mode 600)
keys.py check PATH...      fails when a package's files hold a key in plain
"""
import json, os, re, secrets, sys

folder = os.path.expanduser("~/.config/AlkuGram")


def keys():
    with open(os.path.join(folder, "api.json")) as f:
        api = json.load(f)
    with open(os.path.join(folder, "client-key")) as f:
        client = f.read().strip().lower()
    number, code = int(api["api_id"]), str(api["api_hash"]).strip().lower()
    if not (0 < number < 1 << 32 and re.fullmatch("[0-9a-f]{32}", code) and re.fullmatch("[0-9a-f]{64}", client)):
        sys.exit("keys.py: api.json or client-key is not written right")
    return number, bytes.fromhex(code), bytes.fromhex(client)


def write(path):
    number, code, client = keys()
    plain = number.to_bytes(4, "little") + code + client
    mask = secrets.token_bytes(len(plain))
    with os.fdopen(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb") as f:
        f.write(b"ALKEYS1\n" + mask + bytes(a ^ b for a, b in zip(plain, mask)))


def check(paths):
    _, code, client = keys()
    plain = [form for key in (code, client) for form in (key, key.hex().encode(), key.hex().upper().encode())]
    count = 0
    for root in paths:
        for path in [root] if os.path.isfile(root) else [os.path.join(d, n) for d, _, names in os.walk(root) for n in names]:
            if os.path.islink(path):
                continue
            count += 1
            with open(path, "rb") as f:
                data = f.read()
            if any(form in data for form in plain):
                sys.exit(f"keys.py: a key stands in plain in {path}")
    print(f"keys.py: {count} files, no key in plain")


if len(sys.argv) == 3 and sys.argv[1] == "write":
    write(sys.argv[2])
elif len(sys.argv) > 2 and sys.argv[1] == "check":
    check(sys.argv[2:])
else:
    sys.exit(__doc__)
