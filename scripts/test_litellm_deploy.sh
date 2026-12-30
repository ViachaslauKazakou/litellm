#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

mkdir -p "$TMP_DIR/bin"
cat > "$TMP_DIR/bin/ssh" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$MOCK_SSH_LOG"
while IFS= read -r line; do
  printf '%s\n' "$line" >> "$MOCK_SSH_SCRIPT"
done
MOCK
cat > "$TMP_DIR/bin/scp" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$MOCK_SCP_LOG"
MOCK
chmod +x "$TMP_DIR/bin/ssh" "$TMP_DIR/bin/scp"

export PATH="$TMP_DIR/bin:$PATH"
export MOCK_SSH_LOG="$TMP_DIR/ssh.log"
export MOCK_SSH_SCRIPT="$TMP_DIR/remote-script.sh"
export MOCK_SCP_LOG="$TMP_DIR/scp.log"
export DEPLOY_ENV_FILE=/dev/null
touch "$TMP_DIR/deploy-key"

cat > "$TMP_DIR/litellm-config.yml" <<'CONFIG'
VPS_HOST: deploy.example
SSH_USER: deploy
SECRET_KEY: must-not-be-forwarded
LITELLM_MASTER_KEY: "sk-test$master"
POSTGRES_USER: learn_user
POSTGRES_PASSWORD: "p@ss:'#$dollar"
OPENAI_API_KEY: openai-test
ANTHROPIC_API_KEY: anthropic-test
DEEPSEEK_API_KEY: deepseek-test
DASHSCOPE_API_KEY: dashscope-test
CONFIG
RUNTIME_ENV_FILE="$TMP_DIR/.env.litellm.prod"
GITHUB_OUTPUT_FILE="$TMP_DIR/github-output"
ruby "$ROOT_DIR/scripts/generate_litellm_env.rb" \
  --input "$TMP_DIR/litellm-config.yml" \
  --output "$RUNTIME_ENV_FILE" \
  --github-output "$GITHUB_OUTPUT_FILE" >/dev/null

if ! grep -Fq "LITELLM_MASTER_KEY='sk-test\$master'" "$RUNTIME_ENV_FILE" \
  || ! grep -Fq "LITELLM_DATABASE_URL='postgresql://learn_user:p%40ss%3A%27%23%24dollar@postgres:5432/litellm'" "$RUNTIME_ENV_FILE" \
  || grep -Fq 'SECRET_KEY' "$RUNTIME_ENV_FILE" \
  || grep -Fq 'sk-test' "$GITHUB_OUTPUT_FILE" \
  || ! grep -Fq 'vps_host=deploy.example' "$GITHUB_OUTPUT_FILE" \
  || [[ "$(ruby -e 'print File.stat(ARGV[0]).mode & 0777' "$RUNTIME_ENV_FILE")" != 384 ]]; then
  printf 'FAIL: generated env is not restricted, masked, or mode 0600.\n' >&2
  exit 1
fi
printf 'PASS: LITELLM_CONFIG generates restricted env and non-secret connection outputs.\n'

cat > "$TMP_DIR/non-string-secret.yml" <<'CONFIG'
VPS_HOST: deploy.example
LITELLM_MASTER_KEY: yes
POSTGRES_USER: learn_user
POSTGRES_PASSWORD: valid-password
OPENAI_API_KEY: openai-test
ANTHROPIC_API_KEY: anthropic-test
DEEPSEEK_API_KEY: deepseek-test
DASHSCOPE_API_KEY: dashscope-test
CONFIG
if ruby "$ROOT_DIR/scripts/generate_litellm_env.rb" \
  --input "$TMP_DIR/non-string-secret.yml" \
  --output "$TMP_DIR/invalid.env" >/dev/null 2>&1; then
  printf 'FAIL: a YAML boolean was silently accepted as a secret.\n' >&2
  exit 1
fi

cat > "$TMP_DIR/trailing-backslash.yml" <<'CONFIG'
VPS_HOST: deploy.example
LITELLM_MASTER_KEY: sk-test-master
POSTGRES_USER: learn_user
POSTGRES_PASSWORD: "ends\\"
OPENAI_API_KEY: openai-test
ANTHROPIC_API_KEY: anthropic-test
DEEPSEEK_API_KEY: deepseek-test
DASHSCOPE_API_KEY: dashscope-test
CONFIG
if ruby "$ROOT_DIR/scripts/generate_litellm_env.rb" \
  --input "$TMP_DIR/trailing-backslash.yml" \
  --output "$TMP_DIR/invalid.env" >/dev/null 2>&1; then
  printf 'FAIL: a secret ending with a backslash was silently changed.\n' >&2
  exit 1
