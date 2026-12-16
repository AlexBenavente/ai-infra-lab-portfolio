# B2 — Kill a Deadline Cloud worker mid-job

**Date:** 2026-12-03 · **Cost:** under $0.01 (about 30 min of one connected worker at
$0.015/worker-hour) · **Farm:** `lab-farm`, queue `lab-queue`, customer-managed fleet `lab-cmf`
(one worker, running in WSL on my PC)

## Scenario
A 40-frame Blender job (`bundle/template.yaml`: one task per frame, Cycles on CPU, about 15 s a
frame). Kill the worker agent with `kill -9` mid-job, as a power cut or a crashed render node
would. Watch what the service does with the stranded work, restart, then jump the queue with a
high-priority job.

## Timeline (UTC)
Sources: my terminal checks, output file mtimes, the agent log
(`/var/log/amazon/deadline/worker-agent.log`, local time) and `list-sessions-for-worker`.

| Time | Event |
|---|---|
| 16:38:59 | Worker agent started; fleet `workerCount` 1, worker `IDLE` |
| 16:41:44 | 40-frame job's first session starts |
| 16:42 | Frame 1 done (about 1 min from submit to first frame) |
| 16:44:12.66 | Frame 9: Blender exits 0, agent logs `SUCCEEDED` locally |
| 16:44:12.73 | Frame 10: Blender starts (pid 1224435) |
| **~16:44:13** | **`kill -9` on the agent**: its log goes silent here |
| 16:44:30 | `out_0010.png` written, by a Blender nobody was tracking any more |
| 16:45:55 | Service still shows the dead worker `RUNNING`; tasks: 8 `SUCCEEDED`, 1 `RUNNING`, 2 `SCHEDULED` |
| **16:49:25** | **Service ends the dead worker's session** (~5 min 12 s after the kill); worker `NOT_RESPONDING`, its tasks back to `READY` |
| 16:56:02 | Agent restarted: "Worker identity loaded from prior run", the **same worker id** |
| 16:56:28 | Frame 9 rendered **again** (26 s after the restart) |
| 16:56:44 | Frame 10 rendered **again** |
| 17:01:45.9 | `B2 urgent` submitted: priority 90 vs 50, frames 101–103 |
| 17:02:00, 17:02:17 | Two more priority-50 frames (30, 31) finished first |
| 17:02:18 | Worker ends the priority-50 session, opens one for the urgent job |
| 17:02:32 – 17:03:05 | Urgent frames 101–103 |
| 17:03:07 | Back to the 40-frame job in a new session; job done 17:05:33 |
| 17:07:48 | Ctrl-C once: agent sets itself `STOPPED` before exiting |

## What broke, and what the service did
- **The service took about 5 minutes to notice the crash.** A dead worker kept showing `RUNNING`
  until the service gave up on its heartbeats (a heartbeat is the worker's regular "I'm alive"
  check-in) and ended its session at 16:49:25.
- **The stranded work was requeued automatically, not failed.** That was the in-flight task *and*
  the work the worker had fetched ahead (`SCHEDULED`; the log shows `QueuedActionCount: 2`). No
  retry by hand was needed; the work waited for a worker.
- **Two different kinds of lost work:**
  - **Frame 9 finished but was never reported.** The agent normally reports each completion within
    0.3–5 s; the kill landed inside that gap.
  - **Frame 10 was finished by an orphan.** `kill -9` stops only the agent, not the Blender it had
    started, which rendered on and wrote its frame 17 s later. Nothing was tracking it. My `pgrep`
    at 16:49 came too late to see it (it matched only `snapfuse`, the Blender snap's mount process,
    a false match like the one in `docs/traps.md` §9).
- **Both frames were rendered twice.** That was safe only because the task is **idempotent**
  (running it twice gives the same result): each task overwrites one fixed file path. A task that
  appended to a file or named its output by timestamp would leave duplicates or corrupt output.
  On a real farm, the orphan is also an untracked process using the node's CPU and writing to
  shared storage after the scheduler thinks the node is dead.

## Priorities
- I predicted about 2 low-priority frames would finish before the urgent job started, because the
  worker would already have them in hand. **Exactly 2 did** (frames 30 and 31; frame 29 finished
  0.14 s after the submit), which matches the queue depth of 2 in the log.
- Submit to the urgent job's first frame starting: about **31 s**. Submit to its first frame done:
  about **47 s**.
- **Priority decides what a worker takes next; it never interrupts a running task.** The wait
  for a hot job is about the length of the work already in flight or fetched. With 15 s frames that
  is trivial; with 40-minute frames, the same 2 frames is over an hour, and the fix is a wrangler
  cancelling or requeueing tasks by hand.

## Time to recover
The crash itself needed no action: the requeue was automatic after about 5 minutes. Rendering
resumed 12 minutes after the kill, and that was set by when I restarted the agent. Cost of the
crash: 2 frames rendered twice, plus the idle gap.

## Not tested
- **A clean stop mid-frame.** The job had already finished when I pressed Ctrl-C, so the only
  thing seen was the agent setting itself `STOPPED` before exiting, compared with a dead worker
  sitting at `RUNNING` for 5 minutes. Whether a clean stop hands its in-flight task straight back,
  and whether it stops its Blender, is still open.
- Killing the whole process group (`kill -9 -<pgid>`), which would take Blender down too, like a
  real power cut.

## What changed afterward
- `docs/traps.md` §7: the queue status `SCHEDULING` means "able to schedule", not "work is
  waiting"; the warning sign is `SCHEDULING_BLOCKED` (budget). Checked against the API reference on
  2026-12-03, because I had expected `IDLE`. Also: `kill -9` on the agent orphans the running
  render.
- Design rule for S1 and P1: **render tasks must be idempotent**, writing a fixed output path per
  frame, because after a crash the farm will run some of them twice.
- Habit: when a process dies, check its children at once, not minutes later.
