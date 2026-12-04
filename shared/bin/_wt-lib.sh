#!/usr/bin/env bash
# _wt-lib.sh — Shared library for wt scripts.
# Source this file in wt scripts: source "$(dirname "$0")/_wt-lib.sh"

# --------------------------------------------------
# Colors (only when stdout is a terminal)
# --------------------------------------------------

if [[ -t 1 ]]; then
  RED=$(tput setaf 1 2>/dev/null || printf '')
  GREEN=$(tput setaf 2 2>/dev/null || printf '')
  YELLOW=$(tput setaf 3 2>/dev/null || printf '')
  BLUE=$(tput setaf 4 2>/dev/null || printf '')
  BOLD=$(tput bold 2>/dev/null || printf '')
  RESET=$(tput sgr0 2>/dev/null || printf '')
else
  RED='' GREEN='' YELLOW='' BLUE='' BOLD='' RESET=''
fi

# --------------------------------------------------
# Logging helpers
# --------------------------------------------------

info()    { echo "${BLUE}INFO${RESET}    $*"; }
success() { echo "${GREEN}SUCCESS${RESET} $*"; }
warn()    { echo "${YELLOW}WARNING${RESET} $*"; }
error()   { echo "${RED}ERROR${RESET}   $*" >&2; }
step()    { echo "${BOLD}→${RESET} $*"; }

# --------------------------------------------------
# Git helpers
# --------------------------------------------------

# Print the repository root or exit with an error.
get_repo_root() {
  local root is_bare current
  if ! is_bare=$(git rev-parse --is-bare-repository 2>/dev/null); then
    current=$(pwd -P)
    if [[ -f "$current/HEAD" && -d "$current/objects" && -d "$current/refs" ]] &&
      is_bare=$(git --git-dir="$current" rev-parse --is-bare-repository 2>/dev/null) &&
      [[ "$is_bare" == "true" ]]; then
      error "Bare repositories are not supported."
      exit 1
    fi
    error "Not inside a git repository."
    exit 1
  fi
  if [[ "$is_bare" == "true" ]]; then
    error "Bare repositories are not supported."
    exit 1
  fi
  root=$(git rev-parse --show-toplevel 2>/dev/null) || {
    error "Not inside a git repository."
    exit 1
  }
  echo "$root"
}

# Resolve a proposed path for a new worktree.
get_new_worktree_path() {
  local branch_name="$1"
  local primary_root="${2:-}"
  local primary_parent primary_name sibling_root slug hash_value

  if [[ -z "$primary_root" ]]; then
    primary_root=$(get_primary_worktree_root) || return 1
  fi
  primary_name="${primary_root##*/}"
  if [[ -z "$primary_name" ]]; then
    error "Unable to derive a sibling worktree directory from the primary path."
    return 1
  fi
  primary_parent="${primary_root%/*}"
  [[ -n "$primary_parent" ]] || primary_parent="/"
  if [[ "$primary_parent" == "/" ]]; then
    sibling_root="/$primary_name.worktrees"
  else
    sibling_root="$primary_parent/$primary_name.worktrees"
  fi

  slug=$(printf '%s' "$branch_name" |
    LC_ALL=C tr '[:upper:]' '[:lower:]' |
    LC_ALL=C sed -E 's/[^a-z0-9._-]+/-/g; s/^[-._]+//; s/[-._]+$//; s/^(.{48}).*$/\1/') || {
    error "Unable to create a worktree name for branch '$branch_name'."
    return 1
  }
  [[ -n "$slug" ]] || slug="branch"

  hash_value=$(printf '%s' "$branch_name" | git -C "$primary_root" hash-object --stdin) || {
    error "Unable to hash branch name '$branch_name'."
    return 1
  }

  printf '%s/%s--%s\n' "$sibling_root" "$slug" "${hash_value:0:8}"
}

open_in_vscode() {
  local worktree_path="$1"
  local reuse_window="$2"
  local stderr_only="${3:-false}"
  local status=0
  local -a window_args

  if ! command -v code >/dev/null 2>&1; then
    error "VS Code CLI 'code' was not found in PATH."
    return 127
  fi

  if [[ "$reuse_window" == true ]]; then
    window_args=(--reuse-window)
  else
    window_args=(--new-window)
  fi

  if [[ "$stderr_only" == true ]]; then
    code "${window_args[@]}" "$worktree_path" >&2 || status=$?
  else
    code "${window_args[@]}" "$worktree_path" || status=$?
  fi

  if ((status != 0)); then
    error "VS Code failed to open '$worktree_path' (exit status $status)."
  fi
  return "$status"
}

