#!/bin/zsh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Adam Royal

set -euo pipefail
zmodload zsh/system
zmodload -F zsh/stat b:zstat

# :P resolves symlinks before '..', just like opening the path.
readonly SCRIPT_PATH="${0:P}"
readonly SCRIPT_NAME="${0:t}"
readonly DEFAULT_GLOBAL_ENV_FILE="${HOME}/.config/gh-pass/config.env"
readonly TRUST_DIR="${HOME}/.config/gh-pass/trusted"

typeset -a LOADED_ENV_FILES
typeset -A EFFECTIVE_ENV EFFECTIVE_SOURCE
typeset -i GIT_CREDENTIAL_GET=0

die() {
  print -ru2 -- "${SCRIPT_NAME}: $*"
  # A nonzero helper status alone still lets Git try another account.
  if (( GIT_CREDENTIAL_GET )); then
    print -r -- $'quit=true\n'
  fi
  exit 1
}

trim() {
  local value="$1"
  value="${value#"${value%%[![:space:]]*}"}"
  REPLY="${value%"${value##*[![:space:]]}"}"
}

# Use one slot per credential family, even across different file and shell names.
record_value() {
  local key="$1" value="$2" source="$3"
  case "$key" in
    GH_PASS_TOKEN_REF|GITHUB_TOKEN) key=GH_TOKEN ;;
    GH_PASS_ENTERPRISE_TOKEN_REF|GITHUB_ENTERPRISE_TOKEN) key=GH_ENTERPRISE_TOKEN ;;
    GH_PASS_HOST) key=GH_HOST ;;
    GH_PASS_REPO) key=GH_REPO ;;
  esac
  EFFECTIVE_ENV[$key]="$value"
  EFFECTIVE_SOURCE[$key]="$source"
}

