from datetime import datetime, timezone

import pytest

from labpipe import publish as pub
from labpipe import review as rv
from labpipe import submit as sb

NOW = datetime(2026, 12, 14, tzinfo=timezone.utc)


@pytest.fixture
def shot(tmp_path):
    root = tmp_path / "shows" / "lab" / "sq010" / "sh010"
    (root / "work" / "anim").mkdir(parents=True)
    work = root / "work" / "anim" / "sh010_anim_work.blend"
    work.write_bytes(b"take one")
    pub.publish(work, root, "anim", 1, 48, artist="artist1", now=NOW)
    work.write_bytes(b"take two")
    pub.publish(work, root, "anim", 1, 44, artist="artist1", now=NOW)
    return root


def build(kind, root, version):
    return sb.build_command(kind, root, "anim", version, "farm-x", "queue-y", "deadline")


def params(cmd):
    return dict(cmd[i + 1].split("=", 1) for i, a in enumerate(cmd) if a == "-p")


def test_preview_frames_come_from_the_sidecar(shot):
    cmd = build("preview", shot, 2)
    assert params(cmd)["Frames"] == "1-44"
    assert params(cmd)["Version"] == "v002"
    assert cmd[cmd.index("--priority") + 1] == "70"
    assert "Sha256" not in params(cmd)


def test_final_refused_until_approved(shot):
    with pytest.raises(rv.ReviewError, match="not approved"):
        build("final", shot, 2)
    rv.add_note(shot, "anim", 2, (1, 44), "still floaty")
    with pytest.raises(rv.ReviewError, match="status: notes"):
        build("final", shot, 2)


def test_final_carries_the_approved_hash_at_lower_priority(shot):
    approved = rv.approve(shot, "anim", 2)["sha256"]
    cmd = build("final", shot, 2)
    assert params(cmd)["Sha256"] == approved
    assert params(cmd)["Frames"] == "1-44"
    assert cmd[cmd.index("--priority") + 1] == "50"
    assert cmd[3].endswith("jobs/final")


def test_approving_v002_does_not_unlock_v001(shot):
    rv.approve(shot, "anim", 2)
    with pytest.raises(rv.ReviewError, match="v001 is not approved"):
        build("final", shot, 1)


def test_unpublished_version_refused(shot):
    with pytest.raises(pub.PublishError, match="not published"):
        build("preview", shot, 3)


def test_cli_dry_run_submits_nothing(shot, capsys, monkeypatch):
    monkeypatch.setattr(sb.subprocess, "run", lambda *a, **k: pytest.fail("submitted on --dry-run"))
    rc = sb.main(["preview", "v002", "--shot-root", str(shot), "--task", "anim",
                  "--farm-id", "f", "--queue-id", "q", "--dry-run"])
    assert rc == 0
    assert "Frames=1-44" in capsys.readouterr().out
