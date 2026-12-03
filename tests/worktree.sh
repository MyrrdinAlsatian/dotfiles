#!/usr/bin/env bash
set -uo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
REPO_ROOT=$(cd -- "$SCRIPT_DIR/.." && pwd -P)
BIN_DIR="$REPO_ROOT/shared/bin"
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_NOSYSTEM=1
export GIT_TERMINAL_PROMPT=0

FIXTURE_ROOT=$(mktemp -d "$SCRIPT_DIR/.worktree-tests.XXXXXX") || exit 1
FIXTURE_ROOT=$(cd -- "$FIXTURE_ROOT" && pwd -P) || exit 1

cleanup() {
  local parent="${FIXTURE_ROOT%/*}"
  local name="${FIXTURE_ROOT##*/}"
  if [[ "$parent" == "$SCRIPT_DIR" && "$name" == .worktree-tests.* ]]; then
    rm -rf -- "$FIXTURE_ROOT"
  fi
}
trap cleanup EXIT

FAILURES=0
CASES=0

init_repo() {
  local repo="$FIXTURE_ROOT/$1"
  mkdir -p "$repo" || return 1
  git -C "$repo" init -q --initial-branch=main || return 1
  git -C "$repo" config user.name "Worktree Test" || return 1
  git -C "$repo" config user.email "worktree-test@example.invalid" || return 1
  printf 'fixture\n' > "$repo/README" || return 1
  git -C "$repo" add README || return 1
  git -C "$repo" commit -qm "initial commit" || return 1
  printf '%s\n' "$repo"
}

expected_new_path() {
  local primary_root="$1"
  local branch_name="$2"
  local slug="$3"
  local primary_parent primary_name hash
  primary_parent="${primary_root%/*}"
  primary_name="${primary_root##*/}"
  hash=$(printf '%s' "$branch_name" | git -C "$primary_root" hash-object --stdin) || return 1
  printf '%s/%s.worktrees/%s--%s\n' "$primary_parent" "$primary_name" "$slug" "${hash:0:8}"
}

make_fake_code() {
  local bin_dir="$1"
  mkdir -p "$bin_dir" || return 1
  cat > "$bin_dir/code" <<'EOF'
#!/usr/bin/env bash
: "${WT_CODE_LOG:?}"
printf '%s\0' "$@" > "$WT_CODE_LOG"
printf 'fake code stdout\n'
printf 'fake code stderr\n' >&2
exit "${WT_CODE_STATUS:-0}"
EOF
  chmod +x "$bin_dir/code"
}

read_nul_args() {
  local file="$1"
  local arg
  CODE_ARGS=()
  [[ -f "$file" ]] || return 1
  while IFS= read -r -d '' arg; do
    CODE_ARGS+=("$arg")
  done < "$file"
}

slot_file_for_path() {
  local worktree_path="$1"
  local admin_dir
  admin_dir=$(git -C "$worktree_path" rev-parse --path-format=absolute --git-dir) || return 1
  printf '%s/wt-slot\n' "$admin_dir"
}

make_delayed_git() {
  local bin_dir="$1"
  mkdir -p "$bin_dir" || return 1
  cat > "$bin_dir/git" <<'EOF'
#!/usr/bin/env bash
real_git="${TEST_REAL_GIT:?}"
barrier="${TEST_SLOT_BARRIER:?}"
create_id="${TEST_CREATE_ID:-}"
command_line=" $* "

if [[ -n "$create_id" && "$command_line" == *" worktree add "* ]]; then
  "$real_git" "$@"
  command_status=$?
  if ((command_status == 0)); then
    : > "$barrier/added.$create_id"
    while [[ ! -e "$barrier/release-add" ]]; do sleep 0.01; done
  fi
  exit "$command_status"
fi

if [[ -n "$create_id" && "$command_line" == *" worktree list --porcelain -z "* ]]; then
  count_file="$barrier/count.$create_id"
  count=0
  if [[ -f "$count_file" ]]; then
    IFS= read -r count < "$count_file"
  fi
  count=$((count + 1))
  printf '%s\n' "$count" > "$count_file"
  if ((count == 3)); then
    snapshot="$barrier/snapshot.$create_id"
    "$real_git" "$@" > "$snapshot"
    command_status=$?
    : > "$barrier/captured.$create_id"
    while [[ ! -e "$barrier/release-scan" ]]; do sleep 0.01; done
    cat "$snapshot"
    exit "$command_status"
  fi
fi

exec "$real_git" "$@"
EOF
  chmod +x "$bin_dir/git"
}

make_fake_npm() {
  local bin_dir="$1"
  mkdir -p "$bin_dir" || return 1
  cat > "$bin_dir/npm" <<'EOF'
#!/usr/bin/env bash
exit 42
EOF
  chmod +x "$bin_dir/npm"
}

make_minimal_worktree_path() {
  local bin_dir="$1"
  local executable
  mkdir -p "$bin_dir" || return 1
  for executable in bash env dirname; do
    ln -s "$(command -v "$executable")" "$bin_dir/$executable" || return 1
  done
}

wait_for_files() {
  local first="$1"
  local second="$2"
  local attempts="${3:-100}"
  local attempt
  for ((attempt = 0; attempt < attempts; attempt++)); do
    if [[ -e "$first" && -e "$second" ]]; then
      return 0
    fi
    sleep 0.01
  done
  return 1
}

run_wt_create() {
  local repo="$1"
  shift
  (
    cd -- "$repo" || exit 1
    "$BIN_DIR/wt-create" "$@"
  )
}

run_wt_script() {
  local cwd="$1"
  local script="$2"
  shift 2
  (
    cd -- "$cwd" || exit 1
    "$BIN_DIR/$script" "$@"
  )
}

assert_equal() {
  local actual="$1"
  local expected="$2"
  local label="$3"
  if [[ "$actual" == "$expected" ]]; then
    return 0
  fi
  printf '  %s: expected <%s>, got <%s>\n' "$label" "$expected" "$actual" >&2
  return 1
}

assert_contains() {
  local actual="$1"
  local expected="$2"
  local label="$3"
  if [[ "$actual" == *"$expected"* ]]; then
    return 0
  fi
  printf '  %s: expected <%s> in <%s>\n' "$label" "$expected" "$actual" >&2
  return 1
}

case_create_local_branch() {
  local repo output expected branch
  repo=$(init_repo "local-branch") || return 1
  git -C "$repo" branch feature-local || return 1
  output=$(run_wt_create "$repo" feature-local --no-install --cd 2>"$FIXTURE_ROOT/local-create.log") || return 1
  expected=$(expected_new_path "$repo" feature-local feature-local) || return 1
  assert_equal "$output" "$expected" "creation stdout" || return 1
  branch=$(git -C "$expected" branch --show-current) || return 1
  assert_equal "$branch" "feature-local" "checked out branch" || return 1
}

case_create_origin_branch() {
  local repo origin output expected upstream
  repo=$(init_repo "origin-branch") || return 1
  origin="$FIXTURE_ROOT/origin.git"
  git init -q --bare "$origin" || return 1
  git -C "$repo" remote add origin "$origin" || return 1
  git -C "$repo" switch -qc remote-only || return 1
  git -C "$repo" push -q -u origin remote-only || return 1
  git -C "$repo" switch -q main || return 1
  git -C "$repo" branch -D remote-only >/dev/null || return 1
  output=$(run_wt_create "$repo" remote-only --no-install --cd 2>"$FIXTURE_ROOT/origin-create.log") || return 1
  expected=$(expected_new_path "$repo" remote-only remote-only) || return 1
  assert_equal "$output" "$expected" "creation stdout" || return 1
  upstream=$(git -C "$expected" for-each-ref --format='%(upstream:short)' refs/heads/remote-only) || return 1
  assert_equal "$upstream" "origin/remote-only" "remote tracking branch" || return 1
}

