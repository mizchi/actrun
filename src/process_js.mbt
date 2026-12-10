///|
#cfg(target="js")
extern "js" fn js_spawn_sync_ffi(
  cmd : String,
  args : FixedArray[String],
  cwd : String,
) -> Int32 =
  #| function(cmd, args, cwd) {
  #|   var cp = require('child_process');
  #|   try {
  #|     var result = cp.spawnSync(cmd, args, {
  #|       cwd: cwd,
  #|       encoding: 'buffer',
  #|       maxBuffer: 50 * 1024 * 1024,
  #|     });
  #|     globalThis._proc_stdout = (result.stdout || Buffer.alloc(0)).toString('utf8');
  #|     globalThis._proc_stderr = (result.stderr || Buffer.alloc(0)).toString('utf8');
  #|     return result.status !== null ? result.status : (result.signal ? 128 : -1);
  #|   } catch(e) {
  #|     globalThis._proc_stdout = '';
  #|     globalThis._proc_stderr = e.message;
  #|     return -1;
  #|   }
  #| }

///|
#cfg(target="js")
extern "js" fn js_spawn_sync_stdin_ffi(
  cmd : String,
  args : FixedArray[String],
  stdin_text : String,
  cwd : String,
) -> Int32 =
  #| function(cmd, args, stdin_text, cwd) {
  #|   var cp = require('child_process');
  #|   try {
  #|     var result = cp.spawnSync(cmd, args, {
  #|       input: stdin_text,
  #|       cwd: cwd,
  #|       encoding: 'buffer',
  #|       maxBuffer: 50 * 1024 * 1024,
  #|     });
  #|     globalThis._proc_stdout = (result.stdout || Buffer.alloc(0)).toString('utf8');
  #|     globalThis._proc_stderr = (result.stderr || Buffer.alloc(0)).toString('utf8');
  #|     return result.status !== null ? result.status : -1;
  #|   } catch(e) {
  #|     globalThis._proc_stdout = '';
  #|     globalThis._proc_stderr = e.message;
  #|     return -1;
  #|   }
  #| }

///|
#cfg(target="js")
extern "js" fn js_get_proc_stdout() -> String =
  #| function() { return globalThis._proc_stdout || ''; }

///|
#cfg(target="js")
extern "js" fn js_get_proc_stderr() -> String =
  #| function() { return globalThis._proc_stderr || ''; }

///|
#cfg(target="js")
async fn run_command(
  cmd : String,
  args : Array[String],
  cwd~ : String = ".",
) -> (Int32, String, String) {
  let code = js_spawn_sync_ffi(cmd, FixedArray::from_array(args[:]), cwd)
  let stdout = js_get_proc_stdout()
  let stderr = js_get_proc_stderr()
  (code, stdout, stderr)
}

///|
#cfg(target="js")
async fn run_command_with_stdin(
  cmd : String,
  args : Array[String],
  stdin_text : String,
  cwd~ : String = ".",
) -> (Int32, String, String) {
  let code = js_spawn_sync_stdin_ffi(
    cmd,
    FixedArray::from_array(args[:]),
    stdin_text,
    cwd,
  )
  let stdout = js_get_proc_stdout()
  let stderr = js_get_proc_stderr()
  (code, stdout, stderr)
}

///|
#cfg(target="js")
fn normalize_cli_args(args : Array[String]) -> Array[String] {
  // process.argv = [node, script, ...args]; drop the interpreter so that
  // args[0] is the script (program) name like on native.
  if args.length() >= 2 {
    args[1:].to_owned()
  } else {
    args
  }
}

///|
/// The names in a directory but `.` and `..`. On Node `@xfs.read_dir` is
/// `readdirSync`, which reads the directory in one pass.
#cfg(target="js")
pub fn read_dir_entries(path : String) -> ArrayView[String] raise @xfs.IOError {
  @xfs.read_dir(path)
}

