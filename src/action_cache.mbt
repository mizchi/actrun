///|
/// The directory that caches are kept under: the cache scope when one is given,
/// else the workspace. `actrun workflow run` gives the repository the run comes
/// from, so that runs in fresh worktree/tmp workspaces (`ws-<time>`) restore what
/// earlier runs saved, as GitHub scopes caches by repository.
fn cache_scope_root(workspace_root : String, cache_scope : String) -> String {
  if cache_scope.length() > 0 {
    cache_scope
  } else {
    workspace_root
  }
}

///|
/// The name of a scope's directory in the cache store: its normalized absolute
/// path with `/` written as `__`, as in the other stores, and `_` and `:` as
/// `_5f` and `_3a`, so that two scopes never share a directory (`/a/b` and
/// `/a__b` would). A path without `_` or `:` keeps the name it had before.
/// A name longer than 200 bytes (a file name has at most 255) is `_h` and the
/// SHA-256 of the path instead; the others start with `__`.
pub fn cache_scope_key(scope_root : String) -> String {
  let path = normalize_exec_path(
    absolute_exec_path(resolve_task_cwd(scope_root, "")),
  )
  let key = StringBuilder()
  for ch in path {
    match ch {
      '/' => key.write_string("__")
      '_' => key.write_string("_5f")
      ':' => key.write_string("_3a")
      _ => key.write_char(ch)
    }
  }
  let name = key.to_string()
  if @utf8.encode(name).length() <= 200 {
    return name
  }
  "_h" + @crypto.bytes_to_hex_string(@crypto.sha256(@utf8.encode(path)))
}

///|
/// Saves copy their entry into a directory of their own under this directory
/// of the cache root, and rename it to the entry when it is complete. It is
/// beside the scopes' stores, not in one, so that no cache key names it, and no
/// scope does either (`cache_scope_key` writes `_` as `_5f`).
fn cache_staging_dir_name() -> String {
  "__actrun_staging"
}

///|
/// Each scope's count of saves is in a directory of its own (named as its store
/// is) under this directory of the cache root, with the lock that a save holds
/// while it counts and while it publishes its entry. It is beside the stores for
/// the reason the staging directory is.
fn cache_sequence_dir_name() -> String {
  "__actrun_sequence"
}

///|
/// Whether a name in the cache root is one of actrun's own directories (of
/// saves in progress, and ones that were cut off, or of the scopes' counts),
/// not a scope's store.
pub fn is_cache_internal_dir(name : String) -> Bool {
  name == cache_staging_dir_name() || name == cache_sequence_dir_name()
}

///|
fn cache_base_root() -> String {
  let configured = @env.get_env_var("ACTRUN_CACHE_ROOT").unwrap_or(
    "_build/actrun/cache",
  )
  ignore(ensure_exec_dir_recursive(configured))
  absolute_exec_path(configured)
}

///|
fn cache_store_root(scope_root : String) -> String {
  let root = cache_base_root() + "/" + cache_scope_key(scope_root)
  ignore(ensure_exec_dir_recursive(root))
  root
}

///|
fn cache_sequence_root(scope_root : String) -> String {
  cache_base_root() +
  "/" +
  cache_sequence_dir_name() +
  "/" +
  cache_scope_key(scope_root)
}

///|
fn cache_sequence_path(scope_root : String) -> String {
  cache_sequence_root(scope_root) + "/count"
}

///|
/// Where a store kept its count before the counts moved out of the stores.
fn legacy_cache_sequence_path(scope_root : String) -> String {
  cache_store_root(scope_root) + "/__actrun_sequence.txt"
}

///|
fn cache_key_metadata_path(cache_root : String) -> String {
  cache_root + "/__actrun_cache_key.txt"
}

///|
fn cache_sequence_metadata_path(cache_root : String) -> String {
  cache_root + "/__actrun_cache_sequence.txt"
}

///|
fn cache_store_path(scope_root : String, key : String) -> String {
  cache_store_root(scope_root) + "/" + sanitize_task_id(key)
}

///|
#warnings("-deprecated")
fn action_cache_parse_int64(value : StringView) -> Int64 raise {
  @string.parse_int64(value)
}

