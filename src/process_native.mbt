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
#borrow(path, buf)
#cfg(target="native")
extern "C" fn actrun_read_dir_ffi(
  path : Bytes,
  buf : Bytes,
  buf_size : Int32,
) -> Int32 = "actrun_read_dir_ffi"

///|
/// The names in a directory but `.` and `..`, in the order the directory gives
/// them: `@xfs.read_dir`, but safe while other processes add or remove entries
/// (several runs of one repository share `_build/actrun/`). `@xfs.read_dir`
/// reads the directory twice and crashes when it changes in between; this reads
/// it once (`read_dir_native.c`).
#cfg(target="native")
pub fn read_dir_entries(path : String) -> ArrayView[String] raise @xfs.IOError {
  let encoded = @utf8.encode(path)
  let c_path = Bytes::makei(encoded.length() + 1, i => {
    if i < encoded.length() {
      encoded[i]
    } else {
      b'\x00'
    }
  })
  let mut size = 16384
  for _ in 0..<8 {
    let buf = Bytes::make(size, b'\x00')
    let total = actrun_read_dir_ffi(c_path, buf, size)
    if total == -2 {
      return @xfs.read_dir(path)
    }
    if total < 0 {
      raise @xfs.IOError("failed to read directory '\{path}'")
    }
    if total <= size {
      let names : Array[String] = []
      let mut pos = 0
      while pos + 4 <= total {
        let length = buf[pos].to_int() |
          (buf[pos + 1].to_int() << 8) |
          (buf[pos + 2].to_int() << 16) |
          (buf[pos + 3].to_int() << 24)
        names.push(@utf8.decode_lossy(buf[pos + 4:pos + 4 + length]))
        pos += 4 + length
      }
      return names[:]
    }
    // the listing did not fit: retry with room for it, and for some growth
    size = total + total / 2 + 4096
  }
  raise @xfs.IOError("directory '\{path}' kept growing while it was read")
}
