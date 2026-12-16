import json
import os
from datetime import datetime, timezone

import pytest

from labpipe import publish as pub
from labpipe import review as rv

NOW = datetime(2026, 12, 14, tzinfo=timezone.utc)


@pytest.fixture
def shot(tmp_path):
    root = tmp_path / "shows" / "lab" / "sq010" / "sh010"
    (root / "work" / "anim").mkdir(parents=True)
    work = root / "work" / "anim" / "sh010_anim_work.blend"
    work.write_bytes(b"take one")
    pub.publish(work, root, "anim", 1, 48, artist="artist1", now=NOW)
    return root, work


def test_note_sets_status_and_pins_hash(shot):
    root, _ = shot
    r = rv.add_note(root, "anim", 1, (22, 40), "floats down, no weight on landing", by="artist1", now=NOW)
    sidecar = json.loads((root / "publish/anim/sh010_anim_v001.json").read_text())

    assert r["status"] == "notes"
    assert r["sha256"] == sidecar["sha256"] == r["events"][0]["sha256"]
    assert r["events"][0]["frames"] == [22, 40]
    assert json.loads((root / "review/sh010_anim_v001.review.json").read_text()) == r


def test_history_is_kept_and_status_follows_latest_event(shot):
    root, _ = shot
    rv.add_note(root, "anim", 1, (22, 40), "first", by="artist1", now=NOW)
    r = rv.approve(root, "anim", 1, by="artist1", now=NOW)
    assert [e["action"] for e in r["events"]] == ["note", "approve"]
    assert r["status"] == "approved"


def test_note_outside_frame_range_is_refused(shot):
    root, _ = shot
    with pytest.raises(rv.ReviewError, match="outside v001's range 1-48"):
        rv.add_note(root, "anim", 1, (40, 60), "too far")
    assert rv.load(root, "anim", 1) is None


def test_unpublished_version_is_refused(shot):
    root, _ = shot
    with pytest.raises(rv.ReviewError, match="not published"):
        rv.approve(root, "anim", 2)


def test_tampered_publish_is_refused(shot):
    root, _ = shot
    blend = root / "publish/anim/sh010_anim_v001.blend"
    os.chmod(blend, 0o644)
    blend.write_bytes(b"swapped after publish")
    with pytest.raises(rv.ReviewError, match="no longer matches"):
        rv.approve(root, "anim", 1)


def test_approved_hash_gate(shot):
    root, _ = shot
    with pytest.raises(rv.ReviewError, match="no review file"):
        rv.approved_hash(root, "anim", 1)
    rv.add_note(root, "anim", 1, (22, 40), "floats")
    with pytest.raises(rv.ReviewError, match="status: notes"):
        rv.approved_hash(root, "anim", 1)
    r = rv.approve(root, "anim", 1)
    assert rv.approved_hash(root, "anim", 1) == r["sha256"]


def test_cli_note_accepts_f_prefixed_frames(shot, capsys):
    root, _ = shot
    assert rv.main(["--shot-root", str(root), "--task", "anim",
                    "note", "v001", "f22-f40", "floats"]) == 0
    assert json.loads(capsys.readouterr().out)["events"][0]["frames"] == [22, 40]
