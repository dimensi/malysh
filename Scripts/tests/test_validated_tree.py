"""Tree SHA hand-off between Fast CI and TestFlight, with a simulated GitHub."""

import importlib.util
import io
import json
import re
import subprocess
import tempfile
import unittest
import zipfile
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location(
    "validated_tree", Path(__file__).resolve().parents[1] / "validated_tree.py"
)
validated_tree = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(validated_tree)

REPO = "dimensi/malysh"
COMMIT = "c" * 40
TREE = "1" * 40
OTHER_TREE = "2" * 40
PR_HEAD = "a" * 40
RUN_ID = 101
ARTIFACT_ID = 202


def trusted_pull():
    return {
        "number": 42,
        "state": "closed",
        "merged_at": "2026-12-18T00:00:00Z",
        "merge_commit_sha": COMMIT,
        "base": {"ref": "main", "repo": {"full_name": REPO}},
        "head": {"ref": "feature/example", "sha": PR_HEAD, "repo": {"full_name": REPO}},
    }


def successful_run(run_id=RUN_ID, attempt=1, run_number=10):
    return {
        "id": run_id,
        "run_attempt": attempt,
        "run_number": run_number,
        "workflow_id": 77,
        "name": "Fast CI",
        "path": ".github/workflows/fast-ci.yml",
        "event": "workflow_dispatch",
        "status": "completed",
        "conclusion": "success",
        "head_sha": PR_HEAD,
        "head_branch": "feature/example",
        "repository": {"full_name": REPO},
        "head_repository": {"full_name": REPO},
    }


def required_jobs(attempt=1):
    return [
        {"name": name, "status": "completed", "conclusion": "success", "run_attempt": attempt}
        for name in validated_tree.REQUIRED_JOBS
    ]


def artifact(run_id=RUN_ID, attempt=1, artifact_id=ARTIFACT_ID):
    return {
        "id": artifact_id,
        "name": f"validated-tree-{run_id}-{attempt}",
        "size_in_bytes": 180,
        "expired": False,
        "workflow_run": {
            "id": run_id,
            "head_sha": PR_HEAD,
            "head_branch": "feature/example",
            "repository_id": 1,
            "head_repository_id": 1,
        },
    }


def archive(tree=TREE, name="validated-tree.txt", extra=None):
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as bundle:
        bundle.writestr(name, tree + "\n")
        if extra:
            bundle.writestr(extra, "extra\n")
    return buffer.getvalue()


class FakeGitHub:
    def __init__(self):
        self.pulls = [trusted_pull()]
        self.workflow = {
            "id": 77,
            "name": "Fast CI",
            "path": ".github/workflows/fast-ci.yml",
            "state": "active",
        }
        self.runs = [successful_run()]
        self.jobs = {RUN_ID: required_jobs()}
        self.artifacts = {RUN_ID: [artifact()]}
        self.archives = {ARTIFACT_ID: archive()}
        self.failure = None

    def api(self, endpoint):
        if self.failure:
            raise self.failure
        if endpoint == f"repos/{REPO}/actions/workflows/fast-ci.yml":
            return self.workflow
        raise AssertionError(f"Unexpected api call: {endpoint}")

    def api_list(self, endpoint, key=None):
        if self.failure:
            raise self.failure
        if endpoint == f"repos/{REPO}/commits/{COMMIT}/pulls":
            return self.pulls
        if endpoint == f"repos/{REPO}/actions/runs?event=workflow_dispatch&head_sha={PR_HEAD}":
            return self.runs
        match = re.fullmatch(rf"repos/{REPO}/actions/runs/(\d+)/jobs\?filter=latest", endpoint)
        if match:
            return self.jobs[int(match.group(1))]
        match = re.fullmatch(rf"repos/{REPO}/actions/runs/(\d+)/artifacts", endpoint)
        if match:
            return self.artifacts[int(match.group(1))]
        raise AssertionError(f"Unexpected api_list call: {endpoint}")

    def download(self, artifact_id):
        if self.failure:
            raise self.failure
        return self.archives[artifact_id]