# Read once. Hash and parse these exact bytes, including any final newline.
# sysread distinguishes EOF (5) from an I/O failure. Never read helper stdin.
read_config() {
  local file="$1" scope="$2" flags=cloexec,nonblock fd chunk
  local -A info
  [[ -f "$file" && -r "$file" ]] || die "missing or unreadable config file: $file"
  if [[ "$scope" == directory ]]; then
    flags+=,nofollow
    [[ ! -L "$file" ]] || die "directory config must not be a symlink: $file"
  fi
  sysopen -r -o "$flags" -u fd "$file" || die "cannot open $file"
  zstat -H info -f "$fd" || die "cannot inspect $file"
  (( (info[mode] & 8#170000) == 8#100000 )) || die "expected a regular file: $file"

  REPLY=""
  while true; do
    if sysread -i "$fd" chunk; then
      REPLY+="$chunk"
    else
      (( $? == 5 )) || die "cannot read $file"
      break
    fi
  done
  exec {fd}<&-
  [[ "$REPLY" != *$'\0'* ]] || die "invalid NUL byte in $file"
}

parse_config() {
  local file="$1" scope="$2" contents="$3"
  local line key value quote
  local -i lineno=0
  for line in "${(@f)contents}"; do
    (( ++lineno ))
    trim "$line"
    line="$REPLY"
    [[ -z "$line" || "$line" == \#* ]] && continue
    if [[ "$line" == export[[:space:]]* ]]; then
      trim "${line#export}"
      line="$REPLY"
    fi

    [[ "$line" =~ '^([A-Za-z_][A-Za-z0-9_]*)=(.*)$' ]] ||
      die "expected KEY=VALUE in $file:$lineno"
    key="${match[1]}"
    trim "${match[2]}"
    value="$REPLY"
    quote="${value[1]}"
    if [[ "$quote" == '"' || "$quote" == "'" ]]; then
      [[ ${#value} -ge 2 && "${value[-1]}" == "$quote" ]] ||
        die "unclosed quote in $file:$lineno"
      value="${value[2,-2]}"
    fi

    case "$key" in
      GH_TOKEN|GITHUB_TOKEN|GH_ENTERPRISE_TOKEN|GITHUB_ENTERPRISE_TOKEN|\
      GH_PASS_TOKEN_REF|GH_PASS_ENTERPRISE_TOKEN_REF)
        [[ -n "$value" ]] || die "empty credential in $file:$lineno" ;;
      GH_HOST|GH_REPO|GH_PASS_HOST|GH_PASS_REPO) ;;
      GH_PASS_*|GH_PATH)
        die "$key cannot be set in $file:$lineno" ;;
      GH_*|GITHUB_*)
        [[ "$scope" != directory ]] || die "$key is not allowed in $file:$lineno" ;;
      *) continue ;;
    esac
    record_value "$key" "$value" "$file:$lineno"
  done
}

# A private record per physical path. Only SHA-256 digests are persisted.
sha256() {
  local result
  result="$(print -rn -- "$1" | /usr/bin/openssl dgst -sha256 -r)" ||
    die "cannot calculate config fingerprint"
  REPLY="${result%% *}"
  [[ ${#REPLY} -eq 64 && "$REPLY" != *[^0-9a-f]* ]] ||
    die "invalid config fingerprint"
}

check_trust_storage() {
  local record="$1" item
  local -A info
  for item in "$TRUST_DIR" "$record"; do
    [[ -e "$item" || -L "$item" ]] || continue
    [[ ! -L "$item" && -O "$item" ]] || die "unsafe trust storage: $item"
    zstat -H info "$item" || die "cannot inspect $item"
    (( !(info[mode] & 8#022) )) || die "trust storage writable by others: $item"
    if [[ "$item" == "$record" ]]; then
      [[ -f "$item" && $info[nlink] -eq 1 ]] || die "invalid trust record: $item"
    else
      [[ -d "$item" ]] || die "expected trust directory: $item"
    fi
  done
}

directory_config() {
  local action="$1" file="$2" record contents digest
  local hint="Review $file and run ${(q)SCRIPT_PATH} --gh-pass-trust ${(q)file:h}"
  sha256 "$file"
  record="$TRUST_DIR/$REPLY"
  check_trust_storage "$record"

  case "$action" in
    untrust)
      /bin/rm -f -- "$record" || die "cannot revoke trust for $file"
      print -r -- "Revoked trust for $file"
      return ;;
    load)
      [[ -f "$record" ]] || die "Untrusted directory config. $hint" ;;
  esac

  read_config "$file" directory
  contents="$REPLY"
  sha256 "$contents"
  digest="$REPLY"
  if [[ "$action" == load ]]; then
    [[ "$(<"$record")" == "$digest" ]] || die "Directory config changed. $hint"
  fi
  parse_config "$file" directory "$contents"
  if [[ "$action" == trust ]]; then
    umask 077
    /bin/mkdir -p -- "$TRUST_DIR" || die "cannot create $TRUST_DIR"
    print -r -- "$digest" >| "$record" || die "cannot record trust for $file"
    print -r -- "Trusted $file"
  else
    LOADED_ENV_FILES+=("$file")
  fi
}

load_user_config() {
  local file="$1"
  read_config "$file" user
  parse_config "$file" user "$REPLY"
  LOADED_ENV_FILES+=("$file")
}

# An optional file may be absent. Inaccessible or invalid paths are errors.
config_exists() {
  local -i ERRNO=0
  [[ -e "$1" || -L "$1" ]] && return 0
  [[ "$errnos[ERRNO]" == ENOENT ]] || die "cannot inspect $1"
  return 1
}

load_configs() {
  local dir="${PWD:P}" file
  local -a files=()

  if (( ${+GH_PASS_GLOBAL_ENV_FILE} )); then
    load_user_config "$GH_PASS_GLOBAL_ENV_FILE"
  elif config_exists "$DEFAULT_GLOBAL_ENV_FILE"; then
    load_user_config "$DEFAULT_GLOBAL_ENV_FILE"
  fi

  # Keep discovery and loading in the main shell so errors are fatal.
  while true; do
    file="${dir%/}/.gh-pass.env"
    if config_exists "$file"; then
      files=("$file" "${files[@]}")
    fi
    [[ "$dir" != / ]] || break
    dir="${dir:h}"
  done
  for file in "${files[@]}"; do
    directory_config load "$file"
  done

  if (( ${+GH_PASS_ENV_FILE} )); then
    load_user_config "$GH_PASS_ENV_FILE"
  fi
}

apply_env_overrides() {
  local key
  # Additional settings in user-specified files (for example GH_PAGER)
  # yield to their shell equivalents, including explicitly empty values.
  for key in "${(@k)EFFECTIVE_ENV}"; do
    case "$key" in
      GH_TOKEN|GH_ENTERPRISE_TOKEN|GH_HOST|GH_REPO) continue ;;
    esac
    if (( ${+parameters[$key]} )); then
      record_value "$key" "${(P)key}" "environment:$key"
    fi
  done

  # Low to high priority, matching gh's preference within each token family.
  for key in GITHUB_TOKEN GITHUB_ENTERPRISE_TOKEN GH_TOKEN GH_ENTERPRISE_TOKEN GH_HOST GH_REPO \
             GH_PASS_TOKEN_REF GH_PASS_ENTERPRISE_TOKEN_REF GH_PASS_HOST GH_PASS_REPO; do
    if [[ -n "${(P)key:-}" ]]; then
      record_value "$key" "${(P)key}" "environment:$key"
    fi
  done
}

is_external_executable() {
  [[ -f "$1" && -x "$1" && ! "$1" -ef "$SCRIPT_PATH" ]]
}

resolve_gh_bin() {
  local dir candidate
  if (( ${+GH_PASS_GH_BIN} )); then
    is_external_executable "$GH_PASS_GH_BIN" || die "invalid GH_PASS_GH_BIN: $GH_PASS_GH_BIN"
    REPLY="${GH_PASS_GH_BIN:P}"
    return
  fi

  for dir in "${path[@]}" /opt/homebrew/bin /usr/local/bin /usr/bin; do
    candidate="${dir:-.}/gh"
    if is_external_executable "$candidate"; then
      REPLY="${candidate:P}"
      return
    fi
  done
  die "could not find the real gh executable. Set GH_PASS_GH_BIN to its full path"
}

requires_pass_cli() {
  local value
  for value in "${(@v)EFFECTIVE_ENV}"; do
    [[ "$value" == pass://* ]] && return 0
  done
  return 1
}

print_usage() {
  cat <<EOF
${SCRIPT_NAME} wraps GitHub CLI with Proton Pass secret references.

Usage:
  ${SCRIPT_NAME} [gh arguments...]
  ${SCRIPT_NAME} --gh-pass-git-credential [git credential helper args...]
  ${SCRIPT_NAME} --gh-pass-trust [directory]
  ${SCRIPT_NAME} --gh-pass-untrust [directory]
  ${SCRIPT_NAME} --gh-pass-doctor
  ${SCRIPT_NAME} --gh-pass-print-example-config
  ${SCRIPT_NAME} --gh-pass-print-gitconfig
  ${SCRIPT_NAME} --gh-pass-help

Config precedence (lowest to highest):
  ${DEFAULT_GLOBAL_ENV_FILE} or GH_PASS_GLOBAL_ENV_FILE
  Approved .gh-pass.env files from the filesystem root to the current directory
  GH_PASS_ENV_FILE, if set
  GITHUB_* then GH_* shell credentials, GH_HOST and GH_REPO
  GH_PASS_TOKEN_REF, GH_PASS_ENTERPRISE_TOKEN_REF, GH_PASS_HOST and GH_PASS_REPO

Review each directory file before trusting it. Changing it requires fresh approval.
GH_PASS_GH_BIN selects the real gh executable.
GH_PASS_MASK_OUTPUT=1 keeps Proton Pass masking enabled. Leave it unset for Git.
EOF
}

print_example_config() {
  cat <<'EOF'
# ~/.config/gh-pass/config.env
GH_TOKEN=pass://Personal/GitHub/token
GH_HOST=github.com

# For GitHub Enterprise Server, use:
# GH_HOST=github.example.com
# GH_ENTERPRISE_TOKEN=pass://Work/GitHub Enterprise/token
EOF
}

print_gitconfig_example() {
  # The shell parses the helper after Git has unquoted the config value.
  local quoted="${(qq)SCRIPT_PATH}"
  quoted="${quoted//\\/\\\\}"
  quoted="${quoted//\"/\\\"}"
  quoted="${quoted//$'\n'/\\n}"
  cat <<EOF
[credential "https://github.com"]
        helper =
        helper = "!${quoted} --gh-pass-git-credential"

# For GitHub Enterprise Server, scope the section to your host:
# [credential "https://github.example.com"]
#         helper =
#         helper = "!${quoted} --gh-pass-git-credential"
EOF
}

print_doctor() {
  local gh_bin="$1" pass_cli_bin="$2" key value
  print -r -- "gh binary: $gh_bin"
  if [[ -n "$pass_cli_bin" ]]; then
    print -r -- "execution mode: pass-cli"
    print -r -- "pass-cli binary: $pass_cli_bin"
    if [[ "${GH_PASS_MASK_OUTPUT:-0}" == 1 ]]; then
      print -r -- "masking: enabled"
    else
      print -r -- "masking: disabled (default)"
    fi
  else
    print -r -- "execution mode: direct gh"
    print -r -- "pass-cli binary: not required"
  fi

  if (( ${#LOADED_ENV_FILES[@]} )); then
    print -r -- "loaded env files:"
    print -rl -- "${(@)LOADED_ENV_FILES/#/  }"
  else
    print -r -- "loaded env files: none"
  fi
  print -r -- "effective values:"
  for key in "${(@ok)EFFECTIVE_ENV}"; do
    value="${EFFECTIVE_ENV[$key]}"
    case "$key" in
      GH_HOST|GH_REPO|GH_PATH) ;;
      *) [[ "$value" == pass://* ]] || value="<redacted>" ;;
    esac
    print -r -- "  $key=$value [${EFFECTIVE_SOURCE[$key]}]"
  done
}

main() {
  local dir gh_bin pass_cli_bin="" key
  local -a pass_cli_args=(run)
  case "${1:-}" in
    --gh-pass-help) print_usage; return ;;
    --gh-pass-print-example-config) print_example_config; return ;;
    --gh-pass-print-gitconfig) print_gitconfig_example; return ;;
    --gh-pass-trust|--gh-pass-untrust)
      (( $# <= 2 )) || die "usage: $SCRIPT_NAME $1 [directory]"
      dir="${2-$PWD}"
      [[ -d "$dir" ]] || die "not a directory: $dir"
      dir="${dir:P}"
      directory_config "${1#--gh-pass-}" "${dir%/}/.gh-pass.env"
      return ;;
    --gh-pass-git-credential)
      shift
      if [[ "${1:-}" == get ]]; then
        GIT_CREDENTIAL_GET=1
      fi
      set -- auth git-credential "$@" ;;
  esac

  load_configs
  apply_env_overrides
  resolve_gh_bin
  gh_bin="$REPLY"
  record_value GH_PATH "$gh_bin" wrapper

  if requires_pass_cli; then
    pass_cli_bin="$(whence -p pass-cli)" ||
      die "pass-cli is required when using Proton Pass secret references"
    is_external_executable "$pass_cli_bin" || die "invalid pass-cli executable: $pass_cli_bin"
    if [[ "${GH_PASS_MASK_OUTPUT:-0}" != 1 ]]; then
      pass_cli_args+=(--no-masking)
    fi
  fi
  if [[ "${1:-}" == --gh-pass-doctor ]]; then
    print_doctor "$gh_bin" "$pass_cli_bin"
    return
  fi

  # pass-cli scans the inherited environment. Discard superseded aliases,
  # then export winners directly without an env file or secrets in argv.
  unset GITHUB_TOKEN GITHUB_ENTERPRISE_TOKEN GH_PASS_TOKEN_REF GH_PASS_ENTERPRISE_TOKEN_REF
  unset GH_PASS_HOST GH_PASS_REPO
  for key in "${(@k)EFFECTIVE_ENV}"; do
    export "$key=${EFFECTIVE_ENV[$key]}"
  done
  if [[ -n "$pass_cli_bin" ]]; then
    exec "$pass_cli_bin" "${pass_cli_args[@]}" -- "$gh_bin" "$@"
  fi
  exec "$gh_bin" "$@"
}

main "$@"
