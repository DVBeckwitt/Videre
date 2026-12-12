#!/usr/bin/env bash
set -euo pipefail
case "${RELEASE_VERSION:?missing release version}" in
  1.22.69)
    previous=v1.22.68
    old_hash=c92ee990d6a15b739e0ad8a835ae5cdb2e2a30ae17f323def9b909310ea1b275
    ;;
  1.22.68)
    previous=v1.22.67
    old_hash=590cf40f4b9de7f65e77adfd9d78eab725a00fa7facbd112c2f0ae984252dc84
    ;;
  *) echo "Unsupported release version $RELEASE_VERSION" >&2; exit 1 ;;
esac
tag=v$RELEASE_VERSION
repo="repos/$GITHUB_REPOSITORY"
dest="$RUNNER_TEMP/release-apks"
mkdir -p "$dest" smoke-evidence
[[ $SOURCE_SHA =~ ^[0-9a-f]{40}$ ]]
apks=(app-release.apk app-arm64-v8a-release.apk app-armeabi-v7a-release.apk app-x86_64-release.apk)

case "$SOURCE" in
  candidate)
    [[ $ARTIFACT_ID =~ ^[0-9]+$ ]]
    gh api "$repo/actions/artifacts/$ARTIFACT_ID" > "$RUNNER_TEMP/artifact.json"
    jq -e --arg sha "$SOURCE_SHA" --argjson repo_id "$GITHUB_REPOSITORY_ID" '
      .name=="videre-apks" and .expired==false and
      .workflow_run.head_sha==$sha and .workflow_run.repository_id==$repo_id and
      .workflow_run.head_repository_id==$repo_id
    ' "$RUNNER_TEMP/artifact.json"
    run_id=$(jq -er '.workflow_run.id' "$RUNNER_TEMP/artifact.json")
    gh api "$repo/actions/runs/$run_id" > "$RUNNER_TEMP/release-run.json"
    jq -e --arg sha "$SOURCE_SHA" '.head_sha==$sha and .path==".github/workflows/release.yml" and .event=="workflow_dispatch" and .conclusion=="success"' "$RUNNER_TEMP/release-run.json"
    gh api "$repo/actions/artifacts/$ARTIFACT_ID/zip" > "$RUNNER_TEMP/apks.zip"
    archive_hash=$(jq -er '.digest | capture("^sha256:(?<h>[0-9a-f]{64})$").h' "$RUNNER_TEMP/artifact.json")
    printf '%s  %s\n' "$archive_hash" "$RUNNER_TEMP/apks.zip" | sha256sum -c -
    for entry in "${apks[@]}" SHA256SUMS; do
      unzip -p "$RUNNER_TEMP/apks.zip" "$entry" > "$dest/$entry"
      test -s "$dest/$entry"
    done
    printf 'candidate_run=%s\nartifact=%s\narchive_sha256=%s\n' "$run_id" "$ARTIFACT_ID" "$archive_hash" > smoke-evidence/origin.txt
    ;;
  published)
    [[ $(gh api "$repo/commits/$tag" --jq '.sha') == "$SOURCE_SHA" ]]
    gh api "$repo/releases/tags/$tag" > "$RUNNER_TEMP/release.json"
    jq -e --arg tag "$tag" '.tag_name==$tag and .prerelease==false and .draft==false' "$RUNNER_TEMP/release.json"
    for entry in "${apks[@]}" SHA256SUMS; do
      asset_id=$(jq -er --arg entry "$entry" '.assets[] | select(.name==$entry and .state=="uploaded") | .id' "$RUNNER_TEMP/release.json")
      digest=$(jq -er --arg entry "$entry" '.assets[] | select(.name==$entry) | .digest | capture("^sha256:(?<h>[0-9a-f]{64})$").h' "$RUNNER_TEMP/release.json")
      gh api -H 'Accept: application/octet-stream' "$repo/releases/assets/$asset_id" > "$dest/$entry"
      printf '%s  %s\n' "$digest" "$dest/$entry" | sha256sum -c -
      printf 'asset=%s id=%s sha256=%s\n' "$entry" "$asset_id" "$digest" >> smoke-evidence/origin.txt
    done
    ;;
  *) echo 'Unknown APK source' >&2; exit 1 ;;
esac
echo "source_commit=$SOURCE_SHA" >> smoke-evidence/origin.txt
python3 .github/verification/verify-apks.py "$dest"

# Use the independently measured public predecessor for the upgrade check.
old_name=app-x86_64-release.apk
old_id=$(gh api "$repo/releases/tags/$previous" --jq '
  select(.draft==false and .prerelease==false) |
  .assets[] | select(.name=="app-x86_64-release.apk" and .state=="uploaded") | .id
')
[[ $old_id =~ ^[0-9]+$ ]]
gh api -H 'Accept: application/octet-stream' "$repo/releases/assets/$old_id" > "$RUNNER_TEMP/previous.apk"
printf '%s  %s\n' "$old_hash" "$RUNNER_TEMP/previous.apk" | sha256sum -c -
printf 'previous_version=%s\nprevious_x86_asset=%s\nprevious_sha256=%s\n' "$previous" "$old_id" "$old_hash" >> smoke-evidence/origin.txt
cp "$dest/$old_name" "$RUNNER_TEMP/$old_name"
{
  echo "APK_SHA256=$(sha256sum "$dest/$old_name" | cut -d' ' -f1)"
  echo "PREVIOUS_RELEASE=$previous"
} >> "$GITHUB_ENV"
cat smoke-evidence/origin.txt >> "$GITHUB_STEP_SUMMARY"
