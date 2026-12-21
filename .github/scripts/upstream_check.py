#!/usr/bin/env python3
"""Manifest-aware upstream commit checker and snapshot helper for OrangeFox."""

from __future__ import annotations

import argparse
import concurrent.futures
import datetime as dt
import json
import pathlib
import re
import subprocess
import sys
import time
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET
from typing import Any

FLAVOR = "orangefox"
DEFAULT_MANIFEST_BRANCH = "fox_16.0"
MANIFEST_REPO_KEY_PREFIX = "OrangeFox/Manifest"
MANIFEST_REPO_URL = "https://gitlab.com/OrangeFox/Manifest.git"
MANIFEST_RAW_BASE = "https://gitlab.com/OrangeFox/Manifest/-/raw/{branch}"
TARGET_REMOTE = "OrangeFox"
REMOTE_LABEL = "OrangeFox"
ENTRY_XML = "twrp-default.xml"
KEY_SUMMARY_PREFIXES = (
    "OrangeFox/Manifest@",
    "OrangeFox/bootable/Recovery@",
    "OrangeFox/vendor/recovery@",
    "OrangeFox/system/update_engine@",
    "OrangeFox/system/vold@",
)
DEP_REMOTES = {
    "github": "https://github.com",
    "gitlab": "https://gitlab.com",
    "LineageOS": "https://github.com/LineageOS",
    "OrangeFox": "https://gitlab.com/OrangeFox",
    "TeamWin": "https://github.com/TeamWin",
}

HEX40_RE = re.compile(r"^[0-9a-f]{40}$", re.IGNORECASE)
MAX_RETRIES = 3
MAX_WORKERS = 10


def fetch_url(url: str) -> str:
    last_err: Exception | None = None
    for attempt in range(1, MAX_RETRIES + 1):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "upstream-check/1.0"})
            with urllib.request.urlopen(req, timeout=20) as resp:
                return resp.read().decode("utf-8")
        except (urllib.error.URLError, TimeoutError, OSError) as exc:
            last_err = exc
            if attempt < MAX_RETRIES:
                time.sleep(2**attempt)
    raise RuntimeError(f"Failed to fetch {url}: {last_err}")


def _matches_removal(proj: dict[str, str], rem_name: str | None, rem_path: str | None) -> bool:
    if rem_name and rem_path:
        return proj["name"] == rem_name and proj["path"] == rem_path
    if rem_name:
        return proj["name"] == rem_name
    if rem_path:
        return proj["path"] == rem_path
    return False


def parse_manifest(
    manifest_branch: str,
    local_manifest_dir: pathlib.Path | None = None,
) -> list[dict[str, str]]:
    remotes: dict[str, str] = {}
    projects_by_path: dict[str, dict[str, str]] = {}
    default_remote: str | None = None
    default_revision = manifest_branch
    visited: set[str] = set()

    def load_xml(name: str) -> str:
        if local_manifest_dir is not None:
            return (local_manifest_dir / name).read_text(encoding="utf-8")
        base = MANIFEST_RAW_BASE.format(branch=manifest_branch).rstrip("/")
        return fetch_url(f"{base}/{name}")

    def walk(xml_name: str) -> None:
        nonlocal default_remote, default_revision
        if xml_name in visited:
            return
        visited.add(xml_name)
        root = ET.fromstring(load_xml(xml_name))
        for elem in root:
            tag = elem.tag
            if tag == "remote":
                r_name = elem.attrib.get("name")
                r_fetch = elem.attrib.get("fetch")
                if r_name and r_fetch:
                    remotes[r_name] = r_fetch.rstrip("/")
            elif tag == "default":
                if elem.attrib.get("remote"):
                    default_remote = elem.attrib["remote"]
                if elem.attrib.get("revision"):
                    default_revision = elem.attrib["revision"]
            elif tag == "remove-project":
                rem_name = elem.attrib.get("name")
                rem_path = elem.attrib.get("path")
                to_drop = [
                    p_key
                    for p_key, proj in projects_by_path.items()
                    if _matches_removal(proj, rem_name, rem_path)
                ]
                for p_key in to_drop:
                    del projects_by_path[p_key]
            elif tag == "project":
                name = elem.attrib["name"]
                path = elem.attrib.get("path", name)
                remote = elem.attrib.get("remote") or default_remote or ""
                rev = elem.attrib.get("revision") or default_revision or manifest_branch
                projects_by_path[path] = {
                    "name": name,
                    "path": path,
                    "remote": remote,
                    "revision": rev,
                }
            elif tag == "include":
                inc_name = elem.attrib.get("name")
                if inc_name:
                    walk(inc_name)

    walk(ENTRY_XML)

    entries: list[dict[str, str]] = [
        {
            "key": f"{MANIFEST_REPO_KEY_PREFIX}@{manifest_branch}",
            "url": MANIFEST_REPO_URL,
            "revision": manifest_branch,
            "local_path": ".repo/manifests",
        }
    ]

    for proj in projects_by_path.values():
        if proj["remote"] != TARGET_REMOTE:
            continue
        path = proj["path"]
        if path.startswith("device/") and not path.startswith("device/qcom/"):
            continue
        fetch = remotes.get(proj["remote"])
        if not fetch:
            raise RuntimeError(f"Unknown remote {proj['remote']!r} for project {proj['name']!r}")
        name = proj["name"]
        rev = proj["revision"]
        url = f"{fetch}/{name}"
        if not url.endswith(".git"):
            url += ".git"
        entries.append(
            {
                "key": f"{REMOTE_LABEL}/{name}@{rev}",
                "url": url,
                "revision": rev,
                "local_path": path,
            }
        )

    return entries


