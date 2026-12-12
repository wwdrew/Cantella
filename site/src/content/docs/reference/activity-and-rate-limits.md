---
title: "Activity, jobs and rate limits"
description: Background work, how to retry it, and how requests to outside services are paced.
---

## What it does

Nearly everything slow in Cantella (scans, reading, cataloguing, fingerprinting, fetches, artwork, conversion, rip-log checks, ReplayGain, downloads) runs as a **background job**. **Activity & Jobs** shows them; the bar and drawer along the bottom show them in short form. **Rate limits** keep Cantella within each outside service's limits, so a big library fills in gradually.

## How it works

### Activity
- Backed by the job table. Each job has a human **label**, optional **progress** (throttled) and a friendly **error**.
- **Drawer**: one line per thing in progress. A job that reports progress (a scan) has its own line; the others share one line per kind of work, counting finished and failed jobs since the line appeared. Work finished before the line appeared isn't counted. **Jobs started by a timer are left out.** Failures are counted until you've seen them. A very long queue is one counted line.
- **Page**: every job of the past week, newest first, filtered by **state** and **kind**; a side panel shows every attempt's error. Per job: **Retry**, **Run now** (waiting to retry or scheduled), **Cancel** (kept, and retryable). **Retry all** reruns the failures the filter shows; **Cancel all** stops a kind's unfinished jobs. Viewers can't.
- **After a restart**: jobs left running are failed so they can be retried and don't block new ones (single node assumed).
- **Duplicates**: a job still waiting is never queued again, however old.
- The database pool is kept bigger than the queues can use at once.

### Rate limits and lanes
Each outside service (MusicBrainz, Discogs, and so on) allows one request per interval, across the whole app. Callers ask first, naming a **lane**:
- **interactive** always goes first: someone's waiting.
- **identity** works out what a release or artist is.
- **detail** fills in what's known about an artist.
- **refresh** keeps old data fresh.
The last three share requests by weight (**6 : 3 : 1** by default), request by request, so a long job can't starve the rest. An empty lane gives its share to the others, and an idle lane doesn't save it up. Someone who stops waiting isn't served. A job's lane is set from what it does (an Editor's request is interactive; background refreshes use refresh).

## Examples

- You press **Look again at all** on editions: those jobs run in the identity lane, while opening an album page (interactive) jumps ahead of them.
- A scan job fails on a locked folder: the side panel shows the error; fix it and press **Retry**.

## Corner cases

| Case | What happens | Test |
|---|---|---|
| Queued job listed by its label | Yes | ✅ `activity_test` |
| Progress recorded and broadcast | Yes | ✅ `activity_test` |
| Editors retry; Viewers can't | Enforced | ✅ `activity_test` |
| Work interrupted by restart is failed | Retryable | ✅ `activity_test` |
| Batch shares a line; own-progress job has its own | Yes | ✅ `activity_test` |
| Timer jobs left out | Yes | ✅ `activity_test` |
| Failure counts until seen | Yes | ✅ `activity_test` |
| Filter by state and kind | Yes | ✅ `activity_test` |
| Cancel all of a kind | Yes | ✅ `activity_test` |
| Very long queue | One counted line | ✅ `activity_test` |
| Waiting jobs aren't queued twice | Yes | ✅ `job_uniqueness_test`, `worker_settings_test` |
| Requests spaced; interactive first | Yes | ✅ `rate_limit_test` |
| Lanes by weight, none starved; idle gives share; no catch-up | Yes | ✅ `rate_limit_test` |
| Lane set per job | Yes | ✅ `rate_limit_test` |
| Real service rate-limit responses (HTTP 429) | Backed off | ◐ per-client tests |
| Several app nodes | Not supported | ❌ |

## Tests

`activity_test`, `rate_limit_test`, `job_uniqueness_test`, `worker_settings_test`, `queue_split_test`.

## Gaps

- Single-node only: restart recovery assumes one node.
- Rate-limit behaviour on real 429 responses is tested per service, not centrally.