fi
printf 'PASS: ambiguous YAML secrets are rejected instead of modified.\n'

# Existing legacy OAuth secrets must not enable SSO unless explicitly opted in.
cp "$TMP_DIR/litellm-config.yml" "$TMP_DIR/sso-legacy.yml"
cat >> "$TMP_DIR/sso-legacy.yml" <<'CONFIG'
GOOGLE_CLIENT_ID: google-client-fixture
GOOGLE_CLIENT_SECRET: google-secret-fixture
PROXY_ADMIN_ID: "123456789"
CONFIG
ruby "$ROOT_DIR/scripts/generate_litellm_env.rb" --input "$TMP_DIR/sso-legacy.yml" --output "$TMP_DIR/sso-off.env" >/dev/null
if grep -Eq '^(GOOGLE_CLIENT_ID|GOOGLE_CLIENT_SECRET|PROXY_ADMIN_ID|ENABLE_GOOGLE_SSO)=' "$TMP_DIR/sso-off.env"; then
  printf 'FAIL: SSO enabled without explicit opt-in.\n' >&2
  exit 1
fi
cp "$TMP_DIR/sso-legacy.yml" "$TMP_DIR/sso-enabled.yml"
printf 'ENABLE_GOOGLE_SSO: true\n' >> "$TMP_DIR/sso-enabled.yml"
ruby "$ROOT_DIR/scripts/generate_litellm_env.rb" --input "$TMP_DIR/sso-enabled.yml" --output "$TMP_DIR/sso-on.env" --github-output "$TMP_DIR/sso-outputs" >/dev/null
for key in GOOGLE_CLIENT_ID GOOGLE_CLIENT_SECRET PROXY_ADMIN_ID; do
  grep -q "^${key}=" "$TMP_DIR/sso-on.env"
done
! grep -Eq 'google-secret-fixture|ENABLE_GOOGLE_SSO' "$TMP_DIR/sso-outputs"
ruby -ryaml -e 'abort "admin-only UI not configured" unless YAML.safe_load(File.read(ARGV[0]), aliases: false).fetch("general_settings").fetch("ui_access_mode") == "admin_only"' "$ROOT_DIR/litellm-config-prod.yaml"
for key in GOOGLE_CLIENT_ID GOOGLE_CLIENT_SECRET PROXY_ADMIN_ID; do
  grep -v "^${key}:" "$TMP_DIR/sso-enabled.yml" > "$TMP_DIR/sso-incomplete.yml"
  if ruby "$ROOT_DIR/scripts/generate_litellm_env.rb" --input "$TMP_DIR/sso-incomplete.yml" --output "$TMP_DIR/sso-incomplete.env" >/dev/null 2>&1; then
    printf 'FAIL: incomplete SSO configuration accepted.\n' >&2
    exit 1
  fi
  [[ ! -e "$TMP_DIR/sso-incomplete.env" ]]
done
cp "$TMP_DIR/sso-enabled.yml" "$TMP_DIR/sso-licensed.yml"
printf 'LITELLM_LICENSE: license-fixture\n' >> "$TMP_DIR/sso-licensed.yml"
ruby "$ROOT_DIR/scripts/generate_litellm_env.rb" --input "$TMP_DIR/sso-licensed.yml" --output "$TMP_DIR/sso-licensed.env" >/dev/null
grep -Fq "LITELLM_LICENSE='license-fixture'" "$TMP_DIR/sso-licensed.env"
printf 'PASS: Google SSO opt-in, complete identity configuration, license forwarding, admin-only UI.\n'

# Exercise the exact server preflight block with a fake count, without a VPS.
awk '/^# LiteLLM v1[.]108[.]33 counts/{active=1} /^if sudo test -f "[$]CONFIG_FILE"; then/{active=0} active {print}' \
  "$ROOT_DIR/scripts/deploy_litellm.sh" > "$TMP_DIR/sso-preflight.sh"