wt_validate_port_step() {
  local step="${WT_PORT_STEP-100}"
  if [[ ! "$step" =~ ^[0-9]+$ ]]; then
    error "WT_PORT_STEP must be a positive integer."
    return 1
  fi
  while [[ "${#step}" -gt 1 && "${step:0:1}" == 0 ]]; do
    step="${step:1}"
  done
  if [[ "$step" == 0 ]]; then
    error "WT_PORT_STEP must be a positive integer."
    return 1
  fi
  WT_PORT_STEP_VALUE="$step"
}

decimal_add() {
  local left="$1"
  local right="$2"
  local left_index=$((${#left} - 1))
  local right_index=$((${#right} - 1))
  local carry=0 left_digit right_digit sum digit result=''

  while ((left_index >= 0 || right_index >= 0 || carry > 0)); do
    left_digit=0
    right_digit=0
    if ((left_index >= 0)); then
      left_digit="${left:left_index:1}"
      left_index=$((left_index - 1))
    fi
    if ((right_index >= 0)); then
      right_digit="${right:right_index:1}"
      right_index=$((right_index - 1))
    fi
    sum=$((left_digit + right_digit + carry))
    digit=$((sum % 10))
    carry=$((sum / 10))
    result="$digit$result"
  done

  printf '%s\n' "$result"
}

decimal_multiply_small() {
  local value="$1"
  local factor="$2"
  local result=0 index
  for ((index = 0; index < factor; index++)); do
    result=$(decimal_add "$result" "$value") || return 1
  done
  printf '%s\n' "$result"
}

get_worktree_slot_file() {
  local worktree_path="$1"
  local admin_dir
  admin_dir=$(git -C "$worktree_path" rev-parse --path-format=absolute --git-dir) || {
    error "Unable to resolve Git admin directory for '$worktree_path'."
    return 1
  }
  printf '%s/wt-slot\n' "$admin_dir"
}

read_worktree_slot_file() {
  local slot_file="$1"
  local line slot_value='' line_count=0

  if [[ ! -e "$slot_file" && ! -L "$slot_file" ]]; then
    printf 'none\n'
    return 0
  fi
  if [[ ! -f "$slot_file" || -L "$slot_file" ]]; then
    error "Invalid worktree slot file: $slot_file"
    return 1
  fi

  while IFS= read -r line || [[ -n "$line" ]]; do
    line_count=$((line_count + 1))
    if ((line_count > 1)); then
      error "Worktree slot file must contain one integer line: $slot_file"
      return 1
    fi
    slot_value="$line"
  done < "$slot_file"

  if ((line_count != 1)) || [[ ! "$slot_value" =~ ^[1-9][0-9]*$ ]]; then
    error "Invalid worktree slot file: $slot_file"
    return 1
  fi
  printf '%s\n' "$slot_value"
}

wt_require_port_slot_lock() {
  if ! command -v flock >/dev/null 2>&1; then
    error "The 'flock' command is required to allocate worktree port slots."
    return 1
  fi
}

wt_acquire_port_slot_lock() {
  local primary_root="$1"
  local common_git_dir saved_umask

  wt_require_port_slot_lock || return 1
  common_git_dir=$(git -C "$primary_root" rev-parse --path-format=absolute --git-common-dir) || {
    error "Unable to resolve Git metadata for the port-slot lock."
    return 1
  }
  WT_SLOT_LOCK_PATH="$common_git_dir/wt-slot.lock"
  if [[ -L "$WT_SLOT_LOCK_PATH" || (-e "$WT_SLOT_LOCK_PATH" && ! -f "$WT_SLOT_LOCK_PATH") ]]; then
    error "Invalid port-slot lock path: $WT_SLOT_LOCK_PATH"
    return 1
  fi

  saved_umask=$(umask) || {
    error "Unable to read the current file creation mask."
    return 1
  }
  umask 077
  if ! exec {WT_SLOT_LOCK_FD}>>"$WT_SLOT_LOCK_PATH"; then
    umask "$saved_umask"
    unset WT_SLOT_LOCK_PATH
    error "Unable to open the port-slot lock in Git metadata."
    return 1
  fi
  umask "$saved_umask"

  if ! flock -x "$WT_SLOT_LOCK_FD"; then
    exec {WT_SLOT_LOCK_FD}>&-
    unset WT_SLOT_LOCK_FD WT_SLOT_LOCK_PATH
    error "Unable to acquire the port-slot lock."
    return 1
  fi
}

wt_release_port_slot_lock() {
  local status=0
  if [[ -n "${WT_SLOT_LOCK_FD:-}" ]]; then
    flock -u "$WT_SLOT_LOCK_FD" || status=$?
    exec {WT_SLOT_LOCK_FD}>&- || status=$?
    unset WT_SLOT_LOCK_FD
  fi
  unset WT_SLOT_LOCK_PATH
  if ((status != 0)); then
    error "Unable to release the port-slot lock cleanly."
  fi
  return "$status"
}

allocate_worktree_slot() {
  local new_worktree="$1"
  local primary_root="$2"
  local index worktree_path slot_file slot_value slot=1
  local -A used_slots=()

  wt_registry_load "$primary_root" || return 1
  for index in "${!WT_RECORD_PATHS[@]}"; do
    worktree_path="${WT_RECORD_PATHS[index]}"
    if [[ "$worktree_path" == "$primary_root" || "$worktree_path" == "$new_worktree" ]]; then
      continue
    fi
    if [[ ! -d "$worktree_path" ]]; then
      error "Cannot allocate a port slot while a registered worktree is unavailable: $worktree_path"
      return 1
    fi
    slot_file=$(get_worktree_slot_file "$worktree_path") || return 1
    slot_value=$(read_worktree_slot_file "$slot_file") || return 1
    if [[ "$slot_value" != none ]]; then
      used_slots["$slot_value"]=1
    fi
  done

  while [[ -n "${used_slots[$slot]+x}" ]]; do
    slot=$((slot + 1))
  done
  printf '%s\n' "$slot"
}

get_worktree_slot() {
  local worktree_path="$1"
  local primary_root="$2"
  local slot_file

  if [[ "$worktree_path" == "$primary_root" ]]; then
    printf '0 (primary)\n'
    return 0
  fi
  slot_file=$(get_worktree_slot_file "$worktree_path") || return 1
  read_worktree_slot_file "$slot_file"
}

rewrite_env_file_with_port_offset() {
  local env_file="$1"
  local offset="$2"
  local line has_newline rewritten_line prefix key old_value quote new_value old_normalized
  local overflow
  local rewritten_contents=''

  if [[ ! -f "$env_file" || -L "$env_file" ]]; then
    error "Copied environment file is unavailable: $env_file"
    return 1
  fi

  while :; do
    line=''
    if IFS= read -r line; then
      has_newline=true
    else
      if [[ -z "$line" ]]; then
        break
      fi
      has_newline=false
    fi

    rewritten_line="$line"
    prefix=''
    key=''
    old_value=''
    quote=''
    # Match PORT and *_PORT keys without treating words like SUPPORT as ports.
    if [[ "$line" =~ ^(export\ )?([A-Za-z0-9_]*_)?PORT=([0-9]+)$ ]]; then
      prefix="${BASH_REMATCH[1]}"
      key="${BASH_REMATCH[2]}PORT"
      old_value="${BASH_REMATCH[3]}"
    elif [[ "$line" =~ ^(export\ )?([A-Za-z0-9_]*_)?PORT=\"([0-9]+)\"$ ]]; then
      prefix="${BASH_REMATCH[1]}"
      key="${BASH_REMATCH[2]}PORT"
      old_value="${BASH_REMATCH[3]}"
      quote='"'
    fi

    if [[ -n "$key" ]]; then
      old_normalized="$old_value"
      while [[ "${#old_normalized}" -gt 1 && "${old_normalized:0:1}" == 0 ]]; do
        old_normalized="${old_normalized:1}"
      done
      new_value=$(decimal_add "$old_normalized" "$offset") || {
        return 1
      }
      overflow=false
      if ((${#new_value} > 5)); then
        overflow=true
      elif ((${#new_value} == 5)) && ((10#$new_value > 65535)); then
        overflow=true
      fi
      if $overflow; then
        warn "$key: $old_value + $offset exceeds 65535; leaving unchanged"
      else
        rewritten_line="${prefix}${key}=${quote}${new_value}${quote}"
        info "$key: $old_value -> $new_value"
      fi
    fi

    if [[ "$has_newline" == true ]]; then
      rewritten_contents+="${rewritten_line}"$'\n'
    else
      rewritten_contents+="$rewritten_line"
    fi
  done < "$env_file"

  if ! printf '%s' "$rewritten_contents" > "$env_file"; then
    error "Unable to rewrite copied environment file '$env_file'."
    return 1
  fi
}

wt_registry_load() {
  local repo_root="${1:-.}"
  local fd pid field field_name field_value
  local record_path='' record_head='' record_ref=''
  local record_detached='' record_locked='' record_prunable='' record_bare=''
  local record_started=false parse_error=false

  WT_RECORD_PATHS=()
  WT_RECORD_HEADS=()
  WT_RECORD_REFS=()
  WT_RECORD_BRANCHES=()
  WT_RECORD_DETACHED=()
  WT_RECORD_LOCKED=()
  WT_RECORD_PRUNABLE=()
  WT_RECORD_BARE=()

  exec {fd}< <(git -C "$repo_root" worktree list --porcelain -z)
  pid=$!

  while :; do
    field=''
    if IFS= read -r -d '' -u "$fd" field; then
      :
    else
      if [[ -n "$field" ]]; then
        parse_error=true
      fi
      break
    fi

    if [[ -z "$field" ]]; then
      if $record_started; then
        if [[ -z "$record_path" || -z "$record_head" ]]; then
          parse_error=true
        else
          WT_RECORD_PATHS+=("$record_path")
          WT_RECORD_HEADS+=("$record_head")
          WT_RECORD_REFS+=("$record_ref")
          WT_RECORD_BRANCHES+=("${record_ref#refs/heads/}")
          WT_RECORD_DETACHED+=("$record_detached")
          WT_RECORD_LOCKED+=("$record_locked")
          WT_RECORD_PRUNABLE+=("$record_prunable")
          WT_RECORD_BARE+=("$record_bare")
        fi
        record_path=''
        record_head=''
        record_ref=''
        record_detached=''
        record_locked=''
        record_prunable=''
        record_bare=''
        record_started=false
      fi
      continue
    fi

    field_name="${field%% *}"
    if [[ "$field" == *" "* ]]; then
      field_value="${field#* }"
    else
      field_value=''
    fi

    case "$field_name" in
      worktree)
        if $record_started || [[ "$field" != "worktree "* || -z "$field_value" ]]; then
          parse_error=true
        fi
        record_path="$field_value"
        record_started=true
        ;;
      HEAD)
        if ! $record_started || [[ -z "$field_value" ]]; then
          parse_error=true
        fi
        record_head="$field_value"
        ;;
      branch)
        if ! $record_started || [[ "$field_value" != refs/heads/* ]]; then
          parse_error=true
        else
          record_ref="refs/heads/${field_value#refs/heads/}"
        fi
        ;;
      detached)
        $record_started || parse_error=true
        record_detached=true
        ;;
      locked)
        $record_started || parse_error=true
        record_locked=true
        ;;
      prunable)
        $record_started || parse_error=true
        record_prunable=true
        ;;
      bare)
        $record_started || parse_error=true
        record_bare=true
        ;;
      *)
        parse_error=true
        ;;
    esac
  done

  if $record_started; then
    if [[ -z "$record_path" || -z "$record_head" ]]; then
      parse_error=true
    else
      WT_RECORD_PATHS+=("$record_path")
      WT_RECORD_HEADS+=("$record_head")
      WT_RECORD_REFS+=("$record_ref")
      WT_RECORD_BRANCHES+=("${record_ref#refs/heads/}")
      WT_RECORD_DETACHED+=("$record_detached")
      WT_RECORD_LOCKED+=("$record_locked")
      WT_RECORD_PRUNABLE+=("$record_prunable")
      WT_RECORD_BARE+=("$record_bare")
    fi
  fi

  exec {fd}<&-
  if ! wait "$pid"; then
    error "Failed to read Git worktree registry."
    return 2
  fi
  if $parse_error; then
    error "Unable to parse Git worktree registry."
    return 2
  fi
  return 0
}

wt_registry_find_branch() {
  local branch_name="$1"
  local repo_root="${2:-.}"
  local index

  WT_LOOKUP_PATH=''
  WT_LOOKUP_HEAD=''
  WT_LOOKUP_REF=''
  WT_LOOKUP_LOCKED=''
  WT_LOOKUP_DETACHED=''

  wt_registry_load "$repo_root" || return 2
  for ((index = 0; index < ${#WT_RECORD_PATHS[@]}; index++)); do
    if [[ "${WT_RECORD_REFS[index]}" == "refs/heads/$branch_name" ]]; then
      WT_LOOKUP_PATH="${WT_RECORD_PATHS[index]}"
      WT_LOOKUP_HEAD="${WT_RECORD_HEADS[index]}"
      WT_LOOKUP_REF="${WT_RECORD_REFS[index]}"
      WT_LOOKUP_LOCKED="${WT_RECORD_LOCKED[index]}"
      WT_LOOKUP_DETACHED="${WT_RECORD_DETACHED[index]}"
      return 0
    fi
  done
  return 1
}

get_primary_worktree_root() {
  local repo_root common_git_dir worktree_git_dir index
  repo_root=$(get_repo_root) || return 1
  common_git_dir=$(git -C "$repo_root" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || {
    error "Unable to resolve the common Git directory."
    return 1
  }
  wt_registry_load "$repo_root" || return 1

  for ((index = 0; index < ${#WT_RECORD_PATHS[@]}; index++)); do
    worktree_git_dir=$(git -C "${WT_RECORD_PATHS[index]}" rev-parse --path-format=absolute --git-dir 2>/dev/null) || continue
    if [[ "$worktree_git_dir" == "$common_git_dir" ]]; then
      echo "${WT_RECORD_PATHS[index]}"
      return 0
    fi
  done

  error "Unable to resolve the primary worktree from Git registry."
  return 1
}

# Check whether a branch exists locally.
branch_exists_locally() {
  git show-ref --verify --quiet "refs/heads/$1"
}

# Check whether a branch exists on origin.
branch_exists_on_origin() {
  git ls-remote --exit-code --heads origin "$1" &>/dev/null
}

# Resolve a local or origin branch to an unambiguous commit ref.
resolve_worktree_base_ref() {
  local branch_name="$1"
  local repo_root="$2"
  local ref

  if ! git -C "$repo_root" check-ref-format --branch "$branch_name" >/dev/null 2>&1; then
    error "Invalid base branch name: $branch_name"
    return 1
  fi

  if [[ "$branch_name" == origin/* ]]; then
    ref="refs/remotes/$branch_name"
  elif git -C "$repo_root" show-ref --verify --quiet "refs/heads/$branch_name"; then
    ref="refs/heads/$branch_name"
  else
    ref="refs/remotes/origin/$branch_name"
  fi

  if ! git -C "$repo_root" rev-parse --verify --quiet "${ref}^{commit}" >/dev/null; then
    error "Base branch '$branch_name' was not found locally or on origin."
    return 1
  fi
  printf '%s\n' "$ref"
}

# Resolve origin/HEAD first, then fall back to a local main or master branch.
get_repository_default_base_ref() {
  local repo_root="$1"
  local ref

  if ref=$(git -C "$repo_root" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null) &&
    [[ "$ref" == refs/remotes/origin/* ]] &&
    git -C "$repo_root" rev-parse --verify --quiet "${ref}^{commit}" >/dev/null; then
    printf '%s\n' "$ref"
    return 0
  fi

  if git -C "$repo_root" show-ref --verify --quiet refs/heads/main; then
    printf 'refs/heads/main\n'
  elif git -C "$repo_root" show-ref --verify --quiet refs/heads/master; then
    printf 'refs/heads/master\n'
  else
    error "Unable to determine the repository default branch from origin/HEAD, main, or master."
    return 1
  fi
}

# Return the default branch (main or master).
get_default_branch() {
  local repo_root="${1:-.}"
  if git -C "$repo_root" show-ref --verify --quiet refs/heads/main; then
    echo "main"
  elif git -C "$repo_root" show-ref --verify --quiet refs/heads/master; then
    echo "master"
  else
    git -C "$repo_root" rev-parse --abbrev-ref HEAD
  fi
}