case_create_prints_one_path() {
  local repo output expected line_count
  repo=$(init_repo "cd-output") || return 1
  output=$(run_wt_create "$repo" output-check --no-install --cd 2>"$FIXTURE_ROOT/cd-output.log") || return 1
  expected=$(expected_new_path "$repo" output-check output-check) || return 1
  assert_equal "$output" "$expected" "single path stdout" || return 1
  line_count=$(printf '%s\n' "$output" | wc -l | tr -d ' ') || return 1
  assert_equal "$line_count" "1" "stdout line count" || return 1
}

case_refuse_existing_directory() {
  local repo target result
  repo=$(init_repo "existing-directory") || return 1
  target=$(expected_new_path "$repo" preexisting preexisting) || return 1
  mkdir -p "${target%/*}" || return 1
  mkdir -p "$target" || return 1
  printf 'keep\n' > "$target/sentinel" || return 1
  if run_wt_create "$repo" preexisting --no-install --cd >"$FIXTURE_ROOT/existing-stdout" 2>"$FIXTURE_ROOT/existing-stderr"; then
    printf '  creation unexpectedly succeeded for an existing directory\n' >&2
    return 1
  fi
  result=$(cat "$target/sentinel") || return 1
  assert_equal "$result" "keep" "existing directory sentinel" || return 1
}

case_registry_lookup_from_primary_and_linked_checkouts() {
  local repo path output
  repo=$(init_repo "registry-lookups") || return 1
  path="$FIXTURE_ROOT/locations/feature auth\\slot"
  mkdir -p "${path%/*}" || return 1
  git -C "$repo" worktree add -q -b feature/auth "$path" || return 1

  output=$(run_wt_script "$repo" wt-switch feature/auth --cd 2>"$FIXTURE_ROOT/switch-feature.log") || return 1
  assert_equal "$output" "$path" "branch lookup from primary" || return 1
  output=$(run_wt_script "$path" wt-switch main --cd 2>"$FIXTURE_ROOT/switch-main.log") || return 1
  assert_equal "$output" "$repo" "primary branch lookup from linked checkout" || return 1

  output=$(run_wt_script "$repo" wt-info main 2>"$FIXTURE_ROOT/info-main.log") || return 1
  assert_contains "$output" "Path:          $repo" "primary info path" || return 1
  output=$(run_wt_script "$repo" wt-status feature/auth 2>"$FIXTURE_ROOT/status-feature.log") || return 1
  assert_contains "$output" "feature/auth" "specific status branch" || return 1
}

case_registry_follows_arbitrary_and_moved_paths() {
  local repo old_path new_path output
  repo=$(init_repo "moved-worktree") || return 1
  old_path="$FIXTURE_ROOT/old location"
  new_path="$FIXTURE_ROOT/external path\\moved"
  mkdir -p "${new_path%/*}" || return 1
  git -C "$repo" worktree add -q -b move/branch "$old_path" || return 1
  git -C "$repo" worktree move "$old_path" "$new_path" >/dev/null || return 1
  output=$(run_wt_script "$repo" wt-switch move/branch --cd 2>"$FIXTURE_ROOT/switch-moved.log") || return 1
  assert_equal "$output" "$new_path" "moved worktree lookup" || return 1
  output=$(run_wt_script "$repo" wt-status 2>"$FIXTURE_ROOT/status-all.log") || return 1
  assert_contains "$output" "move/branch" "status enumerates moved worktree" || return 1
}

case_similarly_named_branches_resolve_exactly() {
  local repo slash_path dash_path output
  repo=$(init_repo "similar-branches") || return 1
  slash_path="$FIXTURE_ROOT/similar slash"
  dash_path="$FIXTURE_ROOT/similar dash"
  git -C "$repo" worktree add -q -b feature/auth "$slash_path" || return 1
  git -C "$repo" worktree add -q -b feature-auth "$dash_path" || return 1
  output=$(run_wt_script "$repo" wt-switch feature/auth --cd 2>"$FIXTURE_ROOT/similar-slash.log") || return 1
  assert_equal "$output" "$slash_path" "slash branch path" || return 1
  output=$(run_wt_script "$repo" wt-switch feature-auth --cd 2>"$FIXTURE_ROOT/similar-dash.log") || return 1
  assert_equal "$output" "$dash_path" "dash branch path" || return 1
}

case_list_preserves_paths_and_labels_detached() {
  local repo path detached_path output detached_line
  repo=$(init_repo "list-paths") || return 1
  path="$FIXTURE_ROOT/list path\\with-backslash"
  detached_path="$FIXTURE_ROOT/detached-worktree"
  git -C "$repo" worktree add -q -b list/branch "$path" || return 1
  git -C "$repo" worktree add -q --detach "$detached_path" HEAD || return 1
  output=$(run_wt_script "$repo" wt-list 2>"$FIXTURE_ROOT/list.log") || return 1
  assert_contains "$output" "$path" "list full path" || return 1
  detached_line=$(printf '%s\n' "$output" | grep -F "$detached_path") || return 1
  assert_contains "$detached_line" "detached" "detached label" || return 1
}

case_switch_fzf_selection_keeps_machine_output_clean() {
  local repo path fakebin output
  repo=$(init_repo "fzf-switch") || return 1
  path="$FIXTURE_ROOT/fzf selected path"
  git -C "$repo" worktree add -q -b picker/one "$path" || return 1
  fakebin="$FIXTURE_ROOT/fake-fzf"
  mkdir -p "$fakebin" || return 1
  cat > "$fakebin/fzf" <<'EOF'
#!/usr/bin/env bash
while IFS= read -r row; do
  branch="${row%%$'\t'*}"
  if [[ "$branch" == "$WT_FAKE_FZF_BRANCH" ]]; then
    printf '%s\n' "$row"
    exit 0
  fi
done
exit 1
EOF
  chmod +x "$fakebin/fzf" || return 1
  output=$(
    export PATH="$fakebin:$PATH"
    export WT_FAKE_FZF_BRANCH="picker/one"
    run_wt_script "$repo" wt-switch --cd 2>"$FIXTURE_ROOT/fzf-switch.log"
  ) || return 1
  assert_equal "$output" "$path" "fzf machine output" || return 1
  assert_contains "$(cat "$FIXTURE_ROOT/fzf-switch.log")" "Select a worktree" "fzf prompt on stderr" || return 1
}

case_bare_repository_is_rejected_explicitly() {
  local bare stderr
  bare="$FIXTURE_ROOT/bare-repository.git"
  git init -q --bare "$bare" || return 1
  if run_wt_script "$bare" wt-list >"$FIXTURE_ROOT/bare.stdout" 2>"$FIXTURE_ROOT/bare.stderr"; then
    printf '  bare repository unexpectedly accepted\n' >&2
    return 1
  fi
  stderr=$(cat "$FIXTURE_ROOT/bare.stderr") || return 1
  assert_contains "$stderr" "Bare repositories are not supported." "bare repository error" || return 1
}

case_remove_uses_registry_and_preserves_unrelated_checkout() {
  local repo target unrelated output branch_exists
  repo=$(init_repo "remove-registry") || return 1
  target="$FIXTURE_ROOT/remove target"
  unrelated="$FIXTURE_ROOT/remove unrelated"
  git -C "$repo" worktree add -q -b remove/target "$target" || return 1
  git -C "$repo" worktree add -q -b remove/unrelated "$unrelated" || return 1
  run_wt_script "$repo" wt-remove remove/target --force >"$FIXTURE_ROOT/remove.out" 2>"$FIXTURE_ROOT/remove.err" || return 1
  [[ ! -e "$target" ]] || return 1
  [[ -d "$unrelated" ]] || return 1
  branch_exists=$(git -C "$repo" show-ref --verify --quiet refs/heads/remove/target; printf '%s' "$?") || return 1
  assert_equal "$branch_exists" "1" "removed branch ref" || return 1
  output=$(git -C "$repo" branch --show-current) || return 1
  assert_equal "$output" "main" "primary checkout remains" || return 1
}