[[ -s "$TMP_DIR/sso-preflight.sh" ]]
check_sso_preflight() (
  export ENV_UPLOAD_FILE="$1" MOCK_BILLABLE_USERS="$2"
  sudo() {
    if [[ "$1" == grep ]]; then
      command "$@"
    else
      cat >/dev/null
      printf '%s\n' "$MOCK_BILLABLE_USERS"
    fi
  }
  source "$TMP_DIR/sso-preflight.sh"
)
if check_sso_preflight "$TMP_DIR/sso-on.env" 13 >/dev/null 2>&1; then
  printf 'FAIL: unlicensed SSO accepted above 5 users.\n' >&2
  exit 1
fi
check_sso_preflight "$TMP_DIR/sso-on.env" 5
check_sso_preflight "$TMP_DIR/sso-off.env" 13
check_sso_preflight "$TMP_DIR/sso-licensed.env" 13
if check_sso_preflight "$TMP_DIR/sso-on.env" invalid >/dev/null 2>&1; then
  printf 'FAIL: SSO accepted when user count could not be verified.\n' >&2
  exit 1
fi
printf 'PASS: SSO deployment preflight rejects unlicensed seats or invalid count before replacement.\n'

# Active model refs must be available to the allowlisted runtime env, not just
# present somewhere in the full app configuration. Future Gemini is optional.
cat > "$TMP_DIR/model-env-ref.yaml" <<'CONFIG'
model_list:
  - model_name: future-model
    litellm_params:
      model: gemini/future-model
      api_key: os.environ/GEMINI_API_KEY
CONFIG
if ruby "$ROOT_DIR/scripts/generate_litellm_env.rb" \
  --input "$TMP_DIR/litellm-config.yml" \
  --model-config "$TMP_DIR/model-env-ref.yaml" \
  --output "$TMP_DIR/missing-provider.env" >/dev/null 2>&1; then
  printf 'FAIL: missing active provider key was accepted.\n' >&2
  exit 1
fi
[[ ! -e "$TMP_DIR/missing-provider.env" ]] || { printf 'FAIL: incomplete runtime env was written.\n' >&2; exit 1; }
cp "$TMP_DIR/litellm-config.yml" "$TMP_DIR/optional-provider.yml"
printf 'GEMINI_API_KEY: gemini-test\n' >> "$TMP_DIR/optional-provider.yml"
ruby "$ROOT_DIR/scripts/generate_litellm_env.rb" \
  --input "$TMP_DIR/optional-provider.yml" \
  --model-config "$TMP_DIR/model-env-ref.yaml" \
  --output "$TMP_DIR/optional-provider.env" >/dev/null
grep -Fq "GEMINI_API_KEY='gemini-test'" "$TMP_DIR/optional-provider.env"
printf 'PASS: active provider refs validated before env output; optional Gemini supported.\n'

cat > "$TMP_DIR/compose.yml" <<'COMPOSE'
services:
  test:
    image: python:3.12-bookworm
    env_file:
      - .env.litellm.prod
    environment:
      DATABASE_URL: "${LITELLM_DATABASE_URL:?missing}"
COMPOSE
docker compose --project-name litellm-env-test \
  --file "$TMP_DIR/compose.yml" \
  --env-file "$RUNTIME_ENV_FILE" \
  config --format json > "$TMP_DIR/compose-config.json"
ruby -rjson - "$TMP_DIR/compose-config.json" <<'RUBY'
  env = JSON.parse(File.read(ARGV.fetch(0))).fetch("services").fetch("test").fetch("environment")
  abort "database URL was not encoded" unless env["DATABASE_URL"] == "postgresql://learn_user:p%40ss%3A%27%23%24dollar@postgres:5432/litellm"
  abort "non-LiteLLM secret leaked into env" if env.key?("SECRET_KEY")
RUBY
docker compose --project-name litellm-env-test \
  --file "$TMP_DIR/compose.yml" \
  --env-file "$RUNTIME_ENV_FILE" \
  run --rm --no-deps --entrypoint python test -c \
  'import os; assert os.environ["LITELLM_MASTER_KEY"] == "sk-test$master"; assert os.environ["POSTGRES_PASSWORD"] == "p@ss:" + chr(39) + "#$dollar"'
cp "$ROOT_DIR/docker-compose.litellm-prod.yml" "$TMP_DIR/docker-compose.litellm-prod.yml"
docker compose --project-name litellm-prod-config-test \
  --file "$TMP_DIR/docker-compose.litellm-prod.yml" \
  --env-file "$RUNTIME_ENV_FILE" \
  config --quiet
docker compose --project-name litellm-env-test \
  --file "$TMP_DIR/compose.yml" \
  --env-file "$RUNTIME_ENV_FILE" \
  down --remove-orphans >/dev/null
