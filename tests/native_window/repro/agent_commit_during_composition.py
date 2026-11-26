#!/usr/bin/env python3
"""Reproduction: an agent commit at the current revision lands while the
person is composing in the same title.

Dagda's host owns the composition and does not tell the app that one is
open, so VisiDeck's edit handler cannot decline or defer the agent's
commit. This script prints what happens; it asserts nothing.

    agent_commit_during_composition.py <visideck> <dagda-client>
"""

import json
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path


def main() -> int:
    binary, client = (Path(p).resolve() for p in sys.argv[1:3])
    tmp = Path(tempfile.mkdtemp(prefix="visideck-repro."))
    os.chmod(tmp, 0o700)
    sock = tmp / "visideck.sock"
    env = dict(os.environ)
    env.setdefault("SDL_VIDEODRIVER", "dummy")
    env.setdefault("SDL_RENDER_DRIVER", "software")
    window = subprocess.Popen(
        [str(binary), "--socket", str(sock), "--control-stdin"],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        text=True,
        env=env,
    )

    def control(command: str) -> None:
        window.stdin.write(command + "\n")
        window.stdin.flush()
        print(f"  window: {command!r} -> {window.stdout.readline().strip()}")

    def agent(*args: str) -> dict:
        out = subprocess.run([str(client), str(sock), *args], capture_output=True, text=True)
        reply = json.loads(out.stdout)
        print(f"  agent:  {' '.join(args)} -> {out.stdout.strip()}")
        return reply

    try:
        print(window.stdout.readline().strip())
        row = agent("inspect", "slide.title")["elements"][1]
        title = row["id"]
        y = row["bounds"]["y"] + row["bounds"]["height"] / 2
        # Caret after "Next" (49 px of text at 24 px), then open a composition.
        control(f"click {row['bounds']['x'] + 16 + 49:.0f} {y:.0f}")
        control("preedit sute")
        revision = agent("edits", str(title))["revision"]
        agent("commit", str(title), "replace_text", str(revision), "text", "Agent plan")
        time.sleep(0.1)
        agent("inspect", "slide.title")
        control("text stages")
        time.sleep(0.1)
        agent("inspect", "slide.title")
        agent("inspect", "deck.status")
        control("quit")
        return window.wait(timeout=5)
    finally:
        if window.poll() is None:
            window.kill()


if __name__ == "__main__":
    raise SystemExit(main())