def parse_dependencies(deps_file: pathlib.Path | None) -> list[dict[str, str]]:
    if deps_file is None or not deps_file.is_file():
        return []
    raw = json.loads(deps_file.read_text(encoding="utf-8"))
    if not isinstance(raw, list):
        raise RuntimeError(f"Dependencies file must contain a JSON array: {deps_file}")
    entries: list[dict[str, str]] = []
    for dep in raw:
        remote = dep["remote"]
        repo = dep["repository"]
        branch = dep.get("branch", "master")
        target_path = dep["target_path"]
        base = DEP_REMOTES.get(remote, remote).rstrip("/")
        url = f"{base}/{repo}"
        if not url.endswith(".git"):
            url += ".git"
        entries.append(
            {
                "key": f"dep:{remote}/{repo}@{branch}",
                "url": url,
                "revision": branch,
                "local_path": target_path,
            }
        )
    return entries


def _pick_sha_from_ls_remote(stdout: str, query: str) -> str | None:
    lines = [line.strip().split("\t", 1) for line in stdout.splitlines() if "\t" in line]
    if not lines:
        return None
    peeled = f"{query}^{{}}"
    for sha, ref in lines:
        if ref == peeled:
            return sha.lower()
    for sha, ref in lines:
        if ref == query:
            return sha.lower()
    for sha, ref in lines:
        if ref.endswith("^{}"):
            return sha.lower()
    return lines[0][0].lower()


def resolve_remote_sha(entry: dict[str, str]) -> tuple[str, str | None, str | None]:
    key = entry["key"]
    url = entry["url"]
    rev = entry["revision"]
    if HEX40_RE.match(rev):
        return (key, rev.lower(), None)

    queries = [rev] if rev.startswith("refs/") else [f"refs/heads/{rev}", rev]
    last_err = "no matching ref"
    for attempt in range(1, MAX_RETRIES + 1):
        had_cmd_err = False
        for query in queries:
            try:
                proc = subprocess.run(
                    ["git", "ls-remote", "--", url, query],
                    capture_output=True,
                    text=True,
                    timeout=30,
                    check=False,
                )
            except (subprocess.TimeoutExpired, OSError) as exc:
                had_cmd_err = True
                last_err = str(exc)
                continue
            if proc.returncode != 0:
                had_cmd_err = True
                last_err = proc.stderr.strip() or f"exit {proc.returncode}"
                continue
            sha = _pick_sha_from_ls_remote(proc.stdout, query)
            if sha:
                return (key, sha, None)
            last_err = f"empty result for {query}"
        if not had_cmd_err and attempt == MAX_RETRIES:
            break
        if attempt < MAX_RETRIES:
            time.sleep(2**attempt)
    return (key, None, f"{url} ({rev}): {last_err}")


def git_rev_parse_head(repo_dir: pathlib.Path, git_dir: pathlib.Path | None = None) -> str | None:
    if git_dir is not None:
        cmd = ["git", f"--git-dir={git_dir}", "rev-parse", "HEAD"]
    else:
        cmd = ["git", "-C", str(repo_dir), "rev-parse", "HEAD"]
    proc = subprocess.run(cmd, capture_output=True, text=True, timeout=15, check=False)
    if proc.returncode != 0:
        return None
    sha = proc.stdout.strip().lower()
    return sha if HEX40_RE.match(sha) else None


