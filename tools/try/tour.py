#!/usr/bin/env python3
"""The try tour: a few chapters, each with something to do and a command
that checks it worked. Used by `sh nixlab.sh try` (interactively) and by
the CI VM test (tests/vm/try-demo.nix, scripted): same chapters, same
checks, so the tour can't rot without a test noticing.

Every chapter's actual commands come from environment variables (set by
the Nix-built wrapper that knows this run's hostnames, ports and paths),
not from anything hardcoded here: one engine, any environment.
"""
import os
import subprocess
import sys
import time

STATE_FILE = os.environ.get("NIXLAB_TRY_STATE", "./nixlab-try/state")
SCRIPTED = os.environ.get("NIXLAB_TRY_SCRIPTED", "") == "1"


def env(name, default=""):
    return os.environ.get(name, default)


# Chapters, as data: title, what to do (told, then the real command), a
# check that confirms it worked, a hint for when it doesn't, and the line
# every chapter ends on. Chapter 2 (break it, reboot) isn't built yet.
CHAPTERS = [
    {
        "id": 1,
        "title": "One line adds an app",
        "tell": (
            "Vaultwarden (a password manager) isn't running yet. Add it the same "
            "way you would on a real lab: one line in vars.nix, then push."
        ),
        "edit": env(
            "NIXLAB_TRY_CH1_EDIT",
            'In your lab\'s vars.nix, under apps, add:\n      vaultwarden.enable = true;',
        ),
        "do": env("NIXLAB_TRY_CH1_DO"),
        "check": env("NIXLAB_TRY_CH1_CHECK"),
        "hint": env(
            "NIXLAB_TRY_CH1_HINT",
            "Give it a minute: Argo CD only syncs after it notices the push, "
            "then Vaultwarden has to pull its image and start.",
        ),
        "closing": (
            "On a real lab this is the same command: edit vars.nix, commit, "
            "push -- Argo CD (or Flux) takes it from there."
        ),
    },
    {
        "id": 3,
        "title": "Runtime switch, with data",
        "tell": (
            "Vaultwarden is running on Kubernetes. Switch it to run natively on "
            "the node instead -- its data goes with it, not left behind."
        ),
        "edit": env(
            "NIXLAB_TRY_CH3_EDIT",
            'In vars.nix, set:\n      apps.vaultwarden.runtime = "native";',
        ),
        "do": env("NIXLAB_TRY_CH3_DO"),
        "check": env("NIXLAB_TRY_CH3_CHECK"),
        "hint": env(
            "NIXLAB_TRY_CH3_HINT",
            "The switch hands the volume over before the native service "
            "starts (modules/apps/handover); give it a couple of minutes.",
        ),
        "closing": (
            "On a real lab this is the same command: edit vars.nix, push, then "
            "`nixlab upgrade` -- the retire and takeover steps carry the data "
            "over either way."
        ),
    },
]
BY_ID = {c["id"]: c for c in CHAPTERS}


def read_state():
    try:
        with open(STATE_FILE) as f:
            return {int(x) for x in f.read().split() if x.strip()}
    except FileNotFoundError:
        return set()


def write_state(done):
    os.makedirs(os.path.dirname(STATE_FILE) or ".", exist_ok=True)
    with open(STATE_FILE, "w") as f:
        f.write(" ".join(str(i) for i in sorted(done)) + "\n")


def run(cmd):
    if not cmd:
        return 0
    # bash, not sh: the caller's environment may export shell functions for
    # these commands to use (bash-only; sh/dash can't see them).
    return subprocess.run(["bash", "-c", cmd]).returncode


def say(line=""):
    print(line, flush=True)


def do_chapter(c, done):
    say(f"\n=== Chapter {c['id']}: {c['title']} ===")
    say(c["tell"])
    say()
    say(c["edit"])
    if not SCRIPTED:
        input("\nMade the change? Press Enter to run the real command. ")
    say(f"$ {c['do']}")
    if run(c["do"]) != 0:
        say("That command failed. " + c["hint"])
        return False
    ok = run(c["check"]) == 0
    tries = 1
    while not ok and SCRIPTED and tries < 60:
        time.sleep(5)
        tries += 1
        ok = run(c["check"]) == 0
    if not ok:
        say("Didn't see it yet. " + c["hint"])
        return False
    say("Checked: it worked.")
    say(c["closing"])
    done.add(c["id"])
    write_state(done)
    return True


def main(argv):
    if len(argv) >= 1 and argv[0] == "reset":
        write_state(set())
        return 0
    chapters = CHAPTERS
    if len(argv) >= 2 and argv[0] == "run" and argv[1] == "--chapters":
        wanted = [int(x) for x in argv[2].split(",")]
        chapters = [BY_ID[i] for i in wanted]
    done = read_state()
    for c in chapters:
        if c["id"] in done and not SCRIPTED:
            say(f"\nChapter {c['id']}: {c['title']} -- already done (nixlab-try-tour reset starts over).")
            continue
        if not do_chapter(c, done):
            return 1
    say("\nThat's the tour so far. More chapters land before the January release.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
