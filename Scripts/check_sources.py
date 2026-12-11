"""Checks that MacPackage builds the files Xcode builds, and that the Mac app's files use none of the
SwiftUI macros the Command Line Tools can't expand. Scripts/check.sh runs it:

    python3 -I Scripts/check_sources.py <repository root>
"""

import json
import re
import subprocess
import sys

# Each Xcode target in Trice.xcodeproj, and the MacPackage target that builds the same files.
TARGETS = {"TriceMac": "Trice", "TriceMacTests": "TriceMacTests"}
# Files only MacPackage has: how it runs the tests inside a test host.
PACKAGE_ONLY = {"Host/HostedTests.swift"}
# SwiftUI's macros: their plugin comes only with Xcode. `@State` is one from the macOS 27 SDK on;
# the Mac app's files write `@ViewState` (App/LibraryParts.swift).
MACROS = re.compile(r"(?<![\w.])(@State|@Entry|@Previewable|@Animatable|@AnimatableIgnored|#Preview)\b")


def xcode_sources(root):
    """Each target's sources, as paths from the repository root."""
    project = json.loads(subprocess.run(
        ["plutil", "-convert", "json", "-o", "-", f"{root}/Trice.xcodeproj/project.pbxproj"],
        check=True, capture_output=True, text=True).stdout)
    objects = project["objects"]
    parents = {child: key for key, value in objects.items() if value.get("isa") == "PBXGroup"
               for child in value.get("children", [])}

    def path(ref):
        parts = []
        while ref in objects:
            item = objects[ref]
            if item.get("path"):
                parts.append(item["path"])
            ref = parents.get(ref)
        return "/".join(reversed(parts))

    sources = {}
    for target in objects[project["rootObject"]]["targets"]:
        item = objects[target]
        for phase in item["buildPhases"]:
            if objects[phase]["isa"] == "PBXSourcesBuildPhase":
                sources[item["name"]] = {path(objects[f]["fileRef"]) for f in objects[phase]["files"]}
    return sources


def package_sources(root):
    """Each MacPackage target's sources, as paths from its folder, which links to the repository's."""
    package = json.loads(subprocess.run(
        ["swift", "package", "--package-path", f"{root}/MacPackage", "describe", "--type", "json"],
        check=True, capture_output=True, text=True).stdout)
    return {target["name"]: set(target.get("sources", [])) for target in package["targets"]}


def main(root):
    problems = []
    xcode, package = xcode_sources(root), package_sources(root)
    for xcode_target, package_target in TARGETS.items():
        built = package.get(package_target, set()) - PACKAGE_ONLY
        for path in sorted(xcode[xcode_target] - built):
            problems.append(f"MacPackage's {package_target} lacks {path}, which Xcode's {xcode_target} builds.")
        for path in sorted(built - xcode[xcode_target]):
            problems.append(f"MacPackage's {package_target} builds {path}, which Xcode's {xcode_target} doesn't.")
    for path in sorted(xcode["TriceMac"]):
        with open(f"{root}/{path}", encoding="utf-8") as source:
            for number, line in enumerate(source, 1):
                code = line.split("//", 1)[0]
                for macro in MACROS.findall(code):
                    problems.append(f"{path}:{number}: {macro} is a SwiftUI macro, which the Command Line "
                                    "Tools can't expand" + ("; write @ViewState." if macro == "@State" else "."))
    for problem in problems:
        print(f"error: {problem}", file=sys.stderr)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
