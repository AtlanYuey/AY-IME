#!/usr/bin/env python3
"""Prints the id of a simulator with the newest iOS of this Mac; makes one if there is none.
    simulator.py <iPhone|iPad> <only iOS versions below this one>"""
import json
import subprocess
import sys

kind, below = sys.argv[1], int(sys.argv[2])


def simctl(*args):
    return subprocess.run(["xcrun", "simctl", *args], check=True, capture_output=True, text=True).stdout


def number(runtime):
    return [int(n) for n in runtime["version"].split(".")]


runtimes = [r for r in json.loads(simctl("list", "runtimes", "-j"))["runtimes"]
            if r.get("isAvailable") and ".iOS-" in r["identifier"] and number(r)[0] < below]
newest = max(runtimes, key=number)
found = [d for d in json.loads(simctl("list", "devices", "available", "-j"))["devices"].get(newest["identifier"], [])
         if d["name"].startswith(kind)]
if not found:
    types = [t for t in newest["supportedDeviceTypes"] if t["name"].startswith(kind)]
    kinds = [t for t in types if "Pro" in t["name"] and "Max" not in t["name"]] or types
    found = [{"name": kinds[-1]["name"], "udid": simctl("create", kinds[-1]["name"], kinds[-1]["identifier"], newest["identifier"]).strip()}]
chosen = next((d for d in found if "Pro" in d["name"]), found[0])
print("iOS", newest["version"], newest.get("buildversion", ""), chosen["name"], file=sys.stderr)
print(chosen["udid"])
