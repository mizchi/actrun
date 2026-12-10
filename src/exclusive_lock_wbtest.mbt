///|
fn exclusive_lock_wbtest_root(name : String) -> String {
  let root = absolute_exec_path("_build/test-workspaces/" + name)
  ignore(exec_remove_tree(root))
  ignore(ensure_exec_dir_recursive(root))
  root
}

///|
/// The id of a process of this host that has exited, and been waited for.
async fn exclusive_lock_wbtest_dead_pid() -> Int32 {
  let pid = @process.spawn_orphan("true", [])
  ignore(@process.wait_pid(pid))
  pid
}

///|
async fn exclusive_lock_wbtest_make_old(path : String) -> Unit {
  ignore(@process.run("touch", ["-t", "202001010000", path]))
}

///|
async test "exclusive_lock_try: a holder that runs keeps the lock, one that is gone loses it" {
  let root = exclusive_lock_wbtest_root("exclusive-lock-holders")
  let lock = root + "/lock"
  let host = exec_lock_host()
  let dead = exclusive_lock_wbtest_dead_pid()
  let results : Array[(String, Bool, Bool)] = []
  async fn attempt(name : String, content : String, old : Bool) -> Unit {
    ignore(write_exec_text(lock, content))
    if old {
      exclusive_lock_wbtest_make_old(lock)
    }
    let taken = exclusive_lock_try(lock)
    let holds = taken is Taken(token) && read_exec_text(lock) == Some(token)
    if taken is Taken(token) {
      exclusive_lock_release(lock, token)
    }
    results.push((name, taken is Taken(_), holds))
    exclusive_lock_remove(lock)
  }
  attempt("running here, old", "\{exec_lock_pid()} \{host} 0 a-1", true)
  attempt("gone here", "\{dead} \{host} 0 b-1", false)
  attempt("elsewhere, fresh", "1 actrun-other.invalid 0 c-1", false)
  attempt("elsewhere, old", "1 actrun-other.invalid 0 d-1", true)
  attempt("no holder, fresh", "", false)
  attempt("no holder, old", "", true)
  // a lock that is let go is removed, and is free for the next one
  let first = exclusive_lock_try(lock)
  let second = exclusive_lock_try(lock)
  if first is Taken(token) {
    exclusive_lock_release(lock, token)
  }
  let third = exclusive_lock_try(lock)
  if third is Taken(token) {
    exclusive_lock_release(lock, token)
  }
  @debug.debug_inspect(
    (
      results,
      first is Taken(_),
      second is Held,
      third is Taken(_),
      read_dir_entries_for_wbtest(root),
    ),
    content=(
      #|(
      #|  [
      #|    ("running here, old", false, false),
      #|    ("gone here", true, true),
      #|    ("elsewhere, fresh", false, false),
      #|    ("elsewhere, old", true, true),
      #|    ("no holder, fresh", false, false),
      #|    ("no holder, old", true, true),
      #|  ],
      #|  true,
      #|  true,
      #|  true,
      #|  [],
      #|)
    ),
  )
  ignore(exec_remove_tree(root))
}

///|
async test "exclusive_lock_try: an abandoned lock is taken away once, through its claim" {
  let root = exclusive_lock_wbtest_root("exclusive-lock-claims")
  let lock = root + "/lock"
  let host = exec_lock_host()
  let dead = exclusive_lock_wbtest_dead_pid()
  let abandoned = "\{dead} \{host} 0 e-1"
  let digest = @crypto.bytes_to_hex_string(
    @crypto.sha256(@utf8.encode(abandoned)),
  )
  let claim = lock + ".taking-" + digest.exact_view(start=0, end=24).to_owned()
  // a process of this host that runs is taking the abandoned lock away: it is
  // left to it
  ignore(write_exec_text(lock, abandoned))
  ignore(write_exec_text(claim, "\{exec_lock_pid()} \{host} 0 f-1"))
  let while_claimed = exclusive_lock_try(lock) is Held
  let left = (read_exec_text(lock), @xfs.path_exists(claim))
  // its claimer is gone too: the claim is taken away, then the lock
  ignore(write_exec_text(claim, "\{dead} \{host} 0 g-1"))
  let taken = exclusive_lock_try(lock)
  let holds = taken is Taken(token) && read_exec_text(lock) == Some(token)
  let entries = read_dir_entries_for_wbtest(root)
  if taken is Taken(token) {
    exclusive_lock_release(lock, token)
  }
  @debug.debug_inspect(
    (while_claimed, left == (Some(abandoned), true), holds, entries),
    content=(
      #|(true, true, true, ["lock"])
    ),
  )
  ignore(exec_remove_tree(root))
}

