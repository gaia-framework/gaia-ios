"""Release planning in a disposable Actions checkout. Never writes remote refs."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile

NUMBER = r"(?:0|[1-9][0-9]*)"
VERSION = rf"{NUMBER}\.{NUMBER}\.{NUMBER}"
SDK_VERSION = "SDK_VERSION"
APP_VERSION = "Gaia/Configs/AppVersion.xcconfig"
PACKAGE_INPUTS = ("Package.swift", "Sources/GaiaSDK", "SDK_VERSION")


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def commit(ref):
    return git("rev-parse", "--verify", f"{ref}^{{commit}}")


def changed(a, b):
    return bool(git("diff", "--name-only", a, b, "--", *PACKAGE_INPUTS))


def versions(revision="HEAD"):
    def read(path):
        if git("ls-tree", "--name-only", revision, "--", path):
            return git("show", f"{revision}:{path}")
        return ""

    sdk = read(SDK_VERSION).strip()
    config = read(APP_VERSION)
    def setting(name, pattern):
        values = re.findall(r"^" + name + r"\s*=\s*(" + pattern + r")\s*$", config, re.MULTILINE)
        if len(values) != 1:
            raise ValueError(f"Expected one {name} in {APP_VERSION}.")
        return values[0]

    app = None
    if config or revision == "HEAD":
        version = setting("MARKETING_VERSION", r"[0-9]+(?:\.[0-9]+){0,2}")
        build = setting("CURRENT_PROJECT_VERSION", r"[0-9]+")
        app = f"{version} ({build})"
    if revision == "HEAD" and not re.fullmatch(VERSION, sdk):
        raise ValueError("Expected three numeric components in SDK_VERSION.")
    return sdk, app


def component_changes(sdk, app):
    # Start before the merge so a retry cannot compare the release with itself.
    # Only stable Apple tags on the stable branch's first-parent history count.
    history = git("log", "--first-parent", "--decorate=short", "--decorate-refs=refs/tags/apple-v*",
                  "--format=%H %D", "HEAD^1")
    for line in history.splitlines():
        revision, _, refs = line.partition(" ")
        if any(re.fullmatch("tag: apple-v" + VERSION, ref) for ref in refs.split(", ")):
            old_sdk, old_app = versions(revision)
            break
    else:
        return {"sdk_change": "First Apple release", "app_change": "First Apple release"}

    def describe(current, previous, pattern):
        if not re.fullmatch(pattern, previous or ""):
            return "No previous version recorded"
        return "Unchanged" if current == previous else f"Updated from `{previous}`"

    return {"sdk_change": describe(sdk, old_sdk, VERSION),
            "app_change": describe(app, old_app, r"[0-9.]+ \([0-9]+\)")}


def plan_sdk(version, stable, run_number):
    target = version
    tags = git("tag", "--merged", "HEAD", "--list", "[0-9]*").splitlines()
    if git("tag", "-l", target) and target not in tags:
        raise ValueError(f"{target} already exists outside this branch. Reconcile the release history.")
    stable_tags = [tag for tag in tags if re.fullmatch(VERSION, tag)]
    if stable_tags:
        latest = max(stable_tags, key=lambda tag: tuple(map(int, tag.split("."))))
        if tuple(map(int, version.split("."))) < tuple(map(int, latest.split("."))):
            raise ValueError(f"SDK target {target} is older than {latest}.")
        if latest == target:
            if changed(target, "HEAD"):
                raise ValueError(f"SDK package inputs changed since {target}. Bump SDK_VERSION.")
            # Repeat the handoff on a retry at the exact stable release commit.
            return target if stable and commit(target) == commit("HEAD") else ""

    if stable:
        return target
    return candidate_tag(target, tags, run_number)


def candidate_tag(target, tags, run_number):
    if not re.fullmatch(r"[1-9]\d*", run_number, re.ASCII):
        raise ValueError("Expected a positive workflow run number for the RC.")
    candidate = f"{target}-rc.{run_number}"
    # A UI-only change after the last RC doesn't need another SDK candidate.
    candidates = [tag for tag in tags if re.fullmatch(re.escape(target) + r"-rc\.[0-9]+", tag)]
    if candidates:
        latest = max(candidates, key=lambda tag: int(tag.rsplit(".", 1)[1]))
        if not changed(latest, "HEAD"):
            return candidate if latest == candidate and commit(latest) == commit("HEAD") else ""
    return candidate


def platform_version(branch, sha, source=None, head=None):
    # SwiftPM consumes plain SemVer tags. GitVersion must see only Apple release
    # tags, even when bootstrapping a repository with historical v-prefixed tags.
    with tempfile.TemporaryDirectory() as directory:
        subprocess.run(["git", "init", "-q", directory], check=True)
        def isolated(*args):
            return subprocess.check_output(["git", "-C", directory, *args], text=True).strip()
        checkout = git("rev-parse", "--show-toplevel")
        isolated("fetch", "-q", "--no-tags", checkout, sha,
                 "+refs/tags/apple-v*:refs/tags/v*",
                 "+refs/remotes/origin/*:refs/remotes/origin/*")
        isolated("switch", "-q", "-C", branch, sha)
        if source and head:
            isolated("branch", "--", source, head)
        for name in ("main", "develop"):
            ref = f"refs/remotes/origin/{name}"
            if name != branch and isolated("for-each-ref", "--format=%(objectname)", ref):
                isolated("branch", name, ref)
        env = {key: value for key, value in os.environ.items() if not key.startswith("GITHUB_")}
        tool = os.environ.get("GITVERSION_EXE", "dotnet-gitversion")
        info = json.loads(subprocess.check_output(
            [tool, "/config", "GitVersion.yml", "/nonormalize", "/nocache", "/output", "json"],
            cwd=directory, env=env, text=True))
        if info["BranchName"] != branch or info["Sha"] != sha:
            raise ValueError("GitVersion calculated a different revision or branch.")
        return info["SemVer"]


def validate_release_tags(sdk_tag, apple_tag, sha):
    # Check all names before either release flow can claim a tag.
    for tag in [sdk_tag, apple_tag]:
        if tag and git("tag", "-l", tag) and commit("refs/tags/" + tag) != sha:
            raise ValueError(f"Tag {tag} already belongs to another commit.")
    if sdk_tag and git("tag", "-l", "v" + sdk_tag) and commit("refs/tags/v" + sdk_tag) != sha:
        raise ValueError(f"SwiftPM also recognizes v{sdk_tag}. Choose an unused SDK version.")


def plan(args):
    branch = args.branch
    stable = branch in ("main", "master")
    if branch != "develop" and not stable and not re.fullmatch(r"(release|hotfix)/" + VERSION, branch):
        raise ValueError("Invalid GitFlow branch.")
    sha = commit("HEAD")
    if stable:
        parents = git("show", "-s", "--format=%P", sha).split()
        if len(parents) != 2 or parents[1] != args.head or not re.fullmatch(r"(release|hotfix)/" + VERSION, args.source):
            raise ValueError("Expected a merge commit with the reviewed release or hotfix head as second parent.")
        version = platform_version(branch, sha, args.source, parents[1])
    else:
        # Push builds have no reviewed PR. Only recreate a validated merge parent.
        version = platform_version(branch, sha)
    if branch == "develop":
        if not re.fullmatch(VERSION + r"-alpha\.[0-9]+", version):
            raise ValueError(f"Unexpected develop version {version}.")
        return {"platform_version": version, "sdk_tag": ""}
    target = (args.source if stable else branch).split("/")[1]
    expected = re.escape(target) if stable else re.escape(target) + r"-beta\.[0-9]+"
    if not re.fullmatch(expected, version):
        raise ValueError(f"GitVersion calculated {version}, expected {target} on {branch}.")
    sdk, app = versions()
    sdk_tag = plan_sdk(sdk, stable, args.run_number)
    validate_release_tags(sdk_tag, "apple-v" + version if stable else "", sha)
    result = {"platform_version": version, "app_version": app, "sdk_version": sdk, "sdk_tag": sdk_tag}
    if stable:
        result.update(component_changes(sdk, app))
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--branch")
    parser.add_argument("--source", default="")
    parser.add_argument("--head")
    parser.add_argument("--run-number", default="")
    args = parser.parse_args()
    result = plan(args)
    for key, value in result.items():
        print(f"{key}={value}")
    if output := os.getenv("GITHUB_OUTPUT"):
        with open(output, "a", encoding="utf-8") as stream:
            for key, value in result.items():
                print(f"{key}={value}", file=stream)
