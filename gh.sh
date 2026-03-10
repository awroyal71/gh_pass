#!/bin/zsh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Adam Royal

set -euo pipefail

readonly SCRIPT_PATH="${0:A}"
readonly SCRIPT_NAME="${0:t}"
readonly DEFAULT_GLOBAL_ENV_FILE="${HOME}/.config/gh-pass/config.env"

typeset -a LOADED_ENV_FILES
typeset -a EXEC_ENV_ARGS
typeset -A EFFECTIVE_ENV
typeset -A EFFECTIVE_SOURCE
typeset -A DIRECT_ENV
typeset -A DIRECT_SOURCE

die() {
  print -u2 -- "${SCRIPT_NAME}: $*"
  exit 1
}

trim() {
  local value="${1-}"
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  print -r -- "$value"
}

is_sensitive_key() {
  case "$1" in
    GH_TOKEN|GITHUB_TOKEN|GH_ENTERPRISE_TOKEN|GITHUB_ENTERPRISE_TOKEN)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

is_supported_key() {
  case "$1" in
    GH_*|GITHUB_*)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

normalize_key() {
  case "$1" in
    GH_PASS_TOKEN_REF)
      print -r -- "GH_TOKEN"
      ;;
    GH_PASS_ENTERPRISE_TOKEN_REF)
      print -r -- "GH_ENTERPRISE_TOKEN"
      ;;
    GH_PASS_HOST)
      print -r -- "GH_HOST"
      ;;
    GH_PASS_REPO)
      print -r -- "GH_REPO"
      ;;
    *)
      print -r -- "$1"
      ;;
  esac
}

