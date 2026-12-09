///|
test "normalize_exec_path: one spelling per directory" {
  @debug.debug_inspect(
    [
      normalize_exec_path("/repo/."),
      normalize_exec_path("/repo/./src//lib/"),
      normalize_exec_path("/repo/ws/../out"),
      normalize_exec_path("/../a"),
      normalize_exec_path("a/../.."),
      normalize_exec_path("./"),
      normalize_exec_path("/"),
    ],
    content=(
      #|["/repo", "/repo/src/lib", "/repo/out", "/a", "..", ".", "/"]
    ),
  )
}

///|
test "workspace_relative_store_path: spelled with `.`, and leaving through `..`" {
  @debug.debug_inspect(
    [
      workspace_relative_store_path("/w/ws/.", "/w/ws/data"),
      workspace_relative_store_path("/w/ws", "/w/ws/a/../b"),
      workspace_relative_store_path("/w/ws", "/w/ws/../out"),
      workspace_relative_store_path("/w/ws", "/w/ws/."),
    ],
    content=(
      #|[Some("data"), Some("b"), None, Some("__root__")]
    ),
  )
}

///|
test "cache_scope_key: one key per scope, however it is spelled" {
  @debug.debug_inspect(
    [
      cache_scope_key("/repo"),
      cache_scope_key("/repo/."),
      cache_scope_key(cache_scope_root("/w/ws-1", "/repo")),
      cache_scope_key(cache_scope_root("/w/ws-1", "")),
    ],
    content=(
      #|["__repo", "__repo", "__repo", "__w__ws-1"]
    ),
  )
}

///|
test "cache_scope_key: distinct scopes never share a directory" {
  @debug.debug_inspect(
    [
      cache_scope_key("/tmp/a/b"),
      cache_scope_key("/tmp/a__b"),
      cache_scope_key("/tmp/a_5fb"),
      cache_scope_key("/c:/x"),
    ],
    content=(
      #|["__tmp__a__b", "__tmp__a_5f_5fb", "__tmp__a_5f5fb", "__c_3a__x"]
    ),
  )
}

///|
#cfg(target="native")
fn cache_wbtest_staging(
  store : String,
  name : String,
  key : String,
  value : String,
) -> String {
  let staging = store + "/" + cache_staging_dir_name() + "/" + name
  ignore(ensure_exec_dir_recursive(staging))
  ignore(write_exec_text(staging + "/value.txt", value))
  ignore(write_exec_text(cache_key_metadata_path(staging), key))
  staging
}

///|
#cfg(target="native")
async test "publish_cache_entry: the first entry stays, a stale one is replaced" {
  let store = absolute_exec_path("_build/test-workspaces/cache-publish-wbtest")
  ignore(exec_remove_tree(store))
  ignore(ensure_exec_dir_recursive(store))
  let entry = store + "/k1"
  let first = cache_wbtest_staging(store, "k1-1", "k1", "ocean")
  let published = publish_cache_entry(first, entry)
  // a second save of the key finds the entry there: it is kept
  let second = cache_wbtest_staging(store, "k1-2", "k1", "river")
  let kept = publish_cache_entry(second, entry)
  // a directory without a key file (a failed save of an older actrun) is replaced
  let stale = store + "/k2"
  ignore(ensure_exec_dir_recursive(stale))
  let third = cache_wbtest_staging(store, "k2-1", "k2", "wave")
  let replaced = publish_cache_entry(third, stale)
  @debug.debug_inspect(
    (
      published,
      kept,
      read_exec_text(entry + "/value.txt"),
      @xfs.path_exists(first),
      @xfs.path_exists(second),
      replaced,
      read_exec_text(stale + "/value.txt"),
    ),
    content=(
      #|(true, true, Some("ocean"), false, false, true, Some("wave"))
    ),
  )
}

///|
#cfg(target="native")
test "resolve_cache_restore_lookup: a save in progress is not an entry" {
  let scope = absolute_exec_path("_build/test-workspaces/cache-staging-wbtest")
  let store = cache_store_root(scope)
  ignore(exec_remove_tree(store))
  ignore(ensure_exec_dir_recursive(store))
  let staging = cache_wbtest_staging(
    cache_base_root(),
    "wbtest-deps-v1-1",
    "deps-v1",
    "ocean",
  )
  let found = match resolve_cache_restore_lookup(scope, "deps-v2", "deps-") {
    Exact(key) => "exact " + key
    Partial(key) => "partial " + key
    Miss => "miss"
    Err(message) => "error " + message
  }
  ignore(exec_remove_tree(staging))
  @debug.debug_inspect(
    found,
    content=(
      #|"miss"
    ),
  )
}

///|
#cfg(target="native")
async test "exec_create_dir_exclusive: only the first creation of a path succeeds" {
  let root = absolute_exec_path("_build/test-workspaces/cache-exclusive-wbtest")
  ignore(exec_remove_tree(root))
  ignore(ensure_exec_dir_recursive(root))
  let path = root + "/1-job-0"
  let first = exec_create_dir_exclusive(path)
  let second = exec_create_dir_exclusive(path)
  ignore(exec_remove_tree(root))
  @debug.debug_inspect((first, second), content="(true, false)")
}

