# labpipe | Which version did the artist approve?

An animator publishes a 48-frame shot, then trims it to 44 frames. A reviewer approves the second take. Can a stale job still send the first take to the farm?

In this lab, the final render needs approval for the exact version and file contents. The preview can run before approval. That lets artists iterate while keeping an old take out of the final queue.

## Try the approval gate locally

From the repository root on Linux or macOS, use Python 3.10 or newer. Installing pytest requires package access. The tests use temporary files and need no AWS credentials, Blender, GPU or Deadline worker.

```bash
cd pipeline
python3 -m venv .venv
. .venv/bin/activate
python -m pip install 'pytest>=8,<9'
python -m pytest -q tests/test_submit.py -k 'refused_until_approved or approving_v002 or carries_the_approved_hash'
python -m pytest -q
```

These commands are for a POSIX filesystem that supports hard links. The Windows review environment blocked hard-link creation, so a full pytest run remains unverified.

The focused run selects three tests. The full suite contains 20 tests across publishing, review and submission. The small stand-in files exercise version and hash checks without rendering frames.

## Follow one shot through the code

| Step | Decision | Evidence |
| --- | --- | --- |
| Publish | Preserve v001 when the artist creates v002. Record the frame range and SHA-256 digest alongside each file. | [Publisher](labpipe/publish.py) · [Tests](tests/test_publish.py) |
| Preview | Read frames 1–44 from v002 instead of reusing the original 48-frame range. | [Submission tests](tests/test_submit.py) |
| Review | A note leaves the shot awaiting approval. Reject a file whose bytes have changed since publication. | [Review logic](labpipe/review.py) · [Tests](tests/test_review.py) |
| Final | Refuse v001 even after v002 is approved. Include the approved digest in the final job parameters. | [Command builder](labpipe/submit.py) · [Job templates](jobs/) |

## What the tests leave out

A valid command does not establish that a worker will finish the job. In a [separate 40-frame Blender drill](../drills/b2-deadline-worker-kill/README.md), Deadline Cloud took about 5 minutes 12 seconds to requeue work after the worker agent stopped. An orphaned render could still finish a frame. That is why a retry needs a predictable output path, even when the scheduler handles recovery.

This is a local review model. The hash checks file identity. A production service would also need authenticated reviewers and protected approval records.
