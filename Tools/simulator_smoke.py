#!/usr/bin/env python3
"""Run from the repository root after the Debug simulator build. Uses a disposable device."""
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import time
import uuid

APP = Path("DerivedData/Build/Products/Debug-iphonesimulator/ContourExample.app")
BUNDLE = "dev.gy.contour.example"
OUTPUT = Path("artifacts")


def sim(*args, env=None):
    return subprocess.run(["xcrun", "simctl", *args], check=True, stdout=subprocess.PIPE,
                          text=True, env=env, timeout=240).stdout.strip()


def device():
    devices = json.loads(sim("list", "devices", "available", "--json"))["devices"]
    candidates = []
    for runtime, rows in devices.items():
        if ".iOS-" not in runtime:
            continue
        version = tuple(map(int, re.findall(r"\d+", runtime.split(".iOS-")[-1])))
        for row in rows:
            if row["name"].startswith("iPhone") and row.get("deviceTypeIdentifier"):
                candidates.append((version, row["name"].endswith(" Pro"), row["name"],
                                   row["deviceTypeIdentifier"], runtime))
    if not candidates:
        raise RuntimeError("Install an iOS Simulator runtime with an available iPhone")
    _, _, name, model, runtime = max(candidates)
    print("Simulator", name, runtime, flush=True)
    if os.environ.get("GITHUB_ACTIONS") == "true":
        # Use a pre-provisioned device only on the ephemeral CI host.
        return next(row["udid"] for row in devices[runtime] if row["name"] == name)
    return sim("create", "Contour-" + uuid.uuid4().hex[:8], model, runtime)


def check_bundle():
    info = plistlib.loads((APP / "Info.plist").read_bytes())
    if info.get("CFBundleDisplayName") != "Contour" or info.get("CFBundleIdentifier") != BUNDLE:
        raise AssertionError("Unexpected app identity")
    primary = info.get("CFBundleIcons", {}).get("CFBundlePrimaryIcon", {})
    if primary.get("CFBundleIconName") != "AppIcon" or not (APP / "Assets.car").is_file():
        raise AssertionError("AppIcon missing from the compiled asset catalog")
    manifests = list(APP.glob("*.bundle/PrivacyInfo.xcprivacy"))
    if not manifests:
        raise AssertionError("Package privacy manifest missing from app")

    for path in manifests:
        info = plistlib.loads(path.read_bytes())
        if info["NSPrivacyTracking"] or info["NSPrivacyCollectedDataTypes"]:
            raise AssertionError(f"Unexpected data use in {path}")
        reasons = {code for api in info["NSPrivacyAccessedAPITypes"]
                   for code in api["NSPrivacyAccessedAPITypeReasons"]}
        if "C617.1" not in reasons:
            raise AssertionError(f"Missing expected declaration in {path}")


def start_app(udid, stage, marker, env, *arguments):
    if marker.exists():
        raise RuntimeError(f"Unexpected stale result for {stage}")
    command = ["xcrun", "simctl", "launch", udid, BUNDLE, *arguments]
    for attempt in range(2):
        print(f"Launching {stage}, attempt {attempt + 1}", flush=True)
        try:
            result = subprocess.run(command, env=env, stdout=subprocess.PIPE, timeout=120, check=True)
            print(result.stdout.decode(errors="replace").strip(), flush=True)
            return
        except subprocess.TimeoutExpired as timeout:
            if marker.exists():
                # The app ran but CoreSimulator did not acknowledge the request in time.
                print("App produced its marker before simctl returned", flush=True)
                return
            if attempt or stage not in ("seed", "lab") or timeout.stdout:
                raise
            # Retry only the first cold launch when simctl has not supplied a PID.
            # Never retry a completed launch, a business assertion, or a reopen.
            time.sleep(3)
            if marker.exists():
                return
            print("Cold launch timed out without PID or marker", flush=True)


def wait_for_marker(marker, timeout=90):
    deadline = time.monotonic() + timeout
    while not marker.exists() and time.monotonic() < deadline:
        time.sleep(0.5)
    return marker.exists()


def launch(udid, stage):
    container = Path(sim("get_app_container", udid, BUNDLE, "data"))
    marker = container / "Library" / "Caches" / f"contour-{stage}.json"
    env = dict(os.environ, SIMCTL_CHILD_CONTOUR_SMOKE=stage)
    start_app(udid, stage, marker, env)
    wait_for_marker(marker)
    time.sleep(4)
    sim("io", udid, "screenshot", str(OUTPUT / f"contour-{stage}.png"))
    if not marker.exists():
        raise RuntimeError(f"{stage} failed to finish")
    raw = marker.read_bytes()
    (OUTPUT / marker.name).write_bytes(raw)
    result = json.loads(raw)
    if result.get("error") or result.get("stage") != stage:
        raise AssertionError(result)
    print(stage, result, flush=True)
    return result


def verify(seed, reopened):
    expected = 4928 * 1024
    for item in (seed, reopened):
        assert item["complete"] is True and item["baseline"] == expected, item
    assert seed["files"] == 256 and seed["bytes"] == expected, seed
    assert seed["growth"] == seed["added"] == seed["overage"] == 0, seed
    assert reopened["files"] == 259 and reopened["added"] == 3, reopened
    assert reopened["bytes"] == expected + 3 * 512 * 1024, reopened
    assert reopened["growth"] == 3 * 512 * 1024 and reopened["overage"] == 1024 * 1024, reopened
    assert reopened["largest"] == "离线/地图-1.pack", reopened


def main():
    check_bundle()
    OUTPUT.mkdir(exist_ok=True)
    udid = device()
    try:
        sim("boot", udid)
        subprocess.run(["xcrun", "simctl", "bootstatus", udid, "-b"], check=True, timeout=480)
        sim("status_bar", udid, "override", "--time", "9:41", "--batteryState", "charged", "--batteryLevel", "100")
        sim("install", udid, str(APP))
        seed = launch(udid, "seed")
        sim("terminate", udid, BUNDLE)
        time.sleep(1)
        reopened = launch(udid, "reopen")
        verify(seed, reopened)
        print("Contour relaunch: PASS")
    finally:
        if os.environ.get("GITHUB_ACTIONS") != "true":
            sim("delete", udid)


if __name__ == "__main__":
    main()
