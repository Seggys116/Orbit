#!/usr/bin/env python3
"""Render the iOS app's demo build on headless simulators and save a screenshot per device, scene and orientation.

The simulators are booted without Simulator.app, so nothing appears on screen and the host's pointer and keyboard are
never touched. The app poses each scene itself from launch arguments (see OrbitMobile/App/MobileLaunchOptions.swift).
"""

from __future__ import annotations

import argparse
import json
import os
import signal
import subprocess
import sys
import time

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BUNDLE_ID = "com.zak-noble-clarke.Orbit"
DEVICE_PREFIX = "Orbit Shots"
DEVICE_TYPE_PREFIX = "com.apple.CoreSimulator.SimDeviceType."

# one device per layout breakpoint from the device research, smallest to largest.
DEVICES = {
    "iphone-se": ("iPhone-SE-3rd-generation", ["portrait"]),
    "iphone-17e": ("iPhone-17e", ["portrait"]),
    "iphone-17-pro": ("iPhone-17-Pro", ["portrait", "landscape"]),
    "iphone-air": ("iPhone-Air", ["portrait"]),
    "iphone-17-pro-max": ("iPhone-17-Pro-Max", ["portrait", "landscape"]),
    "iphone-duo": ("iPhone-Duo", ["portrait", "landscape"]),
    "ipad-mini": ("iPad-mini-A17-Pro", ["portrait", "landscape"]),
    "ipad-air-11": ("iPad-Air-11-inch-M4", ["portrait", "landscape"]),
    "ipad-pro-13": ("iPad-Pro-13-inch-M5-16GB", ["portrait", "landscape"]),
}

DEFAULT_PAGE = "https://en.wikipedia.org/wiki/Orbit"
# a recipe page that declares schema.org Recipe data, so the reader scene shows the recipe template
RECIPE_PAGE = "https://www.bbcgoodfood.com/recipes/easy-pancakes"

# scene name -> (launch arguments, seconds to let it settle)
SCENES = {
    "shortcuts": (["-OrbitScene", "shortcuts", "-OrbitPage", DEFAULT_PAGE], 10.0),
    "page": (["-OrbitScene", "page", "-OrbitPage", DEFAULT_PAGE], 9.0),
    "tabs": (["-OrbitScene", "tabs", "-OrbitPage", DEFAULT_PAGE], 4.0),
    "command": (["-OrbitScene", "command", "-OrbitCommandText", "orbit"], 4.0),
    "start": (["-OrbitScene", "start"], 3.5),
    "temporary": (["-OrbitScene", "temporary"], 3.5),
    "sidebar": (["-OrbitScene", "sidebar", "-OrbitPage", DEFAULT_PAGE], 9.0),
    "collapsed": (["-OrbitScene", "collapsed", "-OrbitPage", DEFAULT_PAGE], 9.0),
    "reader": (["-OrbitScene", "reader", "-OrbitPage", RECIPE_PAGE], 24.0),
    "reading": (["-OrbitScene", "page", "-OrbitSpace", "1", "-OrbitPage", "https://developer.apple.com/documentation/swiftui"], 9.0),
}


def run(cmd: list[str], check: bool = True, capture: bool = True) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, check=check, capture_output=capture, text=True)


def simctl(*args: str, check: bool = True) -> subprocess.CompletedProcess:
    return run(["xcrun", "simctl", *args], check=check)


def runtime_for(device_type: str) -> str | None:
    """The newest installed iOS runtime that can run this device type (the iPhone Duo has its own 27.1 build)."""
    runtimes = json.loads(simctl("list", "runtimes", "--json").stdout)["runtimes"]
    wanted = DEVICE_TYPE_PREFIX + device_type
    fits = [
        r for r in runtimes
        if r.get("platform") == "iOS" and r.get("isAvailable")
        and any(d.get("identifier") == wanted for d in r.get("supportedDeviceTypes", []))
    ]
    if not fits:
        return None
    fits.sort(key=lambda r: [int(p) for p in r["version"].split(".")])
    return fits[-1]["identifier"]


def ensure_device(key: str, device_type: str, runtime: str) -> str:
    name = f"{DEVICE_PREFIX} {key}"
    devices = json.loads(simctl("list", "devices", "--json").stdout)["devices"]
    for device in devices.get(runtime, []):
        if device["name"] == name and device.get("isAvailable", True):
            return device["udid"]
    return simctl("create", name, DEVICE_TYPE_PREFIX + device_type, runtime).stdout.strip()


