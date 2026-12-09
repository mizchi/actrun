///|
/// The lock file both builds take, so that a native and a Node actrun that save
/// to the same cache scope at the same time also wait for each other. Only the
/// few calls to the OS differ between the builds (`exec_lock_*`, in
/// process_native.mbt and process_js.mbt); the protocol is this code in both.
///
/// A lock file holds its holder's token, `<pid> <host> <ms> <random>`, which
/// names the holder and is never used twice. It is created whole: the token is
/// written to a file of the process's own, which is then hard-linked to the
/// lock file's path; the link fails when the lock file exists. A holder
/// removes the lock file when done, if it still holds its token.
///
/// Where hard links cannot be made, the lock cannot be had, and saves fail at
/// once. A lock file created in place would be empty for a moment, which a
/// process taking away an abandoned empty lock file could take for that file
/// and remove.
let exclusive_lock_count : Ref[Int32] = { val: 0, }

///|
fn exclusive_lock_token() -> String {
  exclusive_lock_count.val += 1
  "\{exec_lock_pid()} \{exec_lock_host()} \{@env.now()} \{exec_lock_random_hex()}-\{exclusive_lock_count.val}"
}

///|
fn exclusive_lock_read(path : String) -> String? {
  try @xfs.read_file_to_string(path) catch {
    _ => None
  } noraise {
    content => Some(content)
  }
}

///|
fn exclusive_lock_remove(path : String) -> Unit {
  @xfs.remove_file(path) catch {
    _ => ()
  }
}

///|
priv enum ExclusiveLockFile {
  Made
  Exists
  Unavailable
}

///|
/// Create the file at `path` holding `content`, unless it exists. `link` makes
/// the hard link (`exec_lock_link`; a test gives one that fails).
fn exclusive_lock_create(
  path : String,
  content : String,
  link : (String, String) -> Int32,
) -> ExclusiveLockFile {
  let own = path +
    ".tmp-" +
    exec_lock_pid().to_string() +
    "-" +
    exec_lock_random_hex()
  defer exclusive_lock_remove(own)
  @xfs.write_string_to_file(own, content) catch {
    _ => return Unavailable
  }
  match link(own, path) {
    0 => Made
    1 => Exists
    _ => Unavailable
  }
}

///|
/// Whether the holder that `content`, read from the lock file at `path`, names
/// is gone. A holder of this host is gone when its process no longer runs; one
/// that runs keeps its lock however long it holds it. A holder of another host
/// cannot be asked, so its lock file (like one that names no holder) is taken
/// for abandoned once it is a minute old.
///
/// Two cases are known not to hold:
/// - A holder that is gone but whose process id now names another running
///   process is taken to hold the lock still: the saves that wait for it fail
///   after about 30 seconds.
/// - Where hosts share the cache root, a process that is stopped for over a
///   minute while it holds the lock, or a claim (between reading the lock file
///   again and removing it), is taken for gone by the other hosts though it
///   still runs. Once it resumes, it shares the lock with the process that
///   took it, or removes that process's lock. A shared directory cannot tell
///   such a process from one that is gone, and a lock of a host that is gone
///   must not block the scope for good.
fn exclusive_lock_holder_gone(path : String, content : String) -> Bool {
  let parts = content.split(" ").to_array()
  if parts.length() == 4 && parts[1] == exec_lock_host() {
    let pid = @string.parse_int64(parts[0]) catch { _ => 0L }
    if pid > 0L && pid <= 0x7fffffffL {
      return exec_lock_process_gone(pid.to_int())
    }
  }
  let modified = @xfs.mtime(path) catch { _ => return false }
  @env.now().reinterpret_as_int64() - modified.sec() * 1000L > 60000L
}

///|
/// Remove the lock file at `path`, which holds `content` and whose holder is
/// gone, unless another process does. Of the processes that find it abandoned,
/// only the one that creates the claim named after `content` removes it, after
/// reading it again: no other process removes a file that holds `content`, and
/// the content is never written again, so the file is still the abandoned one
/// when removed. A claim whose claimer is gone is taken away the same way (up
/// to three claims deep), and then tried again.
fn exclusive_lock_take_away(
  path : String,
  content : String,
  token : String,
  depth : Int32,
  link : (String, String) -> Int32,
) -> Unit {
  let digest = @crypto.bytes_to_hex_string(
    @crypto.sha256(@utf8.encode(content)),
  )
  let claim = path + ".taking-" + digest.exact_view(start=0, end=24).to_owned()
  for _ in 0..<2 {
    match exclusive_lock_create(claim, token, link) {
      Made => {
        if exclusive_lock_read(path) == Some(content) {
          exclusive_lock_remove(path)
        }
        exclusive_lock_remove(claim)
        return
      }
      Unavailable => return
      Exists => ()
    }
    // the claim is gone again (its claimer is done) or taken away below: try
    // it once more
    if exclusive_lock_read(claim) is Some(claimer) {
      if depth >= 3 || !exclusive_lock_holder_gone(claim, claimer) {
        return
      }
      exclusive_lock_take_away(claim, claimer, token, depth + 1, link)
    }
  }
}

///|
priv enum ExclusiveLockAttempt {
  Taken(String)
  Held
  Failed
}

///|
fn exclusive_lock_attempt(
  made : ExclusiveLockFile,
  token : String,
) -> ExclusiveLockAttempt {
  match made {
    Made => Taken(token)
    Exists => Held
    Unavailable => Failed
  }
}

///|
/// Take the lock file at `path` if no one holds it, or its holder is gone: the
/// token it then holds, Held when another holds it, or Failed when it cannot be
/// made. It does not wait, so no other job of this process acts on the lock
/// file in between.
fn exclusive_lock_try(
  path : String,
  link~ : (String, String) -> Int32 = exec_lock_link,
) -> ExclusiveLockAttempt {
  let token = exclusive_lock_token()
  match exclusive_lock_create(path, token, link) {
    Exists => ()
    made => return exclusive_lock_attempt(made, token)
  }
  guard exclusive_lock_read(path) is Some(seen) else {
    return exclusive_lock_attempt(
      exclusive_lock_create(path, token, link),
      token,
    )
  }
  if !exclusive_lock_holder_gone(path, seen) {
    return Held
  }
  exclusive_lock_take_away(path, seen, token, 0, link)
  exclusive_lock_attempt(exclusive_lock_create(path, token, link), token)
}

///|
fn exclusive_lock_release(path : String, token : String) -> Unit {
  if exclusive_lock_read(path) == Some(token) {
    exclusive_lock_remove(path)
  }
}

///|
async fn exclusive_lock_acquire(
  path : String,
  link : (String, String) -> Int32,
) -> String? {
  for _ in 0..<3000 {
    match exclusive_lock_try(path, link~) {
      Taken(token) => return Some(token)
      Held => @async.sleep(10)
      Failed => return None
    }
  }
  None
}

///|
/// Run `f` while holding the lock file at `path`, which other processes, of
/// either build, and the other jobs of this process alike wait for, and give
/// what it gives, or None when the lock cannot be had within about 30 seconds
/// (at once where the lock file cannot be made).
/// It is polled rather than waited for in a worker thread, so saves that wait
/// for it do not take up the threads that the save holding it needs to finish.
/// `link` makes the lock file's hard link (a test gives one that fails).
async fn[T] exec_with_exclusive_lock(
  path : String,
  f : async () -> T?,
  link~ : (String, String) -> Int32 = exec_lock_link,
) -> T? {
  guard exclusive_lock_acquire(path, link) is Some(token) else { return None }
  defer exclusive_lock_release(path, token)
  f()
}