record_value() {
  local key="$1"
  local value="$2"
  local source="$3"

  if is_sensitive_key "$key" && [[ "$value" != pass://* ]]; then
    DIRECT_ENV[$key]="$value"
    DIRECT_SOURCE[$key]="$source"
    unset "EFFECTIVE_ENV[$key]" 2>/dev/null || true
    unset "EFFECTIVE_SOURCE[$key]" 2>/dev/null || true
    return
  fi

  EFFECTIVE_ENV[$key]="$value"
  EFFECTIVE_SOURCE[$key]="$source"
  unset "DIRECT_ENV[$key]" 2>/dev/null || true
  unset "DIRECT_SOURCE[$key]" 2>/dev/null || true
}

load_env_file() {
  local file="$1"
  local line
  local key
  local value
  local first_char
  local last_char
  local lineno=0

  [[ -f "$file" ]] || die "missing env file: $file"

  while IFS= read -r line || [[ -n "$line" ]]; do
    (( lineno += 1 ))
    line="${line%$'\r'}"
    line="$(trim "$line")"

    if [[ -z "$line" ]]; then
      continue
    fi

    if [[ "${line[1]}" == "#" ]]; then
      continue
    fi

    if [[ "$line" == export\ * ]]; then
      line="$(trim "${line#export }")"
    fi

    if ! [[ "$line" =~ '^([A-Za-z_][A-Za-z0-9_]*)=(.*)$' ]]; then
      die "invalid entry in $file:$lineno; expected KEY=VALUE"
    fi

    key="$(normalize_key "${match[1]}")"
    value="$(trim "${match[2]}")"

    if ! is_supported_key "$key"; then
      continue
    fi

    if (( ${#value} >= 2 )); then
      first_char="${value[1]}"
      last_char="${value[-1]}"
      if [[ "$first_char" == '"' && "$last_char" == '"' ]]; then
        value="${value[2,-2]}"
      elif [[ "$first_char" == "'" && "$last_char" == "'" ]]; then
        value="${value[2,-2]}"
      fi
    fi

    record_value "$key" "$value" "$file:$lineno"
  done < "$file"

  LOADED_ENV_FILES+=("$file")
}

collect_env_files() {
  local dir="$PWD"
  local parent_dir
  local candidate
  local -a files
  local -a ancestor_files
  local global_env_file="${GH_PASS_GLOBAL_ENV_FILE:-$DEFAULT_GLOBAL_ENV_FILE}"

  files=()
  ancestor_files=()

  if [[ -f "$global_env_file" ]]; then
    files+=("$global_env_file")
  fi

  while true; do
    candidate="${dir}/.gh-pass.env"
    if [[ -f "$candidate" ]]; then
      ancestor_files=("$candidate" "${ancestor_files[@]}")
    fi

    parent_dir="${dir:h}"
    if [[ "$parent_dir" == "$dir" ]]; then
      break
    fi
    dir="$parent_dir"
  done

  files+=("${ancestor_files[@]}")

  if [[ -n "${GH_PASS_ENV_FILE:-}" ]]; then
    if [[ ! -f "$GH_PASS_ENV_FILE" ]]; then
      die "GH_PASS_ENV_FILE does not exist: $GH_PASS_ENV_FILE"
    fi
    files+=("$GH_PASS_ENV_FILE")
  fi

  if (( ${#files[@]} > 0 )); then
    print -r -l -- "${files[@]}"
  fi
}

apply_env_overrides() {
  if [[ -n "${GITHUB_TOKEN:-}" ]]; then
    record_value "GITHUB_TOKEN" "$GITHUB_TOKEN" "environment:GITHUB_TOKEN"
  fi

  if [[ -n "${GITHUB_ENTERPRISE_TOKEN:-}" ]]; then
    record_value "GITHUB_ENTERPRISE_TOKEN" "$GITHUB_ENTERPRISE_TOKEN" "environment:GITHUB_ENTERPRISE_TOKEN"
  fi

  if [[ -n "${GH_TOKEN:-}" ]]; then
    record_value "GH_TOKEN" "$GH_TOKEN" "environment:GH_TOKEN"
  fi

  if [[ -n "${GH_ENTERPRISE_TOKEN:-}" ]]; then
    record_value "GH_ENTERPRISE_TOKEN" "$GH_ENTERPRISE_TOKEN" "environment:GH_ENTERPRISE_TOKEN"
  fi

  if [[ -n "${GH_HOST:-}" ]]; then
    record_value "GH_HOST" "$GH_HOST" "environment:GH_HOST"
  fi

  if [[ -n "${GH_REPO:-}" ]]; then
    record_value "GH_REPO" "$GH_REPO" "environment:GH_REPO"
  fi

  if [[ -n "${GH_PASS_TOKEN_REF:-}" ]]; then
    record_value "GH_TOKEN" "$GH_PASS_TOKEN_REF" "environment:GH_PASS_TOKEN_REF"
  fi

  if [[ -n "${GH_PASS_ENTERPRISE_TOKEN_REF:-}" ]]; then
    record_value "GH_ENTERPRISE_TOKEN" "$GH_PASS_ENTERPRISE_TOKEN_REF" "environment:GH_PASS_ENTERPRISE_TOKEN_REF"
  fi

  if [[ -n "${GH_PASS_HOST:-}" ]]; then
    record_value "GH_HOST" "$GH_PASS_HOST" "environment:GH_PASS_HOST"
  fi

  if [[ -n "${GH_PASS_REPO:-}" ]]; then
    record_value "GH_REPO" "$GH_PASS_REPO" "environment:GH_PASS_REPO"
  fi
}

resolve_gh_bin() {
  local candidate
  local fallback

  if [[ -n "${GH_PASS_GH_BIN:-}" ]]; then
    candidate="$GH_PASS_GH_BIN"
  else
    candidate="$(whence -p gh 2>/dev/null || true)"
  fi

  if [[ -n "$candidate" && -x "$candidate" && "$candidate" != "$SCRIPT_PATH" ]]; then
    print -r -- "$candidate"
    return 0
  fi

  for fallback in /opt/homebrew/bin/gh /usr/local/bin/gh /usr/bin/gh; do
    if [[ -x "$fallback" && "$fallback" != "$SCRIPT_PATH" ]]; then
      print -r -- "$fallback"
      return 0
    fi
  done

  die "could not find the real gh executable; set GH_PASS_GH_BIN to its full path"
}

resolve_pass_cli_bin() {
  local candidate
  candidate="$(whence -p pass-cli 2>/dev/null || true)"
  if [[ -z "$candidate" || ! -x "$candidate" ]]; then
    die "pass-cli is required when using Proton Pass secret references"
  fi
  print -r -- "$candidate"
}

requires_pass_cli() {
  local key
  for key in ${(k)EFFECTIVE_ENV}; do
    if [[ "${EFFECTIVE_ENV[$key]}" == pass://* ]]; then
      return 0
    fi
  done
  return 1
}

quote_env_value() {
  local value="$1"
  value="${value//\\/\\\\}"
  value="${value//$'\n'/\\n}"
  value="${value//\"/\\\"}"
  print -r -- "\"$value\""
}

write_runtime_env_file() {
  local key
  local runtime_env_file

  runtime_env_file="$(mktemp "${TMPDIR:-/tmp}/gh-pass.XXXXXX")" || die "failed to create a temporary env file"
  chmod 600 "$runtime_env_file" 2>/dev/null || true

  {
    for key in ${(ok)EFFECTIVE_ENV}; do
      printf '%s=%s\n' "$key" "$(quote_env_value "${EFFECTIVE_ENV[$key]}")"
    done
  } > "$runtime_env_file"

  print -r -- "$runtime_env_file"
}

build_exec_env_args() {
  local gh_bin="$1"
  local include_effective_env="$2"
  local key

  EXEC_ENV_ARGS=()

  if [[ "$include_effective_env" == "yes" ]]; then
    for key in ${(ok)EFFECTIVE_ENV}; do
      EXEC_ENV_ARGS+=("${key}=${EFFECTIVE_ENV[$key]}")
    done
  fi

  for key in ${(ok)DIRECT_ENV}; do
    EXEC_ENV_ARGS+=("${key}=${DIRECT_ENV[$key]}")
  done

  EXEC_ENV_ARGS+=("GH_PATH=${gh_bin}")
}

display_value() {
  local key="$1"
  local value="$2"

  if is_sensitive_key "$key" && [[ "$value" != pass://* ]]; then
    print -r -- "<redacted>"
    return 0
  fi

  print -r -- "$value"
}

print_usage() {
  cat <<EOF
${SCRIPT_NAME} wraps GitHub CLI with Proton Pass secret references.

Usage:
  ${SCRIPT_NAME} [gh arguments...]
  ${SCRIPT_NAME} --gh-pass-git-credential [git credential helper args...]
  ${SCRIPT_NAME} --gh-pass-doctor
  ${SCRIPT_NAME} --gh-pass-print-example-config
  ${SCRIPT_NAME} --gh-pass-print-gitconfig
  ${SCRIPT_NAME} --gh-pass-help

Config precedence:
  Lowest:
    ${DEFAULT_GLOBAL_ENV_FILE}
    .gh-pass.env files from the filesystem root down to the current directory
    GH_PASS_ENV_FILE, if set
    Standard GH_* / GITHUB_* variables in the current shell
  Highest:
    GH_PASS_* variables in the current shell

Wrapper-specific variables:
  GH_PASS_TOKEN_REF -> GH_TOKEN
  GH_PASS_ENTERPRISE_TOKEN_REF -> GH_ENTERPRISE_TOKEN
  GH_PASS_HOST -> GH_HOST
  GH_PASS_REPO -> GH_REPO
  GH_PASS_GH_BIN -> full path to the real gh binary
  GH_PASS_MASK_OUTPUT=1 -> keep Proton Pass output masking enabled

Notes:
  - This wrapper only invokes pass-cli when an effective value starts with pass://
  - Output masking is disabled by default so commands like:
      gh auth token
      gh auth setup-git
    continue to work the same way they do with the 1Password shell plugin
  - Use --gh-pass-git-credential in git config to proxy:
      gh auth git-credential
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
  local escaped_script_path

  escaped_script_path="$(printf '%q' "$SCRIPT_PATH")"

  cat <<EOF
[credential "https://github.com"]
        helper =
        helper = !${escaped_script_path} --gh-pass-git-credential

# For GitHub Enterprise Server, scope the section to your host:
# [credential "https://github.example.com"]
#         helper =
#         helper = !${escaped_script_path} --gh-pass-git-credential
EOF
}

print_doctor() {
  local gh_bin="$1"
  local pass_cli_mode="$2"
  local key
  local pass_cli_path

  print -- "gh binary: ${gh_bin}"

  if [[ "$pass_cli_mode" == "yes" ]]; then
    pass_cli_path="$(resolve_pass_cli_bin)"
    print -- "execution mode: pass-cli"
    print -- "pass-cli binary: ${pass_cli_path}"
    if [[ "${GH_PASS_MASK_OUTPUT:-0}" == "1" ]]; then
      print -- "masking: enabled"
    else
      print -- "masking: disabled (default)"
    fi
  else
    print -- "execution mode: direct gh"
    print -- "pass-cli binary: not required"
  fi

  if (( ${#LOADED_ENV_FILES[@]} > 0 )); then
    print -- "loaded env files:"
    for key in "${LOADED_ENV_FILES[@]}"; do
      print -- "  ${key}"
    done
  else
    print -- "loaded env files: none"
  fi

  print -- "effective values:"

  if (( ${#EFFECTIVE_ENV[@]} == 0 && ${#DIRECT_ENV[@]} == 0 )); then
    print -- "  none"
  fi

  for key in ${(ok)EFFECTIVE_ENV}; do
    print -- "  ${key}=$(display_value "$key" "${EFFECTIVE_ENV[$key]}") [${EFFECTIVE_SOURCE[$key]}]"
  done

  for key in ${(ok)DIRECT_ENV}; do
    print -- "  ${key}=$(display_value "$key" "${DIRECT_ENV[$key]}") [${DIRECT_SOURCE[$key]}]"
  done
}

main() {
  local gh_bin
  local env_file
  local -a env_files
  local pass_cli_mode="no"
  local pass_cli_bin
  local runtime_env_file=""
  local -a pass_cli_args
  local exit_code

  gh_bin="$(resolve_gh_bin)"

  env_files=()
  while IFS= read -r env_file; do
    if [[ -n "$env_file" ]]; then
      env_files+=("$env_file")
      load_env_file "$env_file"
    fi
  done < <(collect_env_files)

  apply_env_overrides

  unset "EFFECTIVE_ENV[GH_PATH]" 2>/dev/null || true
  unset "EFFECTIVE_SOURCE[GH_PATH]" 2>/dev/null || true
  DIRECT_ENV[GH_PATH]="$gh_bin"
  DIRECT_SOURCE[GH_PATH]="wrapper"

  if requires_pass_cli; then
    pass_cli_mode="yes"
  fi

  case "${1:-}" in
    --gh-pass-git-credential)
      shift
      set -- auth git-credential "$@"
      ;;
    --gh-pass-help)
      print_usage
      exit 0
      ;;
    --gh-pass-print-example-config)
      print_example_config
      exit 0
      ;;
    --gh-pass-print-gitconfig)
      print_gitconfig_example
      exit 0
      ;;
    --gh-pass-doctor)
      print_doctor "$gh_bin" "$pass_cli_mode"
      exit 0
      ;;
  esac

  if [[ "$pass_cli_mode" == "yes" ]]; then
    pass_cli_bin="$(resolve_pass_cli_bin)"
    runtime_env_file="$(write_runtime_env_file)"
    trap 'if [[ -n "${runtime_env_file:-}" ]]; then rm -f "${runtime_env_file}"; fi' EXIT INT TERM HUP
    build_exec_env_args "$gh_bin" "no"
    pass_cli_args=(run --env-file "$runtime_env_file")
    if [[ "${GH_PASS_MASK_OUTPUT:-0}" != "1" ]]; then
      pass_cli_args+=(--no-masking)
    fi
    env "${EXEC_ENV_ARGS[@]}" "$pass_cli_bin" "${pass_cli_args[@]}" -- "$gh_bin" "$@"
    exit_code=$?
    exit "$exit_code"
  fi

  build_exec_env_args "$gh_bin" "yes"
  exec env "${EXEC_ENV_ARGS[@]}" "$gh_bin" "$@"
}

main "$@"
