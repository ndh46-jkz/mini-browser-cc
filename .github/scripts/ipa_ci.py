"""Coordinate macOS allocations and validate the selected IPA on Linux."""
import hashlib
import json
import os
import pathlib
import plistlib
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import time
import zipfile

REPO = os.environ.get("GITHUB_REPOSITORY")
DIST = pathlib.Path("dist")
PENDING = {"queued", "requested", "waiting", "pending"}


def gh(*args):
    return subprocess.check_output(["gh", *args], text=True, timeout=45)


def api(path, *args, allow_missing=False):
    endpoint = f"repos/{REPO}/{path}"
    if not allow_missing:
        return json.loads(gh("api", endpoint, *args))
    response = subprocess.run(["gh", "api", endpoint, *args], text=True,
                              capture_output=True, timeout=45)
    if response.returncode and response.stderr.strip().endswith("(HTTP 404)"):
        return None
    if response.returncode:
        print(response.stderr, file=sys.stderr, end="")
        response.check_returncode()
    return json.loads(response.stdout)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def validate(directory, sha):
    manifest = json.loads((directory / "provenance.json").read_text())
    require(manifest["sha"] == sha, "Incorrect artifact SHA")
    require(manifest["xcode"] == "Xcode 16.4\nBuild version 16F6"
            and manifest["swift"].startswith("Apple Swift version 6.1.2 ")
            and manifest["sdk"] == "18.5", "Unexpected toolchain")
    require(manifest["settings"] == {
        "ARCHS": "arm64", "SWIFT_OPTIMIZATION_LEVEL": "-O",
        "SWIFT_COMPILATION_MODE": "singlefile", "SWIFT_VERSION": "5.9",
        "IPHONEOS_DEPLOYMENT_TARGET": "16.0", "CODE_SIGNING_ALLOWED": "NO",
    }, "Unexpected effective build settings")
    ipa = directory / "MiniBrowserCC.ipa"
    with ipa.open("rb") as source:
        require(hashlib.file_digest(source, "sha256").hexdigest() == manifest["ipa_sha256"],
                "IPA checksum mismatch")
    with zipfile.ZipFile(ipa) as archive:
        require(archive.testzip() is None, "Corrupt IPA")
        app = "Payload/MiniBrowserCC.app/"
        info = plistlib.loads(archive.read(app + "Info.plist"))
        require(info["CFBundleIdentifier"] == "local.minibrowser.cc"
                and info["MinimumOSVersion"] == "16.0"
                and info["CFBundleShortVersionString"] == manifest["version"]
                and info["CFBundleVersion"] == manifest["build"]
                and info["CFBundleExecutable"] == "MiniBrowserCC", "Unexpected IPA metadata")
        with archive.open(app + info["CFBundleExecutable"]) as executable:
            magic, cpu = struct.unpack("<II", executable.read(8))
        require((magic, cpu) == (0xfeedfacf, 0x0100000c), "IPA executable is not thin ARM64")
    return manifest


def download(run, artifact, directory):
    gh("run", "download", str(run), "--repo", REPO, "--name", artifact, "--dir", str(directory))


def dispatch(runner, sha, parent):
    payload = {
        "ref": os.environ["GITHUB_REF_NAME"], "return_run_details": True,
        "inputs": {"runner": runner, "expected_sha": sha, "parent": parent},
    }
    response = subprocess.run(
        ["gh", "api", f"repos/{REPO}/actions/workflows/build.yml/dispatches",
         "--input", "-"],
        input=json.dumps(payload), text=True, capture_output=True, check=True, timeout=45,
    )
    run_id = json.loads(response.stdout)["workflow_run_id"]
    print(f"Requested {runner}: {run_id}", flush=True)
    return run_id