case_remove_refuses_callers_checkout_without_side_effects() {
  local repo target unrelated branch_exists
  repo=$(init_repo "remove-safety") || return 1
  target="$FIXTURE_ROOT/remove-current"
  unrelated="$FIXTURE_ROOT/remove-stays"
  git -C "$repo" worktree add -q -b remove/current "$target" || return 1
  git -C "$repo" worktree add -q -b remove/stays "$unrelated" || return 1
  if run_wt_script "$target" wt-remove remove/current --force >"$FIXTURE_ROOT/remove-current.out" 2>"$FIXTURE_ROOT/remove-current.err"; then
    printf '  removal unexpectedly succeeded for caller checkout\n' >&2
    return 1
  fi
  [[ -d "$target" && -d "$unrelated" ]] || return 1
  git -C "$repo" show-ref --verify --quiet refs/heads/remove/current || return 1
  git -C "$repo" show-ref --verify --quiet refs/heads/remove/stays || return 1
  if run_wt_script "$repo" wt-remove main --force >"$FIXTURE_ROOT/remove-primary.out" 2>"$FIXTURE_ROOT/remove-primary.err"; then
    printf '  removal unexpectedly succeeded for primary checkout\n' >&2
    return 1
  fi
  [[ -d "$repo" ]] || return 1
  git -C "$repo" show-ref --verify --quiet refs/heads/main || return 1
}

case_merge_from_linked_checkout_targets_primary() {
  local repo target output
  repo=$(init_repo "merge-linked") || return 1
  target="$FIXTURE_ROOT/merge-linked-feature"
  git -C "$repo" worktree add -q -b merge/feature "$target" || return 1
  printf 'feature\n' > "$target/FEATURE" || return 1
  git -C "$target" add FEATURE || return 1
  git -C "$target" commit -qm "feature commit" || return 1
  run_wt_script "$target" wt-merge merge/feature >"$FIXTURE_ROOT/merge-linked.out" 2>"$FIXTURE_ROOT/merge-linked.err" || return 1
  [[ ! -e "$target" ]] || return 1
  git -C "$repo" show-ref --verify --quiet refs/heads/merge/feature && return 1
  [[ -f "$repo/FEATURE" ]] || return 1
  output=$(git -C "$repo" branch --show-current) || return 1
  assert_equal "$output" "main" "default branch checkout" || return 1
}

case_merge_no_ff_flag_is_preserved() {
  local repo target merge_line parent_one parent_two
  repo=$(init_repo "merge-no-ff") || return 1
  target="$FIXTURE_ROOT/merge-no-ff-feature"
  git -C "$repo" worktree add -q -b merge/no-ff "$target" || return 1
  printf 'feature\n' > "$target/FEATURE" || return 1
  git -C "$target" add FEATURE || return 1
  git -C "$target" commit -qm "feature commit" || return 1
  run_wt_script "$repo" wt-merge merge/no-ff --no-ff >"$FIXTURE_ROOT/merge-no-ff.out" 2>"$FIXTURE_ROOT/merge-no-ff.err" || return 1
  [[ ! -e "$target" ]] || return 1
  git -C "$repo" show-ref --verify --quiet refs/heads/merge/no-ff && return 1
  merge_line=$(git -C "$repo" rev-list --parents -n 1 HEAD) || return 1
  read -r _ parent_one parent_two <<< "$merge_line"
  [[ -n "$parent_one" && -n "$parent_two" ]] || return 1
}

case_merge_refuses_dirty_primary_without_mutation() {
  local repo target original_head current_head
  repo=$(init_repo "merge-dirty-primary") || return 1
  target="$FIXTURE_ROOT/merge-dirty-feature"
  git -C "$repo" worktree add -q -b merge/dirty "$target" || return 1
  printf 'feature\n' > "$target/FEATURE" || return 1
  git -C "$target" add FEATURE || return 1
  git -C "$target" commit -qm "feature commit" || return 1
  printf 'keep dirty\n' > "$repo/dirty.txt" || return 1
  original_head=$(git -C "$repo" rev-parse HEAD) || return 1
  if run_wt_script "$repo" wt-merge merge/dirty >"$FIXTURE_ROOT/merge-dirty.out" 2>"$FIXTURE_ROOT/merge-dirty.err"; then
    printf '  merge unexpectedly succeeded with dirty primary checkout\n' >&2
    return 1
  fi
  current_head=$(git -C "$repo" rev-parse HEAD) || return 1
  assert_equal "$current_head" "$original_head" "primary HEAD after refusal" || return 1
  [[ -f "$repo/dirty.txt" && -d "$target" ]] || return 1
  git -C "$repo" show-ref --verify --quiet refs/heads/merge/dirty || return 1
}

case_merge_refuses_locked_target_without_mutation() {
  local repo target original_head current_head
  repo=$(init_repo "merge-locked-target") || return 1
  target="$FIXTURE_ROOT/merge-locked-feature"
  git -C "$repo" worktree add -q -b merge/locked "$target" || return 1
  printf 'feature\n' > "$target/FEATURE" || return 1
  git -C "$target" add FEATURE || return 1
  git -C "$target" commit -qm "feature commit" || return 1
  git -C "$repo" worktree lock --reason "fixture lock" "$target" || return 1
  original_head=$(git -C "$repo" rev-parse HEAD) || return 1
  if run_wt_script "$repo" wt-merge merge/locked >"$FIXTURE_ROOT/merge-locked.out" 2>"$FIXTURE_ROOT/merge-locked.err"; then
    printf '  merge unexpectedly succeeded with locked target worktree\n' >&2
    return 1
  fi
  current_head=$(git -C "$repo" rev-parse HEAD) || return 1
  assert_equal "$current_head" "$original_head" "primary HEAD after lock refusal" || return 1
  [[ -d "$target" ]] || return 1
  git -C "$repo" show-ref --verify --quiet refs/heads/merge/locked || return 1
}

case_creation_uses_external_hashed_paths_without_exclude_changes() {
  local repo exclude_file before after first second first_hash second_hash output
  repo=$(init_repo "new-layout") || return 1
  exclude_file="$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir)/info/exclude"
  before=$(cat "$exclude_file") || return 1

  first_hash=$(printf '%s' feature/auth | git -C "$repo" hash-object --stdin) || return 1
  first="$FIXTURE_ROOT/new-layout.worktrees/feature-auth--${first_hash:0:8}"
  output=$(run_wt_create "$repo" feature/auth --no-install --cd 2>"$FIXTURE_ROOT/new-layout-first.log") || return 1
  assert_equal "$output" "$first" "slash branch external path" || return 1

  second_hash=$(printf '%s' feature-auth | git -C "$repo" hash-object --stdin) || return 1
  second="$FIXTURE_ROOT/new-layout.worktrees/feature-auth--${second_hash:0:8}"
  output=$(run_wt_create "$repo" feature-auth --no-install --cd 2>"$FIXTURE_ROOT/new-layout-second.log") || return 1
  assert_equal "$output" "$second" "dash branch external path" || return 1
  [[ "$first" != "$second" ]] || return 1
  [[ -d "$first" && -d "$second" ]] || return 1

  after=$(cat "$exclude_file") || return 1
  assert_equal "$after" "$before" "Git exclude unchanged" || return 1
}

