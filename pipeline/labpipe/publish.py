"""Publish a work file as an immutable, versioned file plus a JSON metadata sidecar.

Seed of roadmap item P1 (S1 step 2). Standard library only.

    <shot_root>/publish/<task>/<shot>_<task>_v001.blend
    <shot_root>/publish/<task>/<shot>_<task>_v001.json

Rules:
- Versions come from publishing, never from saving. Next version = highest existing + 1.
- A published file is never overwritten: both files are created with an exclusive
  hard link (fails if the name exists) and then made read-only.
- Publishing bytes identical to the latest version is refused: nothing changed.
- The frame range is *declared* by the publisher, not read from the file
  (that needs bpy: roadmap P2). The sidecar says so.
"""

from __future__ import annotations

import argparse
import getpass
import hashlib
import json
import os
import re
import shutil
import stat
import sys
import tempfile
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path

SCHEMA_VERSION = 1
READ_ONLY = stat.S_IRUSR | stat.S_IRGRP | stat.S_IROTH  # 0o444
_CHUNK = 1024 * 1024


class PublishError(Exception):
    """A publish was refused; nothing was written."""


@dataclass(frozen=True)
class ShotContext:
    show: str
    sequence: str
    shot: str
    root: Path

    @classmethod
    def from_root(cls, root: Path) -> "ShotContext":
        """<anything>/<show>/<sequence>/<shot> -> context. P1 replaces this with G8 show files."""
        root = root.expanduser().resolve()
        if len(root.parts) < 4:
            raise PublishError(f"shot root too shallow to hold show/sequence/shot: {root}")
        return cls(show=root.parent.parent.name, sequence=root.parent.name, shot=root.name, root=root)


def sha256_of(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(_CHUNK), b""):
            h.update(chunk)
    return h.hexdigest()


def existing_versions(publish_dir: Path, shot: str, task: str, ext: str) -> list[int]:
    pattern = re.compile(rf"^{re.escape(shot)}_{re.escape(task)}_v(\d{{3,}}){re.escape(ext)}$")
    if not publish_dir.is_dir():
        return []
    return sorted(int(m.group(1)) for p in publish_dir.iterdir() if (m := pattern.match(p.name)))


def _write_exclusive(dest: Path, write) -> None:
    """Write via a temp file in the same directory, then hard-link it to `dest`.

    os.link fails with FileExistsError if `dest` exists, so an existing version can
    never be overwritten, even by two publishes racing for the same number.
    """
    fd, tmp = tempfile.mkstemp(dir=dest.parent, prefix=".tmp-publish-")
    try:
        with os.fdopen(fd, "wb") as f:
            write(f)
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp, READ_ONLY)
        os.link(tmp, dest)
    finally:
        os.unlink(tmp)


def publish(
    source: Path,
    shot_root: Path,
    task: str,
    frame_start: int,
    frame_end: int,
    fps: float = 24.0,
    artist: str | None = None,
    source_note: str | None = None,
    now: datetime | None = None,
) -> dict:
    """Publish `source`; return the sidecar dict that was written."""
    source = Path(source)
    if not source.is_file():
        raise PublishError(f"no such file: {source}")
    if frame_end < frame_start:
        raise PublishError(f"frame range {frame_start}-{frame_end} ends before it starts")
    if not re.fullmatch(r"[a-z][a-z0-9]*", task):
        raise PublishError(f"task must be lowercase letters/digits: {task!r}")

    ctx = ShotContext.from_root(Path(shot_root))
    ext = source.suffix
    publish_dir = ctx.root / "publish" / task
    publish_dir.mkdir(parents=True, exist_ok=True)

    digest = sha256_of(source)
    versions = existing_versions(publish_dir, ctx.shot, task, ext)
    if versions:
        latest = publish_dir / f"{ctx.shot}_{task}_v{versions[-1]:03d}.json"
        if latest.is_file() and json.loads(latest.read_text())["sha256"] == digest:
            raise PublishError(f"identical to v{versions[-1]:03d} (sha256 {digest[:12]}); nothing to publish")
    version = (versions[-1] + 1) if versions else 1

    stem = f"{ctx.shot}_{task}_v{version:03d}"
    dest = publish_dir / f"{stem}{ext}"
    sidecar_path = publish_dir / f"{stem}.json"

    # Copy, then hash the copy: the recorded hash describes the published bytes,
    # even if the artist saves the work file again mid-publish.
    def copy_source(f):
        with source.open("rb") as src:
            shutil.copyfileobj(src, f, _CHUNK)

    _write_exclusive(dest, copy_source)
    published_digest = sha256_of(dest)
    if published_digest != digest:
        dest.unlink()  # needs write on the directory, not the file
        raise PublishError("work file changed while publishing; save, then publish again")

    sidecar = {
        "schema": SCHEMA_VERSION,
        "show": ctx.show,
        "sequence": ctx.sequence,
        "shot": ctx.shot,
        "task": task,
        "version": version,
        "file": dest.name,
        "sha256": published_digest,
        "size_bytes": dest.stat().st_size,
        "frame_start": frame_start,
        "frame_end": frame_end,
        "fps": fps,
        "frame_range_source": "declared",
        "artist": artist or getpass.getuser(),
        "source_note": source_note,
        "source_path": str(source.resolve()),
        "published_at": (now or datetime.now(timezone.utc)).isoformat(timespec="seconds"),
    }
    body = (json.dumps(sidecar, indent=2) + "\n").encode()
    _write_exclusive(sidecar_path, lambda f: f.write(body))
    return sidecar


def _frame_range(text: str) -> tuple[int, int]:
    m = re.fullmatch(r"(-?\d+)-(-?\d+)", text)
    if not m:
        raise argparse.ArgumentTypeError("use START-END, e.g. 1-48")
    return int(m.group(1)), int(m.group(2))


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("source", type=Path, help="work file to publish")
    p.add_argument("--shot-root", type=Path, required=True, help="e.g. ~/shows/lab/sq010/sh010")
    p.add_argument("--task", required=True, help="e.g. anim")
    p.add_argument("--frames", type=_frame_range, required=True, help="START-END, e.g. 1-48")
    p.add_argument("--fps", type=float, default=24.0)
    p.add_argument("--artist", help="defaults to the login name")
    p.add_argument("--source-note", help="review note this version answers (omit for none)")
    a = p.parse_args(argv)
    try:
        sidecar = publish(a.source, a.shot_root, a.task, *a.frames, fps=a.fps,
                          artist=a.artist, source_note=a.source_note)
    except PublishError as e:
        print(f"publish refused: {e}", file=sys.stderr)
        return 1
    print(json.dumps(sidecar, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
