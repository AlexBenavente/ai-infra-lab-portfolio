import hashlib
import json
import stat
from datetime import datetime, timezone

import pytest

from labpipe import publish as pub


@pytest.fixture
def shot(tmp_path):
    root = tmp_path / "shows" / "lab" / "sq010" / "sh010"
    (root / "work" / "anim").mkdir(parents=True)
    work = root / "work" / "anim" / "sh010_anim_work.blend"
    work.write_bytes(b"take one")
    return root, work


def run(root, work, **kw):
    kw.setdefault("now", datetime(2026, 12, 11, tzinfo=timezone.utc))
    return pub.publish(work, root, "anim", 1, 48, artist="artist1", **kw)


def test_first_publish_is_v001_with_sidecar(shot):
    root, work = shot
    side = run(root, work)
    out = root / "publish" / "anim"
    blend, meta = out / "sh010_anim_v001.blend", out / "sh010_anim_v001.json"

    assert side["version"] == 1
    assert blend.read_bytes() == b"take one"
    assert json.loads(meta.read_text()) == side
    assert side["sha256"] == hashlib.sha256(b"take one").hexdigest()
    assert (side["show"], side["sequence"], side["shot"]) == ("lab", "sq010", "sh010")
    assert (side["frame_start"], side["frame_end"], side["frame_range_source"]) == (1, 48, "declared")
    assert side["source_note"] is None


def test_published_files_are_read_only(shot):
    root, work = shot
    run(root, work)
    for f in (root / "publish" / "anim").iterdir():
        assert stat.S_IMODE(f.stat().st_mode) == 0o444, f.name


def test_changed_work_file_becomes_v002_and_v001_is_untouched(shot):
    root, work = shot
    v1 = run(root, work)
    work.write_bytes(b"take two")
    v2 = run(root, work, source_note="f22-30: no weight on landing")

    assert v2["version"] == 2
    assert v2["source_note"] == "f22-30: no weight on landing"
    assert (root / "publish/anim/sh010_anim_v001.blend").read_bytes() == b"take one"
    assert v1["sha256"] != v2["sha256"]


def test_identical_bytes_are_refused(shot):
    root, work = shot
    run(root, work)
    with pytest.raises(pub.PublishError, match="identical to v001"):
        run(root, work)
    assert len(list((root / "publish" / "anim").iterdir())) == 2


def test_existing_version_is_never_overwritten(shot, monkeypatch):
    root, work = shot
    run(root, work)
    work.write_bytes(b"take two")
    # Simulate a racing publisher that already took v002's number.
    monkeypatch.setattr(pub, "existing_versions", lambda *a: [1])
    (root / "publish/anim/sh010_anim_v002.blend").write_bytes(b"someone else")
    with pytest.raises(FileExistsError):
        run(root, work)
    assert (root / "publish/anim/sh010_anim_v002.blend").read_bytes() == b"someone else"


def test_backwards_frame_range_is_refused(shot):
    root, work = shot
    with pytest.raises(pub.PublishError, match="ends before it starts"):
        pub.publish(work, root, "anim", 48, 1)


def test_cli_prints_sidecar(shot, capsys):
    root, work = shot
    assert pub.main([str(work), "--shot-root", str(root), "--task", "anim", "--frames", "1-48"]) == 0
    assert json.loads(capsys.readouterr().out)["file"] == "sh010_anim_v001.blend"
