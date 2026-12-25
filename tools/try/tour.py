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
# Argo CD syncs a freshly-pushed app and the per-app backup credentials it
# needs (a separate Application, modules/k8s/platform/core/secrets.nix) as
# two reconciliations that converge on their own, not always within its
# first poll: 5s steps, long enough to cover a few of its own sync
# intervals rather than give up on a system that's still catching up.
WAIT_TRIES = int(os.environ.get("NIXLAB_TRY_WAIT_TRIES", "180"))
CHECK_TRIES = int(os.environ.get("NIXLAB_TRY_CHECK_TRIES", "120"))


def env(name, default=""):
    return os.environ.get(name, default)


# Chapters, as data: title, what to do (told, then the real command), a
# check that confirms it worked, a hint for when it doesn't, and the line
# every chapter ends on. Run in this order (not 1, 3, 2): chapter 2 reboots
# the machine, and that's the only reboot the tour needs if it comes before
# chapter 3's runtime switch (which only ever runs `switch-to-configuration`,
# no reboot) -- doing it after would mean rebooting a node that's already
# carrying Vaultwarden natively, proving nothing extra about chapter 2 for a
# slower tour.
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
        "id": 2,
        "title": "Nothing drifts",
        "tell": (
            "Break the machine and the cluster behind nixlab's back -- not how "
            "you'd normally change either -- and see what comes back on its own."
        ),
        "edit": env(
            "NIXLAB_TRY_CH2_EDIT",
            "On the machine, delete /etc/hostname by hand (rm -f /etc/hostname). "
            "On the cluster, delete Vaultwarden's Deployment by hand "
            "(kubectl -n vaultwarden delete deployment vaultwarden). Neither "
            "touches vars.nix.",
        ),
        "do": env("NIXLAB_TRY_CH2_DO"),
        # The cluster side's fix: Argo CD's self-heal, not a push -- nothing
        # was committed, so there's nothing for it to notice but the live
        # state no longer matching what it last applied.
        "wait_tell": (
            "Broken. Waiting for Argo CD to notice the deleted Deployment and "
            "put it back (self-heal) -- no push needed, nothing changed in "
            "vars.nix..."
        ),
        "wait_check": env("NIXLAB_TRY_CH2_WAIT"),
        "wait_hint": env(
            "NIXLAB_TRY_CH2_WAIT_HINT",
            "Argo CD's controller watches the cluster on its own, not just git; "
            "this is usually quick. `kubectl -n vaultwarden get deploy` shows it "
            "when it's back.",
        ),
        # The machine side's fix: reboot it for real. NixOS rebuilds /etc from
        # the declared config at every boot, and with impermanence the rest of
        # the root is wiped too -- there's nowhere else for a hand edit to hide.
        "then": env("NIXLAB_TRY_CH2_THEN"),
        "check": env("NIXLAB_TRY_CH2_CHECK"),
        "hint": env(
            "NIXLAB_TRY_CH2_HINT",
            "Give the reboot a couple of minutes: the machine comes back clean "
            "(impermanence) and rebuilds /etc from vars.nix before anything else "
            "starts.",
        ),
        "closing": (
            "On a real lab this is the same story: a hand edit, a deleted "
            "resource, even a crashed node -- the declared config and Argo "
            "CD's self-heal put it back. Only data under /persist ever "
            "survives a reboot, so nothing else can drift either."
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
        # The real signal to wait for before switching the node: the
        # Kubernetes side's retire Job (modules/apps/handover) has handed
        # the data over. Without this, the node's takeover can start
        # before there's anything to take, and waits on its own, with no
        # word on why -- the tour says why instead.
        "wait_tell": (
            "Pushed. Waiting for Argo CD to notice and hand Vaultwarden's "
            "data over to S3 (the retire step)..."
        ),
        "wait_check": env("NIXLAB_TRY_CH3_WAIT"),
        "wait_hint": env(
            "NIXLAB_TRY_CH3_WAIT_HINT",
            "Argo CD syncs every few minutes on its own; this can take a while. "
            "`kubectl -n vaultwarden get jobs -l nixlab.dev/handover=retire` "
            "shows it when it starts.",
        ),
        "then": env("NIXLAB_TRY_CH3_THEN"),
        "check": env("NIXLAB_TRY_CH3_CHECK"),
        "hint": env(
            "NIXLAB_TRY_CH3_HINT",
            "The switch hands the volume over before the native service "
            "starts (modules/apps/handover); give it a couple of minutes.",
        ),
        "closing": (
            "On a real lab this is the same command: edit vars.nix, push, wait "
            "for the retire step the same way, then `nixlab upgrade` -- the "
            "takeover carries the data over either way."
        ),
    },
    {
        "id": 4,
        "title": "Restore from a backup",
        "tell": (
            "Vaultwarden's data is already backed up on a schedule (per-app "
            "backups, to the demo's local S3). Write something to it, back "
            "it up now, lose the data, then bring it back."
        ),
        "edit": env(
            "NIXLAB_TRY_CH4_EDIT",
            "Write something to Vaultwarden (we'll stand in for it), back it "
            "up now, delete that data by hand, and restore it.",
        ),
        "do": env("NIXLAB_TRY_CH4_DO"),
        "then": env("NIXLAB_TRY_CH4_THEN"),
        "check": env("NIXLAB_TRY_CH4_CHECK"),
        "hint": env(
            "NIXLAB_TRY_CH4_HINT",
            "A backup waits for any backup already running to finish first, "
            "and a restore stops Vaultwarden, replaces its data and starts "
            "it again: give either a few seconds.",
        ),
        "closing": (
            "On a real lab this is the same two commands: `nixlab backup "
            "vaultwarden` now, and (after losing the data) `nixlab restore "
            "vaultwarden` -- the same per-app backups every app gets."
        ),
    },
    {
        "id": 5,
        "title": "Typed config catches a typo",
        "tell": (
            "A typo in vars.nix never reaches the machine: the same check "
            "CI runs before a push catches it first, and nixlab's errors "
            "name the fix."
        ),
        "edit": env(
            "NIXLAB_TRY_CH5_EDIT",
            "Misspell an app under apps in vars.nix (we'll stand in for "
            'it):\n      vualtwarden.enable = true;',
        ),
        "do": env("NIXLAB_TRY_CH5_DO"),
        "then": env("NIXLAB_TRY_CH5_THEN"),
        "check": env("NIXLAB_TRY_CH5_CHECK"),
        "hint": env(
            "NIXLAB_TRY_CH5_HINT",
            "nixlab's own checks (`nix flake check`, the same one CI runs) "
            "evaluate vars.nix before anything builds: a misspelled app "
            "name fails there, naming the closest match.",
        ),
        "closing": (
            "On a real lab this is `nix flake check` -- the same check CI "
            "runs before your push can reach the machine, run locally "
            "instead: it catches it just as fast."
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


# poll(cmd, tries, interval): the real command, retried (never a plain
# sleep) because the thing it's waiting for -- Argo CD noticing a push,
# an app starting -- takes its own time either way. True once it
# succeeds, False if it never does within tries * interval seconds.
def poll(cmd, tries, interval=5):
    for i in range(tries):
        if run(cmd) == 0:
            return True
        if i < tries - 1:
            time.sleep(interval)
    return False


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
    # The real signal a step needs before the next one, if it has one
    # (chapter 3: Argo CD handing the data over before the switch) --
    # polled, shown while it's waited for, never just slept through.
    if c.get("wait_check"):
        say(c["wait_tell"])
        if not poll(c["wait_check"], tries=WAIT_TRIES, interval=5):
            say("Still waiting. " + c.get("wait_hint", c["hint"]))
            return False
    if c.get("then"):
        say(f"$ {c['then']}")
        if run(c["then"]) != 0:
            say("That command failed. " + c["hint"])
            return False
    if not poll(c["check"], tries=CHECK_TRIES, interval=5):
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
    say("\nThat's the tour.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
