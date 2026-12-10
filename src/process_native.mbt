///|
#cfg(target="native")
async fn run_command(
  cmd : String,
  args : Array[String],
  cwd~ : String = ".",
) -> (Int32, String, String) {
  let (code, stdout, stderr) = @process.collect_output(cmd, args, cwd~)
  (code, stdout.text(), stderr.text())
}

///|
#cfg(target="native")
async fn run_command_with_stdin(
  cmd : String,
  args : Array[String],
  stdin_text : String,
  cwd~ : String = ".",
) -> (Int32, String, String) {
  // Pipe stdin via printf to avoid write_to_process API complexity
  let quoted_args = args.map(fn(a) { shell_quote(a) })
  let shell_cmd = "printf '%s' " +
    shell_quote(stdin_text) +
    " | " +
    shell_quote(cmd) +
    " " +
    quoted_args.join(" ")
  let (code, stdout, stderr) = @process.collect_output(
    "sh",
    ["-c", shell_cmd],
    cwd~,
  )
  (code, stdout.text(), stderr.text())
}

///|
#cfg(target="native")
fn shell_quote(s : String) -> String {
  "'" + s.replace_all(old="'", new="'\"'\"'") + "'"
}

///|
#cfg(target="native")
fn normalize_cli_args(args : Array[String]) -> Array[String] {
  args
}

///|
/// Rename a directory to a path that does not exist yet, atomically: false when
/// the target exists (renameat2 RENAME_NOREPLACE / renameatx_np RENAME_EXCL).
async fn exec_rename_no_replace(src : String, dst : String) -> Bool {
  @afs.rename(src, dst, replace=false) catch {
    _ => return false
  }
  true
}

///|
/// Create a directory that does not exist yet, atomically: false when the path
/// exists (or the directory cannot be made), so of two processes only one gets it.
async fn exec_create_dir_exclusive(path : String) -> Bool {
  @afs.mkdir(path) catch {
    _ => return false
  }
  true
}

///|
/// Make a directory and its parents unless they exist, also when other
/// processes make them at the same time.
async fn exec_ensure_dir_shared(path : String) -> Bool {
  @afs.mkdir(path, recursive=true, allow_exist=true) catch {
    _ => return false
  }
  true
}

///|
/// Rename a file over another, atomically: a reader of `dst` sees the old file
/// or the new one, never a part of either.
async fn exec_rename_replace(src : String, dst : String) -> Bool {
  @afs.rename(src, dst, replace=true) catch {
    _ => return false
  }
  true
}

///|
/// What the lock file of exclusive_lock.mbt needs from the OS (see
/// exclusive_lock_native.c); process_js.mbt makes the same calls in Node.
extern "C" fn exec_lock_process_gone_ffi(pid : Int32) -> Int32 = "actrun_lock_process_gone"

///|
extern "C" fn exec_lock_pid_ffi() -> Int32 = "actrun_lock_pid"

///|
#borrow(src, dst)
extern "C" fn exec_lock_link_ffi(src : Bytes, dst : Bytes) -> Int32 = "actrun_lock_link"

///|
extern "C" fn exec_lock_hostname_ffi() -> Bytes = "actrun_lock_hostname"

///|
extern "C" fn exec_lock_random_ffi() -> UInt64 = "actrun_lock_random"

///|
/// True when no process has the id `pid` on this host.
fn exec_lock_process_gone(pid : Int32) -> Bool {
  exec_lock_process_gone_ffi(pid) == 1
}

///|
fn exec_lock_pid() -> Int32 {
  exec_lock_pid_ffi()
}

///|
fn exec_lock_host() -> String {
  @utf8.decode_lossy(exec_lock_hostname_ffi())
}

///|
fn exec_lock_random_hex() -> String {
  exec_lock_random_ffi().to_string(radix=16)
}

///|
fn exec_c_path(path : String) -> Bytes {
  let encoded = @utf8.encode(path)
  let out = FixedArray::make(encoded.length() + 1, b'\x00')
  for i in 0..<encoded.length() {
    out[i] = encoded[i]
  }
  Bytes::from_array(out)
}

///|
/// Make `dst` a hard link to `src`: 0 when made, 1 when `dst` exists, 2 when
/// it cannot be made otherwise (as on a filesystem without hard links).
fn exec_lock_link(src : String, dst : String) -> Int32 {
  exec_lock_link_ffi(exec_c_path(src), exec_c_path(dst))
}