def build(derived_data: str) -> str:
    log = os.path.join(derived_data, "mobile-screenshots-build.log")
    os.makedirs(derived_data, exist_ok=True)
    with open(log, "w") as handle:
        result = subprocess.run(
            [
                "xcodebuild", "-project", "Orbit.xcodeproj", "-scheme", "OrbitMobile",
                "-configuration", "Debug", "-sdk", "iphonesimulator",
                "-destination", "generic/platform=iOS Simulator",
                "-derivedDataPath", derived_data, "CODE_SIGNING_ALLOWED=NO", "build",
            ],
            cwd=REPO_ROOT, stdout=handle, stderr=subprocess.STDOUT,
        )
    if result.returncode != 0:
        raise SystemExit(f"error: build failed (exit {result.returncode}); see {log}")
    app = os.path.join(derived_data, "Build", "Products", "Debug-iphonesimulator", "OrbitMobile.app")
    if not os.path.isdir(app):
        raise SystemExit(f"error: build succeeded but {app} is missing")
    return app


def displays(udid: str) -> list[str]:
    """Device names of the built-in screens; the iPhone Duo has two (outer and inner)."""
    out = simctl("io", udid, "enumerate", check=False).stdout
    names: list[str] = []
    block: dict[str, str] = {}
    for line in out.splitlines() + ["Screen ID: end"]:
        stripped = line.strip()
        if stripped.startswith("Screen ID:"):
            if block.get("Screen Type") == "Integrated" and block.get("Device Name"):
                names.append(block["Device Name"])
            block = {}
        elif ":" in stripped:
            key, value = stripped.split(":", 1)
            block[key.strip()] = value.strip()
    return names


def capture(udid: str, path: str, display: str | None) -> bool:
    cmd = ["io", udid, "screenshot"]
    if display:
        cmd.append(f"--display={display}")
    cmd += ["--mask=black", path]
    return simctl(*cmd, check=False).returncode == 0


# name -> (scene args, hinge angle, event, settle s). Events need a running app and open hinge; landscape-left gives portrait.
POSES = {
    "open-page-landscape": (["-OrbitScene", "collapsed", "-OrbitPage", DEFAULT_PAGE], 180, "portrait", 12.0),
    "open-sidebar-portrait": (["-OrbitScene", "sidebar", "-OrbitPage", DEFAULT_PAGE], 180, "landscape-left", 12.0),
    "half-tabletop-portrait": (["-OrbitScene", "sidebar", "-OrbitPage", DEFAULT_PAGE], 120, "landscape-left", 12.0),
    "half-book-landscape": (["-OrbitScene", "sidebar", "-OrbitPage", DEFAULT_PAGE], 120, "portrait", 12.0),
}

POSE_HELPER_SOURCE = os.path.join(REPO_ROOT, "Scripts", "duo_pose.m")
POSE_HELPER = os.path.join(REPO_ROOT, "build", "duo_pose")


def build_pose_helper() -> str:
    """The folding helper, built for the simulator SDK and run inside the simulator."""
    if os.path.exists(POSE_HELPER) and os.path.getmtime(POSE_HELPER) >= os.path.getmtime(POSE_HELPER_SOURCE):
        return POSE_HELPER
    os.makedirs(os.path.dirname(POSE_HELPER), exist_ok=True)
    run(["xcrun", "--sdk", "iphonesimulator", "clang", "-arch", "arm64", "-mios-simulator-version-min=17.0", "-fobjc-arc",
         "-framework", "Foundation", "-framework", "IOKit", POSE_HELPER_SOURCE, "-o", POSE_HELPER])
    run(["codesign", "-f", "-s", "-", POSE_HELPER])
    return POSE_HELPER


JOURNEYS = {
    # journey -> (scene launch arguments, seconds to record)
    "swipe-tabs": (["-OrbitScene", "page", "-OrbitPage", DEFAULT_PAGE], 15.0),
    "shortcuts": (["-OrbitScene", "page", "-OrbitPage", DEFAULT_PAGE], 12.0),
    "overview": (["-OrbitScene", "page", "-OrbitPage", DEFAULT_PAGE], 14.0),
    "command": (["-OrbitScene", "page", "-OrbitPage", DEFAULT_PAGE], 13.0),
    "sidebar": (["-OrbitScene", "page", "-OrbitPage", DEFAULT_PAGE], 14.0),
    "spaces": (["-OrbitScene", "page", "-OrbitPage", DEFAULT_PAGE], 13.0),
    "collapse-sidebar": (["-OrbitScene", "page", "-OrbitPage", DEFAULT_PAGE], 12.0),
    "swipe-new-tab": (["-OrbitScene", "page", "-OrbitPage", DEFAULT_PAGE], 12.0),
    "swipe-tabs-rapid": (["-OrbitScene", "page", "-OrbitPage", DEFAULT_PAGE], 12.0),
}