///|
fn read_exec_int(path : String) -> Int32? {
  guard read_exec_text(path) is Some(content) else { return None }
  let trimmed = content.trim(chars=" \t\r\n").to_owned()
  if trimmed.length() == 0 {
    return None
  }
  let parsed = action_cache_parse_int64(trimmed) catch { _ => return None }
  Some(parsed.to_int())
}

///|
/// Run `f` holding the scope's lock, which saves to the scope take to count
/// themselves and to publish their entries; None when it cannot be had.
async fn[T] with_cache_scope_lock(
  scope_root : String,
  f : async () -> T?,
) -> T? {
  let sequence_root = cache_sequence_root(scope_root)
  if !exec_ensure_dir_shared(sequence_root) {
    return None
  }
  exec_with_exclusive_lock(sequence_root + "/lock", f)
}

///|
/// Count a save in its scope, and give the save's sequence: one more than the
/// scope's count so far, which ranks its entry above every entry counted
/// before it. Saves count under the scope's lock, so no two get one sequence,
/// and a save that is slow to write its count does not set the count back.
async fn next_cache_sequence(scope_root : String) -> Int32? {
  let sequence_root = cache_sequence_root(scope_root)
  let sequence_path = cache_sequence_path(scope_root)
  with_cache_scope_lock(scope_root, () => {
    // a store that an earlier actrun counted in carries on from its count
    let count = match read_exec_int(sequence_path) {
      Some(count) => count
      None => read_exec_int(legacy_cache_sequence_path(scope_root)).unwrap_or(0)
    }
    let next = count + 1
    // Replace the count whole: a save that dies while it writes leaves the old
    // count, not a file cut short (read as no count, which would start the
    // count over and rank new entries below the old ones).
    let next_path = sequence_root + "/count.next"
    if write_exec_text(next_path, next.to_string()) &&
      exec_rename_replace(next_path, sequence_path) {
      Some(next)
    } else {
      None
    }
  })
}

///|
/// Write a save's key and sequence into its staging directory.
async fn write_cache_metadata(
  scope_root : String,
  key : String,
  cache_root : String,
) -> Bool {
  guard next_cache_sequence(scope_root) is Some(sequence) else { return false }
  if !write_exec_text(cache_key_metadata_path(cache_root), key) {
    return false
  }
  write_exec_text(
    cache_sequence_metadata_path(cache_root),
    sequence.to_string(),
  )
}

///|
fn read_cache_entry_key(cache_root : String) -> String? {
  let key_path = cache_key_metadata_path(cache_root)
  if @xfs.path_exists(key_path) {
    return read_exec_text(key_path).map(text => {
      text.trim(chars=" \t\r\n").to_owned()
    })
  }
  None
}

///|
/// An entry is complete once its key file is written, which a save does last:
/// an entry that a save left behind half-written (or is still writing) is not a hit.
fn cache_entry_complete(cache_root : String) -> Bool {
  @xfs.path_exists(cache_key_metadata_path(cache_root))
}

///|
fn read_cache_entry_sequence(cache_root : String) -> Int32 {
  read_exec_int(cache_sequence_metadata_path(cache_root)).unwrap_or(0)
}

///|
fn restore_key_candidates(
  key : String,
  restore_keys_input : String,
) -> Array[String] {
  let candidates : Array[String] = []
  candidates.push(key)
  for restore_key in split_nonempty_lines(restore_keys_input) {
    candidates.push(restore_key)
  }
  candidates
}

///|
priv enum CacheRestoreLookup {
  Exact(String)
  Partial(String)
  Miss
  Err(String)
}

///|
fn resolve_cache_restore_lookup(
  scope_root : String,
  key : String,
  restore_keys_input : String,
) -> CacheRestoreLookup {
  if cache_entry_complete(cache_store_path(scope_root, key)) {
    return Exact(key)
  }
  let store_root = cache_store_root(scope_root)
  let entries = try @xfs.read_dir(store_root) catch {
    _ => return Err("failed to inspect cache store")
  } noraise {
    value => value
  }
  let candidates = restore_key_candidates(key, restore_keys_input)
  for candidate in candidates {
    let mut selected_key = ""
    let mut selected_sequence = -1
    for entry in entries {
      if entry == "__actrun_sequence.txt" {
        continue
      }
      let entry_root = store_root + "/" + entry
      guard read_cache_entry_key(entry_root) is Some(entry_key) else {
        continue
      }
      let sequence = read_cache_entry_sequence(entry_root)
      if entry_key.has_prefix(candidate) && sequence >= selected_sequence {
        selected_key = entry_key
        selected_sequence = sequence
      }
    }
    if selected_key.length() > 0 {
      return Partial(selected_key)
    }
  }
  Miss
}

