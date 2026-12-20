#!/usr/bin/env python3
"""Drives the install questions through a real terminal (pty), no network.
   python3 tests/wizard.py [--show]   --show prints what the user sees"""
import os, pty, re, select, subprocess, sys, tempfile, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASH = "/opt/homebrew/bin/bash" if os.path.exists("/opt/homebrew/bin/bash") else "bash"
SHOW = "--show" in sys.argv
PROMPT = re.compile(r"\? (?:\x1b\[[0-9;]*m)*[^\n]*: $")


def run(answers, setup=":"):
    """Answer each prompt in turn; returns (exit code, screen text, resulting settings)."""
    tmp = tempfile.mkdtemp()
    stub = os.path.join(tmp, "uapi")
    with open(stub, "w") as f:
        f.write('#!/bin/sh\necho \'{"result":{"data":{"main_domain":"webrel.site","addon_domains":[]},"status":1}}\'\n')
    os.chmod(stub, 0o755)
    out = os.path.join(tmp, "result")
    script = (f'. "{ROOT}/n8nctl"; trap - EXIT ERR; '
              f'find_node() {{ return 1; }}; account_memory_mb() {{ echo 1024; }}; '
              f'domain="" db=sqlite profile=standard memory=512 backup=daily keep=7; {setup}; '
              f'install_wizard; echo "$domain $db $profile $memory $backup" >"{out}"')
    pid, fd = pty.fork()
    if pid == 0:
        os.environ.update(HOME=tmp, PATH=tmp + ":" + os.environ["PATH"], TERM="xterm")
        os.execvp(BASH, [BASH, "-c", script])
    screen, seen, answers, deadline = "", 0, list(answers), time.time() + 30
    while time.time() < deadline:
        if select.select([fd], [], [], 0.2)[0]:
            try:
                data = os.read(fd, 4096)
            except OSError:
                break
            if not data:
                break
            screen += data.decode("utf-8", "replace").replace("\r\n", "\n")
        if answers and PROMPT.search(re.sub(r"\x1b\[[0-9;]*m", "", screen[seen:])):
            seen = len(screen)
            a = answers.pop(0)
            os.write(fd, a.encode() if a == "\x04" else (a + "\n").encode())
    else:
        os.kill(pid, 9)
        print("TIMEOUT, screen so far:\n" + screen)
    code = os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1])
    result = open(out).read().strip() if os.path.exists(out) else ""
    subprocess.run(["rm", "-rf", tmp])
    return code, re.sub(r"\x1b\[[0-9;]*m", "", screen), result, answers


fails = 0
def check(name, answers, want, code=0, contains="", setup=":"):
    global fails
    rc, screen, got, left = run(answers, setup)
    good = got == want and rc == code and contains in screen and not left
    print(("  ok   " if good else "  FAIL ") + name)
    if not good:
        fails += 1
        print(f"    want {want!r} rc={code}; got {got!r} rc={rc}; unused answers {left}\n{screen}")
    elif SHOW:
        print(screen)


check("only Enter gives the recommended setup", ["", "", ""], "n8n.webrel.site sqlite standard 512 daily")
check("custom, by number", ["flows.webrel.site", "2", "2", "1", "2", "2", "1"], "flows.webrel.site postgres strict 1024 weekly",
      contains="limited to 1024 MB")
check("quick setup warns on a small hosting plan", ["", "", ""], "n8n.webrel.site sqlite standard 512 daily",
      contains="limited to 512 MB", setup="account_memory_mb() { echo 512; }")
check("no warning when the plan is big enough", ["", "", "3"], "", code=1, contains="Backups        Daily, last 7 kept\n\n  Everything",
      setup="account_memory_mb() { echo 4096; }")
check("Ctrl+D never installs", ["", "", "\x04"], "", code=1, contains="Cancelled")
check("words work too", ["", "custom", "PostgreSQL", "open", "1 GB", "off", "install"], "n8n.webrel.site postgres open 1024 off")
check("a pasted URL is cleaned", [" https://Flows.WebRel.site/home ", "1", "1"], "flows.webrel.site sqlite standard 512 daily")
check("bad answers are asked again", ["not a domain", "n8n.webrel.site", "9", "1", "maybe", "1"],
      "n8n.webrel.site sqlite standard 512 daily", contains="Please type a number from 1 to 2")
check("typed memory amount", ["", "2", "", "", "4", "abc", "100", "0768", "", "1"], "n8n.webrel.site sqlite standard 768 daily",
      contains="at least 256")
check("change answers starts over and keeps them", ["a.webrel.site", "2", "2", "", "", "3", "2", "", "1", "1"],
      "a.webrel.site postgres standard 512 off")
check("cancel installs nothing", ["", "", "3"], "", code=1, contains="Nothing was installed")
check("command-line values are kept", ["", "2", "", "", "", "", ""], "n8n.webrel.site sqlite strict 700 daily",
      contains="from the command line", setup="memory=700 profile=strict")
print("wizard tests:", "all passed" if not fails else f"{fails} failed")
sys.exit(1 if fails else 0)