printf 'PASS: Docker Compose preserves special characters and gets the generated DB URL.\n'

if VPS_HOST=mock.invalid VPS_SSH_PORT=65536 \
  bash "$ROOT_DIR/scripts/deploy_litellm.sh" --ssh-key "$TMP_DIR/deploy-key" \
  >/dev/null 2>&1; then
  printf 'FAIL: invalid SSH port was accepted.\n' >&2
  exit 1
fi
if [[ -s "$MOCK_SSH_LOG" || -s "$MOCK_SCP_LOG" ]]; then
  printf 'FAIL: an invalid SSH port reached ssh/scp.\n' >&2
  exit 1
fi
printf 'PASS: invalid SSH port is rejected before connecting.\n'

printf 'model_list: [\n' > "$TMP_DIR/invalid-litellm-config.yaml"
if bash "$ROOT_DIR/scripts/deploy_litellm.sh" \
  --host mock.invalid --user deploy --port 22 \
  --ssh-key "$TMP_DIR/deploy-key" \
  --config "$TMP_DIR/invalid-litellm-config.yaml" \
  --env-file "$RUNTIME_ENV_FILE" >/dev/null 2>&1; then
  printf 'FAIL: malformed LiteLLM YAML was accepted.\n' >&2
  exit 1
fi
if [[ -s "$MOCK_SSH_LOG" || -s "$MOCK_SCP_LOG" ]]; then
  printf 'FAIL: malformed LiteLLM YAML reached ssh/scp.\n' >&2
  exit 1
fi
printf 'PASS: malformed LiteLLM YAML is rejected before SSH/SCP.\n'

# Disallow the application source directory that LearnService releases clean.
if bash "$ROOT_DIR/scripts/deploy_litellm.sh" \
  --host mock.invalid --user deploy --port 22 \
  --ssh-key "$TMP_DIR/deploy-key" --remote-dir /opt/learn-service \
  --env-file "$RUNTIME_ENV_FILE" >/dev/null 2>&1; then
  printf 'FAIL: deploy accepted the shared LearnService source directory.\n' >&2
  exit 1
fi
if [[ -s "$MOCK_SSH_LOG" || -s "$MOCK_SCP_LOG" ]]; then
  printf 'FAIL: unsafe remote directory reached SSH/SCP.\n' >&2
  exit 1
fi
printf 'PASS: unsafe shared remote directory rejected before SSH/SCP.\n'

# CI passes a file containing already trusted host keys. The mocked commands
# verify that both SSH and SCP honor that pin and never TOFU.
export VPS_SSH_KNOWN_HOSTS_FILE="$TMP_DIR/known_hosts"
if bash "$ROOT_DIR/scripts/deploy_litellm.sh" \
  --host mock.invalid --user deploy --port 22 \
  --ssh-key "$TMP_DIR/deploy-key" --remote-dir /opt/litellm \
  --env-file "$RUNTIME_ENV_FILE" >/dev/null 2>&1; then
  printf 'FAIL: missing host pin was accepted.\n' >&2
  exit 1
fi
[[ ! -s "$MOCK_SSH_LOG" && ! -s "$MOCK_SCP_LOG" ]] || { printf 'FAIL: missing pin reached SSH/SCP.\n' >&2; exit 1; }
printf 'mock.invalid ssh-ed25519 fixture-only\n' > "$VPS_SSH_KNOWN_HOSTS_FILE"
printf 'PASS: missing host pin rejected before SSH/SCP.\n'

: > "$MOCK_SSH_LOG"
: > "$MOCK_SSH_SCRIPT"
: > "$MOCK_SCP_LOG"
bash "$ROOT_DIR/scripts/deploy_litellm.sh" \
  --host mock.invalid \
  --user deploy \
  --port 22 \
  --ssh-key "$TMP_DIR/deploy-key" \
  --remote-dir /opt/litellm \
  --env-file "$RUNTIME_ENV_FILE" >/dev/null

if [[ "$(wc -l < "$MOCK_SCP_LOG" | tr -d ' ')" != 3 ]] \
  || ! grep -Fq "$ROOT_DIR/litellm-config-prod.yaml" "$MOCK_SCP_LOG" \
  || ! grep -Fq "$ROOT_DIR/docker-compose.litellm-prod.yml" "$MOCK_SCP_LOG" \
  || ! grep -Fq "$RUNTIME_ENV_FILE" "$MOCK_SCP_LOG"; then
  printf 'FAIL: deploy did not upload config, Compose, and generated runtime env.\n' >&2
  exit 1
