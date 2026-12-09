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