///|
fn workspace_relative_store_path(
  workspace_root : String,
  resolved_path : String,
) -> String? {
  let workspace_abs = normalize_exec_path(
    absolute_exec_path(resolve_task_cwd(workspace_root, "")),
  )
  let resolved_abs = normalize_exec_path(absolute_exec_path(resolved_path))
  if resolved_abs == workspace_abs {
    return Some("__root__")
  }
  let prefix = workspace_abs + "/"
  if resolved_abs.has_prefix(prefix) {
    return Some(
      exec_text_slice(resolved_abs, prefix.length(), resolved_abs.length()),
    )
  }
  None
}

///|
fn normalize_cache_path(path : String) -> String {
  let trimmed = path.trim(chars=" \t\r\n").to_owned()
  if trimmed.has_prefix("~/") {
    let home = @env.get_env_var("HOME").unwrap_or("")
    if home.length() > 0 {
      return home + exec_text_slice(trimmed, 1, trimmed.length())
    }
  }
  if trimmed == "~" {
    return @env.get_env_var("HOME").unwrap_or(trimmed)
  }
  trimmed
}

///|
fn normalize_cache_paths(paths : Array[String]) -> Array[String] {
  let result : Array[String] = []
  for path in paths {
    result.push(normalize_cache_path(path))
  }
  result
}

///|
/// Take away a directory without a key file at an entry's place: one that an
/// older actrun left behind from a failed save. Saves publish under the scope's
/// lock, so no other save publishes an entry there meanwhile. A writer that
/// does not take that lock still could (an older actrun, which writes entries
/// in place, or a save of the other build: the native and JS locks do not
/// exclude each other), so the directory is renamed to `aside` first, and put
/// back if it turns out to be a complete entry. Gives whether it was left at
/// `aside`, for the caller to remove.
async fn set_aside_stale_cache_entry(
  cache_root : String,
  aside : String,
) -> Bool {
  if !exec_rename_no_replace(cache_root, aside) {
    return false
  }
  if cache_entry_complete(aside) && exec_rename_no_replace(aside, cache_root) {
    return false
  }
  // stale, or an entry that a writer without the lock replaced meanwhile
  true
}

///|
/// Put a save's staging directory at the cache entry's place, unless an entry
/// is already there: the rename does not replace it, so of two saves of one key
/// the first to publish is kept, and an entry is never seen half-written.
/// Gives whether the entry is in place, and the directories to remove: a stale
/// one taken away, and the staging directory when it was not published. The
/// caller holds the scope's lock, and removes them once it has let go, so that
/// removing a large tree does not hold up the scope's other saves.
async fn place_cache_entry(
  staging : String,
  cache_root : String,
) -> (Bool, Array[String]) {
  let leftovers : Array[String] = []
  for attempt in 0..<3 {
    if exec_rename_no_replace(staging, cache_root) {
      return (true, leftovers)
    }
    if cache_entry_complete(cache_root) {
      break
    }
    if @xfs.path_exists(cache_root) {
      let aside = staging + "-aside-" + attempt.to_string()
      if set_aside_stale_cache_entry(cache_root, aside) {
        leftovers.push(aside)
      }
    }
  }
  leftovers.push(staging)
  (cache_entry_complete(cache_root), leftovers)
}

///|
/// Publish a save's staging directory as the cache entry, under the scope's
/// lock: a save that finds a stale directory at the entry's place takes it away
/// and publishes before any other save looks, so it never takes away an entry
/// that another save has just published.
async fn publish_cache_entry(
  scope_root : String,
  staging : String,
  cache_root : String,
) -> Bool {
  let (published, leftovers) = match
    with_cache_scope_lock(scope_root, () => {
      Some(place_cache_entry(staging, cache_root))
    }) {
    Some(placed) => placed
    None => (false, [staging])
  }
  for leftover in leftovers {
    ignore(exec_remove_tree(leftover))
  }
  published
}