def coordinate():
    sha = os.environ["GITHUB_SHA"]
    parent = f"{os.environ['GITHUB_RUN_ID']}.{os.environ['GITHUB_RUN_ATTEMPT']}"
    strategy = os.environ["STRATEGY"]
    larger = os.environ["LARGER_RUNNER_ENABLED"] == "true"
    require(strategy in {"auto", "arm", "intel", "larger"}, "Unknown runner strategy")
    require(strategy != "larger" or larger, "Larger runner is not enabled")
    runs = {}
    finished = set()
    started = set()
    winner = None
    deadline = time.monotonic() + 25 * 60

    def launch(runner):
        runs[runner] = (dispatch(runner, sha, parent), time.monotonic())

    try:
        launch("arm" if strategy == "auto" else strategy)
        while time.monotonic() < deadline:
            successes = []
            for runner, (run_id, requested) in list(runs.items()):
                if runner in finished:
                    continue
                # GitHub can return the dispatch ID before the run or its jobs are visible.
                initializing = runner not in started and time.monotonic() - requested < 30
                run = api(f"actions/runs/{run_id}", allow_missing=initializing)
                if run is None:
                    continue
                require(run["head_sha"] == sha, "Branch advanced during dispatch; rerun for current SHA")
                jobs = api(f"actions/runs/{run_id}/jobs", allow_missing=initializing)
                if jobs is None:
                    continue
                job = next((job for job in jobs["jobs"] if job["name"] == "macOS worker"), {})
                if job.get("runner_id") or job.get("steps"):
                    started.add(runner)
                if run["status"] == "completed":
                    finished.add(runner)
                    if run["conclusion"] == "success" and job.get("conclusion") == "success":
                        successes.append((job["completed_at"], runner, run))
                    elif job.get("steps"):
                        failed = next((step["name"] for step in job["steps"]
                                       if step["conclusion"] == "failure"), "job")
                        print(f"{runner}: execution failed at {failed}; no automatic retry", flush=True)
                    elif job.get("conclusion") == "skipped" or run["conclusion"] == "cancelled":
                        raise ValueError(f"{runner}: worker was skipped or cancelled")
                    else:
                        print(f"{runner}: runner allocation failed before checkout", flush=True)
                elif (runner not in started and time.monotonic() - requested >= 300
                      and job.get("status", run["status"]) in PENDING):
                    finished.add(runner)
                    print(f"{runner}: runner allocation exceeded 300 seconds", flush=True)

            for _, runner, run in sorted(successes):
                try:
                    with tempfile.TemporaryDirectory() as temp:
                        path = pathlib.Path(temp)
                        download(run["id"], f"MiniBrowserCC-worker-{run['run_attempt']}", path)
                        manifest = validate(path, sha)
                        require(manifest["runner"] == runner and manifest["coordinator"] == parent
                                and manifest["worker"] == str(run["id"])
                                and manifest["worker_attempt"] == str(run["run_attempt"]),
                                "Artifact does not belong to the dispatched worker")
                        shutil.copytree(path, DIST)
                except (ValueError, KeyError, OSError, struct.error, zipfile.BadZipFile,
                        subprocess.SubprocessError) as error:
                    print(f"{runner}: artifact validation failed: {error}", flush=True)
                    continue
                winner = run["id"]
                print(f"Verified {runner} IPA from run {winner}", flush=True)
                return

            now = time.monotonic()
            if strategy == "auto" and "intel" not in runs and not started:
                if "arm" in finished or now - runs["arm"][1] >= 75:
                    launch("intel")
            if (strategy == "auto" and larger and "intel" in runs and "larger" not in runs
                    and not started and all(now - requested >= 75 or runner in finished
                                            for runner, (_, requested) in runs.items())):
                launch("larger")
            if finished == runs.keys():
                break
            time.sleep(5)
        raise ValueError("No valid IPA within the allocation and execution limits")
    finally:
        for run_id, _ in runs.values():
            if run_id == winner:
                continue
            try:
                run = api(f"actions/runs/{run_id}")
                if run["status"] != "completed":
                    gh("api", f"repos/{REPO}/actions/runs/{run_id}/cancel", "-X", "POST")
            except subprocess.SubprocessError as error:
                print(f"::warning::Could not cancel redundant run {run_id}: {error}")