class ReuseTests(unittest.TestCase):
    def verify(self, fake=None, tree=TREE, config_matches=True):
        fake = fake or FakeGitHub()
        with patch.object(validated_tree, "_config_matches_base", return_value=config_matches):
            return validated_tree.verify_reuse(
                repo=REPO, commit=COMMIT, tree=tree,
                api=fake.api, api_list=fake.api_list, download=fake.download,
            )

    def assertRejected(self, fake, fragment=None, tree=TREE):
        decision = self.verify(fake, tree=tree)
        self.assertFalse(decision.reuse, decision.reason)
        if fragment:
            self.assertIn(fragment, decision.reason)
        return decision

    def test_matching_run_and_artifact_allow_reuse(self):
        decision = self.verify()
        self.assertTrue(decision.reuse, decision.reason)
        self.assertEqual(decision.run_id, RUN_ID)
        self.assertEqual(decision.artifact_id, ARTIFACT_ID)
        self.assertIn("подтверждает дерево", decision.reason)

    def test_squash_merge_with_changed_tree_runs_fallback(self):
        decision = self.assertRejected(FakeGitHub(), tree=OTHER_TREE)
        self.assertIn("подтверждает дерево", decision.reason)
        self.assertIn(TREE, decision.reason)
        self.assertIn(OTHER_TREE, decision.reason)

    def test_fast_ci_configuration_changed_since_pr_base_runs_fallback(self):
        decision = self.verify(config_matches=False)
        self.assertFalse(decision.reuse)
        self.assertIn("конфигурация Fast CI", decision.reason)

    def test_configuration_must_match_pr_base_tree(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            subprocess.run(["git", "init", "-q"], cwd=root, check=True)
            subprocess.run(["git", "config", "user.email", "test@example.invalid"], cwd=root, check=True)
            subprocess.run(["git", "config", "user.name", "Test"], cwd=root, check=True)
            paths = (
                ".github/workflows/fast-ci.yml", "Scripts/ci-test.sh",
                ".swiftformat", ".swiftlint.yml", "Gemfile", "Gemfile.lock",
            )
            for name in paths:
                target = root / name
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_text(f"original {name}\n", encoding="utf-8")
            subprocess.run(["git", "add", "."], cwd=root, check=True)
            subprocess.run(["git", "commit", "-qm", "base"], cwd=root, check=True)
            base = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=root, text=True).strip()
            (root / "Scripts/ci-test.sh").write_text("changed\n", encoding="utf-8")
            subprocess.run(["git", "commit", "-qam", "config change"], cwd=root, check=True)
            changed = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=root, text=True).strip()
            with patch.object(validated_tree, "ROOT", root):
                self.assertTrue(validated_tree._config_matches_base(base, base))
                self.assertFalse(validated_tree._config_matches_base(changed, base))
                self.assertFalse(validated_tree._config_matches_base(base, None))
                self.assertFalse(validated_tree._config_matches_base(base, "f" * 40))

    def test_no_successful_fast_ci_run_means_fallback(self):
        for change in (
            lambda f: f.runs.clear(),
            lambda f: f.runs[0].update(conclusion="failure"),
            lambda f: f.runs[0].update(conclusion="cancelled"),
            lambda f: f.runs[0].update(status="in_progress"),
            lambda f: f.runs[0].update(event="push"),
            lambda f: f.runs[0].update(event="pull_request"),
            lambda f: f.runs[0].update(workflow_id=999),
            lambda f: f.runs[0].update(name="Other"),
            lambda f: f.runs[0].update(path=".github/workflows/other.yml"),
            lambda f: f.runs[0].update(head_sha="b" * 40),
            lambda f: f.runs[0].update(head_branch="feature/other"),
            lambda f: f.runs[0].update(repository={"full_name": "other/malysh"}),
            lambda f: f.runs[0].update(head_repository={"full_name": "other/malysh"}),
        ):
            fake = FakeGitHub()
            change(fake)
            with self.subTest(change=change):
                self.assertRejected(fake)

    def test_untrusted_or_unmerged_pull_request_cannot_supply_evidence(self):
        for change in (
            lambda p: p.update(state="open"),
            lambda p: p.update(merged_at=None),
            lambda p: p.update(merge_commit_sha="d" * 40),
            lambda p: p["base"].update(ref="develop"),
            lambda p: p["base"]["repo"].update(full_name="other/malysh"),
            lambda p: p["head"]["repo"].update(full_name="other/malysh"),
            lambda p: p["head"].update(sha=""),
            lambda p: p["head"].update(ref=""),
        ):
            fake = FakeGitHub()
            change(fake.pulls[0])
            with self.subTest(change=change):
                self.assertRejected(fake, "merged PR")

    def test_ambiguous_pull_request_means_fallback(self):
        fake = FakeGitHub()
        fake.pulls.append(trusted_pull())
        self.assertRejected(fake, "единственный")
        fake = FakeGitHub()
        fake.pulls = []
        self.assertRejected(fake, "единственный")
        fake = FakeGitHub()
        fake.pulls[0]["number"] = 43
        fake.pulls.append({**trusted_pull(), "number": 42})
        self.assertRejected(fake, "единственный")

    def test_workflow_must_be_canonical_and_active(self):
        for change in (
            lambda w: w.update(id=999),
            lambda w: w.update(name="Other"),
            lambda w: w.update(path=".github/workflows/other.yml"),
            lambda w: w.update(state="disabled_manually"),
        ):
            fake = FakeGitHub()
            change(fake.workflow)
            with self.subTest(change=change):
                self.assertRejected(fake)
        fake = FakeGitHub()
        fake.failure = RuntimeError("gitHub unavailable")
        self.assertRejected(fake, "gitHub unavailable")

    def test_workflow_lookup_failure_means_fallback(self):
        fake = FakeGitHub()
        original = fake.api

        def missing(endpoint):
            if endpoint.endswith("fast-ci.yml"):
                raise RuntimeError("HTTP 404")
            return original(endpoint)

        fake.api = missing
        self.assertRejected(fake, "Fast CI")

    def test_every_required_job_must_succeed(self):
        for change in (
            lambda jobs: jobs.pop(0),
            lambda jobs: jobs[0].update(name="Something else"),
            lambda jobs: jobs[0].update(status="in_progress"),
            lambda jobs: jobs[0].update(conclusion="skipped"),
            lambda jobs: jobs[0].update(conclusion="failure"),
            lambda jobs: jobs[0].update(run_attempt=0),
            lambda jobs: jobs.append(dict(jobs[0])),
        ):
            fake = FakeGitHub()
            change(fake.jobs[RUN_ID])
            with self.subTest(change=change):
                self.assertRejected(fake)

        fake = FakeGitHub()
        fake.jobs[RUN_ID] = []
        self.assertRejected(fake, "нет обязательных проверок")

    def test_artifact_must_be_small_exact_and_from_the_same_run(self):
        for change in (
            lambda a: a.update(name="other"),
            lambda a: a.update(expired=True),
            lambda a: a.update(workflow_run={**a["workflow_run"], "id": 999}),
            lambda a: a.update(workflow_run={**a["workflow_run"], "head_sha": "b" * 40}),
            lambda a: a.update(workflow_run={**a["workflow_run"], "head_branch": "feature/other"}),
            lambda a: a.update(size_in_bytes=0),
            lambda a: a.update(size_in_bytes=5000),
        ):
            fake = FakeGitHub()
            change(fake.artifacts[RUN_ID][0])
            with self.subTest(change=change):
                self.assertRejected(fake)

        fake = FakeGitHub()
        fake.artifacts[RUN_ID] = []
        self.assertRejected(fake, "отсутствует артефакт")

        fake = FakeGitHub()
        fake.artifacts[RUN_ID].append(artifact(artifact_id=203))
        self.assertRejected(fake, "несколько артефактов")

    def test_artifact_content_must_be_only_the_tree_sha(self):
        for content in (
            b"",
            b"not hex\n",
            (TREE + "\n" + TREE + "\n").encode(),
            (OTHER_TREE + "\n").encode(),
            b'{"tree": "' + TREE.encode() + b'"}\n',
            (TREE + " extra\n").encode(),
        ):
            fake = FakeGitHub()
            fake.archives[ARTIFACT_ID] = archive(tree=content.decode())
            with self.subTest(content=content):
                self.assertRejected(fake)

        fake = FakeGitHub()
        buffer = io.BytesIO()
        with zipfile.ZipFile(buffer, "w") as bundle:
            bundle.writestr("validated-tree.txt", TREE + "\n")
            bundle.writestr("extra.txt", "extra\n")
        fake.archives[ARTIFACT_ID] = buffer.getvalue()
        self.assertRejected(fake, "только")

        fake = FakeGitHub()
        fake.archives[ARTIFACT_ID] = b"not a zip"
        self.assertRejected(fake, "повреждён")

        fake = FakeGitHub()
        buffer = io.BytesIO()
        with zipfile.ZipFile(buffer, "w") as bundle:
            bundle.writestr("other.txt", TREE + "\n")
        fake.archives[ARTIFACT_ID] = buffer.getvalue()
        self.assertRejected(fake)

    def test_download_failure_means_fallback(self):
        fake = FakeGitHub()

        def fail(artifact_id):
            raise RuntimeError("download timed out")

        fake.download = fail
        self.assertRejected(fake, "не удалось скачать")

    def test_newer_broken_attempt_does_not_hide_an_older_valid_run(self):
        fake = FakeGitHub()
        newer = successful_run(run_id=102, run_number=11)
        fake.runs.insert(0, newer)
        fake.jobs[102] = required_jobs()
        fake.artifacts[102] = []
        decision = self.verify(fake)
        self.assertTrue(decision.reuse, decision.reason)
        self.assertEqual(decision.run_id, RUN_ID)

    def test_retry_attempt_uses_latest_attempt_jobs_and_artifact(self):
        fake = FakeGitHub()
        fake.runs = [successful_run(attempt=2)]
        fake.jobs[RUN_ID] = required_jobs(attempt=1) + required_jobs(attempt=2)
        fake.artifacts[RUN_ID] = [artifact(attempt=1, artifact_id=201), artifact(attempt=2, artifact_id=ARTIFACT_ID)]
        fake.archives[201] = archive(OTHER_TREE)
        decision = self.verify(fake)
        self.assertTrue(decision.reuse, decision.reason)
        self.assertEqual(decision.artifact_id, ARTIFACT_ID)

        fake = FakeGitHub()
        fake.runs = [successful_run(attempt=2)]
        fake.jobs[RUN_ID] = required_jobs(attempt=1)
        self.assertRejected(fake, "нет обязательных проверок")

    def test_unexpected_repository_is_not_trusted(self):
        fake = FakeGitHub()
        decision = validated_tree.verify_reuse(
            repo="other/malysh", commit=COMMIT, tree=TREE,
            api=fake.api, api_list=fake.api_list, download=fake.download,
        )
        self.assertFalse(decision.reuse)
        self.assertIn("репозиторий", decision.reason)


