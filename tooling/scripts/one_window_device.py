#!/usr/bin/env python3
"""Checks on an Android emulator that Sennit keeps one window with one
connection, that what a second window was opened with arrives, and that a
reply from a notification is sent once or said not to be.

    one_window_device.py emulator-5554 app-debug.apk OUT [CASE ...]

It covers what no test without a device can: that `MainActivity`, the sync
service and the reply service do what the rules in `OneWindow.kt` and
`Holds.kt` say. The app is a debug build of a test entry:

    flutter build apk --debug -t integration_test/one_window_app.dart \\
        --dart-define=WEFT_HOMESERVER=http://10.0.2.2:8008

and the server the one of tooling/docker, seeded with alice and bob. Rate
limits have to be off there (see the README). WEFT_HOMESERVER says where it is
as seen from here, http://localhost:8008 without it.

Use an emulator of your own with an image that allows `adb root`: the app's
data is deleted, and lock screen, network and permissions are changed. Tried
with Android 13 and 15. Writes screenshots to OUT, and ends with 1 when a case
failed. Without CASE all run, which takes about fifteen minutes.
"""

import json
import os
import re
import subprocess
import sys
import time
import urllib.parse
import urllib.request
from pathlib import Path

PACKAGE = "com.bostrot.weft"
WINDOW = f"{PACKAGE}/.MainActivity"
ICON = (
    "am start -a android.intent.action.MAIN -c android.intent.category.LAUNCHER "
    f"-n {PACKAGE}/.LauncherDefault"
)
SERVICE = f"{PACKAGE}/com.bostrot.weft.keepalive.KeepAliveService"
SERVER = os.environ.get("WEFT_HOMESERVER", "http://localhost:8008")
NEW_TASK, CLEAR_TASK, MULTIPLE_TASK = 0x10000000, 0x00008000, 0x08000000
# The one a ringing call is posted under (`CallNotifications`).
CALL = 510481
# What the notices say, in the emulator's English.
WAITING = "No need to send it again"
AGAIN = "then send it again"

serial, apk, out = sys.argv[1:4]
OUT = Path(out)
CASES = {}
failures = []


def adb(*args, timeout=40):
    try:
        return subprocess.run(
            ["adb", "-s", serial, *args], capture_output=True, text=True,
            errors="replace", timeout=timeout, check=False,
        ).stdout
    except subprocess.TimeoutExpired:
        return ""


def shell(command, timeout=40):
    return adb("shell", command, timeout=timeout)


def log(*what):
    print(time.strftime("%H:%M:%S"), *what, flush=True)


def check(what, right, seen=""):
    log("  ok  " if right else "  FAILED", what, "" if right else seen)
    if not right:
        failures.append(f"{case_name}: {what}")
        shot(f"failed-{case_name}-{len(failures)}")
        (OUT / f"failed-{case_name}-{len(failures)}.txt").write_text(adb("logcat", "-d"))


def until(done, seconds=30):
    end = time.time() + seconds
    while time.time() < end:
        if result := done():
            return result
        time.sleep(0.5)
    return done()


# ---- The server ------------------------------------------------------------

def server(method, path, body=None, token=None):
    request = urllib.request.Request(
        f"{SERVER}/_matrix/client/v3/{path}", method=method,
        data=None if body is None else json.dumps(body).encode(),
        headers={"Authorization": f"Bearer {token}"} if token else {},
    )
    with urllib.request.urlopen(request, timeout=20) as answer:
        return json.load(answer)


def login(user):
    return server("POST", "login", {
        "type": "m.login.password", "password": "weft-test-password",
        "identifier": {"type": "m.id.user", "user": user},
    })["access_token"]


def say(text):
    """Bob writes, so that there is a notification to answer."""
    server(
        "PUT", f"rooms/{room}/send/m.room.message/{time.time_ns()}",
        {"msgtype": "m.text", "body": text}, bob,
    )


def sent(text):
    """How often [text] is in the chat on the server."""
    page = server("GET", f"rooms/{room}/messages?dir=b&limit=50", token=bob)
    return sum(e["content"].get("body") == text for e in page["chunk"])


