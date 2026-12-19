#!/usr/bin/env python3
"""Turns Alpine's root file system tar plus our overlay folder into an initramfs, without unpacking anything to disk."""
import gzip, os, sys, tarfile

def main(rootfs, overlay, out):
    entries = {}  # path -> (mode, link count, data, (major, minor))
    with tarfile.open(rootfs) as tar:
        for m in tar:
            path = m.name.removeprefix("./").strip("/")
            if not path or path == ".":
                continue
            perm = m.mode & 0o7777
            if m.isdir():   entries[path] = (0o040000 | perm, b"")
            elif m.issym(): entries[path] = (0o120777, m.linkname.encode())
            elif m.islnk(): entries[path] = entries[m.linkname.removeprefix("./").strip("/")]
            elif m.isfile():entries[path] = (0o100000 | perm, tar.extractfile(m).read())
    repos = "etc/apk/repositories"
    mode, data = entries[repos]
    # apk checks the signature of every package list, so plain http is safe here and much faster in an emulator.
    entries[repos] = (mode, data.replace(b"https://", b"http://"))
    for folder, _, files in os.walk(overlay):
        rel = os.path.relpath(folder, overlay)
        if rel != "." and rel not in entries:
            entries[rel] = (0o040755, b"")
        for name in files:
            full = os.path.join(folder, name)
            path = os.path.normpath(os.path.join(rel, name))
            run = path == "init" or path.startswith("usr/bin/")
            with open(full, "rb") as f:
                entries[path] = (0o100755 if run else 0o100644, f.read())
    blob = bytearray()
    def add(path, mode, data, ino):
        name = path.encode() + b"\0"
        fields = (ino, mode, 0, 0, 1, 1767225600, len(data), 0, 0, 0, 0, len(name), 0)
        blob.extend(b"070701" + b"".join(b"%08X" % f for f in fields) + name)
        blob.extend(b"\0" * (-len(blob) % 4)); blob.extend(data); blob.extend(b"\0" * (-len(blob) % 4))
    for ino, path in enumerate(sorted(entries), 1):
        add(path, *entries[path], ino)
    add("TRAILER!!!", 0, b"", 0)
    with open(out, "wb") as raw, gzip.GzipFile(fileobj=raw, mode="wb", compresslevel=9, mtime=0) as f:
        f.write(blob)

main(*sys.argv[1:4])
