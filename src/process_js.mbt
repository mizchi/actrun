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
/// Take the lock file at `path` if no one holds it, and give the token it
/// holds ("" when another process holds it). The file names this process (id
/// and host) and a random token, and is created whole: written to a file of
/// this process's own and hard-linked into place, which fails when the lock
/// file exists.
///
/// A lock file whose holder is gone is taken away first. A holder of this host
/// is gone when its process no longer runs; one that runs keeps its lock
/// however long it holds it. A holder of another host cannot be asked, so its
/// file is taken for abandoned once it is a minute old. Of the processes that
/// find a lock file abandoned, only the one that creates the claim named after
/// its token removes it, after reading it again: no other process removes a
/// file that holds that token, so it is still the abandoned file when removed.
/// A claim whose claimer is gone is taken away the same way.
#cfg(target="js")
extern "js" fn js_try_lock_ffi(path : String) -> String =
  #| function(path) {
  #|   var fs = require('fs');
  #|   var os = require('os');
  #|   var crypto = require('crypto');
  #|   var host = os.hostname();
  #|   var token = process.pid + ' ' + host + ' ' + Date.now() + ' ' + crypto.randomBytes(8).toString('hex');
  #|   function read(file) {
  #|     try { return fs.readFileSync(file, 'utf8'); } catch (e) { return null; }
  #|   }
  #|   function createWith(file, content) {
  #|     var tmp = file + '.tmp-' + process.pid + '-' + crypto.randomBytes(6).toString('hex');
  #|     try {
  #|       fs.writeFileSync(tmp, content);
  #|       try {
  #|         fs.linkSync(tmp, file);
  #|         return true;
  #|       } catch (e) {
  #|         if (e.code === 'EEXIST') return false;
  #|         // a filesystem without hard links: create the file in place
  #|         try { fs.writeFileSync(file, content, { flag: 'wx' }); return true; } catch (e2) { return false; }
  #|       }
  #|     } catch (e) {
  #|       return false;
  #|     } finally {
  #|       try { fs.unlinkSync(tmp); } catch (e) {}
  #|     }
  #|   }
  #|   function gone(file, content) {
  #|     var parts = content.split(' ');
  #|     if (parts.length === 4 && parts[1] === host) {
  #|       try { process.kill(parseInt(parts[0], 10), 0); return false; } catch (e) { return e.code === 'ESRCH'; }
  #|     }
  #|     try { return Date.now() - fs.statSync(file).mtimeMs > 60000; } catch (e) { return false; }
  #|   }
  #|   function takeAway(file, content, depth) {
  #|     var claim = file + '.taking-' + crypto.createHash('sha256').update(content).digest('hex').slice(0, 24);
  #|     if (createWith(claim, token)) {
  #|       if (read(file) === content) { try { fs.unlinkSync(file); } catch (e) {} }
  #|       try { fs.unlinkSync(claim); } catch (e) {}
  #|       return;
  #|     }
  #|     var claimer = read(claim);
  #|     if (depth < 3 && claimer !== null && gone(claim, claimer)) takeAway(claim, claimer, depth + 1);
  #|   }
  #|   if (createWith(path, token)) return token;
  #|   var seen = read(path);
  #|   if (seen !== null && !gone(path, seen)) return '';
  #|   if (seen !== null) takeAway(path, seen, 0);
  #|   return createWith(path, token) ? token : '';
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
/// away when its holder is gone (see `js_try_lock_ffi`). A holder that is gone
/// but whose process id now names another running process is taken to hold
/// it, and the saves that wait fail. The two builds do not lock each other out.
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
