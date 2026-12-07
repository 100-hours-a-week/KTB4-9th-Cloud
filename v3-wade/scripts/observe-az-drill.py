#!/usr/bin/env python3
"""Record public Wade health and state changes from outside EKS."""

import argparse
import json
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from urllib.error import HTTPError, URLError
from urllib.request import urlopen


CHECKS = {
    "daily-problems": (
        "https://wade.cosmoscode.site/api/daily-problems",
        "message",
        "daily_problems_retrieval_success",
    ),
    "grafana": ("https://grafana-wade.cosmoscode.site/api/health", "database", "ok"),
}
HTTP_TIMEOUT = 4
FAILURES_TO_MARK_DOWN = 2
SUCCESSES_TO_RECOVER = 2


def utc_now():
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds")


def emit(run_id, event, **fields):
    entry = {"time_utc": utc_now(), "run_id": run_id, "event": event, **fields}
    print(json.dumps(entry, ensure_ascii=False), flush=True)


def probe(check):
    url, key, expected = check
    started = time.monotonic()
    status = None
    error = None
    try:
        with urlopen(url, timeout=HTTP_TIMEOUT) as response:
            status = response.status
            body = json.load(response)
        if status != 200 or not isinstance(body, dict) or body.get(key) != expected:
            error = "unexpected response"
    except HTTPError as exc:
        status = exc.code
        error = "HTTP error"
    except (URLError, OSError, ValueError) as exc:
        error = type(exc).__name__
    return {
        "ok": error is None,
        "http": status,
        "elapsed_ms": round((time.monotonic() - started) * 1000),
        "error": error,
    }


def update_check(run_id, check, result, state):
    was_down, failures, successes = state
    if result["ok"]:
        failures, successes = 0, successes + 1
    else:
        failures, successes = failures + 1, 0
    if not was_down and failures >= FAILURES_TO_MARK_DOWN:
        emit(run_id, "state_change", check=check, state="down")
        was_down = True
    elif was_down and successes >= SUCCESSES_TO_RECOVER:
        emit(run_id, "state_change", check=check, state="recovered")
        was_down = False
    return was_down, failures, successes


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run-id", required=True)
    parser.add_argument("--seconds", type=int, default=300)
    parser.add_argument("--interval", type=int, default=5)
    args = parser.parse_args()
    if args.interval < 1 or args.seconds < 1:
        parser.error("Duration and interval must be positive.")
    deadline = time.monotonic() + args.seconds
    states = {name: (False, 0, 0) for name in CHECKS}
    try:
        with ThreadPoolExecutor(max_workers=len(CHECKS)) as pool:
            while (started := time.monotonic()) < deadline:
                pending = {name: pool.submit(probe, check) for name, check in CHECKS.items()}
                for name, future in pending.items():
                    result = future.result()
                    emit(args.run_id, "probe", check=name, **result)
                    states[name] = update_check(args.run_id, name, result, states[name])
                time.sleep(max(0, min(started + args.interval, deadline) - time.monotonic()))
    except KeyboardInterrupt:
        emit(args.run_id, "observer_stopped", reason="operator")
        return 130
    emit(args.run_id, "observer_stopped", reason="duration_elapsed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