///|
async test "exec_with_exclusive_lock: waits for another process's lock, and takes one it left" {
  let root = exclusive_lock_wbtest_root("exclusive-lock-processes")
  let lock = root + "/lock"
  let marker = root + "/released"
  let go = root + "/go"
  let host = exec_lock_host()
  // another process takes the lock as both builds do, keeps it until this
  // test has seen it and a while longer, notes that it lets go, and lets go
  let script =
    #|printf '%s %s 0 h-1' "$$" "$1" > "$2.own" && ln "$2.own" "$2" && rm "$2.own" &&
    #|i=0 && while [ ! -e "$4" ] && [ "$i" -lt 1000 ]; do sleep 0.01; i=$((i + 1)); done &&
    #|sleep 0.3 && printf done > "$3" && rm "$2"
  let holder = @process.spawn_orphan("sh", [
    "-c", script, "sh", host, lock, marker, go,
  ])
  for _ in 0..<500 {
    if @xfs.path_exists(lock) {
      break
    }
    @async.sleep(10)
  }
  let held_by_other = read_exec_text(lock).map(content => {
    content.has_prefix(holder.to_string() + " ")
  })
  ignore(write_exec_text(go, "go"))
  let waited = exec_with_exclusive_lock(lock, () => Some(read_exec_text(marker)))
  ignore(@process.wait_pid(holder))
  // another process takes the lock and exits holding it
  let script =
    #|printf '%s %s 0 i-1' "$$" "$1" > "$2.own" && ln "$2.own" "$2" && rm "$2.own"
  let leaver = @process.spawn_orphan("sh", ["-c", script, "sh", host, lock])
  ignore(@process.wait_pid(leaver))
  let left = read_exec_text(lock).map(content => {
    content.has_prefix(leaver.to_string() + " ")
  })
  let after_leaver = exec_with_exclusive_lock(lock, () => Some("ran"))
  @debug.debug_inspect(
    (held_by_other, waited, left, after_leaver, @xfs.path_exists(lock)),
    content=(
      #|(Some(true), Some(Some("done")), Some(true), Some("ran"), false)
    ),
  )
  ignore(exec_remove_tree(root))
}

///|
test "exec_lock_link: makes a link once, and tells an existing path apart" {
  let root = exclusive_lock_wbtest_root("exclusive-lock-link")
  ignore(write_exec_text(root + "/own", "token"))
  let first = exec_lock_link(root + "/own", root + "/lock")
  let second = exec_lock_link(root + "/own", root + "/lock")
  let missing = exec_lock_link(root + "/missing", root + "/other")
  @debug.debug_inspect(
    (first, second, missing, read_exec_text(root + "/lock")),
    content=(
      #|(0, 1, 2, Some("token"))
    ),
  )
  ignore(exec_remove_tree(root))
}

///|
async test "exec_with_exclusive_lock: gives up at once where the lock file cannot be made" {
  let root = exclusive_lock_wbtest_root("exclusive-lock-unavailable")
  // the lock file's directory is missing, so no file can be made there
  let lock = root + "/missing/lock"
  let started = @env.now()
  let ran = exec_with_exclusive_lock(lock, () => Some("ran"))
  let quick = @env.now() - started < 1000UL
  @debug.debug_inspect(
    (ran, quick, read_dir_entries_for_wbtest(root)),
    content=(
      #|(None, true, [])
    ),
  )
  ignore(exec_remove_tree(root))
}

///|
async test "exclusive_lock_try: where hard links cannot be made, no lock file is made or taken away" {
  let root = exclusive_lock_wbtest_root("exclusive-lock-no-links")
  let lock = root + "/lock"
  let host = exec_lock_host()
  let dead = exclusive_lock_wbtest_dead_pid()
  // a link that cannot be made; it notes whether the lock file's path held a
  // file meanwhile (a lock file made in place would)
  let lock_seen : Array[Bool] = []
  let no_link = (_ : String, dst : String) => {
    if dst == lock {
      lock_seen.push(@xfs.path_exists(lock))
    }
    2
  }
  let free = exclusive_lock_try(lock, link=no_link) is Failed
  let free_entries = read_dir_entries_for_wbtest(root)
  // an abandoned empty lock file, and one of a process that has exited: the
  // lock file's link reports the file there, as a real one does, and only a
  // claim's link cannot be made, so the takeover is reached and refused, and
  // the lock files are left
  let claims_tried : Array[String] = []
  let claim_fails = (src : String, dst : String) => {
    if dst.contains(".taking-") {
      claims_tried.push(dst)
      2
    } else {
      exec_lock_link(src, dst)
    }
  }
  ignore(write_exec_text(lock, ""))
  exclusive_lock_wbtest_make_old(lock)
  let empty = exclusive_lock_try(lock, link=claim_fails) is Held
  let empty_left = read_exec_text(lock)
  let empty_claims = claims_tried.length()
  let abandoned = "\{dead} \{host} 0 j-1"
  ignore(write_exec_text(lock, abandoned))
  let exited = exclusive_lock_try(lock, link=claim_fails) is Held
  let exited_left = read_exec_text(lock) == Some(abandoned)
  let exited_claims = claims_tried.length() - empty_claims
  @debug.debug_inspect(
    (
      free,
      free_entries,
      lock_seen[0],
      (empty, empty_left, empty_claims),
      (exited, exited_left, exited_claims),
      read_dir_entries_for_wbtest(root),
    ),
    content=(
      #|(true, [], false, (true, Some(""), 1), (true, true, 1), ["lock"])
    ),
  )
  ignore(exec_remove_tree(root))
}

///|
async test "exec_with_exclusive_lock: where the link fails after the token is written, the callback does not run" {
  let root = exclusive_lock_wbtest_root("exclusive-lock-link-fails")
  let lock = root + "/lock"
  // the token file is written in full before the link is tried; the link then
  // fails
  let at_link : Array[(Bool, Int32, Bool)] = []
  let failing = (src : String, dst : String) => {
    let token = read_exec_text(src).unwrap_or("")
    at_link.push(
      (
        src.has_prefix(lock + ".tmp-"),
        token.split(" ").to_array().length(),
        @xfs.path_exists(dst),
      ),
    )
    2
  }
  let ran : Array[String] = []
  let started = @env.now()
  let result = exec_with_exclusive_lock(
    lock,
    () => {
      ran.push("ran")
      Some("ran")
    },
    link=failing,
  )
  let quick = @env.now() - started < 1000UL
  @debug.debug_inspect(
    (result, ran, quick, at_link, read_dir_entries_for_wbtest(root)),
    content=(
      #|(None, [], true, [(true, 4, false)], [])
    ),
  )
  ignore(exec_remove_tree(root))
}