case_creation_normalizes_ascii_slug_and_limits_length() {
  local repo branch output expected long_suffix long_branch long_slug leaf leaf_slug
  repo=$(init_repo "slug-rules") || return 1
  branch='Feat/Áuth'
  expected=$(expected_new_path "$repo" "$branch" "feat-uth") || return 1
  output=$(run_wt_create "$repo" "$branch" --no-install --cd 2>"$FIXTURE_ROOT/slug-unicode.log") || return 1
  assert_equal "$output" "$expected" "lowercase ASCII slug" || return 1

  printf -v long_suffix '%*s' 60 ''
  long_suffix="${long_suffix// /A}"
  long_branch="long/$long_suffix"
  printf -v long_slug '%*s' 43 ''
  long_slug="${long_slug// /a}"
  expected=$(expected_new_path "$repo" "$long_branch" "long-$long_slug") || return 1
  output=$(run_wt_create "$repo" "$long_branch" --no-install --cd 2>"$FIXTURE_ROOT/slug-long.log") || return 1
  assert_equal "$output" "$expected" "48-character slug path" || return 1
  leaf="${output##*/}"
  leaf_slug="${leaf%%--*}"
  [[ "${#leaf_slug}" -le 48 ]] || return 1
}

case_creation_validates_branch_before_filesystem_changes() {
  local repo output
  repo=$(init_repo "invalid-branch") || return 1
  if run_wt_create "$repo" 'invalid//branch' --no-install --cd >"$FIXTURE_ROOT/invalid-branch.out" 2>"$FIXTURE_ROOT/invalid-branch.err"; then
    printf '  invalid branch unexpectedly accepted\n' >&2
    return 1
  fi
  [[ ! -e "$FIXTURE_ROOT/invalid-branch.worktrees" ]] || return 1
  output=$(cat "$FIXTURE_ROOT/invalid-branch.err") || return 1
  assert_contains "$output" "Invalid branch name" "invalid branch error" || return 1
}

case_creation_from_linked_checkout_uses_shared_primary_parent_and_caller_head() {
  local repo source_path output primary_head source_head expected actual
  repo=$(init_repo "linked-creation") || return 1
  source_path="$FIXTURE_ROOT/source-worktree"
  git -C "$repo" worktree add -q -b source/task "$source_path" || return 1
  printf 'unique caller commit\n' > "$source_path/CALLER_HEAD" || return 1
  git -C "$source_path" add CALLER_HEAD || return 1
  git -C "$source_path" commit -qm "unique caller commit" || return 1
  primary_head=$(git -C "$repo" rev-parse HEAD) || return 1
  source_head=$(git -C "$source_path" rev-parse HEAD) || return 1
  output=$(run_wt_create "$source_path" from-linked --no-install --cd 2>"$FIXTURE_ROOT/linked-create.log") || return 1
  expected=$(expected_new_path "$repo" from-linked from-linked) || return 1
  assert_equal "$output" "$expected" "linked creation primary parent" || return 1
  actual=$(git -C "$output" rev-parse HEAD) || return 1
  assert_equal "$actual" "$source_head" "new branch starts at caller HEAD" || return 1
  [[ "$actual" != "$primary_head" ]] || return 1
}

case_creation_preserves_nested_legacy_worktree() {
  local repo legacy new_path expected output
  repo=$(init_repo "legacy-nested") || return 1
  legacy="$repo/.worktrees/legacy"
  mkdir -p "${legacy%/*}" || return 1
  git -C "$repo" worktree add -q -b legacy/branch "$legacy" || return 1
  output=$(run_wt_create "$repo" fresh --no-install --cd 2>"$FIXTURE_ROOT/legacy-new.log") || return 1
  expected=$(expected_new_path "$repo" fresh fresh) || return 1
  assert_equal "$output" "$expected" "new external worktree path" || return 1
  [[ -d "$legacy" ]] || return 1
  new_path=$(run_wt_script "$repo" wt-switch legacy/branch --cd 2>"$FIXTURE_ROOT/legacy-switch.log") || return 1
  assert_equal "$new_path" "$legacy" "legacy path remains usable" || return 1
}

case_creation_refuses_file_and_dangling_symlink_destinations() {
  local repo file_path link_path result
  repo=$(init_repo "occupied-targets") || return 1
  file_path=$(expected_new_path "$repo" file-target file-target) || return 1
  mkdir -p "${file_path%/*}" || return 1
  printf 'keep file\n' > "$file_path" || return 1
  if run_wt_create "$repo" file-target --no-install --cd >"$FIXTURE_ROOT/file-target.out" 2>"$FIXTURE_ROOT/file-target.err"; then
    printf '  creation unexpectedly replaced existing file\n' >&2
    return 1
  fi
  result=$(cat "$file_path") || return 1
  assert_equal "$result" "keep file" "existing file contents" || return 1

  link_path=$(expected_new_path "$repo" link-target link-target) || return 1
  ln -s "$FIXTURE_ROOT/missing-target" "$link_path" || return 1
  if run_wt_create "$repo" link-target --no-install --cd >"$FIXTURE_ROOT/link-target.out" 2>"$FIXTURE_ROOT/link-target.err"; then
    printf '  creation unexpectedly replaced dangling symlink\n' >&2
    return 1
  fi
  [[ -L "$link_path" ]] || return 1
}

case_creation_refuses_non_directory_sibling_parent() {
  local repo sibling_parent output
  repo=$(init_repo "sibling-parent-conflict") || return 1
  sibling_parent="$FIXTURE_ROOT/sibling-parent-conflict.worktrees"
  printf 'preserve sibling data\n' > "$sibling_parent" || return 1
  if run_wt_create "$repo" blocked-by-file --no-install --cd >"$FIXTURE_ROOT/sibling-parent.out" 2>"$FIXTURE_ROOT/sibling-parent.err"; then
    printf '  creation unexpectedly used a non-directory sibling parent\n' >&2
    return 1
  fi
  output=$(cat "$sibling_parent") || return 1
  assert_equal "$output" "preserve sibling data" "sibling conflict preserved" || return 1
  assert_contains "$(cat "$FIXTURE_ROOT/sibling-parent.err")" "not a directory" "sibling conflict diagnostic" || return 1
  git -C "$repo" show-ref --verify --quiet refs/heads/blocked-by-file && return 1
  return 0
}

case_creation_refuses_checked_out_branch_with_actual_path() {
  local repo actual expected output
  repo=$(init_repo "checked-out-branch") || return 1
  actual="$FIXTURE_ROOT/actual-checked-out-path"
  git -C "$repo" worktree add -q -b already/active "$actual" || return 1
  expected=$(expected_new_path "$repo" already/active already-active) || return 1
  if run_wt_create "$repo" already/active --no-install --cd >"$FIXTURE_ROOT/checked-out.out" 2>"$FIXTURE_ROOT/checked-out.err"; then
    printf '  checked-out branch unexpectedly accepted for creation\n' >&2
    return 1
  fi
  output=$(cat "$FIXTURE_ROOT/checked-out.err") || return 1
  assert_contains "$output" "$actual" "checked-out branch actual path" || return 1
  [[ ! -e "$expected" && ! -L "$expected" ]] || return 1
  [[ -d "$actual" ]] || return 1
}

