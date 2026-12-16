"""Per-version review file: frame-anchored notes and an approval, pinned to a content hash.

Stand-in for production tracking (roadmap G5, Kitsu). Standard library only.

    <shot_root>/review/<shot>_<task>_v001.review.json

Rules:
- The review file is append-only history: every note or approval is an event.
  `status` is derived from the latest decision and written for humans to read.
- Every event records the sha256 it was made against, copied from the publish
  sidecar, and the published file is re-hashed first: you cannot review bytes
  that differ from what was published.
- Note frames must sit inside the version's frame range.
- `approved_hash()` is what a final render must use (S1 step 7), never "latest".
"""

from __future__ import annotations

import argparse
import getpass
import json
import os
import re
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path

from labpipe.publish import PublishError, ShotContext, sha256_of

SCHEMA_VERSION = 1
STATUSES = ("pending", "notes", "approved")


class ReviewError(PublishError):
    """A review action was refused; nothing was written."""


def _paths(shot_root: Path, task: str, version: int) -> tuple[ShotContext, Path, Path]:
    ctx = ShotContext.from_root(Path(shot_root))
    stem = f"{ctx.shot}_{task}_v{version:03d}"
    sidecar = ctx.root / "publish" / task / f"{stem}.json"
    review = ctx.root / "review" / f"{stem}.review.json"
    return ctx, sidecar, review


def _verified_sidecar(sidecar_path: Path) -> dict:
    if not sidecar_path.is_file():
        raise ReviewError(f"not published: {sidecar_path.name} does not exist")
    sidecar = json.loads(sidecar_path.read_text())
    published = sidecar_path.parent / sidecar["file"]
    actual = sha256_of(published)
    if actual != sidecar["sha256"]:
        raise ReviewError(f"{published.name} no longer matches its sidecar hash: refusing to review it")
    return sidecar


def load(shot_root: Path, task: str, version: int) -> dict | None:
    _, _, review_path = _paths(shot_root, task, version)
    return json.loads(review_path.read_text()) if review_path.is_file() else None


def _record(shot_root, task, version, event: dict) -> dict:
    ctx, sidecar_path, review_path = _paths(shot_root, task, version)
    sidecar = _verified_sidecar(sidecar_path)
    review = load(shot_root, task, version) or {
        "schema": SCHEMA_VERSION,
        "show": ctx.show, "sequence": ctx.sequence, "shot": ctx.shot,
        "task": task, "version": version, "file": sidecar["file"],
        "sha256": sidecar["sha256"],
        "status": "pending",
        "events": [],
    }
    if review["sha256"] != sidecar["sha256"]:
        raise ReviewError("review file and publish sidecar disagree on the hash")
    if event.get("frames"):
        start, end = event["frames"]
        if not (sidecar["frame_start"] <= start <= end <= sidecar["frame_end"]):
            raise ReviewError(
                f"frames {start}-{end} outside v{version:03d}'s range "
                f"{sidecar['frame_start']}-{sidecar['frame_end']}")
    event = {**event, "sha256": sidecar["sha256"]}
    review["events"].append(event)
    review["status"] = {"note": "notes", "approve": "approved"}[event["action"]]

    review_path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=review_path.parent, prefix=".tmp-review-")
    with os.fdopen(fd, "w") as f:
        f.write(json.dumps(review, indent=2) + "\n")
    os.replace(tmp, review_path)  # atomic: readers see the old file or the new one
    return review


def _stamp(by: str | None, now: datetime | None) -> dict:
    return {"by": by or getpass.getuser(),
            "at": (now or datetime.now(timezone.utc)).isoformat(timespec="seconds")}


def add_note(shot_root, task, version, frames: tuple[int, int], text: str,
             by: str | None = None, now: datetime | None = None) -> dict:
    if not text.strip():
        raise ReviewError("empty note")
    return _record(shot_root, task, version,
                   {"action": "note", "frames": list(frames), "text": text, **_stamp(by, now)})


def approve(shot_root, task, version, by: str | None = None, now: datetime | None = None) -> dict:
    return _record(shot_root, task, version, {"action": "approve", **_stamp(by, now)})


def approved_hash(shot_root, task, version) -> str:
    """The hash a final render must use. Raises unless the version is approved and unchanged."""
    review = load(shot_root, task, version)
    if not review or review["status"] != "approved":
        raise ReviewError(f"v{version:03d} is not approved "
                          f"(status: {review['status'] if review else 'no review file'})")
    _, sidecar_path, _ = _paths(shot_root, task, version)
    if _verified_sidecar(sidecar_path)["sha256"] != review["sha256"]:
        raise ReviewError("approved hash does not match the published file")
    return review["sha256"]


def _frames(text: str) -> tuple[int, int]:
    m = re.fullmatch(r"f?(\d+)(?:-f?(\d+))?", text)
    if not m:
        raise argparse.ArgumentTypeError("use START-END or a single frame, e.g. 22-40")
    start = int(m.group(1))
    return start, int(m.group(2) or start)


def _version(text: str) -> int:
    m = re.fullmatch(r"v?(\d+)", text)
    if not m:
        raise argparse.ArgumentTypeError("use v001 or 1")
    return int(m.group(1))


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--shot-root", type=Path, required=True)
    p.add_argument("--task", required=True)
    p.add_argument("--by", help="defaults to the login name")
    sub = p.add_subparsers(dest="cmd", required=True)
    n = sub.add_parser("note", help="add a frame-anchored note (status -> notes)")
    n.add_argument("version", type=_version)
    n.add_argument("frames", type=_frames)
    n.add_argument("text")
    a = sub.add_parser("approve", help="approve this version's hash (status -> approved)")
    a.add_argument("version", type=_version)
    s = sub.add_parser("show", help="print the review file")
    s.add_argument("version", type=_version)
    args = p.parse_args(argv)
    try:
        if args.cmd == "note":
            out = add_note(args.shot_root, args.task, args.version, args.frames, args.text, by=args.by)
        elif args.cmd == "approve":
            out = approve(args.shot_root, args.task, args.version, by=args.by)
        else:
            out = load(args.shot_root, args.task, args.version)
            if out is None:
                raise ReviewError(f"no review file for v{args.version:03d}")
    except PublishError as e:
        print(f"review refused: {e}", file=sys.stderr)
        return 1
    print(json.dumps(out, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
