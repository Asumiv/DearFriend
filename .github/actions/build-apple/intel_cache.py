"""Inspect the optional Intel Xcode native compilation cache, not DerivedData."""
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys

MAX_SIZE = 256 * 1024 * 1024


def cache_key():
    def run(*args):
        return subprocess.check_output(args, text=True).strip()

    env = os.environ
    sdk = {"macos": "macosx", "ios": "iphoneos"}[env["PLATFORM"]]
    xcode = run("xcodebuild", "-version")
    version = re.fullmatch(r"Xcode (\d+)(?:\.[0-9]+)*\nBuild version \S+", xcode)
    if not version or int(version[1]) < 26 or env["RUNNER_ARCH"] != "X64":
        return ""
    if not re.fullmatch(r"[0-9a-f]{64}", env["INPUTS_HASH"]):
        raise ValueError("missing build-input hash")
    data = [env["RUNNER_ARCH"], sdk, xcode, run("sw_vers", "-buildVersion"),
            run("xcrun", "--sdk", sdk, "--show-sdk-build-version"),
            run("git", "-C", env["FLUTTER_ROOT"], "rev-parse", "HEAD"), env["INPUTS_HASH"]]
    return "df-native-cas-v1-" + sdk + "-" + hashlib.sha256(json.dumps(data).encode()).hexdigest()


def cache_size(root):
    # Count logical bytes, including sparse files. Do not cache links or special files.
    if not root.exists() and not root.is_symlink():
        return 0
    if not stat.S_ISDIR(root.lstat().st_mode):
        return None
    total = 0
    def fail(exc):
        raise exc
    for base, dirs, files in os.walk(root, onerror=fail):
        for name in dirs:
            if not stat.S_ISDIR((Path(base) / name).lstat().st_mode):
                return None
        for name in files:
            entry = (Path(base) / name).lstat()
            if not stat.S_ISREG(entry.st_mode) or entry.st_nlink != 1:
                return None
            total += entry.st_size
            if total > MAX_SIZE:
                return None
    return total


if __name__ == "__main__":
    mode = sys.argv[1]
    root = Path(os.environ["RUNNER_TEMP"]) / "dearfriend-xcode-cas"
    if mode == "key":
        key = cache_key()
        if key:
            with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
                print(f"key={key}", file=out)
    elif mode in {"use", "save"}:
        size = cache_size(root)
        print(f"Intel compiler cache: {size} logical bytes." if size is not None else
              "Intel compiler cache skipped: oversized or unsafe entries.")
        if size is None or (mode == "save" and not size):
            sys.exit(1)
        if mode == "use":
            root.mkdir(exist_ok=True)
    else:
        sys.exit("unknown cache inspection mode")
