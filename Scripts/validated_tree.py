#!/usr/bin/env python3
"""Write and verify the Fast CI `validated-tree.txt` hand-off.

Fast CI certifies the Git tree that its tests actually checked out. A release
may skip its fallback Fast CI only when the canonical Fast CI workflow, for the
trusted merged pull request, uploaded that exact tree in a successful run with
all required jobs. Anything doubtful means the caller must run Fast CI for the
release commit before signing.
"""

from __future__ import annotations

import argparse
import io
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import zipfile
from dataclasses import dataclass

ROOT = Path(__file__).resolve().parents[1]
REPOSITORY = "dimensi/malysh"
WORKFLOW_FILE = "fast-ci.yml"
WORKFLOW_PATH = ".github/workflows/fast-ci.yml"
WORKFLOW_NAME = "Fast CI"
WORKFLOW_EVENT = "workflow_dispatch"
VALIDATED_FILE = "validated-tree.txt"
ARTIFACT_PREFIX = "validated-tree"
TREE_SHA = re.compile(r"^[0-9a-f]{40}$")

# Every job that must have completed successfully for the artifact to be
# trusted. Skipped jobs (for example a documentation-only run) are not enough.
REQUIRED_JOBS = (
    "Classify changes",
    "Static checks",
    "Build test products",
    "Fast tests (core)",
    "Fast tests (timers)",
    "Validated tree",
)

# The Fast CI configuration and tooling must not change in the release PR
# relative to its base: results from a different runner/lint/selection setup
# are not reused. Paths are compared as Git objects (trees for directories).
FAST_CI_CONFIG_PATHS = (
    ".github/workflows/fast-ci.yml",
    "Scripts",
    ".swiftformat",
    ".swiftlint.yml",
    "Gemfile",
    "Gemfile.lock",
)


class ReuseRejected(ValueError):
    """The evidence for reusing Fast CI is absent, stale or untrusted."""


@dataclass(frozen=True)
class Decision:
    reuse: bool
    reason: str
    run_id: int | None = None
    artifact_id: int | None = None


def git_tree(commit: str) -> str:
    """Return the Git Tree SHA of an actual commit in this checkout."""
    result = subprocess.run(
        ["git", "rev-parse", f"{commit}^{{tree}}"],
        text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False, cwd=str(ROOT),
    )
    if result.returncode:
        raise ReuseRejected(result.stderr.strip() or f"git rev-parse {commit}^{{tree}} failed")
    tree = result.stdout.strip()
    if not TREE_SHA.fullmatch(tree):
        raise ReuseRejected(f"Некорректный Tree SHA: {tree!r}")
    return tree


def _git_object(ref: str, path: str) -> str:
    result = subprocess.run(
        ["git", "rev-parse", f"{ref}:{path}"],
        text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False, cwd=str(ROOT),
    )
    if result.returncode:
        raise ReuseRejected(result.stderr.strip() or f"git rev-parse {ref}:{path} failed")
    return result.stdout.strip()


def _config_matches_base(commit: str, base_sha: object) -> bool:
    """Fast CI workflow, scripts and lint/Ruby tooling must match the PR base."""
    if not isinstance(base_sha, str) or not TREE_SHA.fullmatch(base_sha):
        return False
    try:
        for path in FAST_CI_CONFIG_PATHS:
            if _git_object(base_sha, path) != _git_object(commit, path):
                return False
    except ReuseRejected:
        return False
    return True


def write_tree_file(path: Path, commit: str = "HEAD") -> str:
    """Write only the Tree SHA of the checked-out commit (plus a newline)."""
    tree = git_tree(commit)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(tree + "\n", encoding="utf-8")
    return tree


def _same_repository(value: object, repo: str) -> bool:
    return isinstance(value, dict) and str(value.get("full_name", "")).lower() == repo.lower()


def _trusted_pull(pull: dict, repo: str, commit: str) -> bool:
    head = pull.get("head") or {}
    base = pull.get("base") or {}
    return (
        str(pull.get("state", "")).lower() == "closed"
        and bool(pull.get("merged_at"))
        and pull.get("merge_commit_sha") == commit
        and base.get("ref") == "main"
        and _same_repository(base.get("repo"), repo)
        and _same_repository(head.get("repo"), repo)
        and isinstance(head.get("sha"), str) and bool(head.get("sha"))
        and isinstance(head.get("ref"), str) and bool(head.get("ref"))
    )