///|
async fn execute_save_cache_native(
  plan : TaskPlan,
  workspace_root : String,
  resolved_plan_env : Map[String, String],
  cache_scope~ : String = "",
) -> TaskRunReport {
  let scope_root = cache_scope_root(workspace_root, cache_scope)
  let key = resolved_plan_env.get("INPUT_KEY").unwrap_or("")
  let path_input = resolved_plan_env.get("INPUT_PATH").unwrap_or("")
  if key.length() == 0 {
    return task_report_failure(
      plan, workspace_root, "cache-save requires with.key",
    )
  }
  let cache_paths = normalize_cache_paths(split_nonempty_lines(path_input))
  if cache_paths.length() == 0 {
    return task_report_failure(
      plan, workspace_root, "cache-save requires with.path",
    )
  }
  let cache_root = cache_store_path(scope_root, key)
  // Caches are shared by every run of the repository, and an entry never
  // changes once saved (as on GitHub).
  if cache_entry_complete(cache_root) {
    return task_report_success(plan, workspace_root)
  }
  // Copy into a staging directory of this save's own, then publish it whole.
  // The directory is created exclusively, so concurrent saves (other runs of
  // the same job included) never share one.
  let staging_root = cache_base_root() + "/" + cache_staging_dir_name()
  let staging_base = staging_root +
    "/" +
    @env.now().to_string() +
    "-" +
    sanitize_task_id(plan.id)
  let mut created = ""
  if exec_ensure_dir_shared(staging_root) {
    for attempt in 0..<100 {
      let candidate = staging_base + "-" + attempt.to_string()
      if exec_create_dir_exclusive(candidate) {
        created = candidate
        break
      }
    }
  }
  let staging = created
  if staging.length() == 0 {
    return task_report_failure(
      plan,
      workspace_root,
      "failed to prepare cache store for '\{key}'",
    )
  }
  // a save that fails leaves nothing behind
  let fail = (message : String) => {
    ignore(exec_remove_tree(staging))
    task_report_failure(plan, workspace_root, message)
  }
  let mut copied = false
  for input_path in cache_paths {
    let resolved_path = resolve_task_cwd(workspace_root, input_path)
    if !@xfs.path_exists(resolved_path) {
      continue
    }
    guard workspace_relative_store_path(workspace_root, resolved_path)
      is Some(relative_path) else {
      return fail(
        "cache-save path '\{input_path}' must stay within the workspace",
      )
    }
    let target = staging + "/" + relative_path
    if !exec_copy_tree(resolved_path, target) {
      return fail("failed to save cache path '\{input_path}'")
    }
    copied = true
  }
  if !copied {
    return fail("cache-save found no files for '\{path_input}'")
  }
  if !write_cache_metadata(scope_root, key, staging) {
    return fail("failed to write cache metadata for '\{key}'")
  }
  if !publish_cache_entry(scope_root, staging, cache_root) {
    return task_report_failure(
      plan,
      workspace_root,
      "failed to publish cache for '\{key}'",
    )
  }
  task_report_success(plan, workspace_root)
}

///|
fn cache_input_result_failure(
  plan : TaskPlan,
  workspace_root : String,
  action_name : String,
  missing_key : Bool,
) -> TaskExecutionResult {
  let message = if missing_key {
    action_name + " requires with.key"
  } else {
    action_name + " requires with.path"
  }
  failure_execution_result(plan, workspace_root, message)
}

