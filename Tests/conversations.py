#!/usr/bin/env python3
"""Plays spoken conversations to Jarvis and checks what it does. Needs ffmpeg.

Speech comes from macOS `say`, Claude is replaced by fake_claude.py, and actions are only described.
"""
import os, subprocess, sys, tempfile
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
JARVIS = sys.argv[1]
# name: (seconds, [(when, words)], text that must appear in this order)
SCENARIOS = {
    "follow-up without the name": (27, [(4, "Jarvis, what time is it?"), (10, "Set the volume to thirty percent."), (24, "I think we should buy some bread.")],
        ["heard: what time is it", "tool: set_volume", "state: standby"]),
    "confirmation": (28, [(4, "Jarvis, please quit the Finder."), (10, "Yes, go ahead."), (16, "Please quit Finder again."), (22, "No, don't do that.")],
        ["state: confirming", "confirmed: true", "state: confirming", "confirmed: false", "did not confirm"]),
    "interruption": (26, [(4, "Jarvis, tell me a story."), (12, "Jarvis, stop."), (18, "Jarvis, give me a system status report.")],
        ["heard: tell me a story", "interrupted", "state: standby", "tool: system_status"]),
}

def run(item):
    name, (length, lines, expected) = item
    with tempfile.TemporaryDirectory() as folder:
        inputs, filters = [], []
        for n, (when, words) in enumerate(lines):
            clip = f"{folder}/{n}.aiff"
            subprocess.run(["say", "-v", "Samantha", "-o", clip, words], check=True)
            inputs += ["-i", clip]
            filters.append(f"[{n}]adelay={when * 1000}:all=1[a{n}]")
        # A little room noise, so silence isn't perfectly silent.
        inputs += ["-f", "lavfi", "-t", str(length), "-i", "anoisesrc=a=0.003"]
        mix = "".join(f"[a{n}]" for n in range(len(lines))) + f"[{len(lines)}]amix=inputs={len(lines) + 1}:normalize=0[o]"
        subprocess.run(["ffmpeg", "-y", "-loglevel", "error", *inputs, "-filter_complex", ";".join(filters + [mix]),
                        "-map", "[o]", "-ar", "48000", f"{folder}/all.wav"], check=True)
        log = subprocess.run([JARVIS, "--simulate", f"{folder}/all.wav", str(length)], capture_output=True, text=True,
                             env={**os.environ, "JARVIS_CLAUDE": f"{HERE}/fake_claude.py"}).stderr
    position = 0
    for text in expected:
        found = log.find(text, position)
        if found < 0:
            return name, f"missing {text!r}\n{log}"
        position = found + len(text)
    if "bread" in "".join(l for l in log.splitlines() if "heard:" in l):
        return name, "reacted to talk that wasn't for it"
    return name, None

with ThreadPoolExecutor(3) as pool:
    results = list(pool.map(run, SCENARIOS.items()))
for name, problem in results:
    print(f"{'FAIL' if problem else 'ok  '} {name}" + (f": {problem}" if problem else ""))
sys.exit(any(problem for _, problem in results))