def _expected_run(run: dict, workflow: dict, repo: str, pull: dict) -> bool:
    head = pull["head"]
    return (
        run.get("workflow_id") == workflow.get("id")
        and run.get("name") == WORKFLOW_NAME
        and run.get("path") == WORKFLOW_PATH
        and run.get("event") == WORKFLOW_EVENT
        and _same_repository(run.get("repository"), repo)
        and _same_repository(run.get("head_repository"), repo)
        and run.get("head_sha") == head["sha"]
        and run.get("head_branch") == head["ref"]
        and run.get("status") == "completed"
        and run.get("conclusion") == "success"
    )


def _verify_jobs(jobs: list[dict], run: dict) -> None:
    attempt = run.get("run_attempt", 1)
    latest = [job for job in jobs if job.get("run_attempt", attempt) == attempt]
    names = [job.get("name") for job in latest]
    missing = [name for name in REQUIRED_JOBS if name not in names]
    if missing:
        raise ReuseRejected(f"в запуске {run.get('id')} нет обязательных проверок: {', '.join(missing)}")
    if len(names) != len(set(names)):
        duplicates = sorted({name for name in names if names.count(name) > 1})
        raise ReuseRejected(f"в запуске {run.get('id')} обязательные проверки неоднозначны: {', '.join(duplicates)}")
    for job in latest:
        if job.get("name") not in REQUIRED_JOBS:
            continue
        if job.get("status") != "completed" or job.get("conclusion") != "success":
            raise ReuseRejected(
                f"обязательная проверка «{job.get('name')}» не завершилась успешно "
                f"({job.get('status')}/{job.get('conclusion')})"
            )


def _verified_artifact(run: dict, pull: dict, artifacts: list[dict], download) -> tuple[int, str]:
    run_id = run.get("id")
    attempt = run.get("run_attempt", 1)
    expected_name = f"{ARTIFACT_PREFIX}-{run_id}-{attempt}"
    matches = [item for item in artifacts if item.get("name") == expected_name]
    if not matches:
        raise ReuseRejected(f"в запуске {run_id} отсутствует артефакт {expected_name}")
    if len(matches) > 1:
        raise ReuseRejected(f"в запуске {run_id} найдено несколько артефактов {expected_name}")
    artifact = matches[0]
    if artifact.get("expired"):
        raise ReuseRejected(f"артефакт {expected_name} истёк")
    linked = artifact.get("workflow_run") or {}
    if linked.get("id") != run_id:
        raise ReuseRejected(f"артефакт {expected_name} относится к другому запуску")
    if linked.get("head_sha") != pull["head"]["sha"] or linked.get("head_branch") != pull["head"]["ref"]:
        raise ReuseRejected(f"артефакт {expected_name} относится к другому коммиту или ветке")
    size = artifact.get("size_in_bytes", 0)
    if not isinstance(size, int) or size <= 0 or size > 4096:
        raise ReuseRejected(f"артефакт {expected_name} имеет недопустимый размер: {size}")
    try:
        archive = download(artifact["id"])
    except Exception as error:  # noqa: BLE001 - any download failure means fallback, not release
        raise ReuseRejected(f"не удалось скачать артефакт {expected_name}: {error}") from error
    try:
        with zipfile.ZipFile(io.BytesIO(archive)) as bundle:
            files = [item for item in bundle.infolist() if not item.is_dir()]
            if len(files) != 1 or Path(files[0].filename).name != VALIDATED_FILE:
                raise ReuseRejected(f"артефакт {expected_name} должен содержать только {VALIDATED_FILE}")
            if files[0].file_size > 128:
                raise ReuseRejected(f"файл {VALIDATED_FILE} слишком велик")
            content = bundle.read(files[0]).decode("utf-8")
    except ReuseRejected:
        raise
    except (OSError, UnicodeError, zipfile.BadZipFile, KeyError) as error:
        raise ReuseRejected(f"артефакт {expected_name} повреждён: {error}") from error
    lines = content.strip().splitlines()
    if len(lines) != 1 or not TREE_SHA.fullmatch(lines[0]):
        raise ReuseRejected(f"файл {VALIDATED_FILE} должен содержать только Tree SHA")
    return artifact["id"], lines[0]