def load_state(state_file: pathlib.Path | None) -> dict[str, str] | None:
    if state_file is None or not state_file.is_file():
        return None
    try:
        data = json.loads(state_file.read_text(encoding="utf-8"))
    except (json.JSONDecodeError, OSError):
        return None
    repos = data.get("repos") if isinstance(data, dict) else None
    if not isinstance(repos, dict):
        return None
    return {str(k): str(v).lower() for k, v in repos.items()}


def write_json(path: pathlib.Path, data: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def append_text(path: pathlib.Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("a", encoding="utf-8") as fh:
        fh.write(text)
        if not text.endswith("\n"):
            fh.write("\n")


def cmd_check(args: argparse.Namespace) -> int:
    deps_file = pathlib.Path(args.deps_file) if args.deps_file else None
    entries = parse_manifest(args.manifest_branch) + parse_dependencies(deps_file)

    current_repos: dict[str, str] = {}
    errors: list[tuple[str, str]] = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=MAX_WORKERS) as executor:
        for key, sha, err in executor.map(resolve_remote_sha, entries):
            if err or not sha:
                errors.append((key, err or "unknown error"))
            else:
                current_repos[key] = sha

    if errors:
        for key, err in errors:
            print(f"::error::Failed to resolve {key}: {err}", file=sys.stderr)
        return 1

    prev_repos = load_state(pathlib.Path(args.state_file) if args.state_file else None)
    now_iso = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    if args.write_current:
        write_json(
            pathlib.Path(args.write_current),
            {
                "flavor": FLAVOR,
                "manifest_branch": args.manifest_branch,
                "checked_at": now_iso,
                "repos": current_repos,
            },
        )

    lines: list[str] = [f"### Upstream Check ({FLAVOR} / `{args.manifest_branch}`)", ""]
    if prev_repos is None:
        should_build = True
        changed_count = len(current_repos)
        lines.append(
            f"No previous `ci-state` baseline found. Tracked `{len(current_repos)}` upstream "
            "repositories — triggering initial build."
        )
    else:
        updated = [
            (k, prev_repos[k], current_repos[k])
            for k in sorted(set(prev_repos) & set(current_repos))
            if prev_repos[k] != current_repos[k]
        ]
        added = [(k, current_repos[k]) for k in sorted(set(current_repos) - set(prev_repos))]
        removed = [(k, prev_repos[k]) for k in sorted(set(prev_repos) - set(current_repos))]
        changed_count = len(updated) + len(added) + len(removed)
        should_build = (changed_count > 0) or bool(args.force)

        if changed_count == 0 and not args.force:
            lines.append(
                f"All {len(current_repos)} tracked upstream repositories match the last build "
                "— exiting gracefully."
            )
        elif changed_count == 0 and args.force:
            lines.append(
                f"All {len(current_repos)} tracked upstream repositories match the last build, "
                "but `force_build` is enabled — triggering build."
            )
        else:
            note = " (`force_build` also enabled)" if args.force else ""
            lines.append(
                f"Detected **{changed_count}** change(s) across {len(current_repos)} tracked "
                f"upstream repositories{note} — triggering build."
            )
            lines.append("")
            lines.append("| Status | Repository | Previous | Current |")
            lines.append("| --- | --- | --- | --- |")
            for k, old, new in updated:
                lines.append(f"| updated | `{k}` | `{old[:8]}` | `{new[:8]}` |")
            for k, new in added:
                lines.append(f"| added | `{k}` | `-` | `{new[:8]}` |")
            for k, old in removed:
                lines.append(f"| removed | `{k}` | `{old[:8]}` | `-` |")

    summary = "\n".join(lines) + "\n"
    print(summary, end="")

    if args.summary_file:
        append_text(pathlib.Path(args.summary_file), summary)
    if args.github_output:
        bool_str = "true" if should_build else "false"
        append_text(
            pathlib.Path(args.github_output),
            f"should_build={bool_str}\nchanged_count={changed_count}\n",
        )
    return 0


def cmd_snapshot_manifest(args: argparse.Namespace) -> int:
    src_dir = pathlib.Path(args.src_dir)
    manifest_dir = src_dir / ".repo" / "manifests"
    entries = parse_manifest(args.manifest_branch, local_manifest_dir=manifest_dir)

    repos: dict[str, str] = {}
    for entry in entries:
        key = entry["key"]
        local_path = entry["local_path"]
        if local_path == ".repo/manifests":
            sha = git_rev_parse_head(manifest_dir)
            if not sha:
                sha = git_rev_parse_head(manifest_dir, git_dir=src_dir / ".repo" / "manifests.git")
        else:
            proj_dir = src_dir / local_path
            if not proj_dir.exists():
                print(f"WARN: {proj_dir} missing; skipping {key}", file=sys.stderr)
                continue
            sha = git_rev_parse_head(proj_dir)
        if not sha:
            print(f"WARN: could not resolve HEAD for {local_path} ({key}); skipping", file=sys.stderr)
            continue
        repos[key] = sha

    payload: dict[str, Any] = {
        "flavor": FLAVOR,
        "manifest_branch": args.manifest_branch,
        "built_at": args.build_date or dt.datetime.now(dt.timezone.utc).strftime("%Y%m%d-%H%M"),
        "device_commit": args.device_commit or "",
        "repos": repos,
    }
    write_json(pathlib.Path(args.output), payload)

    if args.summary_output:
        summary_lines = [
            f"- `{k}`: `{repos[k][:8]}`"
            for k in sorted(repos)
            if k.startswith(KEY_SUMMARY_PREFIXES)
        ]
        summary_lines.append(f"- Total tracked upstream repos: {len(repos)}")
        out_path = pathlib.Path(args.summary_output)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        out_path.write_text("\n".join(summary_lines) + "\n", encoding="utf-8")

    print(f"Wrote manifest snapshot with {len(repos)} repos to {args.output}")
    return 0


def cmd_snapshot_deps(args: argparse.Namespace) -> int:
    output_path = pathlib.Path(args.output)
    data = json.loads(output_path.read_text(encoding="utf-8"))
    repos = data.setdefault("repos", {})
    src_dir = pathlib.Path(args.src_dir)
    deps_file = pathlib.Path(args.deps_file) if args.deps_file else None
    entries = parse_dependencies(deps_file)

    added = 0
    for entry in entries:
        dep_dir = src_dir / entry["local_path"]
        if not dep_dir.exists():
            print(f"WARN: {dep_dir} missing; skipping {entry['key']}", file=sys.stderr)
            continue
        sha = git_rev_parse_head(dep_dir)
        if not sha:
            print(f"WARN: could not resolve HEAD for {dep_dir} ({entry['key']}); skipping", file=sys.stderr)
            continue
        repos[entry["key"]] = sha
        added += 1

    write_json(output_path, data)
    print(f"Added {added} dependency snapshot(s) to {output_path}")
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Check and snapshot upstream recovery commits.")
    sub = parser.add_subparsers(dest="command", required=True)

    p_check = sub.add_parser("check", help="Compare live upstream commits against saved state.")
    p_check.add_argument("--manifest-branch", default=DEFAULT_MANIFEST_BRANCH)
    p_check.add_argument("--state-file", default="")
    p_check.add_argument("--deps-file", default="")
    p_check.add_argument("--force", action="store_true")
    p_check.add_argument("--summary-file", default="")
    p_check.add_argument("--github-output", default="")
    p_check.add_argument("--write-current", default="")
    p_check.set_defaults(func=cmd_check)

    p_snap = sub.add_parser("snapshot-manifest", help="Snapshot synced manifest repos from disk.")
    p_snap.add_argument("--manifest-branch", default=DEFAULT_MANIFEST_BRANCH)
    p_snap.add_argument("--src-dir", required=True)
    p_snap.add_argument("--output", required=True)
    p_snap.add_argument("--summary-output", default="")
    p_snap.add_argument("--device-commit", default="")
    p_snap.add_argument("--build-date", default="")
    p_snap.set_defaults(func=cmd_snapshot_manifest)

    p_deps = sub.add_parser("snapshot-deps", help="Append cloned twrp.dependencies commits to snapshot.")
    p_deps.add_argument("--src-dir", required=True)
    p_deps.add_argument("--deps-file", default="")
    p_deps.add_argument("--output", required=True)
    p_deps.set_defaults(func=cmd_snapshot_deps)

    return parser


def main() -> int:
    parser = build_parser()
    args = parser.parse_args()
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())
