"""The release bundles workflow builds a macOS bundle for a release only.

The scripts the workflow runs inline (the scope decision, the final verdict
and the two steps that verify the built release) are read from
.github/workflows/release-bundles.yml and run here on tables of inputs, with
`git` and `nix` replaced by functions. The wiring that feeds them is checked
beside them.

usage: check_release_bundles_workflow.py ROOT
"""

import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

import yaml

WORKFLOW = ".github/workflows/release-bundles.yml"
SHARED_STEPS = [
    "Build the bundle",
    "Print the release and commit through the Nix route",
    "Smoke-test the bundle on this platform",
    "Keep the bundle",
]
VERIFY_STEPS = [
    "Verify the release with its bundles",
    "A bundle whose commands fail the journey is refused",
]
TOLD = "--without-macos-bundle"

# label, event, ref, files a pull request changes, bundles, macos
SCOPE = [
    (
        "a pull request changing a Nix file",
        "pull_request",
        "refs/pull/1/merge",
        "nix/release.nix",
        "true",
        "false",
    ),
    (
        "a pull request changing this workflow",
        "pull_request",
        "refs/pull/1/merge",
        WORKFLOW,
        "true",
        "false",
    ),
    (
        "a pull request changing a documentation page",
        "pull_request",
        "refs/pull/1/merge",
        "docs/overview.md",
        "false",
        "false",
    ),
    ("a push to main", "push", "refs/heads/main", "", "true", "false"),
    ("a release tag", "push", "refs/tags/v9.9.9", "", "true", "true"),
    ("a manual run", "workflow_dispatch", "refs/heads/main", "", "true", "true"),
]

PASSED = {
    "SCOPE": "success",
    "BUNDLES": "success",
    "LINUX_ASKED": "true",
    "MACOS": "success",
    "MACOS_ASKED": "true",
    "INSTALL": "success",
    "JOURNEY": "success",
    "VERIFY": "success",
    "EVENT": "push",
}
NOT_ASKED = {"MACOS": "skipped", "MACOS_ASKED": "false", "EVENT": "pull_request"}
NOTHING_RAN = {"INSTALL": "skipped", "JOURNEY": "skipped", "VERIFY": "skipped"}
MANUAL = {"EVENT": "workflow_dispatch", **NOTHING_RAN}
NO_BUNDLE = {"BUNDLES": "skipped", **NOTHING_RAN}

# the line a green verdict ends on: a manual run names only what it ran
BUILT = (
    "every bundle asked for and every package was built and tested, the journey "
    "played from the release's files, the release verified from its bundles "
)
SAID = {
    "a release run where everything passed": BUILT + "(macOS asked: true)",
    "a pull request without a macOS bundle": BUILT + "(macOS asked: false)",
    "a pull request that builds no bundle": "no release or packaging file changed",
    "a manual run": "manual run: the Linux bundle and the macOS bundle were built "
    "and smoke-tested",
}

# label, green, what differs from a release run where everything passed
VERDICT = [
    ("a release run where everything passed", True, {}),
    ("a release run without a macOS bundle", False, {"MACOS": "skipped"}),
    ("a release run whose macOS job failed", False, {"MACOS": "failure"}),
    ("a release run whose macOS job was cancelled", False, {"MACOS": "cancelled"}),
    (
        "a release run whose Linux bundle failed",
        False,
        {"BUNDLES": "failure", **NOTHING_RAN},
    ),
    ("a pull request without a macOS bundle", True, NOT_ASKED),
    (
        "a pull request that built a macOS bundle unasked",
        False,
        {**NOT_ASKED, "MACOS": "success"},
    ),
    (
        "a pull request whose unasked macOS job failed",
        False,
        {**NOT_ASKED, "MACOS": "failure"},
    ),
    (
        "a pull request that builds no bundle",
        True,
        {**NOT_ASKED, **NO_BUNDLE, "LINUX_ASKED": "false"},
    ),
    ("a run whose Linux bundle was asked for and skipped", False, NO_BUNDLE),
    (
        "a run with no answer about the Linux bundle",
        False,
        {**NOT_ASKED, **NO_BUNDLE, "LINUX_ASKED": ""},
    ),
    ("a run that built a Linux bundle unasked", False, {"LINUX_ASKED": "false"}),
    (
        "a pull request whose Linux bundle failed",
        False,
        {**NOT_ASKED, **NOTHING_RAN, "BUNDLES": "failure"},
    ),
    (
        "a pull request whose verification was skipped",
        False,
        {**NOT_ASKED, "VERIFY": "skipped"},
    ),
    (
        "a pull request with no answer about macOS",
        False,
        {**NOT_ASKED, "MACOS_ASKED": ""},
    ),
    (
        "a run whose scope job failed",
        False,
        {
            **NOT_ASKED,
            **NOTHING_RAN,
            "SCOPE": "failure",
            "BUNDLES": "skipped",
            "LINUX_ASKED": "",
            "MACOS_ASKED": "",
        },
    ),
    ("a manual run", True, MANUAL),
    ("a manual run without a macOS bundle", False, {**MANUAL, "MACOS": "skipped"}),
    ("a manual run whose Linux bundle failed", False, {**MANUAL, "BUNDLES": "failure"}),
]


def step(job: dict, key: str, value: str) -> dict:
    return next((s for s in job.get("steps", []) if s.get(key) == value), {})


def run(script: str, env: dict, root: Path) -> subprocess.CompletedProcess:
    # GitHub runs a `run:` without a shell of its own as `bash -e`
    return subprocess.run(
        [shutil.which("bash"), "-e", "-c", script],
        cwd=root,
        env={"PATH": os.environ["PATH"], **env},
        capture_output=True,
        text=True,
    )