///|
#cfg(target="native")
async test "set_aside_stale_cache_entry: an entry is put back, a stale directory removed" {
  let root = absolute_exec_path("_build/test-workspaces/cache-aside-wbtest")
  ignore(exec_remove_tree(root))
  ignore(ensure_exec_dir_recursive(root))
  // an entry that another save published after this one found a stale directory
  let entry = cache_wbtest_staging(root, "k1", "k1", "ocean")
  set_aside_stale_cache_entry(entry, root + "/k1-aside")
  let stale = root + "/k2"
  ignore(ensure_exec_dir_recursive(stale))
  ignore(write_exec_text(stale + "/partial.txt", "x"))
  set_aside_stale_cache_entry(stale, root + "/k2-aside")
  @debug.debug_inspect(
    (
      read_exec_text(entry + "/value.txt"),
      @xfs.path_exists(root + "/k1-aside"),
      @xfs.path_exists(stale),
      @xfs.path_exists(root + "/k2-aside"),
    ),
    content=(
      #|(Some("ocean"), false, false, false)
    ),
  )
  ignore(exec_remove_tree(root))
}

///|
test "cache_scope_key: a name longer than 200 bytes is a digest of the path" {
  let deep = "/tmp/" + "_".repeat(100)
  let key = cache_scope_key(deep)
  let other = cache_scope_key(deep + "x")
  @debug.debug_inspect(
    (
      key.has_prefix("_h"),
      key.length(),
      key == other,
      cache_scope_key(deep + "/.") == key,
      cache_scope_key("/tmp/a"),
    ),
    content=(
      #|(true, 66, false, true, "__tmp__a")
    ),
  )
}

///|
#cfg(target="native")
fn cache_wbtest_clear_sequence(scope : String) -> Unit {
  ignore(exec_remove_tree(cache_sequence_root(scope)))
}

///|
#cfg(target="native")
async test "write_cache_metadata: counts saves beside the stores, not in the entry" {
  let scope = absolute_exec_path("_build/test-workspaces/cache-sequence-wbtest")
  cache_wbtest_clear_sequence(scope)
  let root = absolute_exec_path("_build/test-workspaces/cache-sequence-staging")
  ignore(exec_remove_tree(root))
  ignore(ensure_exec_dir_recursive(root + "/a"))
  ignore(ensure_exec_dir_recursive(root + "/b"))
  let wrote_a = write_cache_metadata(scope, "k-a", root + "/a")
  let wrote_b = write_cache_metadata(scope, "k-b", root + "/b")
  let entry_files = @xfs.read_dir(root + "/b").to_owned()
  entry_files.sort()
  @debug.debug_inspect(
    (
      wrote_a,
      wrote_b,
      read_exec_text(cache_sequence_path(scope)),
      read_exec_text(cache_sequence_metadata_path(root + "/a")),
      read_exec_text(cache_sequence_metadata_path(root + "/b")),
      entry_files,
      @xfs.path_exists(cache_sequence_root(scope) + "/count.next"),
    ),
    content=(
      #|(
      #|  true,
      #|  true,
      #|  Some("2"),
      #|  Some("1"),
      #|  Some("2"),
      #|  ["__actrun_cache_key.txt", "__actrun_cache_sequence.txt"],
      #|  false,
      #|)
    ),
  )
  ignore(exec_remove_tree(root))
  cache_wbtest_clear_sequence(scope)
}

///|
#cfg(target="native")
async test "next_cache_sequence: concurrent saves get distinct sequences, and the count does not go back" {
  let scope = absolute_exec_path(
    "_build/test-workspaces/cache-sequence-concurrent",
  )
  cache_wbtest_clear_sequence(scope)
  let sequences : Array[Int32] = []
  @async.with_task_group(group => {
    for _ in 0..<24 {
      group.spawn_bg(() => {
        if next_cache_sequence(scope) is Some(sequence) {
          sequences.push(sequence)
        }
      })
    }
  })
  sequences.sort()
  @debug.debug_inspect(
    (
      sequences == Array::makei(24, i => i + 1),
      read_exec_text(cache_sequence_path(scope)),
    ),
    content=(
      #|(true, Some("24"))
    ),
  )
  cache_wbtest_clear_sequence(scope)
}

///|
#cfg(target="native")
async test "next_cache_sequence: a store that an earlier actrun counted in carries on from its count" {
  let scope = absolute_exec_path("_build/test-workspaces/cache-sequence-legacy")
  cache_wbtest_clear_sequence(scope)
  ignore(write_exec_text(legacy_cache_sequence_path(scope), "7"))
  let first = next_cache_sequence(scope)
  let second = next_cache_sequence(scope)
  @debug.debug_inspect(
    (first, second),
    content=(
      #|(Some(8), Some(9))
    ),
  )
  ignore(exec_remove_tree(cache_store_root(scope)))
  cache_wbtest_clear_sequence(scope)
}
