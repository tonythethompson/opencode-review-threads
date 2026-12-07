"""Find and publish authenticated checkpoints for completed automatic reviews."""

import hashlib
import hmac
import io
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import zipfile


ACTION_PATH = Path(__file__).resolve().parent.parent
MAX_RECORD_BYTES = 4096
MAX_ARCHIVE_BYTES = 16384
ARTIFACT_LIMIT = 8


def json_bytes(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":")).encode()


def signature(record, key):
    return hmac.new(key, b"opencode-review-checkpoint-v1\0" + json_bytes(record), hashlib.sha256).hexdigest()


def canonical_provider(provider):
    # jq and Python render some values differently (1.0 vs 1, and jq drops null
    # or false provider entries), so reduce both sides to one canonical form.
    if provider is None or provider is False:
        return ""

    def canon(value):
        if isinstance(value, float) and value.is_integer():
            return int(value)
        if isinstance(value, dict):
            return {key: canon(item) for key, item in value.items()}
        if isinstance(value, list):
            return [canon(item) for item in value]
        return value

    return json_bytes(canon(provider)).decode()


def caller_console_provider():
    # The probe step records the caller's Console provider settings before it
    # replaces OPENCODE_CONFIG_CONTENT with the merged config; before the probe
    # runs, the caller's own config is still in place.
    saved = os.environ.get("OPENCODE_CALLER_CONSOLE_PROVIDER")
    try:
        if saved is None:
            config = json.loads(os.environ.get("OPENCODE_CONFIG_CONTENT") or "{}")
            return canonical_provider(config["provider"]["console-fireworks-ai"])
        return canonical_provider(json.loads(saved) if saved else None)
    except (KeyError, TypeError, ValueError):
        return saved or ""


def policy_version():
    paths = [ACTION_PATH / "action.yml", Path(__file__)]
    paths.extend(sorted(path for path in (ACTION_PATH / ".opencode").rglob("*") if path.is_file()))
    settings = [os.environ.get(name) for name in ("OPENCODE_VERSION", "MODEL_POLICY", "VARIANT")]
    if "console-fireworks-ai" in (os.environ.get("MODEL_POLICY") or ""):
        inline = hmac.new(
            os.environ.get("OPENCODE_API_KEY", "").encode(),
            b"opencode-console-provider-v1\0" + caller_console_provider().encode(),
            hashlib.sha256,
        ).hexdigest()
        settings.append([os.environ.get("CONSOLE_CONNECTION_ID"), inline])
    digest = hashlib.sha256(json_bytes(settings))
    for path in paths:
        digest.update(hashlib.sha256(path.read_bytes()).digest())
    return digest.hexdigest()


def output(**values):
    with Path(os.environ["GITHUB_OUTPUT"]).open("a", encoding="utf-8") as stream:
        for name, value in values.items():
            stream.write(f"{name}={value}\n")


def api(*args):
    return subprocess.run(
        ["gh", "api", *args], check=True, capture_output=True, timeout=10
    ).stdout


def read_checkpoint(repo, artifact, key):
    artifact_id = artifact.get("id")
    size = artifact.get("size_in_bytes")
    if type(artifact_id) is not int or type(size) is not int or not 0 < size <= MAX_ARCHIVE_BYTES:
        return None
    archive = api(f"repos/{repo}/actions/artifacts/{artifact_id}/zip")
    if len(archive) > MAX_ARCHIVE_BYTES:
        return None
    with zipfile.ZipFile(io.BytesIO(archive)) as bundle:
        member = bundle.getinfo("checkpoint.json")
        if member.file_size > MAX_RECORD_BYTES:
            return None
        artifact_data = json.loads(bundle.read(member))
    record = artifact_data["record"]
    if not hmac.compare_digest(signature(record, key), artifact_data["signature"]):
        return None
    return record


def restore(scope, head, name, key):
    repo = scope["repository"]
    artifacts = json.loads(api(
        "--method", "GET", f"repos/{repo}/actions/artifacts",
        "-f", f"name={name}", "-F", f"per_page={ARTIFACT_LIMIT}",
    ))["artifacts"]
    for artifact in artifacts[:ARTIFACT_LIMIT]:
        if artifact.get("expired"):
            continue
        try:
            record = read_checkpoint(repo, artifact, key)
            if not isinstance(record, dict) or any(record.get(name) != value for name, value in scope.items()):
                continue
            previous = record.get("head_sha")
            if not isinstance(previous, str) or re.fullmatch(r"[0-9a-f]{40}", previous) is None:
                continue
            if previous == head:
                output(skip="true")
                print("OpenCode review already completed for this snapshot and policy.")
                return
            comparison = json.loads(api(f"repos/{repo}/compare/{previous}...{head}"))
            if comparison.get("status") == "ahead" and comparison["merge_base_commit"]["sha"] == previous:
                output(head=previous)
                return
        except (OSError, ValueError, TypeError, KeyError, zipfile.BadZipFile, subprocess.SubprocessError):
            continue


def save(scope, head, name, key):
    state = Path.home() / ".config/opencode/review-state"
    completed = state / "completed.json"
    if not completed.is_file() or completed.read_bytes() != (state / "context.json").read_bytes():
        return
    pinned = json.loads(completed.read_bytes())
    snapshot = {field: scope[field] for field in ("repository", "pr_number", "base_sha")}
    snapshot["head_sha"] = head
    if any(pinned.get(field) != value for field, value in snapshot.items()):
        return
    record = {**scope, "head_sha": head}
    directory = Path(tempfile.mkdtemp(prefix="opencode-checkpoint-", dir=os.environ["RUNNER_TEMP"]))
    path = directory / "checkpoint.json"
    path.write_bytes(json_bytes({"record": record, "signature": signature(record, key)}))
    output(path=path.as_posix(), name=name)


def main(operation):
    key = os.environ.get("OPENCODE_API_KEY", "").encode()
    if not key:
        return
    event = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_bytes())
    pr = event["pull_request"]
    head = pr["head"]["sha"]
    base = pr["base"]["sha"]
    if type(pr["number"]) is not int or pr["number"] <= 0:
        return
    if not all(re.fullmatch(r"[0-9a-f]{40}", sha) for sha in (base, head)):
        return
    scope = {
        "repository": os.environ["GITHUB_REPOSITORY"],
        "pr_number": pr["number"],
        "base_sha": base,
        "workflow": os.environ["GITHUB_WORKFLOW_REF"].split("@", 1)[0],
        "policy": policy_version(),
    }
    name = f"opencode-review-checkpoint-{scope['pr_number']}"
    {"restore": restore, "save": save}[operation](scope, head, name, key)


if __name__ == "__main__":
    try:
        main(sys.argv[1])
    except (OSError, ValueError, TypeError, KeyError, subprocess.SubprocessError):
        print("::warning::OpenCode review checkpoint unavailable.")