# ---- The phone -------------------------------------------------------------

def shot(name):
    with open(OUT / f"{name}.png", "wb") as file:
        subprocess.run(
            ["adb", "-s", serial, "exec-out", "screencap", "-p"],
            stdout=file, timeout=40, check=False,
        )


def said():
    """What the test entry printed since the case began."""
    return re.findall(r"WINDOW (.*)", adb("logcat", "-d", "-s", "flutter"))


def arrived():
    return [line[8:].strip() for line in said() if line.startswith("ARRIVED")]


def engines(which="app"):
    return said().count(f"ENGINE {which}")


def state():
    return next((s for s in reversed(said()) if s.startswith("STATE")), "")


def windows():
    seen = re.findall(
        r"ActivityRecord\{(\S+) u\d+ com\.bostrot\.weft/\S*(?:MainActivity|Launcher\w+)\}? t(\d+)",
        shell("dumpsys activity activities"),
    )
    return sorted(set(seen))


def front():
    found = re.search(
        r"ResumedActivity[=:] ?ActivityRecord\{\S+ u\d+ (\S+)",
        shell("dumpsys activity activities"),
    )
    return found[1] if found else ""


def screen():
    shell("uiautomator dump /sdcard/ui.xml")
    return shell("cat /sdcard/ui.xml")


def place(pattern, ui=None):
    found = re.search(
        rf'<node[^>]*(?:text|content-desc)="{pattern}"[^>]*'
        r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', ui or screen(),
    )
    if not found:
        return None
    left, top, right, bottom = map(int, found.groups())
    return (left + right) // 2, (top + bottom) // 2


def tap(pattern, tries=4):
    for _ in range(tries):
        if at := place(pattern):
            shell(f"input tap {at[0]} {at[1]}")
            time.sleep(1)
            return True
        time.sleep(1)
    return False


def home():
    shell("input keyevent HOME")
    time.sleep(1.5)


def ask(what):
    shell(f"run-as {PACKAGE} touch files/{what}")


def connection(on):
    """The built-in connection of the settings."""
    xml = f'<map><boolean name=\\"enabled\\" value=\\"{str(on).lower()}\\" /></map>'
    shell(
        f"run-as {PACKAGE} sh -c 'mkdir -p shared_prefs; "
        f'echo "{xml}" > shared_prefs/weft_sync.xml\''
    )


def forget_windows():
    for _, task in windows():
        shell(f"am stack remove {task}")


def opened():
    """Sennit freshly opened by its icon, with its client."""
    shell(f"am force-stop {PACKAGE}; am force-stop com.android.documentsui")
    forget_windows()
    adb("logcat", "-c")
    shell(ICON)
    check("opens", until(lambda: "client=true" in state()), said()[-3:])
    time.sleep(3)


def link(name, flags=NEW_TASK):
    shell(
        f"am start -f {flags} -a android.intent.action.VIEW "
        f"-d weft://nothing/{name} -n {WINDOW}"
    )


def share(text, flags=NEW_TASK, more=""):
    shell(
        f"am start {more} -f {flags} -a android.intent.action.SEND -t text/plain "
        f"--es android.intent.extra.TEXT {text} -n {WINDOW}"
    )


def ring():
    """What a tap on a ringing call opens, or the call itself when locked."""
    shell(
        f"am start -f {NEW_TASK} -a android.intent.action.MAIN "
        f"--ei notificationId {CALL} --es payload x -n {WINDOW}"
    )
    time.sleep(4)


def picker():
    ask("pick")
    check("a file picker is open", until(lambda: "documentsui" in front(), 15), front())


def one_window():
    now = windows()
    check("one window", len(now) == 1, now)
    check("one engine in front", engines() == 1, engines())


def once(what):
    # A window waits for the one before it, and a second time comes soon after.
    until(lambda: what in arrived(), 25)
    time.sleep(3)
    check(f"{what} arrives once", arrived().count(what) == 1, arrived())


def case(run):
    CASES[run.__name__] = run
    return run


# ---- One window ------------------------------------------------------------

