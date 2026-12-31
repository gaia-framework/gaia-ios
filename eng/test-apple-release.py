"""Rehearse Apple releases locally without creating remote tags."""
from pathlib import Path
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class ReleaseRehearsal(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.repo = Path(self.temporary.name)
        self.git("init", "-q", "-b", "main")
        self.git("config", "user.name", "Release fixture")
        self.git("config", "user.email", "release@example.invalid")
        for name in ("SDK_VERSION", "GitVersion.yml", "eng/apple-release.py", "Gaia/Configs/AppVersion.xcconfig"):
            path = self.repo / name
            path.parent.mkdir(exist_ok=True, parents=True)
            shutil.copy(ROOT / name, path)
        self.git("add", ".")
        self.git("commit", "-qm", "Initial Apple release")
        self.git("tag", "apple-v1.0.0")
        self.git("tag", "v9.0.0")  # Historical non-SDK release.
        self.git("tag", "8.0.0-rc.1")  # Independent prerelease tag.
        self.git("update-ref", "refs/remotes/origin/main", "HEAD")

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.repo, text=True).strip()

    def plan(self, branch, *options, succeeds=True):
        env = os.environ.copy()
        env.pop("GITHUB_OUTPUT", None)
        result = subprocess.run([sys.executable, "eng/apple-release.py", "--branch", branch,
                                 "--run-number", "7", *options], cwd=self.repo, text=True,
                                capture_output=True, env=env)
        if succeeds:
            self.assertEqual(result.returncode, 0, result.stderr)
        else:
            self.assertNotEqual(result.returncode, 0)
        return result.stdout + result.stderr

    def test_push_does_not_recreate_unreviewed_branches(self):
        self.git("switch", "-qc", "develop")
        self.git("commit", "--allow-empty", "-qm", "Development build")
        self.assertEqual(self.plan("develop", "--source", "", "--head", ""),
                         self.plan("develop", "--source=--invalid-option", "--head", "HEAD"))

    def test_first_release_without_develop_or_platform_tags(self):
        self.git("tag", "-d", "apple-v1.0.0")
        self.git("switch", "-qc", "release/1.0.0")
        self.git("commit", "--allow-empty", "-qm", "Prepare first Apple release")
        head = self.git("rev-parse", "HEAD")
        self.git("switch", "-q", "main")
        self.git("merge", "--no-ff", "-qm", "Merge pull request #2 from fixture/release/1.0.0", head)
        self.assertIn("Expected a merge commit", self.plan(
            "main", "--source=--invalid-option", "--head", head, succeeds=False))
        self.assertIn("Expected a merge commit", self.plan(
            "main", "--source", "release/1.0.0", "--head=--invalid-option", succeeds=False))
        arguments = ("--source", "release/1.0.0", "--head", head)
        self.assertIn("platform_version=1.0.0", self.plan("main", *arguments))
        sdk = (self.repo / "SDK_VERSION").read_text().strip()
        self.git("tag", "v" + sdk, "HEAD^1")
        self.assertIn("SwiftPM also recognizes", self.plan("main", *arguments, succeeds=False))

    def test_review_product_change_requires_new_sdk_version(self):
        sdk = (self.repo / "SDK_VERSION").read_text().strip()
        self.git("tag", sdk)
        self.git("switch", "-qc", "release/1.1.0")
        review = self.repo / "Sources/GaiaCodeReview/Review/Review.swift"
        review.parent.mkdir(parents=True)
        review.write_text("// Changed review product\n")
        self.git("add", "Sources")
        self.git("commit", "-qm", "Update the shared review UI")
        self.assertIn("Bump SDK_VERSION", self.plan("release/1.1.0", succeeds=False))

    def test_candidate_stable_retry_and_version_bump(self):
        self.git("switch", "-qc", "release/1.1.0")
        self.git("commit", "--allow-empty", "-qm", "Prepare release")
        sdk = (self.repo / "SDK_VERSION").read_text().strip()
        self.assertIn(f"sdk_tag={sdk}-rc.7", self.plan("release/1.1.0"))
        self.git("tag", f"{sdk}-rc.7")
        self.git("switch", "-q", "main")
        head = self.git("rev-parse", "release/1.1.0")
        self.git("merge", "--no-ff", "-qm", "Merge pull request #1 from fixture/release/1.1.0", head)
        stable = ("--source", "release/1.1.0", "--head", head)
        self.assertIn("platform_version=1.1.0", self.plan("main", *stable))
        self.git("tag", sdk)
        self.git("tag", "apple-v1.1.0")
        self.assertIn(f"sdk_tag={sdk}\n", self.plan("main", *stable))
        self.git("switch", "-qc", "hotfix/1.1.1")
        self.git("commit", "--allow-empty", "-qm", "UI only")
        self.assertIn("sdk_tag=\n", self.plan("hotfix/1.1.1"))
        (self.repo / "Package.swift").write_text("// changed package inputs\n")
        self.git("add", "Package.swift")
        self.git("commit", "-qm", "SDK changed")
        self.assertIn("Bump SDK_VERSION", self.plan("hotfix/1.1.1", succeeds=False))


if __name__ == "__main__":
    unittest.main()
