#!/usr/bin/env python3
"""Runs integration_test/contact_birthday_device_test.dart, or
contact_greetings_device_test.dart, which starts with it, on a device.

    contact_birthday_device.py android emulator-5554 app-debug.apk OUT
    contact_birthday_device.py ios SIMULATOR-UDID Runner.app OUT

The app is a debug build of the test: `flutter build apk --debug -t TEST`, or
for a simulator `flutter build ios --simulator --config-only -t TEST` and then
xcodebuild. `flutter test -d` does not work on either: on Android it does not
find the launcher entry, which is an activity-alias, and for a simulator the
app needs a stand-in for ffmpeg_kit.

Puts invented contacts into the address book, answers the permission prompt
(on a simulator access is given beforehand, nothing can tap there), adds one
more contact while the test runs, and writes screenshots to OUT. Use an
emulator or simulator of your own: it is left with those contacts.
"""

import re
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PACKAGE = "com.bostrot.weft"
LIMIT = 15 * 60  # seconds

# name, number, birthday, account type, Telegram id
CONTACTS = [
    ("Ada Muster", "+49 151 00012341", "1990-03-14", "com.google", None),
    ("Bo Muster", "0151 00012342", "--01-02", None, None),
    ("Mia Sample", "+49 151 00012343", "1991-05-06", "vnd.sec.contact.phone", None),
    ("Nora Example", None, "1993-04-05", None, None),
    ("Finn Muster", None, "1994-07-09", None, "71234567845"),
    ("Gil Muster", "+49 151 00012346", "1992-07-08T00:00:00.000Z", None, None),
    ("Hanna Muster", "+49 151 00012347", "1970-02-03", None, None),
    ("Ivo Example", "0151 00012347", "1999-09-19", None, None),
    ("Ole Beispiel", "0049 151 00012348", "1988-08-09", None, None),
    ("Jo Muster", "+49 151 00012349", "1981-01-01", None, None),
]
LATER = ("Kai Muster", "+49 151 00012350", "--11-11", None, None)
TELEGRAM = "vnd.android.cursor.item/vnd.org.telegram.messenger.android.profile"


class Android:
    def __init__(self, serial):
        self.adb = ["adb", "-s", serial]

    def shell(self, command, timeout=30):
        return subprocess.run(
            [*self.adb, "shell", command],
            capture_output=True, text=True, timeout=timeout, check=False,
        ).stdout

    def row(self, raw_id, mimetype, **data):
        binds = " ".join(f"--bind {k}:s:'{v}'" for k, v in data.items())
        self.shell(
            "content insert --uri content://com.android.contacts/data "
            f"--bind raw_contact_id:i:{raw_id} --bind mimetype:s:{mimetype} {binds}"
        )

    def add(self, contact):
        name, number, birthday, account, telegram = contact
        binds = (
            f"--bind account_type:s:{account} --bind account_name:s:sample@example.org"
            if account else "--bind account_type:n: --bind account_name:n:"
        )
        uri = "content://com.android.contacts/raw_contacts"
        self.shell(f"content insert --uri {uri} {binds}")
        ids = re.findall(r"_id=(\d+)", self.shell(f"content query --uri {uri} --projection _id"))
        raw_id = max(map(int, ids))
        item = "vnd.android.cursor.item"
        self.row(raw_id, f"{item}/name", data1=name)
        if number:
            self.row(raw_id, f"{item}/phone_v2", data1=number, data2="2")
        # `content` splits what it is given at every colon not escaped.
        self.row(raw_id, f"{item}/contact_event", data1=birthday.replace(":", "\\:"), data2="3")
        there = self.shell(
            "content query --uri content://com.android.contacts/data --projection data1"
        )
        if f"data1={birthday}" not in there:
            print(f"NOT STORED as {birthday}, only the day: {name}")
            self.row(raw_id, f"{item}/contact_event", data1=birthday[:10], data2="3")
        if telegram:
            self.row(raw_id, TELEGRAM, data1=telegram)

    def prepare(self, app):
        subprocess.run([*self.adb, "install", "-r", app], timeout=300, check=True)
        self.shell(f"pm clear {PACKAGE}")
        self.shell("pm clear com.android.providers.contacts")
        for contact in CONTACTS:
            self.add(contact)
        print(self.shell(
            "content query --uri content://com.android.contacts/data "
            "--projection contact_id:mimetype:data1:data4"
        ))

    def start(self, app):
        subprocess.run([*self.adb, "logcat", "-c"], timeout=30, check=True)
        self.shell(f"am start -n {PACKAGE}/{PACKAGE}.MainActivity")
        return [*self.adb, "logcat", "-v", "raw", "-s", "flutter"]

    def change(self):
        self.add(LATER)

    def allow(self):
        for _ in range(20):
            self.shell("uiautomator dump /sdcard/ui.xml")
            ui = self.shell("cat /sdcard/ui.xml")
            found = re.search(
                r'permission_allow_button"[^>]*bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', ui
            )
            if found:
                left, top, right, bottom = map(int, found.groups())
                self.shell(f"input tap {(left + right) // 2} {(top + bottom) // 2}")
                return
            time.sleep(1)
        print("no permission prompt found")

    def shot(self, path):
        with open(path, "wb") as out:
            subprocess.run([*self.adb, "exec-out", "screencap", "-p"], stdout=out, timeout=30, check=False)