///|
fn restore_cache_store_native(
  workspace_root : String,
  scope_root : String,
  key : String,
  restore_keys_input : String,
  lookup_only : Bool,
) -> CacheRestoreLookup {
  let lookup = resolve_cache_restore_lookup(scope_root, key, restore_keys_input)
  let matched_key = match lookup {
    Exact(found_key) => found_key
    Partial(found_key) => found_key
    Miss => return Miss
    Err(message) => return Err(message)
  }
  if lookup_only {
    return match lookup {
      Exact(_) => Exact(matched_key)
      Partial(_) => Partial(matched_key)
      Miss => Miss
      Err(message) => Err(message)
    }
  }
  let cache_root = cache_store_path(scope_root, matched_key)
  let entries = try @xfs.read_dir(cache_root) catch {
    _ => return Err("failed to inspect cache '\{matched_key}'")
  } noraise {
    value => value
  }
  for entry in entries {
    if entry == "__actrun_cache_key.txt" ||
      entry == "__actrun_cache_sequence.txt" {
      continue
    }
    let source = cache_root + "/" + entry
    if entry == "__root__" {
      let root_entries = try @xfs.read_dir(source) catch {
        _ => return Err("failed to inspect cache '\{matched_key}' root")
      } noraise {
        value => value
      }
      for root_entry in root_entries {
        // Reject entries that could escape the workspace via path traversal
        if root_entry.contains("..") {
          continue
        }
        if !exec_copy_tree(
            source + "/" + root_entry,
            workspace_root + "/" + root_entry,
          ) {
          return Err("failed to restore cache '\{matched_key}'")
        }
      }
    } else if entry.contains("..") {
      return Err("cache entry '\{entry}' contains invalid path component")
    } else if !exec_copy_tree(source, workspace_root + "/" + entry) {
      return Err("failed to restore cache '\{matched_key}'")
    }
  }
  match lookup {
    Exact(_) => Exact(matched_key)
    Partial(_) => Partial(matched_key)
    Miss => Miss
    Err(message) => Err(message)
  }
}

///|
fn execute_restore_cache_native(
  plan : TaskPlan,
  workspace_root : String,
  resolved_plan_env : Map[String, String],
  cache_scope~ : String = "",
) -> TaskExecutionResult {
  let key = resolved_plan_env.get("INPUT_KEY").unwrap_or("")
  let restore_keys_input = resolved_plan_env
    .get("INPUT_RESTORE_KEYS")
    .unwrap_or("")
  let lookup_only = parse_bool_false_default(
    resolved_plan_env.get("INPUT_LOOKUP_ONLY").unwrap_or(""),
  )
  let fail_on_cache_miss = parse_bool_false_default(
    resolved_plan_env.get("INPUT_FAIL_ON_CACHE_MISS").unwrap_or(""),
  )
  let path_input = resolved_plan_env.get("INPUT_PATH").unwrap_or("")
  if key.length() == 0 {
    return cache_input_result_failure(
      plan, workspace_root, "cache-restore", true,
    )
  }
  if split_nonempty_lines(path_input).length() == 0 {
    return cache_input_result_failure(
      plan, workspace_root, "cache-restore", false,
    )
  }
  let cache_hit = match
    restore_cache_store_native(
      workspace_root,
      cache_scope_root(workspace_root, cache_scope),
      key,
      restore_keys_input,
      lookup_only,
    ) {
    Exact(_) => "true"
    Partial(_) => "false"
    Miss =>
      if fail_on_cache_miss {
        return failure_execution_result(
          plan,
          workspace_root,
          "cache miss for key '\{key}' and fail-on-cache-miss is true",
        )
      } else {
        "false"
      }
    Err(message) =>
      return failure_execution_result(plan, workspace_root, message)
  }
  {
    report: task_report_success(plan, workspace_root),
    env_updates: {},
    path_entries: [],
    output_values: { "cache-hit": cache_hit },
    state_updates: {},
  }
}

