"""Offline regression tests for the stable release authorization gate."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().with_name("check-release-authorization.sh")
REPO = "example/taskly"


class AuthorizationTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.git("init", "-q")
        self.git("config", "user.name", "Release Test")
        self.git("config", "user.email", "test@example.invalid")
        self.version = self.root / "VERSION"
        self.version.write_text("0.1.0\n")
        self.git("add", "VERSION")
        self.git("commit", "-qm", "previous version")
        self.version.write_text("0.2.0\n")
        self.git("commit", "-qam", "candidate version")
        self.sha = self.git("rev-parse", "HEAD")
        self.pr = {
            "number": 42, "merged_at": "2026-12-11T00:00:00Z",
            "merge_commit_sha": self.sha, "base": {"ref": "main"},
            "head": {"ref": "release/v0.2.0", "repo": {"full_name": REPO}},
        }
        bin_dir = self.root / "bin"
        bin_dir.mkdir()
        gh = bin_dir / "gh"
        gh.write_text('''#!/usr/bin/env bash
set -euo pipefail
[[ "$#" == 5 && "$1" == api && "$2" == --paginate && "$4" == --jq ]]
case "$3" in
  "repos/$GH_REPO/commits/$GITHUB_SHA/pulls?per_page=100")
    [[ "${FAIL_API:-}" != pulls ]]
    printf '%s' "$PR_JSON" | jq -r "$5" ;;
  "repos/$GH_REPO/pulls/42/files?per_page=100")
    [[ "${FAIL_API:-}" != files ]]
    printf '%s' "$FILES_JSON" | jq -r "$5" ;;
  *) exit 99 ;;
esac
''')
        gh.chmod(0o755)
        self.env = dict(os.environ, PATH=str(bin_dir) + os.pathsep + os.environ["PATH"],
                        GH_REPO=REPO, GITHUB_SHA=self.sha, FAIL_API="")

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.root, text=True).strip()

    def check_gate(self, allow=False, prs=None, files=None, **extra):
        env = dict(self.env, PR_JSON=json.dumps([self.pr] if prs is None else prs),
                   FILES_JSON=json.dumps([{"filename": "VERSION"}] if files is None else files),
                   )
        env.update(extra)
        run = subprocess.run(["bash", str(SCRIPT), "VERSION"], cwd=self.root,
                             env=env, capture_output=True, text=True, timeout=10)
        self.assertEqual(run.returncode == 0, allow, run.stdout + run.stderr)
        self.assertEqual("Authorized release PR" in run.stdout, allow)

    def test_exact_merged_release(self):
        self.check_gate(allow=True)

    def test_no_associated_pr(self):
        self.check_gate(prs=[])

    def test_wrong_identity(self):
        for key, value in [("merged_at", None), ("merge_commit_sha", "0" * 40),
                           ("base", {"ref": "develop"}),
                           ("head", {"ref": "feature/test", "repo": {"full_name": REPO}}),
                           ("head", {"ref": "release/v0.3.0", "repo": {"full_name": REPO}}),
                           ("head", {"ref": "release/v0.2.0", "repo": {"full_name": "fork/taskly"}})]:
            with self.subTest(key=key, value=value):
                self.check_gate(prs=[dict(self.pr, **{key: value})])

    def test_ambiguous_pr(self):
        self.check_gate(prs=[self.pr, dict(self.pr, number=43)])

    def test_version_not_reviewed(self):
        self.check_gate(files=[{"filename": "docs/VERSION"}])

    def test_unchanged_version(self):
        self.git("commit", "--allow-empty", "-qm", "no version change")
        self.sha = self.git("rev-parse", "HEAD")
        self.pr["merge_commit_sha"] = self.sha
        self.env["GITHUB_SHA"] = self.sha
        self.check_gate()

    def test_invalid_stable_version(self):
        self.version.write_text("0.2.0-rc.1\n")
        self.check_gate()

    def test_api_errors(self):
        for endpoint in ("pulls", "files"):
            with self.subTest(endpoint=endpoint):
                self.check_gate(FAIL_API=endpoint)


if __name__ == "__main__":
    unittest.main(verbosity=2)