def sync_legacy_latest(manifest, require_fresh):
    """Keep old shortcuts that hard-code the literal latest tag working."""
    release = api("releases/tags/latest")
    assets = {asset["name"]: asset for asset in release["assets"]}
    name = "MiniBrowserCC.ipa"
    digest = f"sha256:{manifest['ipa_sha256']}"
    current = assets.get(name)
    if current and current["digest"] == digest:
        return
    pending_name = f"{manifest['sha']}.pending.ipa"
    pending = DIST / pending_name
    shutil.copyfile(DIST / name, pending)
    gh("release", "upload", "latest", str(pending), "--repo", REPO, "--clobber")
    staged = next(asset for asset in api("releases/tags/latest")["assets"]
                  if asset["name"] == pending_name)
    require(staged["digest"] == digest, "Legacy download staging digest mismatch")

    def rename(asset, filename):
        return api(f"releases/assets/{asset['id']}", "-X", "PATCH", "-f", f"name={filename}")

    require_fresh()
    if current:
        rollback = f"MiniBrowserCC-rollback-{current['id']}.ipa"
        rename(current, rollback)
    try:
        rename(staged, name)
    except subprocess.SubprocessError:
        actual = api("releases/tags/latest")["assets"]
        if current and not any(asset["name"] == name for asset in actual):
            rename(current, name)
        raise
    gh("release", "edit", "latest", "--repo", REPO, "--latest=false",
       "--notes", f"Compatibility download for MiniCC {manifest['version']}. "
       f"Source: {manifest['sha']}. SHA-256: {manifest['ipa_sha256']}. "
       "Older IPA assets are retained for rollback.")


def publish():
    run_id = os.environ["SOURCE_RUN"]
    version = os.environ["RELEASE_VERSION"]
    main_sha = os.environ["GITHUB_SHA"]
    require(run_id.isdecimal(), "Expected a numeric coordinator run ID")

    def require_fresh():
        require(api("git/ref/heads/main")["object"]["sha"] == main_sha, "Main has advanced")

    require_fresh()
    run = api(f"actions/runs/{run_id}")
    sha = run["head_sha"]
    approved_rc = (run_id == "51064562316"
                   and sha == "c1aeb217271513f8446cf6ff0c3c02cb481ae78c"
                   and os.environ["APPROVED_IPA_SHA256"] ==
                       "d1b4b0e41b5f22422269b2440b6771f11fbd9b400e351d0acb33c0a746120b7f")
    if approved_rc:
        subprocess.run(["git", "merge-base", "--is-ancestor", sha, main_sha], check=True)
        subprocess.run(["git", "diff", "--exit-code", sha, main_sha, "--", "MiniBrowserCC",
                        "Tests", "project.yml", ".github/scripts/build-ipa.sh"], check=True)
    require((approved_rc or (sha == main_sha and run["head_branch"] == "main"))
            and run["conclusion"] == "success"
            and run["path"].split("@")[0] == ".github/workflows/build.yml"
            and run["head_repository"]["full_name"] == REPO, "Ineligible source run")
    download(run_id, f"MiniBrowserCC-ipa-{run['run_attempt']}", DIST)
    manifest = validate(DIST, sha)
    require(manifest["coordinator"] == f"{run_id}.{run['run_attempt']}"
            and manifest["version"] == version, "Release version or coordinator mismatch")
    require(manifest["ipa_sha256"] == os.environ["APPROVED_IPA_SHA256"], "IPA was not accepted for release")
    tag = f"minicc-{sha}"
    releases = json.loads(gh("release", "list", "--repo", REPO, "--limit", "100",
                             "--json", "tagName,isDraft"))
    existing = next((release for release in releases if release["tagName"] == tag), None)
    if existing and not existing["isDraft"]:
        require_fresh()
        sync_legacy_latest(manifest, require_fresh)
        return
    if not existing:
        notes = (f"MiniCC {version} ({manifest['build']})\n\n"
                 f"Commit: {sha}\nBuild run: {run_id}\nIPA SHA-256: {manifest['ipa_sha256']}")
        gh("release", "create", tag, "--repo", REPO, "--target", sha,
           "--draft", "--title", f"MiniCC {version}", "--notes", notes)
    with tempfile.TemporaryDirectory() as temp:
        staged = pathlib.Path(temp)
        gh("release", "upload", tag, str(DIST / "MiniBrowserCC.ipa"),
           str(DIST / "provenance.json"), "--repo", REPO, "--clobber")
        gh("release", "download", tag, "--repo", REPO, "--dir", str(staged),
           "--pattern", "MiniBrowserCC.ipa", "--pattern", "provenance.json")
        require(validate(staged, sha) == manifest, "Draft asset verification failed")
    require_fresh()
    gh("release", "edit", tag, "--repo", REPO, "--draft=false", "--latest")
    sync_legacy_latest(manifest, require_fresh)


def stop(_signum, _frame):
    raise SystemExit("Coordinator cancelled")


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    {"coordinate": coordinate, "publish": publish}[sys.argv[1]]()
