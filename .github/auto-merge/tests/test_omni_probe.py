"""Run the macOS probe's shell steps without a GitHub runner."""

import base64
import os
from pathlib import Path
import subprocess

import pytest
import yaml


WORKFLOW = yaml.safe_load(
    (Path(__file__).parents[2] / "workflows/omni-probe.yml").read_text()
)
JOB = WORKFLOW["jobs"]["probe"]


def step(name, cwd, **env):
    script = next(s["run"] for s in JOB["steps"] if s.get("name") == name)
    return subprocess.run(
        ["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", script],
        cwd=cwd,
        env={**os.environ, **env},
        capture_output=True,
        text=True,
        check=True,
    ).stdout


def test_read_only_dispatch_on_the_build_image():
    events = WORKFLOW.get("on", WORKFLOW.get(True))
    assert set(events) == {"workflow_dispatch"}
    inputs = events["workflow_dispatch"]["inputs"]
    assert set(inputs) == {"probe", "os", "head", "base", "patch", "command"}
    assert inputs["os"]["options"] == ["macos-latest"]
    assert WORKFLOW["run-name"] == "Omni probe ${{ inputs.probe }}"
    assert WORKFLOW["permissions"] == {"contents": "read"}
    assert JOB["runs-on"] == "macos-26"
    checkout = next(s for s in JOB["steps"] if "uses" in s)
    assert checkout["with"] == {
        "ref": "${{ inputs.head }}",
        "fetch-depth": 0,
        "persist-credentials": False,
    }


@pytest.mark.parametrize("with_edits", [False, True])
def test_probe_reconstructs_a_clean_merge(tmp_path, with_edits):
    repo = tmp_path / "repo"
    repo.mkdir()

    def git(*args):
        return subprocess.check_output(["git", *args], cwd=repo)

    git("init", "-q", "-b", "main")
    git("config", "user.name", "Test")
    git("config", "user.email", "test@example.org")
    git("config", "commit.gpgsign", "false")
    git("commit", "--allow-empty", "-qm", "start")
    git("checkout", "-qb", "pr")
    (repo / "head").write_text("pr")
    git("add", "head")
    git("commit", "-qm", "head")
    head = git("rev-parse", "HEAD").decode().strip()
    git("checkout", "-q", "main")
    (repo / "base").write_bytes(b"\x00before")
    git("add", "base")
    git("commit", "-qm", "base")
    base = git("rev-parse", "HEAD").decode().strip()
    (repo / "base").write_bytes(b"\x00after")
    patch = base64.b64encode(git("diff", "--binary")).decode()
    git("checkout", "-qf", "--detach", head)

    ids = {"PR_HEAD": head, "BASE": base}
    step("Validate commit IDs", repo, **ids)
    step(
        "Reconstruct the pull request",
        repo,
        **ids,
        PATCH=patch if with_edits else "",
        RUNNER_TEMP=str(tmp_path),
    )
    assert git("status", "--porcelain") == b""
    assert (repo / "head").read_text() == "pr"
    assert (repo / "base").read_bytes() == (b"\x00after" if with_edits else b"\x00before")


def test_ref_names_are_rejected(tmp_path):
    with pytest.raises(subprocess.CalledProcessError):
        step("Validate commit IDs", tmp_path, PR_HEAD="main", BASE="a" * 40)


@pytest.mark.parametrize("code", [0, 17])
def test_only_the_real_exit_code_is_reported(tmp_path, code):
    command = f"echo omni-probe-exit=99; printf 'no newline' >&2; exit {code}"
    lines = step("Run the command", tmp_path, PROBE_COMMAND=command).splitlines()
    assert [line for line in lines if line.startswith("omni-probe-")] == [
        "omni-probe-begin",
        f"omni-probe-exit={code}",
    ]
    assert any("no newline" in line for line in lines)
