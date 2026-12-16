"""Submit a preview or final render of a published version to Deadline Cloud.

Everything the job needs comes from files, never from typing:
- frames and file name from the publish sidecar;
- for a final, the hash from the review file, via review.approved_hash(),
  which refuses unless the version is approved and its bytes are unchanged.

Farm and queue ids: --farm-id/--queue-id, or LABPIPE_FARM_ID/LABPIPE_QUEUE_ID.
Deadline CLI: DEADLINE_CLI, default ~/deadline-cli/bin/deadline.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shlex
import subprocess
import sys
from pathlib import Path

from labpipe.publish import PublishError, ShotContext
from labpipe.review import approved_hash

JOBS_DIR = Path(__file__).resolve().parent.parent / "jobs"
PRIORITY = {"preview": 70, "final": 50}  # previews jump ahead of finals in the queue


def _version(text: str) -> int:
    m = re.fullmatch(r"v?(\d+)", text)
    if not m:
        raise argparse.ArgumentTypeError("use v001 or 1")
    return int(m.group(1))


def build_command(kind: str, shot_root: Path, task: str, version: int,
                  farm_id: str, queue_id: str, deadline_cli: str) -> list[str]:
    if kind not in PRIORITY:
        raise PublishError(f"unknown job kind: {kind}")
    ctx = ShotContext.from_root(Path(shot_root))
    v = f"v{version:03d}"
    sidecar_path = ctx.root / "publish" / task / f"{ctx.shot}_{task}_{v}.json"
    if not sidecar_path.is_file():
        raise PublishError(f"not published: {sidecar_path.name} does not exist")
    sidecar = json.loads(sidecar_path.read_text())

    params = {
        "ShotRoot": str(ctx.root),
        "Shot": ctx.shot,
        "Task": task,
        "Version": v,
        "Frames": f"{sidecar['frame_start']}-{sidecar['frame_end']}",
    }
    if kind == "final":
        params["Sha256"] = approved_hash(ctx.root, task, version)  # the gate

    cmd = [deadline_cli, "bundle", "submit", str(JOBS_DIR / kind),
           "--farm-id", farm_id, "--queue-id", queue_id,
           "--priority", str(PRIORITY[kind]), "--yes"]
    for k, val in params.items():
        cmd += ["-p", f"{k}={val}"]
    return cmd


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("kind", choices=sorted(PRIORITY))
    p.add_argument("version", type=_version)
    p.add_argument("--shot-root", type=Path, required=True)
    p.add_argument("--task", required=True)
    p.add_argument("--farm-id", default=os.environ.get("LABPIPE_FARM_ID"))
    p.add_argument("--queue-id", default=os.environ.get("LABPIPE_QUEUE_ID"))
    p.add_argument("--dry-run", action="store_true", help="print the command, submit nothing")
    a = p.parse_args(argv)
    if not (a.farm_id and a.queue_id):
        p.error("farm and queue ids needed: --farm-id/--queue-id or LABPIPE_FARM_ID/LABPIPE_QUEUE_ID")
    cli = os.environ.get("DEADLINE_CLI", str(Path.home() / "deadline-cli/bin/deadline"))
    try:
        cmd = build_command(a.kind, a.shot_root, a.task, a.version, a.farm_id, a.queue_id, cli)
    except PublishError as e:
        print(f"submit refused: {e}", file=sys.stderr)
        return 1
    print(shlex.join(cmd))
    if a.dry_run:
        return 0
    return subprocess.run(cmd).returncode


if __name__ == "__main__":
    sys.exit(main())