def verify_reuse(*, repo: str, commit: str, tree: str, api, api_list, download) -> Decision:
    """Return whether a successful Fast CI run certifies exactly this tree."""
    try:
        if repo.lower() != REPOSITORY:
            raise ReuseRejected(f"неожиданный репозиторий: {repo}")
        if not TREE_SHA.fullmatch(tree):
            raise ReuseRejected(f"некорректный Tree SHA релизного коммита: {tree!r}")

        pulls = api_list(f"repos/{repo}/commits/{commit}/pulls", None)
        if not isinstance(pulls, list):
            raise ReuseRejected("GitHub вернул неполный список связанных pull request")
        trusted = [pull for pull in pulls if isinstance(pull, dict) and _trusted_pull(pull, repo, commit)]
        if len(trusted) != 1:
            raise ReuseRejected(
                f"для коммита {commit} не найден единственный доверенный merged PR из main "
                f"(найдено {len(trusted)})"
            )
        pull = trusted[0]
        base_sha = (pull.get("base") or {}).get("sha")
        if not _config_matches_base(commit, base_sha):
            raise ReuseRejected(
                "конфигурация Fast CI (workflow, Scripts, lint/Ruby) в релизном дереве отличается "
                "от base-коммита PR; нужен резервный Fast CI для точного релизного коммита"
            )

        try:
            workflow = api(f"repos/{repo}/actions/workflows/{WORKFLOW_FILE}")
        except Exception as error:  # noqa: BLE001
            raise ReuseRejected(f"ожидаемый workflow Fast CI недоступен: {error}") from error
        if (
            not isinstance(workflow, dict)
            or workflow.get("name") != WORKFLOW_NAME
            or workflow.get("path") != WORKFLOW_PATH
            or workflow.get("state") != "active"
        ):
            raise ReuseRejected("Fast CI workflow не совпадает с ожидаемым")
        workflow_id = workflow.get("id")
        if not isinstance(workflow_id, int):
            raise ReuseRejected("GitHub не вернул идентификатор workflow Fast CI")

        head = pull["head"]
        runs = api_list(
            f"repos/{repo}/actions/runs?event={WORKFLOW_EVENT}&head_sha={head['sha']}", "workflow_runs"
        )
        if not isinstance(runs, list):
            raise ReuseRejected("GitHub вернул неполный список запусков")
        candidates = [
            run for run in runs
            if isinstance(run, dict) and _expected_run(run, workflow, repo, pull)
        ]
        if not candidates:
            raise ReuseRejected(
                f"нет успешного запуска Fast CI для PR #{pull.get('number')} и коммита {head['sha']}"
            )
        candidates.sort(key=lambda run: (run.get("run_number", 0), run.get("id", 0)), reverse=True)

        reasons: list[str] = []
        for run in candidates:
            run_id = run.get("id")
            try:
                jobs = api_list(f"repos/{repo}/actions/runs/{run_id}/jobs?filter=latest", "jobs")
                if not isinstance(jobs, list):
                    raise ReuseRejected("GitHub вернул неполный список проверок запуска")
                _verify_jobs(jobs, run)
                artifacts = api_list(f"repos/{repo}/actions/runs/{run_id}/artifacts", "artifacts")
                if not isinstance(artifacts, list):
                    raise ReuseRejected("GitHub вернул неполный список артефактов запуска")
                artifact_id, artifact_tree = _verified_artifact(run, pull, artifacts, download)
                if artifact_tree != tree:
                    raise ReuseRejected(
                        f"артефакт запуска {run_id} подтверждает дерево {artifact_tree}, "
                        f"а релизный коммит имеет дерево {tree}"
                    )
                return Decision(
                    True,
                    f"Fast CI run {run_id} подтверждает дерево {tree} (PR #{pull.get('number')}).",
                    run_id=run_id,
                    artifact_id=artifact_id,
                )
            except ReuseRejected as error:
                reasons.append(f"запуск {run_id}: {error}")
        raise ReuseRejected("; ".join(reasons) or "ни один запуск Fast CI не подтвердил дерево")
    except Exception as error:  # noqa: BLE001 - cannot confirm -> caller runs fallback Fast CI
        return Decision(False, str(error) or error.__class__.__name__)