case_open_uses_registered_paths_and_dispatcher() {
  local repo path fakebin output log
  repo=$(init_repo "open-command") || return 1
  path="$FIXTURE_ROOT/open worktree path"
  git -C "$repo" worktree add -q -b open/branch "$path" || return 1
  fakebin="$FIXTURE_ROOT/fake-code-open"
  make_fake_code "$fakebin" || return 1

  log="$FIXTURE_ROOT/code-branch.log"
  output=$(
    export PATH="$fakebin:$PATH" WT_CODE_LOG="$log" WT_CODE_STATUS=0
    run_wt_script "$repo" wt-open open/branch >"$FIXTURE_ROOT/open-branch.out" 2>"$FIXTURE_ROOT/open-branch.err"
  ) || return 1
  read_nul_args "$log" || return 1
  assert_equal "${#CODE_ARGS[@]}" "2" "default editor argument count" || return 1
  assert_equal "${CODE_ARGS[0]}" "--new-window" "default editor window mode" || return 1
  assert_equal "${CODE_ARGS[1]}" "$path" "path passed as one editor argument" || return 1

  log="$FIXTURE_ROOT/code-reuse.log"
  output=$(
    export PATH="$fakebin:$PATH" WT_CODE_LOG="$log" WT_CODE_STATUS=0
    run_wt_script "$repo" wt-open open/branch --reuse-window >"$FIXTURE_ROOT/open-reuse.out" 2>"$FIXTURE_ROOT/open-reuse.err"
  ) || return 1
  read_nul_args "$log" || return 1
  assert_equal "${CODE_ARGS[0]}" "--reuse-window" "reuse editor window mode" || return 1
  assert_equal "${CODE_ARGS[1]}" "$path" "reuse path argument" || return 1

  log="$FIXTURE_ROOT/code-current.log"
  output=$(
    export PATH="$fakebin:$PATH" WT_CODE_LOG="$log" WT_CODE_STATUS=0
    run_wt_script "$repo" wt-open >"$FIXTURE_ROOT/open-current.out" 2>"$FIXTURE_ROOT/open-current.err"
  ) || return 1
  read_nul_args "$log" || return 1
  assert_equal "${CODE_ARGS[0]}" "--new-window" "current checkout default mode" || return 1
  assert_equal "${CODE_ARGS[1]}" "$repo" "current checkout default path" || return 1

  log="$FIXTURE_ROOT/code-dispatch.log"
  output=$(
    export PATH="$fakebin:$PATH" WT_CODE_LOG="$log" WT_CODE_STATUS=0
    run_wt_script "$repo" wt open open/branch --reuse-window >"$FIXTURE_ROOT/open-dispatch.out" 2>"$FIXTURE_ROOT/open-dispatch.err"
  ) || return 1
  read_nul_args "$log" || return 1
  assert_equal "${CODE_ARGS[0]}" "--reuse-window" "dispatcher window mode" || return 1
  assert_equal "${CODE_ARGS[1]}" "$path" "dispatcher path argument" || return 1
}

case_open_rejects_unknown_branch_and_flags_without_editor() {
  local repo fakebin log
  repo=$(init_repo "open-invalid") || return 1
  fakebin="$FIXTURE_ROOT/fake-code-invalid"
  make_fake_code "$fakebin" || return 1
  log="$FIXTURE_ROOT/code-invalid.log"
  if (
    export PATH="$fakebin:$PATH" WT_CODE_LOG="$log" WT_CODE_STATUS=0
    run_wt_script "$repo" wt-open no-such-branch
  ) >"$FIXTURE_ROOT/open-unknown.out" 2>"$FIXTURE_ROOT/open-unknown.err"; then
    printf '  opening unknown branch unexpectedly succeeded\n' >&2
    return 1
  fi
  [[ ! -e "$log" ]] || return 1
  assert_contains "$(cat "$FIXTURE_ROOT/open-unknown.err")" "not found" "unknown branch error" || return 1
  if (
    export PATH="$fakebin:$PATH" WT_CODE_LOG="$log" WT_CODE_STATUS=0
    run_wt_script "$repo" wt-open --invalid
  ) >"$FIXTURE_ROOT/open-bad-flag.out" 2>"$FIXTURE_ROOT/open-bad-flag.err"; then
    printf '  opening with invalid flag unexpectedly succeeded\n' >&2
    return 1
  fi
  [[ ! -e "$log" ]] || return 1
  assert_contains "$(cat "$FIXTURE_ROOT/open-bad-flag.err")" "Unknown option" "invalid flag error" || return 1
}

case_open_reports_editor_failure_and_missing_cli() {
  local repo fakebin minimal_bin status stderr executable
  repo=$(init_repo "open-errors") || return 1
  fakebin="$FIXTURE_ROOT/fake-code-failure"
  make_fake_code "$fakebin" || return 1
  if (
    export PATH="$fakebin:$PATH" WT_CODE_LOG="$FIXTURE_ROOT/code-failure.log" WT_CODE_STATUS=17
    run_wt_script "$repo" wt-open
  ) >"$FIXTURE_ROOT/open-failure.out" 2>"$FIXTURE_ROOT/open-failure.err"; then
    printf '  editor failure unexpectedly succeeded\n' >&2
    return 1
  else
    status=$?
  fi
  assert_equal "$status" "17" "editor exit status" || return 1
  stderr=$(cat "$FIXTURE_ROOT/open-failure.err") || return 1
  assert_contains "$stderr" "VS Code failed to open" "editor failure diagnostic" || return 1

  minimal_bin="$FIXTURE_ROOT/no-code-bin"
  mkdir -p "$minimal_bin" || return 1
  for executable in bash env git dirname; do
    ln -s "$(command -v "$executable")" "$minimal_bin/$executable" || return 1
  done
  if (
    export PATH="$minimal_bin"
    run_wt_script "$repo" wt-open
  ) >"$FIXTURE_ROOT/open-missing.out" 2>"$FIXTURE_ROOT/open-missing.err"; then
    printf '  open unexpectedly succeeded without code CLI\n' >&2
    return 1
  else
    status=$?
  fi
  assert_equal "$status" "127" "missing CLI status" || return 1
  stderr=$(cat "$FIXTURE_ROOT/open-missing.err") || return 1
  assert_contains "$stderr" "code" "missing CLI diagnostic" || return 1
}

case_create_code_flags_and_output_contract() {
  local repo fakebin path expected output log status stderr
  repo=$(init_repo "create-code") || return 1
  fakebin="$FIXTURE_ROOT/fake-code-create"
  make_fake_code "$fakebin" || return 1
  log="$FIXTURE_ROOT/create-default-code.log"
  expected=$(expected_new_path "$repo" no-editor no-editor) || return 1
  output=$(
    export PATH="$fakebin:$PATH" WT_CODE_LOG="$log" WT_CODE_STATUS=0
    run_wt_create "$repo" no-editor --no-install --cd 2>"$FIXTURE_ROOT/create-default.log"
  ) || return 1
  assert_equal "$output" "$expected" "creation without editor stdout" || return 1
  [[ ! -e "$log" ]] || return 1

  if run_wt_create "$repo" reuse-without-code --no-install --reuse-window --cd >"$FIXTURE_ROOT/reuse-without-code.out" 2>"$FIXTURE_ROOT/reuse-without-code.err"; then
    printf '  --reuse-window unexpectedly accepted without --code\n' >&2
    return 1
  fi
  expected=$(expected_new_path "$repo" reuse-without-code reuse-without-code) || return 1
  [[ ! -e "$expected" && ! -L "$expected" ]] || return 1
  [[ ! -s "$FIXTURE_ROOT/reuse-without-code.out" ]] || return 1
  git -C "$repo" show-ref --verify --quiet refs/heads/reuse-without-code && return 1
  assert_contains "$(cat "$FIXTURE_ROOT/reuse-without-code.err")" "requires --code" "reuse without code error" || return 1

  log="$FIXTURE_ROOT/create-code-success.log"
  expected=$(expected_new_path "$repo" with-code with-code) || return 1
  output=$(
    export PATH="$fakebin:$PATH" WT_CODE_LOG="$log" WT_CODE_STATUS=0
    run_wt_script "$repo" wt create with-code --no-install --code --cd 2>"$FIXTURE_ROOT/create-code-success.err"
  ) || return 1
  assert_equal "$output" "$expected" "--code machine stdout" || return 1
  assert_contains "$(cat "$FIXTURE_ROOT/create-code-success.err")" "fake code stdout" "editor output on stderr in machine mode" || return 1
  read_nul_args "$log" || return 1
  assert_equal "${CODE_ARGS[0]}" "--new-window" "create editor default mode" || return 1
  assert_equal "${CODE_ARGS[1]}" "$expected" "create editor path argument" || return 1

  log="$FIXTURE_ROOT/create-code-reuse.log"
  expected=$(expected_new_path "$repo" reuse-code reuse-code) || return 1
  output=$(
    export PATH="$fakebin:$PATH" WT_CODE_LOG="$log" WT_CODE_STATUS=0
    run_wt_create "$repo" reuse-code --no-install --code --reuse-window --cd 2>"$FIXTURE_ROOT/create-code-reuse.err"
  ) || return 1
  assert_equal "$output" "$expected" "reuse editor machine stdout" || return 1
  read_nul_args "$log" || return 1
  assert_equal "${CODE_ARGS[0]}" "--reuse-window" "create reuse editor mode" || return 1
  assert_equal "${CODE_ARGS[1]}" "$expected" "create reuse path argument" || return 1

  log="$FIXTURE_ROOT/create-code-failure.log"
  expected=$(expected_new_path "$repo" code-fails code-fails) || return 1
  if (
    export PATH="$fakebin:$PATH" WT_CODE_LOG="$log" WT_CODE_STATUS=23
    run_wt_create "$repo" code-fails --no-install --code --cd
  ) >"$FIXTURE_ROOT/create-code-failure.out" 2>"$FIXTURE_ROOT/create-code-failure.err"; then
    printf '  create unexpectedly succeeded after editor failure\n' >&2
    return 1
  else
    status=$?
  fi
  [[ "$status" -ne 0 ]] || return 1
  [[ ! -s "$FIXTURE_ROOT/create-code-failure.out" ]] || return 1
  [[ -d "$expected" ]] || return 1
  git -C "$expected" branch --show-current | grep -qx 'code-fails' || return 1
  stderr=$(cat "$FIXTURE_ROOT/create-code-failure.err") || return 1
  assert_contains "$stderr" "Worktree creation succeeded" "create failure retains worktree message" || return 1
  assert_contains "$stderr" "opening in VS Code failed" "create failure opening diagnostic" || return 1
}

