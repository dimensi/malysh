#!/usr/bin/env bash
set -euo pipefail

for name in YC_FUNCTION_ID YC_RUNTIME_SERVICE_ACCOUNT_ID YDB_CONNECTION_STRING; do
  if [[ -z "${!name:-}" ]]; then
    echo "Missing $name" >&2
    exit 1
  fi
done

env_vars=("YDB_CONNECTION_STRING=$YDB_CONNECTION_STRING")
secret_refs=()
expected=()
for environment in PRODUCTION SANDBOX; do
  key="APNS_${environment}_KEY_ID"
  secret_version="APNS_${environment}_SECRET_VERSION_ID"
  token="CLOUDKIT_${environment}_API_TOKEN"
  if [[ -z "${!key:-}${!secret_version:-}${!token:-}" ]]; then
    continue
  fi
  if [[ -z "${!key:-}" || -z "${!secret_version:-}" || -z "${!token:-}" ||
        -z "${YC_APNS_LOCKBOX_ID:-}" || -z "${APNS_TEAM_ID:-}" ]]; then
    echo "Incomplete APNs and CloudKit configuration for $environment" >&2
    exit 1
  fi
  private_key="APNS_${environment}_PRIVATE_KEY"
  env_vars+=("$key=${!key}" "$token=${!token}")
  secret_refs+=(--secret "id=$YC_APNS_LOCKBOX_ID,version-id=${!secret_version},key=$private_key,environment-variable=$private_key")
  expected+=("$(printf '%s' "$environment" | tr '[:upper:]' '[:lower:]')")
done

promote_version="${PROMOTE_VERSION_ID:-}"
if [[ -n "$promote_version" && ${#expected[@]} == 0 ]]; then
  echo "A relay with push disabled cannot be promoted" >&2
  exit 1
fi
if (( ${#expected[@]} > 0 )); then
  env_vars+=("APNS_TEAM_ID=$APNS_TEAM_ID")
fi
configuration_fingerprint="$(printf '%s\0' "${env_vars[@]}" ${secret_refs[@]+"${secret_refs[@]}"} |
  openssl dgst -sha256 -r | cut -d ' ' -f 1)"
description="Partner push relay ${GITHUB_SHA:-local} $configuration_fingerprint"
if [[ -n "$promote_version" ]]; then
  version_json="$(yc serverless function version get-by-tag --function-id "$YC_FUNCTION_ID" \
    --tag candidate --format json)"
  if ! jq -e --arg version "$promote_version" --arg description "$description" \
    --arg account "$YC_RUNTIME_SERVICE_ACCOUNT_ID" '
      .id == $version and .status == "ACTIVE" and .description == $description
      and .service_account_id == $account' <<<"$version_json" >/dev/null; then
    echo "Promotion requires the active candidate built from this revision and configuration" >&2
    exit 1
  fi
else
  root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  package="$(mktemp -d)"
  trap 'rm -rf "$package"' EXIT
  relay="$root/Server/PartnerPushRelay"
  cp "$relay/go.mod" "$relay/go.sum" "$package/"
  for file in "$relay"/*.go; do
    if [[ "$file" != *_test.go ]]; then
      cp "$file" "$package/"
    fi
  done
  environment_arg="$(IFS=,; printf '%s' "${env_vars[*]}")"

  # Cloud Functions also applies its own $latest tag to every new version.
  version_json="$(yc serverless function version create \
    --function-id "$YC_FUNCTION_ID" \
    --service-account-id "$YC_RUNTIME_SERVICE_ACCOUNT_ID" \
    --runtime golang123 --entrypoint relay.Handler --memory 256MB --execution-timeout 25s \
    --tags candidate --description "$description" \
    --no-logging --source-path "$package" --environment "$environment_arg" \
    ${secret_refs[@]+"${secret_refs[@]}"} --format json)"
fi
version="$(jq -er '.id' <<<"$version_json")"

endpoint="https://functions.yandexcloud.net/$YC_FUNCTION_ID?tag=candidate"
headers=(-H "Authorization: Bearer ${YC_IAM_TOKEN:-$(yc iam create-token)}")
health_version="$(curl --fail --silent --show-error --max-time 35 --retry 2 "${headers[@]}" \
  "$endpoint&route=/health" --output /dev/null --write-out '%header{x-function-version-id}')"
if [[ "$health_version" != "$version" ]]; then
  echo "Health probe reached a different function version" >&2
  exit 1
fi
expected_keys="$(IFS=,; printf '%s' "${expected[*]-}")"
if ! curl --fail --silent --show-error --max-time 35 --retry 2 "${headers[@]}" \
  "$endpoint&route=/v1/config" | jq -e '
    . == ({
      sandbox: (env.CLOUDKIT_SANDBOX_API_TOKEN // ""),
      production: (env.CLOUDKIT_PRODUCTION_API_TOKEN // "")
    } | with_entries(select(.value != "")))' >/dev/null; then
  echo "Candidate CloudKit configuration does not match expected environments" >&2
  exit 1
fi

# Deliberately incomplete requests exercise ingress without any diary or tokens.
events_url="$endpoint&route=/v1/events"
without_installation="$(curl --silent --show-error --max-time 35 "${headers[@]}" \
  --header 'Content-Type: application/json' --data '{}' --output /dev/null \
  --write-out '%{http_code}' "$events_url")"
with_installation="$(curl --silent --show-error --max-time 35 "${headers[@]}" \
  --header 'Content-Type: application/json' --data '{}' --output /dev/null \
  --header 'X-Malysh-Authorization: Bearer AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' \
  --write-out '%{http_code}' "$events_url")"
if [[ "$without_installation" != 401 || "$with_installation" != 400 ]]; then
  echo "Candidate authorization probe expected 401/400 and got $without_installation/$with_installation" >&2
  exit 1
fi
echo "Candidate $version passed private health, configuration and authorization probes (${expected_keys:-push disabled})"

if [[ -n "$promote_version" ]]; then
  yc serverless function version set-tag "$version" --tag live --format json > /dev/null
  echo "Promoted $version to live"
fi
