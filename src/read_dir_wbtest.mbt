///|
fn read_dir_wbtest_root(name : String) -> String {
  let root = absolute_exec_path("_build/test-workspaces/" + name)
  ignore(exec_remove_tree(root))
  ignore(ensure_exec_dir_recursive(root))
  root
}

///|
test "read_dir_entries: lists every name but . and .., hidden ones included" {
  let root = read_dir_wbtest_root("read-dir-basic")
  ignore(write_exec_text(root + "/a.txt", "a"))
  ignore(write_exec_text(root + "/.hidden", "h"))
  ignore(ensure_exec_dir_recursive(root + "/sub"))
  let names = read_dir_entries(root).to_owned()
  names.sort()
  let missing = try read_dir_entries(root + "/missing") catch {
    _ => "error"
  } noraise {
    _ => "listed"
  }
  ignore(exec_remove_tree(root))
  @debug.debug_inspect(
    (names, missing),
    content=(
      #|(["sub", "a.txt", ".hidden"], "error")
    ),
  )
}

///|
test "read_dir_entries: a listing larger than the first buffer is read whole" {
  let root = read_dir_wbtest_root("read-dir-large")
  // 1000 names of 40 bytes take about 44 KB, more than the first 16 KB buffer
  let prefix = "entry-with-a-rather-long-name-"
  for i in 0..<1000 {
    ignore(write_exec_text(root + "/" + prefix + (10000 + i).to_string(), ""))
  }
  let names = read_dir_entries(root).to_owned()
  names.sort()
  ignore(exec_remove_tree(root))
  @debug.debug_inspect(
    (names.length(), names[0], names[999]),
    content=(
      #|(
      #|  1000,
      #|  "entry-with-a-rather-long-name-10000",
      #|  "entry-with-a-rather-long-name-10999",
      #|)
    ),
  )
}

///|
/// Lists a directory of 3000 files over and over while another process creates
/// and removes files in it. `@xfs.read_dir` crashes here (it counts the
/// entries, then fills an array of that size in a second pass); every listing
/// must hold the 3000 files that do not change, and only files of the two
/// kinds.
async test "read_dir_entries: safe while another process changes the directory" {
  let root = read_dir_wbtest_root("read-dir-concurrent")
  let dir = root + "/dir"
  ignore(ensure_exec_dir_recursive(dir))
  for i in 0..<3000 {
    ignore(write_exec_text(dir + "/keep-" + i.to_string(), ""))
  }
  let script =
    #|root="$1"
    #|(
    #|  : > "$root/started"
    #|  i=0
    #|  while [ ! -e "$root/stop" ] && [ -d "$root/dir" ]; do
    #|    : > "$root/dir/churn-$i"
    #|    rm -f "$root/dir/churn-$i" "$root/dir/churn-$((i - 1))"
    #|    i=$((i + 1))
    #|  done
    #|  : > "$root/stopped"
    #|) </dev/null >/dev/null 2>&1 &
  ignore(run_command("sh", ["-c", script, "sh", root]))
  let mut waited = 0
  while !@xfs.path_exists(root + "/started") && waited < 500 {
    @async.sleep(10)
    waited += 1
  }
  let mut listings = 0
  let mut bad = 0
  let mut error = ""
  for _ in 0..<1500 {
    let names = read_dir_entries(dir) catch {
      @xfs.IOError(message) => {
        error = message
        break
      }
    }
    let mut kept = 0
    for name in names {
      if name.has_prefix("keep-") {
        kept += 1
      } else if !name.has_prefix("churn-") {
        bad += 1
      }
    }
    if kept != 3000 {
      bad += 1
    }
    listings += 1
  }
  ignore(write_exec_text(root + "/stop", ""))
  waited = 0
  while !@xfs.path_exists(root + "/stopped") && waited < 500 {
    @async.sleep(10)
    waited += 1
  }
  ignore(exec_remove_tree(root))
  @debug.debug_inspect(
    (listings, bad, error),
    content=(
      #|(1500, 0, "")
    ),
  )
}