case_port_slots_allocate_reuse_and_display() {
  local repo first second third first_slot_file slot output manual
  repo=$(init_repo "port-slots") || return 1

  output=$(run_wt_create "$repo" slot-one --no-install --cd 2>"$FIXTURE_ROOT/slot-one.log") || return 1
  first="$output"
  first_slot_file=$(slot_file_for_path "$first") || return 1
  slot=$(cat "$first_slot_file") || return 1
  assert_equal "$slot" "1" "first worktree slot" || return 1

  output=$(run_wt_create "$repo" slot-two --no-install --cd 2>"$FIXTURE_ROOT/slot-two.log") || return 1
  second="$output"
  slot=$(cat "$(slot_file_for_path "$second")") || return 1
  assert_equal "$slot" "2" "second worktree slot" || return 1
  assert_contains "$(cat "$FIXTURE_ROOT/slot-two.log")" "port offset 200" "second slot port offset" || return 1
  output=$(run_wt_script "$repo" wt-info slot-two 2>"$FIXTURE_ROOT/slot-info.log") || return 1
  assert_contains "$output" "Slot:          2" "info displays linked slot" || return 1
  output=$(run_wt_script "$repo" wt-info main 2>"$FIXTURE_ROOT/primary-slot-info.log") || return 1
  assert_contains "$output" "Slot:          0 (primary)" "info displays primary slot" || return 1

  run_wt_script "$repo" wt-remove slot-one --force >"$FIXTURE_ROOT/slot-remove.out" 2>"$FIXTURE_ROOT/slot-remove.err" || return 1
  [[ ! -e "$first_slot_file" ]] || return 1
  output=$(run_wt_create "$repo" slot-three --no-install --cd 2>"$FIXTURE_ROOT/slot-three.log") || return 1
  third="$output"
  slot=$(cat "$(slot_file_for_path "$third")") || return 1
  assert_equal "$slot" "1" "reused lowest slot" || return 1

  manual="$FIXTURE_ROOT/manual-without-slot"
  git -C "$repo" worktree add -q -b manual/old "$manual" || return 1
  output=$(run_wt_script "$repo" wt-info manual/old 2>"$FIXTURE_ROOT/manual-slot-info.log") || return 1
  assert_contains "$output" "Slot:          none" "info reports legacy slot absence" || return 1
}

case_concurrent_creates_receive_distinct_slots() {
  local repo fakebin barrier real_git path_one path_two slot_file_one slot_file_two
  local slot_one slot_two status_one status_two attempt
  repo=$(init_repo "concurrent-slots") || return 1
  git -C "$repo" branch agent/one || return 1
  git -C "$repo" branch agent/two || return 1
  fakebin="$FIXTURE_ROOT/delayed-git"
  barrier="$FIXTURE_ROOT/concurrent-slot-barrier"
  real_git=$(command -v git) || return 1
  make_delayed_git "$fakebin" || return 1
  mkdir -p "$barrier" || return 1

  (
    export PATH="$fakebin:$PATH"
    export TEST_REAL_GIT="$real_git" TEST_SLOT_BARRIER="$barrier" TEST_CREATE_ID=one
    run_wt_create "$repo" agent/one --no-install --cd >"$barrier/path.one" 2>"$barrier/error.one"
    printf '%s\n' "$?" > "$barrier/status.one"
  ) &
  local pid_one=$!
  (
    export PATH="$fakebin:$PATH"
    export TEST_REAL_GIT="$real_git" TEST_SLOT_BARRIER="$barrier" TEST_CREATE_ID=two
    run_wt_create "$repo" agent/two --no-install --cd >"$barrier/path.two" 2>"$barrier/error.two"
    printf '%s\n' "$?" > "$barrier/status.two"
  ) &
  local pid_two=$!

  if ! wait_for_files "$barrier/added.one" "$barrier/added.two" 500; then
    : > "$barrier/release-add"
    : > "$barrier/release-scan"
    wait "$pid_one" 2>/dev/null || true
    wait "$pid_two" 2>/dev/null || true
    printf '  both concurrent worktrees were not created in time\n' >&2
    return 1
  fi
  : > "$barrier/release-add"

  for ((attempt = 0; attempt < 100; attempt++)); do
    if [[ -e "$barrier/captured.one" && -e "$barrier/captured.two" ]]; then
      break
    fi
    sleep 0.01
  done
  : > "$barrier/release-scan"
  wait "$pid_one" 2>/dev/null || true
  wait "$pid_two" 2>/dev/null || true

  status_one=$(cat "$barrier/status.one") || return 1
  status_two=$(cat "$barrier/status.two") || return 1
  assert_equal "$status_one" "0" "first concurrent create status" || return 1
  assert_equal "$status_two" "0" "second concurrent create status" || return 1
  path_one=$(cat "$barrier/path.one") || return 1
  path_two=$(cat "$barrier/path.two") || return 1
  slot_file_one=$(slot_file_for_path "$path_one") || return 1
  slot_file_two=$(slot_file_for_path "$path_two") || return 1
  slot_one=$(cat "$slot_file_one") || return 1
  slot_two=$(cat "$slot_file_two") || return 1
  [[ "$slot_one" != "$slot_two" ]] || {
    printf '  concurrent creates both received slot %s\n' "$slot_one" >&2
    return 1
  }
}