class Ios:
    def __init__(self, udid):
        self.udid = udid

    def simctl(self, *args):
        subprocess.run(["xcrun", "simctl", *args], timeout=60, check=False)

    def add(self, contact):
        name, number, birthday, _, _ = contact
        first, last = name.split(" ")
        lines = ["BEGIN:VCARD", "VERSION:3.0", f"N:{last};{first};;;", f"FN:{name}"]
        if number:
            lines.append(f"TEL;TYPE=CELL:{number}")
        # vCard 3.0 has no birthday without a year; this is how Apple writes it.
        if birthday.startswith("--"):
            lines.append(f"BDAY;X-APPLE-OMIT-YEAR=1604:1604{birthday[1:]}")
        else:
            lines.append(f"BDAY:{birthday[:10]}")
        lines.append("END:VCARD")
        with tempfile.NamedTemporaryFile("w", suffix=".vcf", delete=False) as card:
            card.write("\r\n".join(lines) + "\r\n")
        self.simctl("addmedia", self.udid, card.name)
        Path(card.name).unlink()

    def prepare(self, app):
        # The test reads English; a new simulator speaks what the Mac does.
        for key, value in (("AppleLanguages", ["-array", "en-US"]), ("AppleLocale", ["en_US"])):
            self.simctl("spawn", self.udid, "defaults", "write", "-g", key, *value)
        self.simctl("install", self.udid, app)
        self.simctl("privacy", self.udid, "grant", "contacts", PACKAGE)
        for contact in CONTACTS:
            self.add(contact)

    def start(self, app):
        return [
            "flutter", "drive", "--driver=test_driver/integration_test.dart",
            f"--use-application-binary={app}", "-d", self.udid,
        ]

    def change(self):
        self.add(LATER)

    def allow(self):
        # Given before the start: doing it now would end the app.
        pass

    def shot(self, path):
        self.simctl("io", self.udid, "screenshot", str(path))


def main():
    kind, device, app, out = sys.argv[1:]
    phone = {"android": Android, "ios": Ios}[kind](device)
    out = Path(out)
    out.mkdir(parents=True, exist_ok=True)
    app = str(Path(app).resolve(strict=True))
    phone.prepare(app)
    test = subprocess.Popen(
        phone.start(app), cwd=ROOT / "apps/weft",
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
    )
    limit = threading.Timer(LIMIT, test.terminate)
    limit.start()
    passed = False
    for line in test.stdout:
        print(line, end="", flush=True)
        # What the test says itself, and what the driver says about it.
        if re.search(r"All tests passed|Some tests failed", line):
            passed = "All tests passed" in line
            break
        step = re.search(r"STEP (\w+) ?(\S*)", line)
        if not step:
            continue
        if step[1] == "shot":
            time.sleep(1)
            phone.shot(out / f"{kind}-{step[2]}.png")
        elif step[1] == "permission":
            phone.allow()
        elif step[1] == "change":
            phone.change()
    limit.cancel()
    test.terminate()
    test.wait()
    if not passed:
        print("not passed")
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
