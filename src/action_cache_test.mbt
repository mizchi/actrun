///|
#cfg(target="native")
fn cache_test_save_job(
  value : String,
  key : String,
  path~ : String = "cache-dir",
  file~ : String = "cache-dir/value.txt",
) -> @actrun.JobSpec {
  @actrun.new_job(
    "save",
    [
      @actrun.new_run_step(
        "write",
        "mkdir -p \"$(dirname '\{file}')\"\nprintf '%s' \{value} > '\{file}'",
        shell=Some("bash"),
      ),
      @actrun.new_uses_step("save", "actions/cache/save@v4", with_values={
        "key": key,
        "path": path,
      }),
    ],
    defaults=@actrun.new_run_defaults(shell=Some("bash")),
  )
}

///|
#cfg(target="native")
fn cache_test_restore_job(
  key : String,
  path~ : String = "cache-dir",
  file~ : String = "cache-dir/value.txt",
) -> @actrun.JobSpec {
  @actrun.new_job(
    "restore",
    [
      @actrun.new_run_step("clear", "rm -rf '\{path}'", shell=Some("bash")),
      @actrun.new_uses_step("restore", "actions/cache/restore@v4", with_values={
        "key": key,
        "path": path,
      }),
      @actrun.new_run_step(
        "verify",
        "printf '%s|%s' \"${{ steps.restore.outputs.cache-hit }}\" \"$(cat '\{file}' 2>/dev/null)\"",
        shell=Some("bash"),
      ),
    ],
    defaults=@actrun.new_run_defaults(shell=Some("bash")),
  )
}

///|
#cfg(target="native")
async fn cache_test_run(
  jobs : Array[@actrun.JobSpec],
  workspace : String,
  cache_scope~ : String = "",
) -> @actrun.WorkflowRunReport {
  let lowered = @actrun.lower_push_workflow(@actrun.new_workflow("ci", jobs))
  @debug.debug_inspect(lowered.errors, content="[]")
  @actrun.execute_lowered_native(
    lowered,
    workspace_root=workspace,
    cache_scope~,
  )
}

///|
#cfg(target="native")
fn cache_test_verified(report : @actrun.WorkflowRunReport) -> String {
  expect_task_report(report, "restore/verify").stdout
  .trim(chars=" \n\r\t")
  .to_owned()
}

///|
#cfg(target="native")
async test "executor: a cache saved in one workspace is restored in another of the same scope" {
  let scope = prepare_workspace("executor-cache-scope-repo")
  let first = prepare_workspace("executor-cache-scope-ws-1")
  let second = prepare_workspace("executor-cache-scope-ws-2")
  test_support_remove_tree(executor_test_cache_store_root(scope))
  let saved = cache_test_run(
    [cache_test_save_job("ocean", "scope-v1")],
    first,
    cache_scope=scope,
  )
  let restored = cache_test_run(
    [cache_test_restore_job("scope-v1")],
    second,
    cache_scope=scope,
  )
  let unscoped = cache_test_run([cache_test_restore_job("scope-v1")], second)
  @debug.debug_inspect(saved.ok, content="true")
  @debug.debug_inspect(
    (cache_test_verified(restored), cache_test_verified(unscoped)),
    content=(
      #|("true|ocean", "false|")
    ),
  )
}

///|
#cfg(target="native")
async test "executor: saving a key that is already cached keeps the saved entry" {
  let workspace = prepare_workspace("executor-cache-keep-entry")
  test_support_remove_tree(executor_test_cache_store_root(workspace))
  let first = cache_test_run(
    [cache_test_save_job("ocean", "keep-v1")],
    workspace,
  )
  let second = cache_test_run(
    [cache_test_save_job("river", "keep-v1")],
    workspace,
  )
  let restored = cache_test_run([cache_test_restore_job("keep-v1")], workspace)
  @debug.debug_inspect((first.ok, second.ok), content="(true, true)")
  @debug.debug_inspect(
    cache_test_verified(restored),
    content=(
      #|"true|ocean"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: a cache key named like the staging directory is saved and restored" {
  let workspace = prepare_workspace("executor-cache-staging-key")
  test_support_remove_tree(executor_test_cache_store_root(workspace))
  let saved = cache_test_run(
    [cache_test_save_job("ocean", "__actrun_staging")],
    workspace,
  )
  let restored = cache_test_run(
    [cache_test_restore_job("__actrun_staging")],
    workspace,
  )
  @debug.debug_inspect(saved.ok, content="true")
  @debug.debug_inspect(
    cache_test_verified(restored),
    content=(
      #|"true|ocean"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: a cache save that fails leaves no entry to restore" {
  let workspace = prepare_workspace("executor-cache-failed-save")
  ensure_dir("_build/test-workspaces/executor-cache-failed-save-outside")
  let store = executor_test_cache_store_root(workspace)
  test_support_remove_tree(store)
  // a path that leaves the workspace through `..` is refused
  let failed = cache_test_run(
    [
      cache_test_save_job(
        "ocean",
        "failed-v1",
        path="cache-dir\n../executor-cache-failed-save-outside",
      ),
    ],
    workspace,
  )
  let save = expect_task_report(failed, "save/save")
  @debug.debug_inspect(
    (save.status, save.stderr),
    content=(
      #|(
      #|  "failed",
      #|  "cache-save path '../executor-cache-failed-save-outside' must stay within the workspace",
      #|)
    ),
  )
  @debug.debug_inspect(@xfs.path_exists(store + "/failed-v1"), content="false")
  let restored = cache_test_run(
    [cache_test_restore_job("failed-v1")],
    workspace,
  )
  @debug.debug_inspect(
    cache_test_verified(restored),
    content=(
      #|"false|"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: a cached file named like the count's temporary is restored" {
  let workspace = prepare_workspace("executor-cache-sequence-next-file")
  test_support_remove_tree(executor_test_cache_store_root(workspace))
  let file = "__actrun_sequence.next"
  let saved = cache_test_run(
    [cache_test_save_job("ocean", "next-v1", path=file, file~)],
    workspace,
  )
  let restored = cache_test_run(
    [cache_test_restore_job("next-v1", path=file, file~)],
    workspace,
  )
  @debug.debug_inspect(saved.ok, content="true")
  @debug.debug_inspect(
    cache_test_verified(restored),
    content=(
      #|"true|ocean"
    ),
  )
}
