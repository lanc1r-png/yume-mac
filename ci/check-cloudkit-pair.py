#!/usr/bin/env python3
"""Read-only preflight for two actual signed Apple app bundles (not unsigned CI builds).
Usage: python3 ci/check-cloudkit-pair.py /path/to/Hehe.app /path/to/Yume.app
No signing, account changes, or CloudKit requests are performed.
"""
import plistlib
import subprocess
import sys
from pathlib import Path

def read_entitlements(path):
    if not Path(path).is_dir():
        raise ValueError("Provide the extracted signed .app directory for each platform.")
    result = subprocess.run(["codesign", "-d", "--entitlements", ":-", path],
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
    if result.returncode or not result.stdout:
        raise ValueError("No readable signed entitlements. Check the actual signed .app.")
    return plistlib.loads(result.stdout)

def inspect(values):
    services = values.get("com.apple.developer.icloud-services", [])
    containers = values.get("com.apple.developer.icloud-container-identifiers", [])
    environment = values.get("com.apple.developer.icloud-container-environment")
    team = values.get("com.apple.developer.team-identifier")
    return "CloudKit" in services, set(containers), environment, team

def main():
    if len(sys.argv) != 3:
        print(__doc__)
        return 2
    try:
        ios = inspect(read_entitlements(sys.argv[1]))
        mac = inspect(read_entitlements(sys.argv[2]))
    except (OSError, ValueError, plistlib.InvalidFileException, TypeError) as error:
        print("NOT VERIFIED:", error)
        return 2
    shared = ios[1] & mac[1]
    good = ios[0] and mac[0] and bool(shared) and bool(ios[2]) and ios[2] == mac[2] and bool(ios[3]) and ios[3] == mac[3]
    print("CloudKit service in both:", ios[0] and mac[0])
    print("Shared entitled container count:", len(shared))
    print("Matching declared environment:", bool(ios[2]) and ios[2] == mac[2])
    print("Matching team identifier:", bool(ios[3]) and ios[3] == mac[3])
    print("CANDIDATE: still requires account, provisioning and private-database test." if good else "NOT READY: retain folder transport.")
    return 0 if good else 1

if __name__ == "__main__":
    sys.exit(main())