@case
def second_window():
    """A window in a task of its own, with the built-in connection on."""
    connection(True)
    opened()
    # More than once: what Android does here depends on how far it is.
    for name in ("second", "third", "fourth", "fifth"):
        home()
        share(name, NEW_TASK | MULTIPLE_TASK)
        once(f"share {name}")
    one_window()
    check("no connection beside the window", engines("--weft-daemon") == 0)
    # And the connection takes over when the last window goes.
    forget_windows()
    check(
        "the connection takes over",
        until(lambda: engines("--weft-daemon") == 1, 15), said()[-4:],
    )
    shell(ICON)
    check("opens again", until(lambda: engines() == 2 and "client=true" in state()))
    connection(False)


@case
def second_window_picker():
    """The same with a file picker over the first window."""
    opened()
    for name in ("behind", "again"):
        picker()
        home()
        share(name, NEW_TASK | MULTIPLE_TASK)
        once(f"share {name}")
    one_window()


@case
def other_task():
    """Shared from another app into its own task, Sennit closed and open."""
    for name in ("closed", "shut"):
        shell(f"am force-stop {PACKAGE}; am force-stop com.android.settings")
        forget_windows()
        adb("logcat", "-c")
        shell("am start -W -a android.settings.SETTINGS")
        found = re.search(
            r"ResumedActivity[=:] ?ActivityRecord\{\S+ u\d+ com\.android\.settings\S* t(\d+)",
            shell("dumpsys activity activities"),
        )
        check("another app is open", bool(found), front())
        task = found[1]
        share(name, 0, f"--task {task}")
        once(f"share {name}")
        one_window()
        check("in a task of its own", all(t != task for _, t in windows()), windows())
    shell(f"am start -W --task {task} -a android.settings.SETTINGS")
    share("open", 0, f"--task {task}")
    once("share open")
    one_window()


@case
def picker_link():
    """Opened while a file picker is over Sennit."""
    opened()
    picker()
    link("picker")
    once("link weft://nothing/picker")
    one_window()
    picker()
    share("picker")
    once("share picker")
    one_window()


@case
def picker_call():
    opened()
    picker()
    ring()
    check("the call is in front", PACKAGE in front(), front())
    one_window()


@case
def killed_picker():
    """Android ended Sennit behind a file picker; its task is still there."""
    for name, start, what in (
        ("share", lambda: share("killed"), "share killed"),
        ("link", lambda: link("killed"), "link weft://nothing/killed"),
        ("call", ring, None),
        ("another task", lambda: share("beside", NEW_TASK | MULTIPLE_TASK), "share beside"),
    ):
        opened()
        picker()
        home()
        time.sleep(3)
        end()
        gone = until(lambda: not shell(f"pidof {PACKAGE}").strip(), 10)
        check("the process has ended", gone)
        check("its task is still there", len(windows()) == 1, windows())
        adb("logcat", "-c")
        start()
        check(f"{name}: opens", until(lambda: "client=true" in state()), said()[-3:])
        if what:
            once(what)
        check(f"{name}: Sennit is in front", PACKAGE in front(), front())
        check(f"{name}: one engine", engines() == 1, engines())


def locked_call(with_picker):
    opened()
    if with_picker:
        picker()
    else:
        home()
    shell(
        "locksettings set-disabled false; locksettings set-pin 1234; "
        "settings put global stay_on_while_plugged_in 0; input keyevent SLEEP"
    )
    time.sleep(2)
    shell("input keyevent WAKEUP")
    time.sleep(1.5)
    try:
        ring()
        shot(case_name)
        check(
            "the call is over the lock screen",
            "mKeyguardOccluded=true" in shell("dumpsys window") and PACKAGE in front(),
            front(),
        )
        one_window()
    finally:
        shell(
            "locksettings clear --old 1234; locksettings set-disabled true; "
            "svc power stayon true; input keyevent WAKEUP; wm dismiss-keyguard"
        )


@case
def locked_picker_call():
    locked_call(True)


@case
def locked_home_call():
    locked_call(False)