def scope_rows(jobs: dict, root: Path):
    script = step(jobs.get("changes", {}), "id", "scope").get("run", "")
    fake = "git() { printf '%s\\n' \"$FILES\"; }\n"
    for label, event, ref, files, bundles, macos in SCOPE:
        with tempfile.NamedTemporaryFile("r") as output:
            done = run(
                fake + script,
                {
                    "EVENT": event,
                    "REF": ref,
                    "BASE": "main",
                    "FILES": files,
                    "GITHUB_OUTPUT": output.name,
                },
                root,
            )
            said = dict(line.split("=", 1) for line in output.read().split())
        got = (done.returncode, said.get("bundles"), said.get("macos"))
        yield (
            f"scope, {label}: bundles={bundles} macos={macos}",
            got == (0, bundles, macos),
            f"got exit, bundles, macos = {got}",
        )


def verdict_rows(jobs: dict, root: Path):
    steps = jobs.get("bundles", {}).get("steps", [{}])
    script = steps[0].get("run", "")
    for label, green, differs in VERDICT:
        done = run(script, {**PASSED, **differs}, root)
        want = "green" if green else "red"
        last = (done.stdout + done.stderr).strip().splitlines()[-1:]
        said = not green or last == [SAID[label]]
        yield (
            f"verdict, {label}: {want}",
            (done.returncode == 0) == green and said,
            f"exit {done.returncode}: {' '.join(last)}",
        )


def verify_rows(jobs: dict, root: Path):
    fake = "nix() { printf 'nix %s\\n' \"$*\"; }\ngit() { echo 0; }\n"
    for name in VERIFY_STEPS:
        script = step(jobs.get("verify", {}), "name", name).get("run", "")
        # only the line that starts the verifier: the steps before it copy files
        for asked in ("false", "true"):
            done = run(
                fake + script, {"MACOS_ASKED": asked, "RUNNER_TEMP": "/nowhere"}, root
            )
            started = [
                line for line in done.stdout.splitlines() if ".#verify-release" in line
            ]
            told = bool(started) and TOLD in started[-1]
            want = "told" if asked == "false" else "not told"
            yield (
                f"step '{name}', macOS asked {asked}: {want}",
                done.returncode == 0 and bool(started) and told == (asked == "false"),
                f"exit {done.returncode}: {started[-1:] or done.stderr.strip()}",
            )


def wiring_rows(jobs: dict):
    linux = jobs.get("bundle", {})
    macos = jobs.get("bundle-macos", {})
    final = jobs.get("bundles", {})
    env = final.get("steps", [{}])[0].get("env", {})

    def row(label, got, want):
        return (f"wiring, {label}", got == want, f"{got!r}, not {want!r}")

    yield row(
        "the Linux bundle job has one runner",
        (linux.get("runs-on"), "strategy" in linux),
        ("nixos", False),
    )
    yield row(
        "the macOS bundle job has one runner",
        (macos.get("runs-on"), "strategy" in macos),
        ("macos-15", False),
    )
    yield row(
        "the macOS bundle job runs when asked for",
        macos.get("if"),
        "needs.changes.outputs.macos == 'true'",
    )
    yield row(
        "the scope job says whether macOS is asked for",
        jobs.get("changes", {}).get("outputs", {}).get("macos"),
        "${{ steps.scope.outputs.macos }}",
    )
    yield row(
        "the scope step reads the ref",
        step(jobs.get("changes", {}), "id", "scope").get("env", {}).get("REF"),
        "${{ github.ref }}",
    )
    yield row(
        "the verified release waits for both bundle jobs",
        sorted(jobs.get("verify", {}).get("needs", [])),
        ["bundle", "bundle-macos", "changes"],
    )
    yield row(
        "the final job waits for every job",
        sorted(final.get("needs", [])),
        ["bundle", "bundle-macos", "changes", "install", "journey", "verify"],
    )
    yield row(
        "the final job reads the Linux result",
        env.get("BUNDLES"),
        "${{ needs.bundle.result }}",
    )
    yield row(
        "the final job reads whether the Linux bundle was asked for",
        env.get("LINUX_ASKED"),
        "${{ needs.changes.outputs.bundles }}",
    )
    yield row(
        "the final job reads the macOS result",
        env.get("MACOS"),
        "${{ needs.bundle-macos.result }}",
    )
    yield row(
        "the final job reads whether macOS was asked for",
        env.get("MACOS_ASKED"),
        "${{ needs.changes.outputs.macos }}",
    )
    for name in VERIFY_STEPS:
        said = step(jobs.get("verify", {}), "name", name).get("env", {})
        yield row(
            f"step '{name}' reads whether macOS was asked for",
            said.get("MACOS_ASKED"),
            "${{ needs.changes.outputs.macos }}",
        )
    for name in SHARED_STEPS:
        first, second = step(linux, "name", name), step(macos, "name", name)
        yield (
            f"wiring, both bundle jobs run the same step '{name}'",
            bool(first) and first == second,
            "missing or different",
        )


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    root = Path(sys.argv[1]).resolve()
    jobs = yaml.load((root / WORKFLOW).read_text(), Loader=yaml.BaseLoader)["jobs"]
    rows = [
        *scope_rows(jobs, root),
        *verdict_rows(jobs, root),
        *verify_rows(jobs, root),
        *wiring_rows(jobs),
    ]
    failed = 0
    for label, ok, detail in rows:
        if ok:
            print(f"check-release-bundles-workflow: {label}")
        else:
            failed += 1
            print(f"check-release-bundles-workflow: FAIL {label} ({detail})")
    if failed:
        print(f"check-release-bundles-workflow: {failed} of {len(rows)} rows fail")
        raise SystemExit(1)
    print(f"check-release-bundles-workflow: PASS {len(rows)} rows")


if __name__ == "__main__":
    main()