///|
#cfg(target="js")
extern "js" fn js_rename_dir_ffi(src : String, dst : String) -> Bool =
  #| function(src, dst) {
  #|   var fs = require('fs');
  #|   try {
  #|     if (fs.existsSync(dst)) return false;
  #|     fs.renameSync(src, dst);
  #|     return true;
  #|   } catch (e) {
  #|     return false;
  #|   }
  #| }

///|
/// Rename a directory to a path that does not exist yet: false when the target
/// exists. Node has no no-replace rename; a rename onto a non-empty directory,
/// which every cache entry is, fails all the same.
#cfg(target="js")
async fn exec_rename_no_replace(src : String, dst : String) -> Bool {
  js_rename_dir_ffi(src, dst)
}

///|
#cfg(target="js")
extern "js" fn js_create_dir_exclusive_ffi(path : String) -> Bool =
  #| function(path) {
  #|   var fs = require('fs');
  #|   try {
  #|     fs.mkdirSync(path);
  #|     return true;
  #|   } catch (e) {
  #|     return false;
  #|   }
  #| }

///|
/// Create a directory that does not exist yet, atomically: false when the path
/// exists (or the directory cannot be made), so of two processes only one gets it.
#cfg(target="js")
async fn exec_create_dir_exclusive(path : String) -> Bool {
  js_create_dir_exclusive_ffi(path)
}

///|
#cfg(target="js")
extern "js" fn js_ensure_dir_shared_ffi(path : String) -> Bool =
  #| function(path) {
  #|   var fs = require('fs');
  #|   try {
  #|     fs.mkdirSync(path, { recursive: true });
  #|     return fs.statSync(path).isDirectory();
  #|   } catch (e) {
  #|     return false;
  #|   }
  #| }

///|
/// Make a directory and its parents unless they exist, also when other
/// processes make them at the same time.
#cfg(target="js")
async fn exec_ensure_dir_shared(path : String) -> Bool {
  js_ensure_dir_shared_ffi(path)
}

///|
#cfg(target="js")
extern "js" fn js_rename_replace_ffi(src : String, dst : String) -> Bool =
  #| function(src, dst) {
  #|   var fs = require('fs');
  #|   try {
  #|     fs.renameSync(src, dst);
  #|     return true;
  #|   } catch (e) {
  #|     return false;
  #|   }
  #| }

///|
/// Rename a file over another, atomically: a reader of `dst` sees the old file
/// or the new one, never a part of either.
#cfg(target="js")
async fn exec_rename_replace(src : String, dst : String) -> Bool {
  js_rename_replace_ffi(src, dst)
}

///|
/// What the lock file of exclusive_lock.mbt needs from the OS, as the native
/// build has it from exclusive_lock_native.c. True when no process has the id
/// `pid` on this host.
#cfg(target="js")
extern "js" fn exec_lock_process_gone(pid : Int32) -> Bool =
  #| function(pid) {
  #|   if (!(pid > 0)) return false;
  #|   try { process.kill(pid, 0); return false; } catch (e) { return e.code === 'ESRCH'; }
  #| }

///|
#cfg(target="js")
extern "js" fn exec_lock_pid() -> Int32 =
  #| function() { return process.pid; }

///|
#cfg(target="js")
extern "js" fn exec_lock_host() -> String =
  #| function() { return require('os').hostname(); }

///|
#cfg(target="js")
extern "js" fn exec_lock_random_hex() -> String =
  #| function() { return require('crypto').randomBytes(8).toString('hex'); }

///|
/// Make `dst` a hard link to `src`: 0 when made, 1 when `dst` exists, 2 when
/// it cannot be made otherwise (as on a filesystem without hard links).
#cfg(target="js")
extern "js" fn exec_lock_link(src : String, dst : String) -> Int32 =
  #| function(src, dst) {
  #|   try { require('fs').linkSync(src, dst); return 0; } catch (e) { return e.code === 'EEXIST' ? 1 : 2; }
  #| }