case_failed_install_keeps_assigned_slot() {
  local repo fakebin expected status slot_file slot
  repo=$(init_repo "slot-before-install") || return 1
  printf '{}\n' > "$repo/package-lock.json" || return 1
  git -C "$repo" add package-lock.json || return 1
  git -C "$repo" commit -qm "add package lock" || return 1
  fakebin="$FIXTURE_ROOT/failing-npm"
  make_fake_npm "$fakebin" || return 1
  expected=$(expected_new_path "$repo" install-fails install-fails) || return 1

  if (
    export PATH="$fakebin:$PATH"
    run_wt_create "$repo" install-fails --cd
  ) >"$FIXTURE_ROOT/install-failure.out" 2>"$FIXTURE_ROOT/install-failure.err"; then
    printf '  fake npm failure unexpectedly succeeded\n' >&2
    return 1
  else
    status=$?
  fi
  assert_equal "$status" "42" "dependency install failure status" || return 1
  [[ -d "$expected" ]] || return 1
  [[ ! -s "$FIXTURE_ROOT/install-failure.out" ]] || return 1
  slot_file=$(slot_file_for_path "$expected") || return 1
  [[ -f "$slot_file" ]] || {
    printf '  failed-install worktree has no slot file\n' >&2
    return 1
  }
  slot=$(cat "$slot_file") || return 1
  assert_equal "$slot" "1" "slot survives dependency failure" || return 1
}

case_missing_flock_fails_before_worktree_creation() {
  local repo minimal_bin stderr
  repo=$(init_repo "missing-flock") || return 1
  minimal_bin="$FIXTURE_ROOT/no-flock-bin"
  make_minimal_worktree_path "$minimal_bin" || return 1

  if (
    export PATH="$minimal_bin"
    run_wt_create "$repo" no-lock --no-install --cd
  ) >"$FIXTURE_ROOT/no-flock.out" 2>"$FIXTURE_ROOT/no-flock.err"; then
    printf '  creation unexpectedly proceeded without flock\n' >&2
    return 1
  fi
  [[ ! -s "$FIXTURE_ROOT/no-flock.out" ]] || return 1
  git -C "$repo" show-ref --verify --quiet refs/heads/no-lock && return 1
  [[ ! -e "$FIXTURE_ROOT/missing-flock.worktrees" ]] || return 1
  stderr=$(cat "$FIXTURE_ROOT/no-flock.err") || return 1
  assert_contains "$stderr" "flock" "missing lock utility diagnostic" || return 1
}

case_slot_lock_releases_after_allocation_error() {
  local repo manual manual_slot lock_file output status stderr recovered slot
  repo=$(init_repo "slot-lock-error") || return 1
  manual="$FIXTURE_ROOT/slot-lock-invalid-metadata"
  git -C "$repo" worktree add -q -b manual/invalid-slot "$manual" || return 1
  manual_slot=$(slot_file_for_path "$manual") || return 1
  printf 'invalid\n' > "$manual_slot" || return 1
  lock_file="$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir)/wt-slot.lock"

  if run_wt_create "$repo" allocation-fails --no-install --cd >"$FIXTURE_ROOT/slot-lock-error.out" 2>"$FIXTURE_ROOT/slot-lock-error.err"; then
    printf '  slot allocation unexpectedly accepted invalid metadata\n' >&2
    return 1
  else
    status=$?
  fi
  [[ "$status" -ne 0 ]] || return 1
  stderr=$(cat "$FIXTURE_ROOT/slot-lock-error.err") || return 1
  assert_contains "$stderr" "Invalid worktree slot file" "allocation error diagnostic" || return 1
  if ! flock -n "$lock_file" -c ':'; then
    printf '  port-slot lock remained held after allocation failure\n' >&2
    return 1
  fi

  printf '1\n' > "$manual_slot" || return 1
  recovered=$(run_wt_create "$repo" allocation-recovers --no-install --cd 2>"$FIXTURE_ROOT/slot-lock-recovered.log") || return 1
  slot=$(cat "$(slot_file_for_path "$recovered")") || return 1
  assert_equal "$slot" "2" "slot assignment after lock recovery" || return 1
}

case_port_offsets_rewrite_only_newly_copied_files() {
  local repo output expected_file env_file
  repo=$(init_repo "port-env-rewrite") || return 1
  printf 'PORT=3000\nDB_PORT="5432"\nexport API_PORT=8080\nPORT_NAME=x\nSUPPORT=1\nHOST=localhost\n' > "$repo/.env.example" || return 1
  git -C "$repo" add .env.example || return 1
  git -C "$repo" commit -qm "add environment example" || return 1
  expected_file="$FIXTURE_ROOT/port-env-expected"
  printf 'PORT=3010\nDB_PORT="5442"\nexport API_PORT=8090\nPORT_NAME=x\nSUPPORT=1\nHOST=localhost\n' > "$expected_file" || return 1

  output=$(
    export WT_PORT_STEP=10
    run_wt_create "$repo" env-offset --no-install --cd 2>"$FIXTURE_ROOT/env-offset.log"
  ) || return 1
  env_file="$output/.env"
  if ! cmp -s "$expected_file" "$env_file"; then
    diff -u "$expected_file" "$env_file" >&2
    return 1
  fi
  assert_contains "$(cat "$FIXTURE_ROOT/env-offset.log")" "PORT: 3000 -> 3010" "PORT rewrite log" || return 1
  assert_contains "$(cat "$FIXTURE_ROOT/env-offset.log")" "DB_PORT: 5432 -> 5442" "quoted DB_PORT rewrite log" || return 1
  assert_contains "$(cat "$FIXTURE_ROOT/env-offset.log")" "API_PORT: 8080 -> 8090" "exported API_PORT rewrite log" || return 1
}

case_port_rewrite_preserves_non_newline_bytes() {
  local repo output expected_file env_file
  repo=$(init_repo "env-line-endings") || return 1
  printf 'PORT=3000\nHOST=localhost' > "$repo/.env.example" || return 1
  git -C "$repo" add .env.example || return 1
  git -C "$repo" commit -qm "add environment example without final newline" || return 1
  expected_file="$FIXTURE_ROOT/env-line-endings-expected"
  printf 'PORT=3100\nHOST=localhost' > "$expected_file" || return 1
  output=$(run_wt_create "$repo" env-line-endings --no-install --cd 2>"$FIXTURE_ROOT/env-line-endings.log") || return 1
  env_file="$output/.env"
  cmp -s "$expected_file" "$env_file" || return 1
}

case_port_offset_overflow_is_unchanged_and_warned() {
  local repo output expected_file env_file log
  repo=$(init_repo "port-overflow") || return 1
  printf 'PORT=65500\nAPI_PORT=100\n' > "$repo/.env.example" || return 1
  git -C "$repo" add .env.example || return 1
  git -C "$repo" commit -qm "add overflow environment example" || return 1
  expected_file="$FIXTURE_ROOT/port-overflow-expected"
  printf 'PORT=65500\nAPI_PORT=200\n' > "$expected_file" || return 1
  log="$FIXTURE_ROOT/port-overflow.log"
  output=$(run_wt_create "$repo" overflow --no-install --cd 2>"$log") || return 1
  env_file="$output/.env"
  if ! cmp -s "$expected_file" "$env_file"; then
    diff -u "$expected_file" "$env_file" >&2
    return 1
  fi
  assert_contains "$(cat "$log")" "exceeds 65535" "overflow warning" || return 1
}

case_preexisting_env_is_not_rewritten() {
  local repo output expected_file env_file
  repo=$(init_repo "preexisting-env") || return 1
  printf 'PORT=3000\n' > "$repo/.env.example" || return 1
  printf 'PORT=9123\nHOST=existing\n' > "$repo/.env" || return 1
  git -C "$repo" add .env.example .env || return 1
  git -C "$repo" commit -qm "add preexisting environment file" || return 1
  expected_file="$FIXTURE_ROOT/preexisting-env-expected"
  printf 'PORT=9123\nHOST=existing\n' > "$expected_file" || return 1
  output=$(run_wt_create "$repo" preexisting-env --no-install --cd 2>"$FIXTURE_ROOT/preexisting-env.log") || return 1
  env_file="$output/.env"
  if ! cmp -s "$expected_file" "$env_file"; then
    diff -u "$expected_file" "$env_file" >&2
    return 1
  fi
}