def record_journey(udid: str, journey: str, orientation: str, appearance: str, out_dir: str, stem: str, display: str | None) -> bool:
    """Plays a scripted in-app journey while simctl records, then writes a frame contact sheet next to the video."""
    scene_args, seconds = JOURNEYS[journey]
    video = os.path.join(out_dir, f"{stem}.mp4")
    sheet = os.path.join(out_dir, f"{stem}-frames.jpg")
    simctl("terminate", udid, BUNDLE_ID, check=False)
    record_cmd = ["xcrun", "simctl", "io", udid, "recordVideo", "--codec=h264", "--mask=black", "--force"]
    if display:
        record_cmd.append(f"--display={display}")
    record_cmd.append(video)
    recorder = subprocess.Popen(record_cmd, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
    try:
        time.sleep(1.0)
        launch = simctl("launch", udid, BUNDLE_ID, "-OrbitDemo", "YES", "-OrbitAppearance", appearance,
                        "-OrbitOrientation", orientation, "-OrbitJourney", journey, *scene_args, check=False)
        if launch.returncode != 0:
            print(f"mobile-screenshots: FAILED launch for journey {journey}: {launch.stderr.strip()}")
            return False
        time.sleep(seconds)
    finally:
        recorder.send_signal(signal.SIGINT)
        try:
            recorder.wait(timeout=30)
        except subprocess.TimeoutExpired:
            recorder.kill()
            recorder.wait()
    if not os.path.exists(video):
        print(f"mobile-screenshots: FAILED no video for {stem}")
        return False
    frames_dir = os.path.join(out_dir, f".{stem}-frames")
    os.makedirs(frames_dir, exist_ok=True)
    subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-i", video, "-vf", "fps=6,scale=360:-2",
                    os.path.join(frames_dir, "f%03d.jpg")], check=False)
    frames = sorted(os.listdir(frames_dir))
    if frames:
        subprocess.run(["montage", *[os.path.join(frames_dir, f) for f in frames],
                        "-tile", "10x", "-geometry", "+2+2", "-background", "#222", sheet], check=False)
    for name in frames:
        os.remove(os.path.join(frames_dir, name))
    os.rmdir(frames_dir)
    print(f"mobile-screenshots: {video}")
    print(f"mobile-screenshots: {sheet}")
    return True


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", required=True, help="directory for the PNGs (created if missing)")
    parser.add_argument("--devices", default=",".join(DEVICES), help="comma-separated keys: " + ", ".join(DEVICES))
    parser.add_argument("--scenes", default="page,tabs,command,sidebar", help="comma-separated: " + ", ".join(SCENES))
    parser.add_argument("--appearance", default="dark", choices=["dark", "light"])
    parser.add_argument("--derived-data", default=os.path.join(REPO_ROOT, "DerivedData-agent"))
    parser.add_argument("--page", help="open this url instead of the default page in the page and sidebar scenes")
    parser.add_argument("--page-fit", choices=["on", "off"], help="force Fit to Screen on or off for the run")
    parser.add_argument("--extra-settle", type=float, default=0.0, help="seconds added to every scene's settle time, for pages and site icons that load slowly")
    parser.add_argument("--space", type=int, help="show this space of the demo (0 Personal, 1 Reading, 2 Work, 3 Travel) instead of the first")
    parser.add_argument("--tag", default="", help="suffix added to every file name, e.g. to compare runs")
    parser.add_argument("--poses", default="", help="comma-separated iPhone Duo inner-screen postures: " + ", ".join(POSES))
    parser.add_argument("--journeys", default="", help="comma-separated journeys to record as video: " + ", ".join(JOURNEYS))
    parser.add_argument("--keep-devices", action="store_true", help="leave the simulators created for the run in place")
    args = parser.parse_args()

    os.makedirs(args.out, exist_ok=True)
    app = build(args.derived_data)
    print(f"mobile-screenshots: built {app}")

    failures = 0
    created: list[str] = []
    for key in [k.strip() for k in args.devices.split(",") if k.strip()]:
        if key not in DEVICES:
            raise SystemExit(f"error: unknown device {key}")
        device_type, orientations = DEVICES[key]
        runtime = runtime_for(device_type)
        if runtime is None:
            print(f"mobile-screenshots: FAILED {key}: no installed iOS runtime supports {device_type}")
            failures += 1
            continue
        udid = ensure_device(key, device_type, runtime)
        created.append(udid)
        simctl("boot", udid, check=False)
        simctl("bootstatus", udid, "-b")
        simctl("ui", udid, "appearance", args.appearance, check=False)
        simctl("status_bar", udid, "override", "--time", "9:41", "--batteryState", "charged",
               "--batteryLevel", "100", "--cellularBars", "4", "--wifiBars", "3", check=False)
        simctl("install", udid, app)
        screen_names = displays(udid)
        try:
            for journey in [j.strip() for j in args.journeys.split(",") if j.strip()]:
                if journey not in JOURNEYS:
                    raise SystemExit(f"error: unknown journey {journey}")
                for orientation in orientations:
                    targets = screen_names if len(screen_names) > 1 else [None]
                    for display in targets:
                        suffix = {"primary": "-outer", "primary-1": "-inner"}.get(display or "", f"-{display}" if display else "")
                        tag = f"-{args.tag}" if args.tag else ""
                        stem = f"{key}-journey-{journey}-{orientation}{suffix}{tag}"
                        if not record_journey(udid, journey, orientation, args.appearance, args.out, stem, display):
                            failures += 1
            for pose in [p.strip() for p in args.poses.split(",") if p.strip()]:
                if pose not in POSES:
                    raise SystemExit(f"error: unknown pose {pose}")
                if key != "iphone-duo":
                    raise SystemExit("error: postures need --devices iphone-duo")
                pose_args, angle, orient, settle = POSES[pose]
                if args.page and "-OrbitPage" in pose_args:
                    pose_args = list(pose_args)
                    pose_args[pose_args.index("-OrbitPage") + 1] = args.page
                if args.space is not None:
                    pose_args = [*pose_args, "-OrbitSpace", str(args.space)]
                helper = build_pose_helper()
                simctl("terminate", udid, BUNDLE_ID, check=False)
                result = simctl("launch", udid, BUNDLE_ID, "-OrbitDemo", "YES", "-OrbitAppearance", args.appearance, *pose_args, check=False)
                if result.returncode != 0:
                    print(f"mobile-screenshots: FAILED launch {key} {pose}: {result.stderr.strip()}")
                    failures += 1
                    continue
                time.sleep(4)
                simctl("spawn", udid, helper, "angle", str(angle), check=False)
                time.sleep(3)
                simctl("spawn", udid, helper, "orient", orient, check=False)
                time.sleep(settle + args.extra_settle)
                tag = f"-{args.tag}" if args.tag else ""
                for display in screen_names:
                    suffix = {"primary": "-outer", "primary-1": "-inner"}.get(display, f"-{display}")
                    path = os.path.join(args.out, f"{key}-{pose}{suffix}{tag}.png")
                    if capture(udid, path, display):
                        print(f"mobile-screenshots: {path}")
                    else:
                        print(f"mobile-screenshots: FAILED capture {path}")
                        failures += 1
                simctl("spawn", udid, helper, "angle", "0", check=False)
            for scene in [s.strip() for s in args.scenes.split(",") if s.strip()]:
                if scene not in SCENES:
                    raise SystemExit(f"error: unknown scene {scene}")
                scene_args, settle = SCENES[scene]
                if args.page and "-OrbitPage" in scene_args:
                    scene_args = list(scene_args)
                    scene_args[scene_args.index("-OrbitPage") + 1] = args.page
                if args.page_fit:
                    scene_args = [*scene_args, "-OrbitPageFit", "YES" if args.page_fit == "on" else "NO"]
                if args.space is not None and "-OrbitSpace" not in scene_args:
                    scene_args = [*scene_args, "-OrbitSpace", str(args.space)]
                for orientation in orientations:
                    simctl("terminate", udid, BUNDLE_ID, check=False)
                    launch = ["launch", udid, BUNDLE_ID, "-OrbitDemo", "YES", "-OrbitAppearance", args.appearance,
                              "-OrbitOrientation", orientation, *scene_args]
                    result = simctl(*launch, check=False)
                    if result.returncode != 0:
                        print(f"mobile-screenshots: FAILED launch {key} {scene} {orientation}: {result.stderr.strip()}")
                        failures += 1
                        continue
                    time.sleep(settle + args.extra_settle)
                    targets = screen_names if len(screen_names) > 1 else [None]
                    for display in targets:
                        suffix = {"primary": "-outer", "primary-1": "-inner"}.get(display or "", f"-{display}" if display else "")
                        tag = f"-{args.tag}" if args.tag else ""
                        path = os.path.join(args.out, f"{key}-{scene}-{orientation}{suffix}{tag}.png")
                        if capture(udid, path, display):
                            print(f"mobile-screenshots: {path}")
                        else:
                            print(f"mobile-screenshots: FAILED capture {path}")
                            failures += 1
        finally:
            simctl("terminate", udid, BUNDLE_ID, check=False)
            simctl("shutdown", udid, check=False)

    if not args.keep_devices:
        for udid in created:
            simctl("delete", udid, check=False)

    print(f"mobile-screenshots: done with {failures} failure(s)")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
