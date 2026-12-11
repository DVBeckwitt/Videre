#!/usr/bin/env bash
set -euo pipefail

[[ "$GITHUB_REPOSITORY" == 'DVBeckwitt/Videre' ]]
[[ "$SOURCE_SHA" =~ ^[0-9a-f]{40}$ ]]
[[ "$ARTIFACT_ID" =~ ^[0-9]+$ ]]

input_dir="$RUNNER_TEMP/repro-input"
evidence_dir="$RUNNER_TEMP/repro-evidence"
mkdir -p "$input_dir" "$evidence_dir"
archive="$RUNNER_TEMP/videre-apks.zip"
apk="app-$ABI-release.apk"

artifact=$(gh api "repos/$GITHUB_REPOSITORY/actions/artifacts/$ARTIFACT_ID")
run_id=$(jq -er --arg sha "$SOURCE_SHA" --argjson repository_id "$GITHUB_REPOSITORY_ID" '
  select(.name == "videre-apks" and .expired == false) |
  .workflow_run |
  select(.head_sha == $sha and .repository_id == $repository_id and .head_repository_id == $repository_id) |
  .id' <<<"$artifact")
digest=$(jq -er '.digest | select(test("^sha256:[0-9a-f]{64}$"))' <<<"$artifact")
gh api "repos/$GITHUB_REPOSITORY/actions/runs/$run_id" | jq -e --arg sha "$SOURCE_SHA" '
  .head_sha == $sha and .path == ".github/workflows/release.yml"
  and .event == "workflow_dispatch" and .conclusion == "success"' >/dev/null
gh api "repos/$GITHUB_REPOSITORY/actions/artifacts/$ARTIFACT_ID/zip" > "$archive"
printf '%s  %s\n' "${digest#sha256:}" "$archive" | sha256sum --check

unzip -p "$archive" SHA256SUMS > "$input_dir/SHA256SUMS"
unzip -p "$archive" "$apk" > "$input_dir/$apk"
(
  cd "$input_dir"
  awk -v expected="$apk" '
    NF == 2 && $2 == expected { print; count++ }
    END { if (count != 1) exit 1 }
  ' SHA256SUMS | sha256sum --check
)

{
  printf 'source_sha=%s\nartifact_id=%s\nrelease_workflow_run=%s\nartifact_digest=%s\nabi=%s\n' \
    "$SOURCE_SHA" "$ARTIFACT_ID" "$run_id" "$digest" "$ABI"
  sha256sum "$input_dir/$apk"
} | tee "$evidence_dir/origin.txt"