fi
if ! grep -Fq 'compose config --quiet' "$MOCK_SSH_SCRIPT" \
  || ! grep -Fq 'compose up -d --no-deps --force-recreate litellm' "$MOCK_SSH_SCRIPT" \
  || ! grep -Fq 'restoring previous LiteLLM files' "$MOCK_SSH_SCRIPT" \
  || ! grep -Fq '.env.litellm.prod' "$MOCK_SSH_SCRIPT" \
  || ! grep -Fq 'install -m 0600' "$MOCK_SSH_SCRIPT" \
  || ! grep -Fq 'sudo docker rm -f learn_litellm_prod' "$MOCK_SSH_SCRIPT" \
  || grep -Fq 'docker-compose.vps.prod.yml' "$MOCK_SSH_SCRIPT"; then
  printf 'FAIL: remote deploy is not validated, scoped, and rollback-capable.\n' >&2
  exit 1
fi
bash -n "$MOCK_SSH_SCRIPT"
if ! grep -Fq 'StrictHostKeyChecking=yes' "$MOCK_SSH_LOG" \
  || ! grep -Fq 'StrictHostKeyChecking=yes' "$MOCK_SCP_LOG" \
  || ! grep -Fq "UserKnownHostsFile=$VPS_SSH_KNOWN_HOSTS_FILE" "$MOCK_SSH_LOG" \
  || ! grep -Fq "UserKnownHostsFile=$VPS_SSH_KNOWN_HOSTS_FILE" "$MOCK_SCP_LOG" \
  || ! grep -Fq 'existing LiteLLM requires a complete rollback bundle' "$MOCK_SSH_SCRIPT"; then
  printf 'FAIL: host pin / rollback precondition lost.\n' >&2
  exit 1
fi
printf 'PASS: pinned SSH/SCP and existing-container rollback precondition.\n'
printf 'PASS: deploy uploads config+Compose+env and scopes update to LiteLLM.\n'

: > "$MOCK_SSH_LOG"
: > "$MOCK_SSH_SCRIPT"
: > "$MOCK_SCP_LOG"
make -C "$ROOT_DIR" vps-deploy \
  LITELLM_CONFIG_FILE="$TMP_DIR/litellm-config.yml" \
  LITELLM_ENV_FILE="$TMP_DIR/.env.litellm.prod" \
  VPS_SSH_KEY="$TMP_DIR/deploy-key" \
  VPS_PORT=2222 \
  LITELLM_REMOTE_DIR=/opt/litellm >/dev/null

if [[ "$(wc -l < "$MOCK_SCP_LOG" | tr -d ' ')" != 3 ]] \
  || ! grep -Fq 'deploy@deploy.example' "$MOCK_SSH_LOG" \
  || ! grep -Fq -- '-p 2222' "$MOCK_SSH_LOG" \
  || ! grep -Fq "$TMP_DIR/.env.litellm.prod" "$MOCK_SCP_LOG" \
  || [[ "$(ruby -e 'print File.stat(ARGV[0]).mode & 0777' "$TMP_DIR/.env.litellm.prod")" != 384 ]]; then
  printf 'FAIL: make vps-deploy did not generate a private env and deploy to YAML host/user.\n' >&2
  exit 1
fi
printf 'PASS: make vps-deploy generates env and deploys to YAML host/user.\n'

COMPOSE_FILE="$ROOT_DIR/docker-compose.litellm-prod.yml"
if ! grep -Fq 'PGHOST: postgres' "$COMPOSE_FILE" \
  || ! grep -Fq 'name: learn_service_prod_network' "$COMPOSE_FILE" \
  || ! grep -Fq 'external: true' "$COMPOSE_FILE" \
  || ! grep -Fq '.env.litellm.prod' "$COMPOSE_FILE" \
  || ! grep -Fq 'LITELLM_DATABASE_URL' "$COMPOSE_FILE" \
  || ! grep -Fq '\gexec' "$COMPOSE_FILE" \
  || grep -Eq '^  postgres:' "$COMPOSE_FILE"; then
  printf 'FAIL: production Compose must use the shared network and PostgreSQL.\n' >&2
  exit 1
fi
printf 'PASS: production Compose uses existing network/Postgres, not a new DB.\n'