@case
def cleared():
    """Opened by something that clears the task, right after leaving."""
    for pause in (0, 0.1, 0.3):
        opened()
        shell(
            f"input keyevent HOME; sleep {pause}; am start -f {NEW_TASK | CLEAR_TASK} "
            f"-a android.intent.action.VIEW -d weft://nothing/clear -n {WINDOW}"
        )
        once("link weft://nothing/clear")
        check(f"one window after {pause} s", len(windows()) == 1, windows())
        check("its client opens", until(lambda: "client=true" in state()))


@case
def old_share():
    """Android made the window anew: its first intent is an old one."""
    opened()
    forget_windows()
    shell(f"am force-stop {PACKAGE}")
    adb("logcat", "-c")
    share("old")
    check("opens", until(lambda: "client=true" in state()))
    once("share old")
    shell("settings put secure font_weight_adjustment 300")
    check("the window is made anew", until(lambda: engines() == 2, 15), engines())
    once("share old")
    shell("settings delete secure font_weight_adjustment")
    until(lambda: engines() == 3, 15)
    home()
    shell(f"am kill {PACKAGE}")
    check("the process has ended", until(lambda: not shell(f"pidof {PACKAGE}").strip(), 10))
    adb("logcat", "-c")
    task = windows()[0][1]
    shell(f"am start --activity-task-on-home --task {task} -n {WINDOW}")
    if not until(lambda: engines(), 5):
        shell("input keyevent APP_SWITCH")
        time.sleep(2)
        shell("input tap 540 1100")
    check("comes back", until(lambda: "client=true" in state()))
    time.sleep(4)
    check("the old share stays away", not arrived(), arrived())
    share("new")
    once("share new")


@case
def position():
    """Sharing a position, without the location service of the plugin."""
    opened()
    shell(f"pm grant {PACKAGE} android.permission.ACCESS_FINE_LOCATION")
    shell("cmd location set-location-enabled true")
    ask("locate")
    for _ in range(20):
        adb("emu", "geo", "fix", "13", "52")
        if any("POSITION" in line for line in said()):
            break
        time.sleep(1)
    check("a position comes", "POSITION 52 13" in said(), said()[-2:])


# ---- Replies ---------------------------------------------------------------

def network(on):
    shell(
        "cmd connectivity airplane-mode disable; svc wifi enable; svc data enable" if on
        else "svc wifi disable; svc data disable; cmd connectivity airplane-mode enable"
    )
    time.sleep(3)


def question():
    """A notification to answer, with Sennit in the background."""
    opened()
    tap("Not now", tries=2)
    home()
    say(f"Question {time.time_ns() % 100000}")
    time.sleep(6)


def end():
    shell(f"am kill {PACKAGE}")
    time.sleep(1)


def reply():
    """Types an answer into the notification. Gives its text."""
    text = f"answer{time.time_ns() // 1000000 % 10000000}"
    shell("cmd statusbar expand-notifications")
    time.sleep(1.5)
    if not place("Reply"):
        ui = screen()
        if expand := place("Expand", ui):
            shell(f"input tap {expand[0]} {expand[1]}")
        elif at := place("(?:Window test.*|Question.*)", ui):
            shell(f"input swipe {at[0]} {at[1]} {at[0]} {at[1] + 500} 300")
        time.sleep(1.5)
    tap("Reply")
    shell(f"input text {text}")
    time.sleep(0.6)
    check("a reply is typed and sent", tap("Send"))
    return text


def notice():
    shell("cmd statusbar expand-notifications")
    time.sleep(1.5)
    ui = screen()
    shot(f"{case_name}-notice")
    shell("cmd statusbar collapse")
    return ui


def nothing_kept():
    """Sennit is opened: the reply is in no draft, and not kept either."""
    shell("cmd statusbar collapse")
    shell(ICON)
    done = until(lambda: "drafts={} kept={}" in state(), 40)
    check("nothing is left of it", done, state())


@case
def reply_plain():
    question()
    end()
    text = reply()
    check("the server has it", until(lambda: sent(text) == 1), sent(text))
    nothing_kept()
    check("the server has it once", sent(text) == 1, sent(text))


