#!/usr/bin/env bash
set +x
set -euo pipefail

case "${1:-}:$#" in
  :0|--schema-only:1|--schema-cloud:1|--deploy-only:1) ;;
  *)
    echo "Usage: bash Scripts/deploy-health-sandbox.sh [--schema-only|--schema-cloud|--deploy-only]" >&2
    exit 1
    ;;
esac
mode="${1:-}"

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
relay="$root/Server/PartnerPushRelay"
database_name=malysh-health-sync-sandbox
database_id=etn38td731a72knhsdh3
function_id=d4e4pesmaf6ma8kh1oct
service_account_id=ajebqfb8lo17k2tc6jqv
bucket=malysh-health-sandbox-d4e4pesmaf6ma8kh1oct

database="$(yc ydb database get "$database_id" --format json)"
if ! connection="$(jq -er --arg name "$database_name" --arg id "$database_id" '
  select(.name == $name and .id == $id) | .endpoint | strings |
  select(test("\\Agrpcs://ydb\\.serverless\\.yandexcloud\\.net:2135/\\?database=(/[a-z0-9-]+)+/" + $id + "\\z"))
' <<<"$database")"; then
  echo "Expected sandbox YDB $database_name ($database_id) with a matching serverless DSN" >&2
  exit 1
fi

package_dir="$(mktemp -d)"
schema_version=""
runtime_deployed=0
package_objects=()
cleanup() {
  local status=$?
  local object
  if [[ -n "$schema_version" ]] && ! yc serverless function version delete \
    "$schema_version" --force >/dev/null 2>&1; then
    yc serverless function version remove-tag "$schema_version" --tag schema >/dev/null 2>&1 || true
    if (( ! runtime_deployed )); then
      echo 'Schema version may still be $latest. If DDL succeeded, use --deploy-only; otherwise retry --schema-cloud while the function is private.' >&2
    fi
    echo "Could not delete schema version $schema_version. Keep the function private until yc serverless function version delete $schema_version --force succeeds." >&2
    status=1
  fi
  for object in ${package_objects[@]+"${package_objects[@]}"}; do
    if ! yc storage s3 rm "s3://$bucket/$object" >/dev/null 2>&1; then
      echo "Could not remove temporary object s3://$bucket/$object" >&2
      status=1
    fi
  done
  rm -rf "$package_dir"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

upload_package() {
  local archive="$1"
  local package_object="deploy/${package_dir##*/}/${archive##*/}"
  package_sha256="$(openssl dgst -sha256 -r "$archive" | cut -d ' ' -f 1)"
  package_objects+=("$package_object")
  yc storage s3 cp "$archive" "s3://$bucket/$package_object" >/dev/null
  package_flags=(--package-bucket-name "$bucket" --package-object-name "$package_object"
    --package-sha256 "$package_sha256")
}

apply_schema() {
  (cd "$relay" && go build -o "$package_dir/health-schema" ./cmd/health-schema)
  yc iam create-token |
    YDB_CONNECTION_STRING="$connection" "$package_dir/health-schema" "$relay/health_schema.sql"
}

if [[ "$mode" == --schema-only ]]; then
  apply_schema
  echo "Applied schema to $database_name"
  exit 0
fi

require_private_function() {
  local bindings
  bindings="$(yc serverless function list-access-bindings "$function_id" --format json)"
  if ! jq -e 'type == "array" and all(.[];
    (.subject.id | sub("^system:"; "")) as $id |
    $id != "allUsers" and $id != "allAuthenticatedUsers")' <<<"$bindings" >/dev/null; then
    echo "Schema deployment requires a private sandbox function" >&2
    exit 1
  fi
}

apply_cloud_schema() {
  (
    cd "$relay"
    CGO_ENABLED=0 GOOS=linux GOARCH=amd64 \
      go build -trimpath -ldflags '-s -w' -o "$package_dir/health-schema" ./cmd/health-schema
  )
  cp "$relay/health_schema.sql" "$package_dir/"
  cat >"$package_dir/handler.sh" <<'EOF'
#!/bin/bash
set -euo pipefail
exec ./health-schema --metadata ./health_schema.sql
EOF
  chmod +x "$package_dir/handler.sh"
  (
    cd "$package_dir"
    zip -q -9 -X schema.zip health-schema handler.sh health_schema.sql
  )

  require_private_function
  upload_package "$package_dir/schema.zip"
  schema_version="$(yc serverless function version create \
    --function-id "$function_id" --service-account-id "$service_account_id" \
    --runtime bash-2204 --entrypoint handler.sh --memory 256MB --execution-timeout 60s \
    "${package_flags[@]}" --no-logging --tags schema \
    --environment "YDB_CONNECTION_STRING=$connection" --format json | jq -er '.id')"
  require_private_function
  if ! yc serverless function invoke "$function_id" --tag schema --data '{}' 2>/dev/null |
    jq -e '.statusCode == 200 and .body == "schema applied"' >/dev/null 2>&1; then
    echo "Sandbox schema invocation failed" >&2
    exit 1
  fi
  echo "Applied schema to $database_name from the private function"
}

(
  cd "$relay"
  CGO_ENABLED=0 GOOS=linux GOARCH=amd64 \
    go build -trimpath -ldflags '-s -w' -o "$package_dir/relay" .
)
cp "$relay/handler.sh" "$package_dir/handler.sh"
chmod +x "$package_dir/handler.sh"
(
  cd "$package_dir"
  zip -q -9 -X sandbox.zip relay handler.sh
)

if ! cloudkit_token="$(yc serverless function version get-by-tag \
  --function-name malysh-partner-push-relay --tag live --format json 2>/dev/null |
  jq -er '.environment.CLOUDKIT_SANDBOX_API_TOKEN | strings | select(length > 0)' 2>/dev/null)"; then
  echo "Could not read the sandbox CloudKit token from the live relay" >&2
  exit 1
fi

upload_package "$package_dir/sandbox.zip"
runtime_package_flags=("${package_flags[@]}")
case "$mode" in
  --schema-cloud) apply_cloud_schema ;;
  --deploy-only) ;;
  *) apply_schema ;;
esac

if ! version="$(yc serverless function version create \
  --function-id "$function_id" --service-account-id "$service_account_id" \
  --runtime bash-2204 --entrypoint handler.sh --memory 256MB --execution-timeout 25s \
  "${runtime_package_flags[@]}" --no-logging \
  --environment "HEALTH_SYNC_ENV=sandbox,YDB_CONNECTION_STRING=$connection,CLOUDKIT_SANDBOX_API_TOKEN=$cloudkit_token" \
  --format json 2>/dev/null | jq -er '.id' 2>/dev/null)"; then
  echo "Could not create the health sandbox function version (diagnostics hidden to protect the token)" >&2
  exit 1
fi
runtime_deployed=1
echo "Created health sandbox function version $version"