def _gh(args: list[str], *, binary: bool = False):
    result = subprocess.run(
        ["gh", *args], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=not binary, check=False,
        env={**os.environ, "GH_PROMPT_DISABLED": "1"},
    )
    if result.returncode:
        detail = result.stderr.strip() if isinstance(result.stderr, str) else result.stderr.decode(errors="replace").strip()
        raise ReuseRejected(detail or f"gh {' '.join(args[:3])} exited {result.returncode}")
    return result.stdout


def gh_api(endpoint: str):
    return json.loads(_gh(["api", endpoint]) or "null")


def gh_api_list(endpoint: str, key: str | None = None) -> list:
    pages = json.loads(_gh(["api", "--paginate", "--slurp", endpoint]) or "[]")
    if not isinstance(pages, list):
        raise ReuseRejected("GitHub вернул неожиданный ответ")
    items: list = []
    for page in pages:
        if key is not None and isinstance(page, dict):
            batch = page.get(key, [])
        elif key is None and isinstance(page, list):
            batch = page
        else:
            raise ReuseRejected(f"Неожиданный список GitHub: {endpoint}")
        if not isinstance(batch, list):
            raise ReuseRejected(f"Неожиданный список GitHub: {endpoint}")
        items.extend(batch)
    return items


def gh_download(repo: str, artifact_id: int) -> bytes:
    return _gh(["api", f"repos/{repo}/actions/artifacts/{artifact_id}/zip"], binary=True)


def _report(decision: Decision, commit: str, tree: str | None) -> str:
    lines = [
        f"reuse={'true' if decision.reuse else 'false'}",
        f"commit={commit}",
        f"tree={tree or ''}",
        f"reason={decision.reason.replace(chr(10), ' ')}",
    ]
    if decision.run_id:
        lines.append(f"run_id={decision.run_id}")
    if decision.artifact_id:
        lines.append(f"artifact_id={decision.artifact_id}")
    return "\n".join(lines) + "\n"


def check(repo: str, commit: str, *, api=None, api_list=None, download=None) -> tuple[Decision, str | None]:
    """Compute the release tree from the checkout and verify a reusable run."""
    if api is None:
        api = gh_api
    if api_list is None:
        api_list = gh_api_list
    try:
        tree = git_tree(commit)
    except Exception as error:  # noqa: BLE001
        return Decision(False, f"Не удалось вычислить Tree SHA релизного коммита: {error}"), None
    if download is None:
        download = lambda artifact_id: gh_download(repo, artifact_id)  # noqa: E731
    decision = verify_reuse(repo=repo, commit=commit, tree=tree, api=api, api_list=api_list, download=download)
    if not decision.reuse:
        decision = Decision(False, f"Fast CI для дерева {tree} не подтверждён; нужен резервный прогон: {decision.reason}")
    return decision, tree


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)

    write = commands.add_parser("write", help="write Tree SHA of the checked-out commit")
    write.add_argument("path", type=Path)

    validate = commands.add_parser("check", help="check whether Fast CI certifies the release tree")
    validate.add_argument("--repo", default=REPOSITORY)
    validate.add_argument("--commit", required=True)
    validate.add_argument("--output", type=Path)
    validate.add_argument("--github-output", type=Path)
    args = parser.parse_args(argv)

    if args.command == "write":
        tree = write_tree_file(args.path)
        print(f"Validated tree: {tree}")
        return 0

    decision, tree = check(args.repo, args.commit)
    report = _report(decision, args.commit, tree)
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(report, encoding="utf-8")
    if args.github_output:
        with args.github_output.open("a", encoding="utf-8") as output:
            output.write(f"reuse={'true' if decision.reuse else 'false'}\n")
            output.write(f"tree={tree or ''}\n")
            output.write(f"reason={decision.reason.replace(chr(10), ' ')}\n")
    print(report, end="")
    return 0


if __name__ == "__main__":
    sys.exit(main())