@case
def reply_limit():
    """The daily limit of the long tasks' service is used up."""
    limit = "activity_manager data_sync_fgs_timeout_duration"
    if int(shell("getprop ro.build.version.sdk")) < 35:
        return log("  skipped: no such limit before Android 15")
    shell(f"device_config put {limit} 12000")
    try:
        opened()
        ask("long_task")
        time.sleep(3)
        home()
        say("Question limit")
        time.sleep(20)
        text = reply()
        check("the server has it", until(lambda: sent(text) == 1), sent(text))
        crash = re.findall(r"FATAL EXCEPTION.*", adb("logcat", "-d"))
        check("no crash", not crash, crash)
    finally:
        shell(f"device_config delete {limit}")
    nothing_kept()


@case
def reply_refused():
    """Android refuses the service with an error, and there is no network."""
    adb("root")
    time.sleep(3)
    question()
    shell(f"pm disable {SERVICE}")
    end()
    network(False)
    try:
        text = reply()
        time.sleep(14)
        ui = notice()
        check("a notice says that it waits", WAITING in ui)
        check("and not to send it again", AGAIN not in ui)
        shell(f"kill -9 $(pidof {PACKAGE})")
    finally:
        network(True)
        shell(f"pm enable {SERVICE}")
    nothing_kept()
    check("the server has it", until(lambda: sent(text) == 1, 60), sent(text))
    time.sleep(5)
    check("once", sent(text) == 1, sent(text))
    check("the notice is gone", WAITING not in notice())


@case
def reply_refused_quietly():
    """Battery use "Restricted": Android refuses it without an error."""
    question()
    shell(f"cmd appops set {PACKAGE} RUN_ANY_IN_BACKGROUND ignore")
    end()
    try:
        text = reply()
        noticed = until(
            lambda: "refused without an error" in adb("logcat", "-d", "-s", "SennitKeepAlive"), 15
        )
        check("Sennit notices", noticed)
        check("the server has it", until(lambda: sent(text) == 1), sent(text))
    finally:
        shell(f"cmd appops set {PACKAGE} RUN_ANY_IN_BACKGROUND allow")
    nothing_kept()


@case
def reply_twice():
    """Two replies to one chat that overlap, without the service."""
    adb("root")
    time.sleep(3)
    question()
    shell(f"pm disable {SERVICE}")
    try:
        first = reply()
        shell("cmd statusbar collapse")
        say("Question again")
        time.sleep(3)
        second = reply()
        check("both are out", until(lambda: sent(first) == sent(second) == 1),
              (sent(first), sent(second)))
    finally:
        shell(f"pm enable {SERVICE}")
    nothing_kept()


# ---- The run ---------------------------------------------------------------

def prepare():
    global bob, room
    shell(f"pm clear {PACKAGE}")
    log(adb("install", "-r", "-g", apk, timeout=300).strip().splitlines()[-1:])
    bob, alice = login("bob"), login("alice")
    room = urllib.parse.quote(server("POST", "createRoom", {
        "invite": ["@alice:localhost"], "is_direct": True,
        "preset": "trusted_private_chat", "name": "Window test",
    }, bob)["room_id"])
    server("POST", f"rooms/{room}/join", {}, alice)
    say("Hello")
    shell(
        "settings put global heads_up_notifications_enabled 0; "
        "locksettings set-disabled true; svc power stayon true"
    )
    adb("logcat", "-c")
    shell(ICON)
    until(lambda: any(line.startswith("SIGN") for line in said()), 120)
    if "SIGNED IN" not in said():
        sys.exit("not signed in: " + str(said()))
    time.sleep(2)


OUT.mkdir(parents=True, exist_ok=True)
case_name = "prepare"
prepare()
for case_name in sys.argv[4:] or list(CASES):
    log(f"== {case_name}")
    try:
        CASES[case_name]()
    except Exception as error:  # noqa: BLE001: the others still run
        check("runs to its end", False, repr(error))
log("failed:" if failures else "all passed", *failures)
sys.exit(1 if failures else 0)
