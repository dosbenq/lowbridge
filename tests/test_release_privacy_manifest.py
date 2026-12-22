"""NAV-10: the app's privacy manifest declares every required-reason API category the app's own Swift sources use."""
import plistlib
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MANIFEST = ROOT / "app/Lowbridge/Lowbridge/PrivacyInfo.xcprivacy"
SOURCES = [ROOT / "app", ROOT / "engine/swift"]
# Apple's required-reason API categories and the symbols that trigger them (docs: "Describing use of required reason API").
CATEGORIES = {
    "NSPrivacyAccessedAPICategoryUserDefaults": r"UserDefaults|@AppStorage|@SceneStorage",
    "NSPrivacyAccessedAPICategoryFileTimestamp": r"contentModificationDateKey|creationDateKey|\.modificationDate|\bfstat\(|\bstat\(|\blstat\(|NSFileModificationDate|NSFileCreationDate",
    "NSPrivacyAccessedAPICategorySystemBootTime": r"systemUptime|mach_absolute_time|kern\.boottime",
    "NSPrivacyAccessedAPICategoryDiskSpace": r"volumeAvailableCapacity|volumeTotalCapacity|systemFreeSize|NSFileSystemFreeSize|\bstatfs\(|\bstatvfs\(",
    "NSPrivacyAccessedAPICategoryActiveKeyboards": r"activeInputModes",
}


def used_categories():
    found = {}
    for base in SOURCES:
        for f in base.rglob("*.swift"):
            if any(p in f.parts for p in (".build", "Tests", "ParserSpike")):
                continue
            text = f.read_text(errors="ignore")
            for cat, pat in CATEGORIES.items():
                if re.search(pat, text):
                    found.setdefault(cat, []).append(f.name)
    return found


def test_manifest_is_valid_and_declares_no_tracking():
    m = plistlib.loads(MANIFEST.read_bytes())
    assert m["NSPrivacyTracking"] is False
    assert m["NSPrivacyTrackingDomains"] == []
    assert m["NSPrivacyCollectedDataTypes"] == []  # location, speech and places stay on the device (PRIVACY.md)


def test_every_used_required_reason_api_is_declared():
    declared = {a["NSPrivacyAccessedAPIType"]: a["NSPrivacyAccessedAPITypeReasons"]
                for a in plistlib.loads(MANIFEST.read_bytes())["NSPrivacyAccessedAPITypes"]}
    missing = {c: files for c, files in used_categories().items() if c not in declared}
    assert not missing, f"used but not declared in PrivacyInfo.xcprivacy: {missing}"
    assert all(declared[c] for c in declared), "a declared category has no reason code"


def test_no_team_or_key_in_tracked_release_files():
    for f in (ROOT / "scripts/release").glob("*"):
        if f.name == "release.env":
            continue
        assert not re.search(r"DEVELOPMENT_TEAM=[A-Z0-9]{10}\b", f.read_text(errors="ignore")), f
    pbx = (ROOT / "app/Lowbridge/Lowbridge.xcodeproj/project.pbxproj").read_text()
    assert 'DEVELOPMENT_TEAM = "";' in pbx and not re.search(r'DEVELOPMENT_TEAM = [A-Z0-9]{10};', pbx)