class TreeFileTests(unittest.TestCase):
    def test_write_tree_file_contains_only_tree_sha(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "nested" / "validated-tree.txt"
            with patch.object(validated_tree, "git_tree", return_value=TREE):
                self.assertEqual(validated_tree.write_tree_file(path), TREE)
            self.assertEqual(path.read_text(encoding="utf-8"), TREE + "\n")

    def test_git_tree_reads_the_actual_checkout(self):
        expected = subprocess.check_output(
            ["git", "rev-parse", "HEAD^{tree}"], cwd=validated_tree.ROOT, text=True
        ).strip()
        self.assertEqual(validated_tree.git_tree("HEAD"), expected)
        self.assertRegex(expected, r"^[0-9a-f]{40}$")

    def test_main_write_uses_head_tree(self):
        with tempfile.TemporaryDirectory() as temp, patch.object(validated_tree, "git_tree", return_value=TREE):
            path = Path(temp) / "validated-tree.txt"
            with redirect_stdout(io.StringIO()):
                self.assertEqual(validated_tree.main(["write", str(path)]), 0)
            self.assertEqual(path.read_text(encoding="utf-8"), TREE + "\n")

    def test_check_writes_report_and_github_output(self):
        fake = FakeGitHub()
        with tempfile.TemporaryDirectory() as temp:
            output_path = Path(temp) / "report.txt"
            github_output = Path(temp) / "github-output.txt"
            with (
                patch.object(validated_tree, "git_tree", return_value=TREE),
                patch.object(validated_tree, "_config_matches_base", return_value=True),
                patch.object(validated_tree, "gh_api", side_effect=fake.api),
                patch.object(validated_tree, "gh_api_list", side_effect=fake.api_list),
                patch.object(validated_tree, "gh_download", side_effect=lambda repo, artifact_id: fake.download(artifact_id)),
                redirect_stdout(io.StringIO()) as stdout,
            ):
                self.assertEqual(validated_tree.main([
                    "check", "--repo", REPO, "--commit", COMMIT,
                    "--output", str(output_path), "--github-output", str(github_output),
                ]), 0)
            report = output_path.read_text(encoding="utf-8")
            self.assertIn("reuse=true\n", report)
            self.assertIn(f"tree={TREE}\n", report)
            self.assertIn(f"run_id={RUN_ID}\n", report)
            self.assertIn("reuse=true\n", github_output.read_text(encoding="utf-8"))
            self.assertIn("reuse=true", stdout.getvalue())

    def test_check_with_unverifiable_tree_reports_fallback_not_exception(self):
        with tempfile.TemporaryDirectory() as temp:
            output_path = Path(temp) / "report.txt"
            with (
                patch.object(validated_tree, "git_tree", side_effect=RuntimeError("not a git checkout")),
                redirect_stdout(io.StringIO()),
            ):
                self.assertEqual(validated_tree.main([
                    "check", "--commit", COMMIT, "--output", str(output_path),
                ]), 0)
            report = output_path.read_text(encoding="utf-8")
            self.assertIn("reuse=false\n", report)
            self.assertIn("Tree SHA", report)

    def test_report_is_single_line_reason(self):
        decision = validated_tree.Decision(False, "line one\nline two")
        report = validated_tree._report(decision, COMMIT, TREE)
        self.assertEqual(report.count("\n"), 4)
        self.assertIn("reason=line one line two", report)


if __name__ == "__main__":
    unittest.main()