case_no_port_offset_keeps_copy_unchanged_but_records_slot() {
  local repo output expected_file env_file slot_file slot
  repo=$(init_repo "no-port-offset") || return 1
  printf 'PORT=3000\nAPI_PORT="8080"\n' > "$repo/.env.example" || return 1
  git -C "$repo" add .env.example || return 1
  git -C "$repo" commit -qm "add environment example" || return 1
  expected_file="$FIXTURE_ROOT/no-port-offset-expected"
  printf 'PORT=3000\nAPI_PORT="8080"\n' > "$expected_file" || return 1
  output=$(run_wt_create "$repo" skip-offset --no-install --no-port-offset --cd 2>"$FIXTURE_ROOT/no-port-offset.log") || return 1
  env_file="$output/.env"
  if ! cmp -s "$expected_file" "$env_file"; then
    diff -u "$expected_file" "$env_file" >&2
    return 1
  fi
  slot_file=$(slot_file_for_path "$output") || return 1
  slot=$(cat "$slot_file") || return 1
  assert_equal "$slot" "1" "slot retained without offset" || return 1
}

case_invalid_port_step_fails_before_creation() {
  local repo expected stderr
  repo=$(init_repo "invalid-port-step") || return 1
  expected=$(expected_new_path "$repo" bad-step bad-step) || return 1
  if (
    export WT_PORT_STEP=0
    run_wt_create "$repo" bad-step --no-install --cd
  ) >"$FIXTURE_ROOT/invalid-port-step.out" 2>"$FIXTURE_ROOT/invalid-port-step.err"; then
    printf '  zero port step unexpectedly accepted\n' >&2
    return 1
  fi
  [[ ! -e "$expected" && ! -L "$expected" ]] || return 1
  git -C "$repo" show-ref --verify --quiet refs/heads/bad-step && return 1
  [[ ! -s "$FIXTURE_ROOT/invalid-port-step.out" ]] || return 1
  stderr=$(cat "$FIXTURE_ROOT/invalid-port-step.err") || return 1
  assert_contains "$stderr" "WT_PORT_STEP" "invalid port step diagnostic" || return 1
}

case_hook_receives_worktree_port_environment() {
  local repo output expected hook_file
  repo=$(init_repo "port-hook") || return 1
  cat > "$repo/.worktree-setup.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$WT_SLOT" "$WT_PORT_OFFSET" "$WT_BRANCH" "$WT_PATH" "$WT_PRIMARY_ROOT" > "$WORKTREE_TEST_HOOK_OUTPUT"
EOF
  git -C "$repo" add .worktree-setup.sh || return 1
  git -C "$repo" commit -qm "add worktree setup hook" || return 1
  hook_file="$FIXTURE_ROOT/hook-environment"
  output=$(
    export WORKTREE_TEST_HOOK_OUTPUT="$hook_file"
    run_wt_create "$repo" hook-branch --no-install --cd 2>"$FIXTURE_ROOT/hook-run.log"
  ) || return 1
  expected="$FIXTURE_ROOT/hook-expected"
  printf '1\n100\nhook-branch\n%s\n%s\n' "$output" "$repo" > "$expected" || return 1
  if ! cmp -s "$expected" "$hook_file"; then
    diff -u "$expected" "$hook_file" >&2
    return 1
  fi
}

run_case() {
  local name="$1"
  local test_function="$2"
  CASES=$((CASES + 1))
  if "$test_function"; then
    printf 'PASS: %s\n' "$name"
  else
    printf 'FAIL: %s\n' "$name" >&2
    FAILURES=$((FAILURES + 1))
  fi
}

run_case "create local branch" case_create_local_branch
run_case "create origin tracking branch" case_create_origin_branch
run_case "create --cd prints one path" case_create_prints_one_path
run_case "refuse existing directory" case_refuse_existing_directory
run_case "creation uses external hashed paths without exclude changes" case_creation_uses_external_hashed_paths_without_exclude_changes
run_case "creation normalizes ASCII slug and limits length" case_creation_normalizes_ascii_slug_and_limits_length
run_case "creation validates branch before filesystem changes" case_creation_validates_branch_before_filesystem_changes
run_case "creation from linked checkout uses shared primary parent and caller HEAD" case_creation_from_linked_checkout_uses_shared_primary_parent_and_caller_head
run_case "creation preserves nested legacy worktree" case_creation_preserves_nested_legacy_worktree
run_case "creation refuses file and dangling symlink destinations" case_creation_refuses_file_and_dangling_symlink_destinations
run_case "creation refuses non-directory sibling parent" case_creation_refuses_non_directory_sibling_parent
run_case "creation refuses checked-out branch with actual path" case_creation_refuses_checked_out_branch_with_actual_path
run_case "open uses registered paths and dispatcher" case_open_uses_registered_paths_and_dispatcher
run_case "open rejects unknown branch and flags without editor" case_open_rejects_unknown_branch_and_flags_without_editor
run_case "open reports editor failure and missing CLI" case_open_reports_editor_failure_and_missing_cli
run_case "create code flags and output contract" case_create_code_flags_and_output_contract
run_case "port slots allocate, reuse, and display" case_port_slots_allocate_reuse_and_display
run_case "concurrent creates receive distinct slots" case_concurrent_creates_receive_distinct_slots
run_case "failed install keeps assigned slot" case_failed_install_keeps_assigned_slot
run_case "missing flock fails before worktree creation" case_missing_flock_fails_before_worktree_creation
run_case "slot lock releases after allocation error" case_slot_lock_releases_after_allocation_error
run_case "port offsets rewrite only copied env files" case_port_offsets_rewrite_only_newly_copied_files
run_case "port rewrite preserves bytes without final newline" case_port_rewrite_preserves_non_newline_bytes
run_case "port offset overflow stays unchanged" case_port_offset_overflow_is_unchanged_and_warned
run_case "preexisting env is not rewritten" case_preexisting_env_is_not_rewritten
run_case "no port offset keeps env unchanged and records slot" case_no_port_offset_keeps_copy_unchanged_but_records_slot
run_case "invalid port step fails before creation" case_invalid_port_step_fails_before_creation
run_case "setup hook receives port environment" case_hook_receives_worktree_port_environment
run_case "registry lookup from primary and linked checkouts" case_registry_lookup_from_primary_and_linked_checkouts
run_case "registry follows arbitrary and moved paths" case_registry_follows_arbitrary_and_moved_paths
run_case "similarly named branches resolve exactly" case_similarly_named_branches_resolve_exactly
run_case "list preserves paths and labels detached worktrees" case_list_preserves_paths_and_labels_detached
run_case "switch fzf selection keeps machine output clean" case_switch_fzf_selection_keeps_machine_output_clean
run_case "bare repository is rejected explicitly" case_bare_repository_is_rejected_explicitly
run_case "remove uses registry and preserves unrelated checkout" case_remove_uses_registry_and_preserves_unrelated_checkout
run_case "remove refuses caller checkout without side effects" case_remove_refuses_callers_checkout_without_side_effects
run_case "merge from linked checkout targets primary" case_merge_from_linked_checkout_targets_primary
run_case "merge preserves --no-ff" case_merge_no_ff_flag_is_preserved
run_case "merge refuses dirty primary without mutation" case_merge_refuses_dirty_primary_without_mutation
run_case "merge refuses locked target without mutation" case_merge_refuses_locked_target_without_mutation

if (( FAILURES > 0 )); then
  printf 'FAILED: %d of %d cases\n' "$FAILURES" "$CASES" >&2
  exit 1
fi

printf 'All %d worktree cases passed.\n' "$CASES"
