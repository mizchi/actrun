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
/// Take the lock file at `path` if no one holds it: create it exclusively,
/// with this process's id, host and a token of its own, and give the token
/// ("" when it is held). A lock file whose holder is gone (a process of this
/// host that no longer runs, or a file a minute old, as a lock is held for a
/// few renames) is taken away first. That is done by a rename to a name of
/// this process's own, and if what was renamed is not the file that was judged
/// stale (another process took the lock meanwhile), it is linked back, which
/// does not replace a lock file made since.
#cfg(target="js")
extern "js" fn js_try_lock_ffi(path : String) -> String =
  #| function(path) {
  #|   var fs = require('fs');
  #|   var os = require('os');
  #|   var token = process.pid + ' ' + os.hostname() + ' ' + Date.now() + ' ' + Math.random();
  #|   function create() {
  #|     try {
  #|       var fd = fs.openSync(path, 'wx');
  #|       try { fs.writeSync(fd, token); } finally { fs.closeSync(fd); }
  #|       return true;
  #|     } catch (e) {
  #|       return false;
  #|     }
  #|   }
  #|   if (create()) return token;
  #|   var seen;
  #|   try { seen = fs.readFileSync(path, 'utf8'); } catch (e) { return create() ? token : ''; }
  #|   var parts = seen.split(' ');
  #|   var stale = false;
  #|   if (parts.length === 4 && parts[1] === os.hostname()) {
  #|     try { process.kill(parseInt(parts[0], 10), 0); } catch (e) { stale = e.code === 'ESRCH'; }
  #|   }
  #|   if (!stale) {
  #|     try { stale = Date.now() - fs.statSync(path).mtimeMs > 60000; } catch (e) { return ''; }
  #|   }
  #|   if (!stale) return '';
  #|   var aside = path + '.stale-' + process.pid + '-' + Math.random();
  #|   try { fs.renameSync(path, aside); } catch (e) { return ''; }
  #|   var moved = null;
  #|   try { moved = fs.readFileSync(aside, 'utf8'); } catch (e) {}
  #|   if (moved !== seen) {
  #|     try { fs.linkSync(aside, path); } catch (e) {}
  #|   }
  #|   try { fs.unlinkSync(aside); } catch (e) {}
  #|   return create() ? token : '';
  #| }

///|
#cfg(target="js")
extern "js" fn js_unlock_ffi(path : String, token : String) -> Unit =
  #| function(path, token) {
  #|   var fs = require('fs');
  #|   try {
  #|     if (fs.readFileSync(path, 'utf8') === token) fs.unlinkSync(path);
  #|   } catch (e) {}
  #| }

///|
/// Run `f` while holding an exclusive lock, as the native build does with an
/// flock on `path`, and give what it gives, or None when the lock cannot be had
/// within about 30 seconds. Node has no file locks, so the lock here is a file
/// created exclusively beside `path` (`path` + ".node"), which a process takes
/// away when its holder is gone. The two builds do not lock each other out.
#cfg(target="js")
async fn[T] exec_with_exclusive_lock(path : String, f : async () -> T?) -> T? {
  let lock_path = path + ".node"
  let mut token = ""
  for _ in 0..<3000 {
    token = js_try_lock_ffi(lock_path)
    if token.length() > 0 {
      break
    }
    @async.sleep(10)
  }
  if token.length() == 0 {
    return None
  }
  let held = token
  defer js_unlock_ffi(lock_path, held)
  f()
}
