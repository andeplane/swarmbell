"""Check the Mac release profile and emit only the entitlements the publisher needs."""

import datetime
import hashlib
import plistlib
import re
import subprocess
import sys

CONTAINER = "iCloud.dev.andeplane.Swarmbell"
BUNDLE_ID = "local.agentbeacon.mac"


def require(condition, message):
    if not condition:
        sys.exit("Away signing failed: " + message)


def signing_identity(requested):
    identities = subprocess.check_output(
        ["/usr/bin/security", "find-identity", "-v", "-p", "codesigning"], text=True
    )
    matches = [
        (fingerprint, team)
        for fingerprint, name, team in re.findall(
            r'^\s*\d+\)\s+([A-F0-9]{40})\s+"(Developer ID Application: .+ \(([A-Z0-9]{10})\))"\s*$',
            identities,
            re.MULTILINE,
        )
        if requested.upper() == fingerprint or requested == name
    ]
    require(len(matches) == 1, "specify one valid Developer ID Application certificate by SHA-1.")
    return matches[0]


def require_distribution(profile, allowed):
    require(
        profile.get("Platform") in (["OSX"], ["macOS"])
        and profile.get("ProvisionsAllDevices") is True
        and "ProvisionedDevices" not in profile
        and not allowed.get("com.apple.security.get-task-allow")
        and not allowed.get("get-task-allow"),
        "expected a macOS Developer ID distribution profile.",
    )
    expiration = profile.get("ExpirationDate")
    require(
        isinstance(expiration, datetime.datetime)
        and expiration > datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None),
        "the provisioning profile is expired or missing an expiration date.",
    )


def require_cloudkit(allowed):
    containers = allowed.get("com.apple.developer.icloud-container-identifiers")
    services = allowed.get("com.apple.developer.icloud-services")
    environments = allowed.get("com.apple.developer.icloud-container-environment")
    # Apple profiles can allow all iCloud services with '*'. The app claims CloudKit only.
    require(
        isinstance(containers, list)
        and CONTAINER in containers
        and (services == "*" or isinstance(services, list) and "CloudKit" in services)
        and (
            environments == "Production"
            or isinstance(environments, list) and "Production" in environments
        ),
        f"the profile must allow production CloudKit for {CONTAINER}.",
    )


def away_entitlements(profile, fingerprint, team):
    allowed = profile.get("Entitlements", {})
    require_distribution(profile, allowed)
    require(
        profile.get("TeamIdentifier") == [team]
        and allowed.get("com.apple.developer.team-identifier") == team
        and any(
            hashlib.sha1(cert).hexdigest().upper() == fingerprint
            for cert in profile.get("DeveloperCertificates", [])
        ),
        "the team or certificate does not match the profile.",
    )
    # Older Apple accounts may have an App ID prefix distinct from the team ID.
    app_id = allowed.get("com.apple.application-identifier")
    require(
        any(
            re.fullmatch("[A-Z0-9]{10}", prefix) and app_id == f"{prefix}.{BUNDLE_ID}"
            for prefix in profile.get("ApplicationIdentifierPrefix", [])
        ),
        f"the profile must authorize the exact Mac bundle {BUNDLE_ID}.",
    )
    require_cloudkit(allowed)
    return {
        "com.apple.application-identifier": app_id,
        "com.apple.developer.team-identifier": team,
        "com.apple.developer.icloud-container-identifiers": [CONTAINER],
        "com.apple.developer.icloud-container-environment": "Production",
        "com.apple.developer.icloud-services": ["CloudKit"],
    }


if __name__ == "__main__":
    profile_path, identity, output_path = sys.argv[1:]
    try:
        decoded = subprocess.check_output(["/usr/bin/security", "cms", "-D", "-i", profile_path])
        profile = plistlib.loads(decoded)
    except (subprocess.CalledProcessError, plistlib.InvalidFileException):
        sys.exit("Away signing failed: unable to decode a signed provisioning profile.")
    fingerprint, team = signing_identity(identity)
    entitlements = away_entitlements(profile, fingerprint, team)
    with open(output_path, "wb") as output:
        plistlib.dump(entitlements, output)
    print(fingerprint)