///|
fn execute_cache_action_native(
  plan : TaskPlan,
  workspace_root : String,
  resolved_plan_env : Map[String, String],
  cache_scope~ : String = "",
) -> TaskExecutionResult {
  let key = resolved_plan_env.get("INPUT_KEY").unwrap_or("")
  let restore_keys_input = resolved_plan_env
    .get("INPUT_RESTORE_KEYS")
    .unwrap_or("")
  let lookup_only = parse_bool_false_default(
    resolved_plan_env.get("INPUT_LOOKUP_ONLY").unwrap_or(""),
  )
  let fail_on_cache_miss = parse_bool_false_default(
    resolved_plan_env.get("INPUT_FAIL_ON_CACHE_MISS").unwrap_or(""),
  )
  let save_always = parse_bool_false_default(
    resolved_plan_env.get("INPUT_SAVE_ALWAYS").unwrap_or("false"),
  )
  let path_input = resolved_plan_env.get("INPUT_PATH").unwrap_or("")
  if key.length() == 0 {
    return cache_input_result_failure(plan, workspace_root, "cache", true)
  }
  if split_nonempty_lines(path_input).length() == 0 {
    return cache_input_result_failure(plan, workspace_root, "cache", false)
  }
  let cache_hit = match
    restore_cache_store_native(
      workspace_root,
      cache_scope_root(workspace_root, cache_scope),
      key,
      restore_keys_input,
      lookup_only,
    ) {
    Exact(_) => "true"
    Partial(_) => "false"
    Miss =>
      if fail_on_cache_miss {
        return {
          report: task_report_failure(
            plan,
            workspace_root,
            "cache miss for key '\{key}' and fail-on-cache-miss is true",
          ),
          env_updates: {},
          path_entries: [],
          output_values: {},
          state_updates: {
            "CACHE_KEY": key,
            "CACHE_PATH": path_input,
            "CACHE_HIT": "",
            "CACHE_SKIP_POST": "true",
          },
        }
      } else {
        ""
      }
    Err(message) =>
      return failure_execution_result(plan, workspace_root, message)
  }
  {
    report: task_report_success(plan, workspace_root),
    env_updates: {},
    path_entries: [],
    output_values: { "cache-hit": cache_hit },
    state_updates: {
      "CACHE_KEY": key,
      "CACHE_PATH": path_input,
      "CACHE_HIT": cache_hit,
      "CACHE_SAVE_ALWAYS": if save_always {
        "true"
      } else {
        ""
      },
    },
  }
}

///|
async fn execute_cache_post_save_native(
  plan : TaskPlan,
  workspace_root : String,
  resolved_plan_env : Map[String, String],
  state : JobRuntimeState,
  cache_scope~ : String = "",
) -> TaskRunReport {
  let saved_state = action_scope_state(state, plan.action_scope)
  let save_always = saved_state.get("CACHE_SAVE_ALWAYS").unwrap_or("") == "true"
  if !save_always {
    if saved_state.get("CACHE_SKIP_POST").unwrap_or("") == "true" {
      return task_report_success(plan, workspace_root)
    }
    if saved_state.get("CACHE_HIT").unwrap_or("") == "true" {
      return task_report_success(plan, workspace_root)
    }
  }
  let key = saved_state
    .get("CACHE_KEY")
    .unwrap_or(resolved_plan_env.get("INPUT_KEY").unwrap_or(""))
  let path_input = saved_state
    .get("CACHE_PATH")
    .unwrap_or(resolved_plan_env.get("INPUT_PATH").unwrap_or(""))
  return execute_save_cache_native(
    plan,
    workspace_root,
    merge_runner_env(resolved_plan_env, {
      "INPUT_KEY": key,
      "INPUT_PATH": path_input,
    }),
    cache_scope~,
  )
}

///|
async fn execute_cache_builtin_native(
  plan : TaskPlan,
  workspace_root : String,
  resolved_plan_env : Map[String, String],
  state : JobRuntimeState,
  action_kind : String,
  cache_scope~ : String = "",
) -> TaskExecutionResult {
  if action_kind == "cache" {
    return execute_cache_action_native(
      plan,
      workspace_root,
      resolved_plan_env,
      cache_scope~,
    )
  }
  if action_kind == "cache-restore" {
    return execute_restore_cache_native(
      plan,
      workspace_root,
      resolved_plan_env,
      cache_scope~,
    )
  }
  if action_kind == "cache-save" {
    return builtin_task_result(
      execute_save_cache_native(
        plan,
        workspace_root,
        resolved_plan_env,
        cache_scope~,
      ),
    )
  }
  if action_kind == "cache-save-post" {
    return builtin_task_result(
      execute_cache_post_save_native(
        plan,
        workspace_root,
        resolved_plan_env,
        state,
        cache_scope~,
      ),
    )
  }
  cache_input_result_failure(plan, workspace_root, action_kind, true)
}
