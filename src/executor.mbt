///|
priv enum NixMode {
  Flake
  Shell
  Packages(Array[String])
  NixNone
}

///|
priv enum SandboxMode {
  Ronly(Array[String]) // ronly with extra args (e.g. ["--writable", "/workspace"])
  SandboxNone
}

///|
fn sandbox_wrap_command(
  config : SandboxMode,
  cmd : String,
  args : Array[String],
) -> (String, Array[String]) {
  match config {
    Ronly(extra_args) => {
      let ronly_args : Array[String] = []
      for arg in extra_args {
        ronly_args.push(arg)
      }
      ronly_args.push("--")
      ronly_args.push(cmd)
      for arg in args {
        ronly_args.push(arg)
      }
      ("ronly", ronly_args)
    }
    SandboxNone => (cmd, args)
  }
}

///|
async fn detect_nix_config(
  workspace_root : String,
  nix_mode : String,
  nix_packages : Array[String],
) -> NixMode {
  let env_nix = @env.get_env_var("ACTRUN_NIX").unwrap_or("")
  if nix_mode == "off" || env_nix == "false" || env_nix == "0" {
    return NixNone
  }
  // Check nix exists via `which` to avoid ENOENT abort from process.run
  let (which_code, _, _) = run_command("which", ["nix"], cwd=".")
  if which_code != 0 {
    return NixNone
  }
  if nix_packages.length() > 0 {
    return Packages(nix_packages)
  }
  if nix_mode == "flake" {
    return Flake
  }
  if nix_mode == "shell" {
    return Shell
  }
  if @xfs.path_exists(workspace_root + "/flake.nix") {
    return Flake
  }
  if @xfs.path_exists(workspace_root + "/shell.nix") {
    return Shell
  }
  if nix_mode == "auto" {
    return Shell
  }
  NixNone
}

///|
fn nix_wrap_command(
  config : NixMode,
  cmd : String,
  args : Array[String],
) -> (String, Array[String]) {
  match config {
    Flake => {
      let nix_args : Array[String] = ["develop", "--command", cmd]
      for arg in args {
        nix_args.push(arg)
      }
      ("nix", nix_args)
    }
    Shell => {
      let inner = shell_escape_joined(cmd, args)
      ("nix-shell", ["--run", inner])
    }
    Packages(pkgs) => {
      let nix_args : Array[String] = []
      for pkg in pkgs {
        nix_args.push("-p")
        nix_args.push(pkg)
      }
      let inner = shell_escape_joined(cmd, args)
      nix_args.push("--run")
      nix_args.push(inner)
      ("nix-shell", nix_args)
    }
    NixNone => (cmd, args)
  }
}

///|
fn shell_escape_joined(cmd : String, args : Array[String]) -> String {
  let parts : Array[String] = [shell_escape_arg(cmd)]
  for arg in args {
    parts.push(shell_escape_arg(arg))
  }
  parts.join(" ")
}

///|
fn lowered_issues(lowered : LoweringResult) -> Array[String] {
  let issues : Array[String] = []
  for err in lowered.errors {
    issues.push(err)
  }
  for err in @wf.ir_issues(lowered.ir) {
    issues.push(err)
  }
  issues
}

///|
fn task_id_map(tasks : Array[@wf.FlowTask]) -> Map[String, @wf.FlowTask] {
  let result : Map[String, @wf.FlowTask] = Map([])
  for task in tasks {
    result[task.id] = task
  }
  result
}

///|
fn selected_task_set(ir : @wf.FlowIr) -> Map[String, Bool] {
  let selected : Map[String, Bool] = Map([])
  if ir.entry_targets.length() == 0 {
    for task in ir.tasks {
      selected[task.id] = true
    }
    return selected
  }
  let task_map = task_id_map(ir.tasks)
  let stack : Array[String] = []
  for target in ir.entry_targets {
    stack.push(target)
  }
  while stack.length() > 0 {
    let id = stack.pop().unwrap_or("")
    if id.length() == 0 || selected.get(id) is Some(_) {
      continue
    }
    selected[id] = true
    match task_map.get(id) {
      Some(task) =>
        for dep in task.needs {
          stack.push(dep)
        }
      None => ()
    }
  }
  selected
}

///|
priv struct JobRuntimeState {
  env_updates : Map[String, String]
  path_entries : Array[String]
  step_outputs : Map[String, Map[String, String]]
  step_outcomes : Map[String, String]
  step_conclusions : Map[String, String]
  action_states : Map[String, Map[String, String]]
  started_action_scopes : Map[String, Bool]
}

///|
priv struct StepFileCommands {
  env_path : String
  path_path : String
  output_path : String
  summary_path : String
  state_path : String
  script_path : String
}

///|
priv struct TaskExecutionResult {
  report : TaskRunReport
  env_updates : Map[String, String]
  path_entries : Array[String]
  output_values : Map[String, String]
  state_updates : Map[String, String]
}

///|
priv struct StartedJobService {
  name : String
  docker_bin : String
  workspace_abs : String
  network_name : String?
}

///|
priv struct JobServicesStartResult {
  started : Array[StartedJobService]
  error : String?
}

///|
fn empty_job_runtime_state() -> JobRuntimeState {
  {
    env_updates: {},
    path_entries: [],
    step_outputs: {},
    step_outcomes: {},
    step_conclusions: {},
    action_states: {},
    started_action_scopes: {},
  }
}

///|
fn job_runtime_state(
  states : Map[String, JobRuntimeState],
  job_id : String,
) -> JobRuntimeState {
  states.get(job_id).unwrap_or(empty_job_runtime_state())
}

///|
fn resolve_task_cwd(workspace_root : String, relative_cwd : String) -> String {
  if relative_cwd.length() == 0 {
    return if workspace_root.length() == 0 { "." } else { workspace_root }
  }
  if relative_cwd.has_prefix("/") ||
    workspace_root.length() == 0 ||
    workspace_root == "." {
    return relative_cwd
  }
  if workspace_root.has_suffix("/") {
    workspace_root + relative_cwd
  } else {
    workspace_root + "/" + relative_cwd
  }
}

///|
fn merge_runner_env(
  base : Map[String, String],
  overlay : Map[String, String],
) -> Map[String, String] {
  let merged : Map[String, String] = Map([])
  for key, value in base {
    merged[key] = value
  }
  for key, value in overlay {
    merged[key] = value
  }
  merged
}

///|
fn exec_text_slice(text : String, start : Int32, end_ : Int32) -> String {
  String::unsafe_substring(text, start~, end=end_)
}

///|
fn append_paths(newer : Array[String], older : Array[String]) -> Array[String] {
  let combined : Array[String] = []
  for path in newer {
    combined.push(path)
  }
  for path in older {
    combined.push(path)
  }
  combined
}

///|
fn apply_composite_output_mappings(
  state : JobRuntimeState,
  step_id : String,
  mappings : Map[String, Map[String, String]],
) -> JobRuntimeState {
  // Check all composite output mappings to see if this step_id is a composite
  // inner step that completes a composite action's last step.
  // step_id format for composite inner steps: "outer__inner"
  // We need to find the outer_step_id and check if it has output mappings.
  let mut outer_step_id = ""
  let mut idx = step_id.length()
  while idx >= 2 {
    idx -= 1
    if idx > 0 &&
      step_id.unsafe_get(idx - 1) == '_'.to_int().to_uint16() &&
      step_id.unsafe_get(idx) == '_'.to_int().to_uint16() {
      outer_step_id = exec_text_slice(step_id, 0, idx - 1)
      break
    }
  }
  if outer_step_id.length() == 0 {
    return state
  }
  // Propagate outcome/conclusion from inner step to outer composite step
  let updated_outcomes : Map[String, String] = Map([])
  for key, value in state.step_outcomes {
    updated_outcomes[key] = value
  }
  let updated_conclusions : Map[String, String] = Map([])
  for key, value in state.step_conclusions {
    updated_conclusions[key] = value
  }
  // Use current inner step's outcome/conclusion as the outer step's
  // (last inner step to run determines the composite action's result)
  match state.step_outcomes.get(step_id) {
    Some(outcome) => {
      let current_outer = updated_outcomes.get(outer_step_id).unwrap_or("")
      // If any inner step failed, the outer step is failure
      if current_outer != "failure" {
        updated_outcomes[outer_step_id] = outcome
      }
    }
    None => ()
  }
  match state.step_conclusions.get(step_id) {
    Some(conclusion) => {
      let current_outer = updated_conclusions.get(outer_step_id).unwrap_or("")
      if current_outer != "failure" {
        updated_conclusions[outer_step_id] = conclusion
      }
    }
    None => ()
  }
  // Resolve composite output mappings if this outer step has them
  let updated_outputs : Map[String, Map[String, String]] = Map([])
  for key, value in state.step_outputs {
    updated_outputs[key] = value
  }
  match mappings.get(outer_step_id) {
    Some(output_map) => {
      let outer_outputs : Map[String, String] = state.step_outputs
        .get(outer_step_id)
        .unwrap_or({})
      for output_name, encoded in output_map {
        // encoded format: "outer__inner:key"
        guard find_colon(encoded) is Some(colon_idx) else { continue }
        let source_step = exec_text_slice(encoded, 0, colon_idx)
        let source_key = exec_text_slice(
          encoded,
          colon_idx + 1,
          encoded.length(),
        )
        match state.step_outputs.get(source_step) {
          Some(source_outputs) =>
            match source_outputs.get(source_key) {
              Some(value) => outer_outputs[output_name] = value
              None => ()
            }
          None => ()
        }
      }
      if outer_outputs.length() > 0 {
        updated_outputs[outer_step_id] = outer_outputs
      }
    }
    None => ()
  }
  {
    env_updates: state.env_updates,
    path_entries: state.path_entries,
    step_outputs: updated_outputs,
    step_outcomes: updated_outcomes,
    step_conclusions: updated_conclusions,
    action_states: state.action_states,
    started_action_scopes: state.started_action_scopes,
  }
}

///|
fn find_colon(text : String) -> Int32? {
  shell_find_char(text, ':')
}

///|
fn apply_job_runtime_updates(
  state : JobRuntimeState,
  step_id : String,
  step_outcome : String?,
  step_conclusion : String?,
  action_scope : String?,
  env_updates : Map[String, String],
  path_entries : Array[String],
  output_values : Map[String, String],
  state_updates : Map[String, String],
) -> JobRuntimeState {
  let updated_paths = append_paths(path_entries, state.path_entries)
  let merged_env = merge_runner_env(state.env_updates, env_updates)
  let updated_outputs : Map[String, Map[String, String]] = Map([])
  for key, value in state.step_outputs {
    updated_outputs[key] = value
  }
  let updated_outcomes : Map[String, String] = Map([])
  for key, value in state.step_outcomes {
    updated_outcomes[key] = value
  }
  let updated_conclusions : Map[String, String] = Map([])
  for key, value in state.step_conclusions {
    updated_conclusions[key] = value
  }
  if step_id.length() > 0 && output_values.length() > 0 {
    updated_outputs[step_id] = output_values
  }
  match step_outcome {
    Some(value) if step_id.length() > 0 => updated_outcomes[step_id] = value
    _ => ()
  }
  match step_conclusion {
    Some(value) if step_id.length() > 0 => updated_conclusions[step_id] = value
    _ => ()
  }
  let updated_env = if updated_paths.length() > 0 {
    let base_path = merged_env
      .get("PATH")
      .unwrap_or(@env.get_env_var("PATH").unwrap_or(""))
    let prefix = updated_paths.join(":")
    merge_runner_env(merged_env, {
      "PATH": if base_path.length() == 0 {
        prefix
      } else {
        prefix + ":" + base_path
      },
    })
  } else {
    merged_env
  }
  let updated_action_states : Map[String, Map[String, String]] = Map([])
  for key, value in state.action_states {
    updated_action_states[key] = value
  }
  let updated_started_action_scopes : Map[String, Bool] = Map([])
  for key, value in state.started_action_scopes {
    updated_started_action_scopes[key] = value
  }
  match action_scope {
    Some(scope) => {
      updated_started_action_scopes[scope] = true
      if state_updates.length() > 0 {
        updated_action_states[scope] = merge_runner_env(
          updated_action_states.get(scope).unwrap_or({}),
          state_updates,
        )
      }
    }
    None => ()
  }
  {
    env_updates: updated_env,
    path_entries: updated_paths,
    step_outputs: updated_outputs,
    step_outcomes: updated_outcomes,
    step_conclusions: updated_conclusions,
    action_states: updated_action_states,
    started_action_scopes: updated_started_action_scopes,
  }
}

///|
fn ensure_exec_dir_impl(path : String) -> Unit raise {
  if !@xfs.path_exists(path) {
    @xfs.create_dir(path)
  }
}

///|
fn ensure_exec_dir(path : String) -> Bool {
  try ensure_exec_dir_impl(path) catch {
    _ => false
  } noraise {
    _ => true
  }
}

///|
fn remove_file(path : String) -> Unit {
  try @xfs.remove_file(path) catch {
    _ => ()
  } noraise {
    _ => ()
  }
}

///|
fn write_exec_text(path : String, text : String) -> Bool {
  try @xfs.write_string_to_file(path, text) catch {
    _ => false
  } noraise {
    _ => true
  }
}

///|
fn read_exec_text(path : String) -> String? {
  try @xfs.read_file_to_string(path) catch {
    _ => None
  } noraise {
    content => Some(content)
  }
}

///|
fn sanitize_task_id(task_id : String) -> String {
  task_id.replace_all(old="/", new="__").replace_all(old=":", new="_")
}

///|
fn absolute_exec_path(path : String) -> String {
  if path.has_prefix("/") {
    return path
  }
  let cwd = @env.current_dir().unwrap_or(@env.get_env_var("PWD").unwrap_or("."))
  if cwd.has_suffix("/") {
    cwd + path
  } else {
    cwd + "/" + path
  }
}

///|
/// A path without `.` segments, repeated or trailing `/`, and with `..` taken
/// back, so that one directory has one spelling (`/repo/.` is `/repo`).
fn normalize_exec_path(path : String) -> String {
  let absolute = path.has_prefix("/")
  let parts : Array[String] = []
  for segment in path.split("/") {
    let part = segment.to_owned()
    if part.length() == 0 || part == "." {
      continue
    }
    if part == ".." {
      match parts.last() {
        Some(last) if last != ".." => ignore(parts.pop())
        _ => if !absolute { parts.push(part) }
      }
      continue
    }
    parts.push(part)
  }
  let joined = parts.join("/")
  if absolute {
    "/" + joined
  } else if joined.length() == 0 {
    "."
  } else {
    joined
  }
}

///|
fn trim_exec_output(text : String) -> String {
  text.trim(chars=" \t\n\r").to_owned()
}

///|
async fn exec_capture_stdout(cmd : String, args : Array[String]) -> String? {
  let (code, stdout, _) = run_command(cmd, args, cwd=".")
  if code == 0 {
    let value = trim_exec_output(stdout)
    if value.length() > 0 {
      Some(value)
    } else {
      None
    }
  } else {
    None
  }
}

///|
async fn runner_os_name() -> String {
  match @env.get_env_var("RUNNER_OS") {
    Some(value) => value
    None =>
      match @env.get_env_var("OS") {
        Some(value) =>
          if value == "Windows_NT" {
            "Windows"
          } else {
            match exec_capture_stdout("uname", ["-s"]) {
              Some(name) =>
                if name == "Darwin" {
                  "macOS"
                } else if name == "Linux" {
                  "Linux"
                } else if name.has_prefix("MINGW") ||
                  name.has_prefix("MSYS") ||
                  name.has_prefix("CYGWIN") {
                  "Windows"
                } else {
                  name
                }
              None => "Linux"
            }
          }
        None =>
          match exec_capture_stdout("uname", ["-s"]) {
            Some(name) =>
              if name == "Darwin" {
                "macOS"
              } else if name == "Linux" {
                "Linux"
              } else if name.has_prefix("MINGW") ||
                name.has_prefix("MSYS") ||
                name.has_prefix("CYGWIN") {
                "Windows"
              } else {
                name
              }
            None => "Linux"
          }
      }
  }
}

///|
async fn runner_arch_name() -> String {
  match @env.get_env_var("RUNNER_ARCH") {
    Some(value) => value
    None =>
      match exec_capture_stdout("uname", ["-m"]) {
        Some(value) => {
          let normalized = value.to_lower()
          if normalized == "x86_64" || normalized == "amd64" {
            "X64"
          } else if normalized == "x86" ||
            normalized == "i386" ||
            normalized == "i686" {
            "X86"
          } else if normalized == "arm64" || normalized == "aarch64" {
            "ARM64"
          } else if normalized == "arm" ||
            normalized == "armv7l" ||
            normalized == "armv6l" {
            "ARM"
          } else {
            value
          }
        }
        None => "X64"
      }
  }
}

///|
fn runner_environment_name() -> String {
  @env.get_env_var("RUNNER_ENVIRONMENT").unwrap_or("self-hosted")
}

///|
fn prepare_runner_temp_dir(job_id : String, workspace_root : String) -> String {
  ignore(ensure_exec_dir("_build"))
  ignore(ensure_exec_dir("_build/actrun"))
  ignore(ensure_exec_dir("_build/actrun/runner_temp"))
  let workspace_key = sanitize_task_id(
    absolute_exec_path(resolve_task_cwd(workspace_root, "")),
  )
  let dir = absolute_exec_path(
    "_build/actrun/runner_temp/" +
    workspace_key +
    "__" +
    sanitize_task_id(job_id),
  )
  ignore(ensure_exec_dir(dir))
  dir
}

///|
fn find_exec_substring(
  text : String,
  pattern : String,
  start : Int32,
) -> Int32? {
  if pattern.length() == 0 {
    return Some(start)
  }
  let mut idx = start
  while idx + pattern.length() <= text.length() {
    let mut matched = true
    let mut offset = 0
    while offset < pattern.length() {
      if text.unsafe_get(idx + offset) != pattern.unsafe_get(offset) {
        matched = false
        break
      }
      offset += 1
    }
    if matched {
      return Some(idx)
    }
    idx += 1
  }
  None
}

///|
fn planned_step_file_commands(
  task_id : String,
  workspace_root : String,
) -> StepFileCommands {
  let workspace_key = sanitize_task_id(
    absolute_exec_path(resolve_task_cwd(workspace_root, "")),
  )
  let prefix = absolute_exec_path(
    "_build/actrun/file_commands/" +
    workspace_key +
    "__" +
    sanitize_task_id(task_id),
  )
  {
    env_path: prefix + ".env",
    path_path: prefix + ".path",
    output_path: prefix + ".output",
    summary_path: prefix + ".summary",
    state_path: prefix + ".state",
    script_path: prefix + ".script",
  }
}

///|
fn prepare_step_file_commands(
  task_id : String,
  workspace_root : String,
) -> StepFileCommands? {
  guard ensure_exec_dir("_build") else { return None }
  guard ensure_exec_dir("_build/actrun") else { return None }
  guard ensure_exec_dir("_build/actrun/file_commands") else { return None }
  let commands = planned_step_file_commands(task_id, workspace_root)
  guard write_exec_text(commands.env_path, "") else { return None }
  guard write_exec_text(commands.path_path, "") else { return None }
  guard write_exec_text(commands.output_path, "") else { return None }
  guard write_exec_text(commands.summary_path, "") else { return None }
  guard write_exec_text(commands.state_path, "") else { return None }
  guard write_exec_text(commands.script_path, "") else { return None }
  Some(commands)
}

///|
fn trim_cr(text : String) -> String {
  text.trim_end(chars="\r").to_owned()
}

///|
fn parse_env_updates(path : String) -> Map[String, String] {
  let updates : Map[String, String] = Map([])
  guard read_exec_text(path) is Some(content) else { return updates }
  let lines = content.split("\n").collect()
  let mut idx = 0
  while idx < lines.length() {
    let line = trim_cr(lines[idx].to_owned())
    if line.length() == 0 {
      idx += 1
      continue
    }
    match line.find("<<") {
      Some(split_idx) => {
        let key = exec_text_slice(line, 0, split_idx)
        let delimiter = exec_text_slice(line, split_idx + 2, line.length())
        if key.length() > 0 && delimiter.length() > 0 {
          let value_lines : Array[String] = []
          let mut cursor = idx + 1
          let mut closed = false
          while cursor < lines.length() {
            let value_line = trim_cr(lines[cursor].to_owned())
            if value_line == delimiter {
              closed = true
              break
            }
            value_lines.push(value_line)
            cursor += 1
          }
          if closed {
            updates[key] = value_lines.join("\n")
            idx = cursor + 1
            continue
          }
        }
        idx += 1
      }
      None =>
        match line.find("=") {
          Some(eq_idx) => {
            let key = exec_text_slice(line, 0, eq_idx)
            if key.length() > 0 {
              updates[key] = exec_text_slice(line, eq_idx + 1, line.length())
            }
            idx += 1
          }
          None => idx += 1
        }
    }
  }
  updates
}

///|
fn parse_path_updates(path : String) -> Array[String] {
  let updates : Array[String] = []
  guard read_exec_text(path) is Some(content) else { return updates }
  for line_view in content.split("\n") {
    let line = trim_cr(line_view.to_owned())
    if line.length() == 0 {
      continue
    }
    updates.push(line)
  }
  updates
}

///|
fn parse_output_values(path : String) -> Map[String, String] {
  parse_env_updates(path)
}

///|
fn parse_state_values(path : String) -> Map[String, String] {
  parse_env_updates(path)
}

///|
fn parse_summary_text(path : String) -> String {
  read_exec_text(path).unwrap_or("")
}

///|
fn step_output_expr_name(expression : String) -> (String, String)? {
  let trimmed = expression.trim(chars=" \t\n\r").to_owned()
  guard trimmed.has_prefix("steps.") && trimmed.length() > 6 else {
    return None
  }
  guard find_exec_substring(trimmed, ".outputs.", 6) is Some(outputs_idx) else {
    return None
  }
  let step_id = exec_text_slice(trimmed, 6, outputs_idx)
  let output_name = exec_text_slice(trimmed, outputs_idx + 9, trimmed.length())
  if step_id.length() == 0 || output_name.length() == 0 {
    None
  } else {
    Some((step_id, output_name))
  }
}

///|
fn step_status_expr_name(expression : String, suffix : String) -> String? {
  let trimmed = expression.trim(chars=" \t\n\r").to_owned()
  guard trimmed.has_prefix("steps.") && trimmed.has_suffix(suffix) else {
    return None
  }
  let step_id = exec_text_slice(trimmed, 6, trimmed.length() - suffix.length())
  if step_id.length() == 0 {
    None
  } else {
    Some(step_id)
  }
}

///|
fn needs_output_expr_name(expression : String) -> (String, String)? {
  let trimmed = expression.trim(chars=" \t\n\r").to_owned()
  guard trimmed.has_prefix("needs.") && trimmed.length() > 6 else {
    return None
  }
  guard find_exec_substring(trimmed, ".outputs.", 6) is Some(outputs_idx) else {
    return None
  }
  let job_id = exec_text_slice(trimmed, 6, outputs_idx)
  let output_name = exec_text_slice(trimmed, outputs_idx + 9, trimmed.length())
  if job_id.length() == 0 || output_name.length() == 0 {
    None
  } else {
    Some((job_id, output_name))
  }
}

///|
fn needs_result_expr_name(expression : String) -> String? {
  let trimmed = expression.trim(chars=" \t\n\r").to_owned()
  guard trimmed.has_prefix("needs.") && trimmed.has_suffix(".result") else {
    return None
  }
  let job_id = exec_text_slice(trimmed, 6, trimmed.length() - 7)
  if job_id.length() == 0 {
    None
  } else {
    Some(job_id)
  }
}

///|
fn env_expr_name(expression : String) -> String? {
  let trimmed = expression.trim(chars=" \t\n\r").to_owned()
  if trimmed.has_prefix("env.") && trimmed.length() > 4 {
    Some(exec_text_slice(trimmed, 4, trimmed.length()))
  } else {
    None
  }
}

///|
fn job_expr_name(expression : String) -> String? {
  let trimmed = expression.trim(chars=" \t\n\r").to_owned()
  if trimmed.has_prefix("job.") && trimmed.length() > 4 {
    Some(exec_text_slice(trimmed, 4, trimmed.length()))
  } else {
    None
  }
}

///|
fn github_expr_name(expression : String) -> String? {
  let trimmed = expression.trim(chars=" \t\n\r").to_owned()
  if trimmed.has_prefix("github.") && trimmed.length() > 7 {
    Some(exec_text_slice(trimmed, 7, trimmed.length()))
  } else {
    None
  }
}

///|
fn runner_expr_name(expression : String) -> String? {
  let trimmed = expression.trim(chars=" \t\n\r").to_owned()
  if trimmed.has_prefix("runner.") && trimmed.length() > 7 {
    Some(exec_text_slice(trimmed, 7, trimmed.length()))
  } else {
    None
  }
}

///|
fn vars_expr_name(expression : String) -> String? {
  let trimmed = expression.trim(chars=" \t\n\r").to_owned()
  if trimmed.has_prefix("vars.") && trimmed.length() > 5 {
    Some(exec_text_slice(trimmed, 5, trimmed.length()))
  } else {
    None
  }
}

///|
fn secrets_expr_name(expression : String) -> String? {
  let trimmed = expression.trim(chars=" \t\n\r").to_owned()
  if trimmed.has_prefix("secrets.") && trimmed.length() > 8 {
    Some(exec_text_slice(trimmed, 8, trimmed.length()))
  } else {
    None
  }
}

///|
fn dispatch_inputs_expr_name(expression : String) -> String? {
  let trimmed = expression.trim(chars=" \t\n\r").to_owned()
  if trimmed.has_prefix("inputs.") && trimmed.length() > 7 {
    Some(exec_text_slice(trimmed, 7, trimmed.length()))
  } else if trimmed.has_prefix("github.event.inputs.") && trimmed.length() > 20 {
    Some(exec_text_slice(trimmed, 20, trimmed.length()))
  } else {
    None
  }
}

///|
fn resolve_step_output(
  state : JobRuntimeState,
  step_id : String,
  output_name : String,
) -> String {
  match map_get_case_insensitive(state.step_outputs, step_id) {
    Some(outputs) =>
      map_get_case_insensitive(outputs, output_name).unwrap_or("")
    None => ""
  }
}

///|
fn resolve_step_outcome(state : JobRuntimeState, step_id : String) -> String {
  map_get_case_insensitive(state.step_outcomes, step_id).unwrap_or("")
}

///|
fn resolve_step_conclusion(state : JobRuntimeState, step_id : String) -> String {
  map_get_case_insensitive(state.step_conclusions, step_id).unwrap_or("")
}

///|
fn resolve_needs_output(
  needs_outputs : Map[String, Map[String, String]],
  job_id : String,
  output_name : String,
) -> String {
  match map_get_case_insensitive(needs_outputs, job_id) {
    Some(outputs) =>
      map_get_case_insensitive(outputs, output_name).unwrap_or("")
    None => ""
  }
}

///|
fn resolve_needs_result(
  needs_results : Map[String, String],
  job_id : String,
) -> String {
  map_get_case_insensitive(needs_results, job_id).unwrap_or("")
}

///|
fn[V] map_get_case_insensitive(values : Map[String, V], key : String) -> V? {
  match values.get(key) {
    Some(value) => Some(value)
    None => {
      let needle = key.to_lower()
      for existing_key, value in values {
        if existing_key.to_lower() == needle {
          return Some(value)
        }
      }
      None
    }
  }
}

///|
fn action_scope_state(
  state : JobRuntimeState,
  action_scope : String?,
) -> Map[String, String] {
  match action_scope {
    Some(scope) => state.action_states.get(scope).unwrap_or({})
    None => {}
  }
}

///|
fn action_scope_started(
  state : JobRuntimeState,
  action_scope : String?,
) -> Bool {
  match action_scope {
    Some(scope) => state.started_action_scopes.get(scope).unwrap_or(false)
    None => false
  }
}

///|
fn action_scope_env(
  state : JobRuntimeState,
  action_scope : String?,
) -> Map[String, String] {
  let env : Map[String, String] = Map([])
  for key, value in action_scope_state(state, action_scope) {
    env["STATE_" + key] = value
  }
  env
}

///|
fn github_action_repository(plan : TaskPlan) -> String {
  match plan.env.get("GITHUB_ACTION_REPOSITORY") {
    Some(value) if value.length() > 0 => value
    _ =>
      match plan.action {
        Some(action) =>
          match action.action_ref {
            GitHubRepo(owner, repo, _, _) => owner + "/" + repo
            _ => ""
          }
        None => ""
      }
  }
}

///|
fn github_action_ref_value(plan : TaskPlan) -> String {
  match plan.env.get("GITHUB_ACTION_REF") {
    Some(value) if value.length() > 0 => value
    _ =>
      match plan.action {
        Some(action) =>
          match action.action_ref {
            GitHubRepo(_, _, version, _) => version
            _ => ""
          }
        None => ""
      }
  }
}

///|
fn leaf_step_id(step_id : String) -> String {
  let mut idx = step_id.length()
  while idx >= 2 {
    idx -= 1
    if step_id.unsafe_get(idx - 1) == '_' && step_id.unsafe_get(idx) == '_' {
      return exec_text_slice(step_id, idx + 1, step_id.length())
    }
  }
  step_id
}

///|
fn is_action_name_char(code : UInt16) -> Bool {
  (code >= 97 && code <= 122) ||
  (code >= 65 && code <= 90) ||
  (code >= 48 && code <= 57) ||
  code == 95
}

///|
fn sanitize_action_name(text : String) -> String {
  let chars : Array[String] = []
  let mut idx = 0
  while idx < text.length() {
    let code = text.unsafe_get(idx)
    if is_action_name_char(code) {
      chars.push(exec_text_slice(text, idx, idx + 1))
    }
    idx += 1
  }
  chars.join("")
}

///|
fn github_action_name_from_ref(action_ref : ActionRef) -> String {
  match action_ref {
    GitHubRepo(owner, repo, _, subpath) => {
      let subpath_text = match subpath {
        Some(path) => if path.length() > 0 { "/" + path } else { "" }
        None => ""
      }
      sanitize_action_name(owner + "/" + repo + subpath_text)
    }
    _ => sanitize_action_name(action_ref_text(action_ref))
  }
}

///|
fn github_action_value(plan : TaskPlan) -> String {
  match plan.env.get("GITHUB_ACTION") {
    Some(value) if value.length() > 0 => value
    _ =>
      if plan.kind == "action" {
        match plan.action {
          Some(action) => github_action_name_from_ref(action.action_ref)
          None => sanitize_action_name(leaf_step_id(plan.step_id))
        }
      } else {
        leaf_step_id(plan.step_id)
      }
  }
}

///|
fn github_action_path_value(plan : TaskPlan) -> String {
  match plan.env.get("GITHUB_ACTION_PATH") {
    Some(value) if value.length() > 0 => value
    _ =>
      match plan.action {
        Some(action) => action.action_path.unwrap_or("")
        None => ""
      }
  }
}

///|
fn push_event_ref(push_event : PushEvent?) -> String {
  match push_event {
    Some(event) =>
      if event.ref_name.length() == 0 {
        ""
      } else if event.ref_name.has_prefix("refs/") {
        event.ref_name
      } else {
        "refs/heads/" + event.ref_name
      }
    None => ""
  }
}

///|
fn push_event_name(
  push_event : PushEvent?,
  event_name~ : String = "push",
) -> String {
  if event_name.length() > 0 {
    return event_name
  }
  match push_event {
    Some(_) => "push"
    None => "push"
  }
}

///|
fn github_repository_owner(push_event : PushEvent?) -> String {
  match push_event {
    Some(event) => {
      let repository = event.repository.trim(chars=" /").to_owned()
      match repository.find("/") {
        Some(idx) =>
          if idx > 0 {
            String::unsafe_substring(repository, start=0, end=idx)
          } else {
            ""
          }
        None => ""
      }
    }
    None => ""
  }
}

///|
fn github_context(
  workflow_name : String,
  plan : TaskPlan,
  workspace_root : String,
  push_event : PushEvent?,
  event_name~ : String = "push",
) -> Map[String, String] {
  {
    "action": github_action_value(plan),
    "actor": match push_event {
      Some(event) => event.actor
      None => ""
    },
    "event_name": push_event_name(push_event, event_name~),
    "workflow": workflow_name,
    "job": plan.job_id,
    "workspace": absolute_exec_path(resolve_task_cwd(workspace_root, "")),
    "ref": push_event_ref(push_event),
    "ref_name": match push_event {
      Some(event) => event.ref_name
      None => ""
    },
    "repository": match push_event {
      Some(event) => event.repository
      None => ""
    },
    "repository_owner": github_repository_owner(push_event),
    "sha": match push_event {
      Some(event) => event.after_sha
      None => ""
    },
    "action_path": github_action_path_value(plan),
    "action_repository": github_action_repository(plan),
    "action_ref": github_action_ref_value(plan),
    "token": @env.get_env_var("ACTRUN_SECRET_GITHUB_TOKEN").unwrap_or(""),
    "server_url": @env.get_env_var("ACTRUN_GITHUB_BASE_URL").unwrap_or(
      "https://github.com",
    ),
    "api_url": "https://api.github.com",
    "graphql_url": "https://api.github.com/graphql",
    "run_id": "",
    "run_number": "",
  }
}

///|
async fn runner_context(
  plan : TaskPlan,
  workspace_root : String,
) -> Map[String, String] {
  {
    "os": runner_os_name(),
    "arch": runner_arch_name(),
    "environment": runner_environment_name(),
    "temp": prepare_runner_temp_dir(plan.job_id, workspace_root),
  }
}

///|
fn runner_vars_context() -> Map[String, String] {
  let values : Map[String, String] = Map([])
  let prefix = "ACTRUN_VAR_"
  for key, value in @env.get_env_vars() {
    if key.has_prefix(prefix) && key.length() > prefix.length() {
      values[exec_text_slice(key, prefix.length(), key.length())] = value
    }
  }
  values
}

///|
fn runner_secrets_context() -> Map[String, String] {
  let values : Map[String, String] = Map([])
  let prefix = "ACTRUN_SECRET_"
  for key, value in @env.get_env_vars() {
    if key.has_prefix(prefix) && key.length() > prefix.length() {
      values[exec_text_slice(key, prefix.length(), key.length())] = value
    }
  }
  values
}

///|
fn json_string_map(values : Map[String, String]) -> Json {
  let json_values : Map[String, Json] = Map([])
  for key, value in values {
    json_values[key] = Json::string(value)
  }
  Json::object(json_values)
}

///|
fn mask_string_map(
  values : Map[String, String],
  secret_values : Array[String],
) -> Map[String, String] {
  let masked : Map[String, String] = Map([])
  for key, value in values {
    masked[key] = mask_secrets(value, secret_values)
  }
  masked
}

///|
pub fn mask_secrets(text : String, secret_values : Array[String]) -> String {
  let mut result = text
  for value in secret_values {
    if value.length() > 0 {
      result = result.replace_all(old=value, new="***")
    }
  }
  result
}

///|
pub fn collect_secret_values() -> Array[String] {
  let values : Array[String] = []
  let prefix = "ACTRUN_SECRET_"
  for key, value in @env.get_env_vars() {
    if key.has_prefix(prefix) &&
      key.length() > prefix.length() &&
      value.length() > 0 {
      values.push(value)
    }
  }
  values
}

///|
fn service_port_segment_value(value : String) -> String {
  let trimmed = value.trim(chars=" \t\r\n").to_owned()
  match trimmed.find("/") {
    Some(idx) => exec_text_slice(trimmed, 0, idx)
    None => trimmed
  }
}

///|
fn service_port_segments(port_spec : String) -> Array[String] {
  let segments : Array[String] = []
  for segment in port_spec.split(":") {
    segments.push(segment.trim(chars=" \t\r\n").to_owned())
  }
  segments
}

///|
fn service_container_port_value(port_spec : String) -> String {
  let segments = service_port_segments(port_spec)
  if segments.length() == 0 {
    return ""
  }
  service_port_segment_value(segments[segments.length() - 1])
}

///|
fn service_host_port_value(port_spec : String) -> String {
  let segments = service_port_segments(port_spec)
  if segments.length() == 0 {
    return ""
  }
  if segments.length() == 1 {
    return service_port_segment_value(segments[0])
  }
  service_port_segment_value(segments[segments.length() - 2])
}

///|
fn job_services_context(
  services : Map[String, JobContainerSpec],
) -> Map[String, String] {
  let values : Map[String, String] = Map([])
  for service_id, service in services {
    for port in service.ports {
      let container_port = service_container_port_value(port)
      if container_port.length() == 0 {
        continue
      }
      values["services." + service_id + ".ports[" + container_port + "]"] = service_host_port_value(
        port,
      )
    }
  }
  values
}

///|
fn plan_job_context(
  job_services : Map[String, Map[String, JobContainerSpec]],
  job_id : String,
) -> Map[String, String] {
  job_services_context(job_services.get(job_id).unwrap_or({}))
}

///|
fn plan_job_service_network_name(
  job_services : Map[String, Map[String, JobContainerSpec]],
  job_id : String,
) -> String? {
  match job_services.get(job_id) {
    Some(services) if services.length() > 0 =>
      Some(job_service_network_name(job_id))
    _ => None
  }
}

///|
fn resolve_expression_value(
  expression : String,
  text : String,
  open_idx : Int32,
  close_idx : Int32,
  state : JobRuntimeState,
  workspace_root : String,
  env_context : Map[String, String],
  job_context : Map[String, String],
  vars_context : Map[String, String],
  secrets_context : Map[String, String],
  github_context : Map[String, String],
  runner_context : Map[String, String],
  needs_outputs : Map[String, Map[String, String]],
  needs_results : Map[String, String],
  dispatch_inputs : Map[String, String],
) -> String {
  let condition_context = new_if_condition_context(
    step_outputs=state.step_outputs,
    step_outcomes=state.step_outcomes,
    step_conclusions=state.step_conclusions,
    workspace_root~,
    env_context~,
    job_context~,
    vars_context~,
    secrets_context~,
    github_context~,
    runner_context~,
    needs_outputs~,
    needs_results~,
  )
  // Before the plain context lookups below, which would read
  // `github.ref == 'x'` as the name of a github.* value
  match evaluate_operator_expression(expression, condition_context) {
    Some(value) => return value
    None => ()
  }
  match step_output_expr_name(expression) {
    Some((step_id, output_name)) =>
      return resolve_step_output(state, step_id, output_name)
    None => ()
  }
  match step_status_expr_name(expression, ".outcome") {
    Some(step_id) => return resolve_step_outcome(state, step_id)
    None => ()
  }
  match step_status_expr_name(expression, ".conclusion") {
    Some(step_id) => return resolve_step_conclusion(state, step_id)
    None => ()
  }
  match needs_output_expr_name(expression) {
    Some((job_id, output_name)) =>
      return resolve_needs_output(needs_outputs, job_id, output_name)
    None => ()
  }
  match needs_result_expr_name(expression) {
    Some(job_id) => return resolve_needs_result(needs_results, job_id)
    None => ()
  }
  match env_expr_name(expression) {
    Some(name) =>
      return map_get_case_insensitive(env_context, name).unwrap_or("")
    None => ()
  }
  match job_expr_name(expression) {
    Some(name) =>
      return map_get_case_insensitive(job_context, name).unwrap_or("")
    None => ()
  }
  match dispatch_inputs_expr_name(expression) {
    Some(name) =>
      return map_get_case_insensitive(dispatch_inputs, name).unwrap_or("")
    None => ()
  }
  match vars_expr_name(expression) {
    Some(name) =>
      return map_get_case_insensitive(vars_context, name).unwrap_or("")
    None => ()
  }
  match secrets_expr_name(expression) {
    Some(name) =>
      return map_get_case_insensitive(secrets_context, name).unwrap_or("")
    None => ()
  }
  match github_expr_name(expression) {
    Some(name) =>
      return map_get_case_insensitive(github_context, name).unwrap_or("")
    None => ()
  }
  match runner_expr_name(expression) {
    Some(name) =>
      return map_get_case_insensitive(runner_context, name).unwrap_or("")
    None => ()
  }
  match evaluate_string_function_expression(expression, condition_context) {
    Some(value) => return value
    None => ()
  }
  exec_text_slice(text, open_idx, close_idx + 2)
}

///|
fn substitute_runtime_text(
  text : String,
  state : JobRuntimeState,
  workspace_root : String,
  env_context : Map[String, String],
  job_context : Map[String, String],
  github_context : Map[String, String],
  runner_context : Map[String, String],
  needs_outputs : Map[String, Map[String, String]],
  needs_results : Map[String, String],
  dispatch_inputs~ : Map[String, String] = Map([]),
) -> String {
  let vars_context = runner_vars_context()
  let secrets_context = runner_secrets_context()
  let chunks : Array[String] = []
  let mut idx = 0
  while idx < text.length() {
    match find_exec_substring(text, "${{", idx) {
      Some(open_idx) => {
        chunks.push(exec_text_slice(text, idx, open_idx))
        match find_exec_substring(text, "}}", open_idx + 3) {
          Some(close_idx) => {
            let expression = exec_text_slice(text, open_idx + 3, close_idx)
            chunks.push(
              resolve_expression_value(
                expression, text, open_idx, close_idx, state, workspace_root, env_context,
                job_context, vars_context, secrets_context, github_context, runner_context,
                needs_outputs, needs_results, dispatch_inputs,
              ),
            )
            idx = close_idx + 2
          }
          None => {
            chunks.push(exec_text_slice(text, open_idx, text.length()))
            idx = text.length()
          }
        }
      }
      None => {
        chunks.push(exec_text_slice(text, idx, text.length()))
        idx = text.length()
      }
    }
  }
  chunks.join("")
}

///|
fn substitute_runtime_optional(
  value : String?,
  state : JobRuntimeState,
  workspace_root : String,
  env_context : Map[String, String],
  job_context : Map[String, String],
  github_context : Map[String, String],
  runner_context : Map[String, String],
  needs_outputs : Map[String, Map[String, String]],
  needs_results : Map[String, String],
  dispatch_inputs~ : Map[String, String] = Map([]),
) -> String? {
  match value {
    Some(text) =>
      Some(
        substitute_runtime_text(
          text,
          state,
          workspace_root,
          env_context,
          job_context,
          github_context,
          runner_context,
          needs_outputs,
          needs_results,
          dispatch_inputs~,
        ),
      )
    None => None
  }
}

///|
fn resolve_plan_env(
  plan : TaskPlan,
  state : JobRuntimeState,
  workspace_root : String,
  job_context : Map[String, String],
  github_context : Map[String, String],
  runner_context : Map[String, String],
  needs_outputs : Map[String, Map[String, String]],
  needs_results : Map[String, String],
) -> Map[String, String] {
  let action_env = action_scope_env(state, plan.action_scope)
  let mut context = merge_runner_env(plan.env, state.env_updates)
  context = merge_runner_env(context, action_env)
  let mut pass = 0
  while pass < 8 {
    let next : Map[String, String] = Map([])
    for key, value in plan.env {
      next[key] = substitute_runtime_text(
        value, state, workspace_root, context, job_context, github_context, runner_context,
        needs_outputs, needs_results,
      )
    }
    for key, value in state.env_updates {
      next[key] = value
    }
    for key, value in action_env {
      next[key] = value
    }
    // Each pass substitutes plan.env again against the last context, so once
    // a pass changes nothing the later ones would not either (and would
    // re-run hashFiles() and the like)
    let settled = next == context
    context = next
    pass += 1
    if settled {
      break
    }
  }
  context
}

///|
fn shell_escape_arg(value : String) -> String {
  "'" + value.replace_all(old="'", new="'\"'\"'") + "'"
}

///|
fn shell_command(
  shell : String,
  script_path : String,
) -> (String, Array[String]) {
  let trimmed = shell.trim(chars=" ").to_owned()
  if trimmed.contains("{0}") {
    let expanded = trimmed.replace_all(
      old="{0}",
      new=shell_escape_arg(script_path),
    )
    return ("sh", ["-c", expanded])
  }
  if trimmed == "pwsh" || trimmed == "powershell" {
    return (trimmed, ["-Command", ". " + shell_escape_arg(script_path)])
  }
  if trimmed == "bash" || trimmed.length() == 0 {
    return ("bash", ["--noprofile", "--norc", "-eo", "pipefail", script_path])
  }
  if trimmed == "sh" {
    return ("sh", ["-e", script_path])
  }
  (trimmed, [script_path])
}

///|
fn env_command_args(
  cmd : String,
  args : Array[String],
  env : Map[String, String],
) -> Array[String] {
  let env_args : Array[String] = []
  for key, value in env {
    env_args.push(key + "=" + value)
  }
  env_args.push(cmd)
  for arg in args {
    env_args.push(arg)
  }
  env_args
}

///|
fn split_exec_words(text : String) -> Array[String] {
  let parts : Array[String] = []
  for part_view in text.split(" ") {
    let part = part_view.trim(chars=" \t\r\n").to_owned()
    if part.length() > 0 {
      parts.push(part)
    }
  }
  parts
}

///|
fn container_registry_host(image : String) -> String? {
  guard image.find("/") is Some(split_idx) else { return None }
  let first = exec_text_slice(image, 0, split_idx)
  if first.contains(".") || first.contains(":") || first == "localhost" {
    Some(first)
  } else {
    None
  }
}

///|
fn service_container_name(job_id : String, service_id : String) -> String {
  "action-runner-service-" +
  sanitize_task_id(job_id + "__" + service_id).to_lower()
}

///|
fn job_service_network_name(job_id : String) -> String {
  "action-runner-job-" + sanitize_task_id(job_id).to_lower()
}

///|
async fn ensure_container_registry_login(
  docker_bin : String,
  workspace_abs : String,
  container : JobContainerSpec,
) -> String? {
  match container.credentials {
    Some(credentials) => {
      let login_args : Array[String] = [
        "login",
        "--password-stdin",
        "-u",
        credentials.username,
      ]
      match container_registry_host(container.image) {
        Some(registry) => login_args.push(registry)
        None => ()
      }
      let (login_code, _, login_stderr) = run_command_with_stdin(
        docker_bin,
        login_args,
        credentials.password,
        cwd=workspace_abs,
      )
      if login_code != 0 {
        // Avoid leaking credentials in error messages
        let stderr_text = trim_exec_output(login_stderr)
        let safe_message = mask_secrets(stderr_text, [
          credentials.password,
          credentials.username,
        ])
        Some(safe_message)
      } else {
        None
      }
    }
    None => None
  }
}

///|
fn resolve_job_container_spec(
  container : JobContainerSpec,
  state : JobRuntimeState,
  workspace_root : String,
  resolved_plan_env : Map[String, String],
  github_ctx : Map[String, String],
  runner_ctx : Map[String, String],
  needs_outputs : Map[String, Map[String, String]],
  needs_results : Map[String, String],
) -> JobContainerSpec {
  let empty_job_context : Map[String, String] = Map([])
  let resolved_env : Map[String, String] = Map([])
  for key, value in container.env {
    resolved_env[key] = substitute_runtime_text(
      value, state, workspace_root, resolved_plan_env, empty_job_context, github_ctx,
      runner_ctx, needs_outputs, needs_results,
    )
  }
  let resolved_ports : Array[String] = []
  for port in container.ports {
    resolved_ports.push(
      substitute_runtime_text(
        port, state, workspace_root, resolved_plan_env, empty_job_context, github_ctx,
        runner_ctx, needs_outputs, needs_results,
      ),
    )
  }
  let resolved_volumes : Array[String] = []
  for volume in container.volumes {
    resolved_volumes.push(
      substitute_runtime_text(
        volume, state, workspace_root, resolved_plan_env, empty_job_context, github_ctx,
        runner_ctx, needs_outputs, needs_results,
      ),
    )
  }
  let resolved_credentials = match container.credentials {
    Some(credentials) =>
      Some(
        new_job_container_credentials_spec(
          substitute_runtime_text(
            credentials.username,
            state,
            workspace_root,
            resolved_plan_env,
            empty_job_context,
            github_ctx,
            runner_ctx,
            needs_outputs,
            needs_results,
          ),
          substitute_runtime_text(
            credentials.password,
            state,
            workspace_root,
            resolved_plan_env,
            empty_job_context,
            github_ctx,
            runner_ctx,
            needs_outputs,
            needs_results,
          ),
        ),
      )
    None => None
  }
  new_job_container_spec(
    substitute_runtime_text(
      container.image,
      state,
      workspace_root,
      resolved_plan_env,
      empty_job_context,
      github_ctx,
      runner_ctx,
      needs_outputs,
      needs_results,
    ),
    credentials=resolved_credentials,
    env=resolved_env,
    ports=resolved_ports,
    volumes=resolved_volumes,
    options=substitute_runtime_optional(
      container.options,
      state,
      workspace_root,
      resolved_plan_env,
      empty_job_context,
      github_ctx,
      runner_ctx,
      needs_outputs,
      needs_results,
    ),
  )
}

///|
async fn cleanup_job_services_native(
  started : Array[StartedJobService],
) -> Unit {
  let service_networks : Map[String, (String, String)] = Map([])
  for service in started {
    match service.network_name {
      Some(name) if name.length() > 0 =>
        service_networks[name] = (service.docker_bin, service.workspace_abs)
      _ => ()
    }
    ignore(
      run_command(
        service.docker_bin,
        ["rm", "-f", service.name],
        cwd=service.workspace_abs,
      ),
    )
  }
  for network_name, service_network in service_networks {
    let (docker_bin, workspace_abs) = service_network
    ignore(
      run_command(
        docker_bin,
        ["network", "rm", network_name],
        cwd=workspace_abs,
      ),
    )
  }
}

///|
async fn cleanup_job_service_network_native(
  docker_bin : String,
  workspace_abs : String,
  network_name : String?,
) -> Unit {
  match network_name {
    Some(name) if name.length() > 0 =>
      ignore(
        run_command(docker_bin, ["network", "rm", name], cwd=workspace_abs),
      )
    _ => ()
  }
}

///|
async fn create_job_service_network_native(
  docker_bin : String,
  workspace_abs : String,
  network_name : String?,
) -> String? {
  match network_name {
    Some(name) if name.length() > 0 => {
      let (code, _, stderr) = run_command(
        docker_bin,
        ["network", "create", name],
        cwd=workspace_abs,
      )
      if code == 0 {
        None
      } else {
        Some(trim_exec_output(stderr))
      }
    }
    _ => None
  }
}

///|
fn service_has_health_check(service : JobContainerSpec) -> Bool {
  match service.options {
    Some(options) => options.contains("--health-cmd")
    None => false
  }
}

///|
async fn sleep_for_service_poll_native() -> Unit {
  ignore(run_command("sleep", ["0.1"], cwd="."))
}

///|
async fn container_inspect_health_status(
  docker_bin : String,
  container_name : String,
  workspace_abs : String,
) -> (Int32, String) {
  // Try docker --format first (docker/podman)
  let (code, stdout, stderr) = run_command(
    docker_bin,
    [
      "inspect", "--format", "{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}",
      container_name,
    ],
    cwd=workspace_abs,
  )
  if code == 0 {
    return (0, trim_exec_output(stdout))
  }
  // Fallback: JSON inspect (apple/container, etc.)
  let (code2, stdout2, _) = run_command(
    docker_bin,
    ["inspect", container_name],
    cwd=workspace_abs,
  )
  if code2 != 0 {
    return (code, trim_exec_output(stderr))
  }
  let json_text = stdout2
  // Parse JSON to extract status
  if json_text.contains("\"running\"") || json_text.contains("\"Running\"") {
    return (0, "running")
  }
  if json_text.contains("\"healthy\"") {
    return (0, "healthy")
  }
  if json_text.contains("\"exited\"") || json_text.contains("\"Exited\"") {
    return (0, "exited")
  }
  (0, "running")
}

///|
async fn wait_for_job_service_health_native(
  service_id : String,
  container_name : String,
  docker_bin : String,
  workspace_abs : String,
) -> String? {
  let mut attempt = 0
  let max_attempts = 20
  while attempt < max_attempts {
    let (code, status) = container_inspect_health_status(
      docker_bin, container_name, workspace_abs,
    )
    if code != 0 {
      return Some("service '\{service_id}' health inspect failed: " + status)
    }
    if status == "healthy" || status == "running" {
      return None
    }
    if status == "unhealthy" || status == "exited" || status == "dead" {
      return Some("service '\{service_id}' became " + status)
    }
    attempt += 1
    if attempt < max_attempts {
      sleep_for_service_poll_native()
    }
  }
  Some("service '\{service_id}' did not become healthy")
}

///|
async fn start_job_services_native(
  job_id : String,
  services : Map[String, JobContainerSpec],
  workspace_root : String,
  state : JobRuntimeState,
  resolved_plan_env : Map[String, String],
  github_ctx : Map[String, String],
  runner_ctx : Map[String, String],
  needs_outputs : Map[String, Map[String, String]],
  needs_results : Map[String, String],
) -> JobServicesStartResult {
  let started : Array[StartedJobService] = []
  let workspace_abs = absolute_exec_path(resolve_task_cwd(workspace_root, ""))
  let network_name = if services.length() > 0 {
    Some(job_service_network_name(job_id))
  } else {
    None
  }
  match
    create_job_service_network_native(
      configured_exec_bin("ACTRUN_DOCKER_BIN", resolved_plan_env, "docker"),
      workspace_abs,
      network_name,
    ) {
    Some(message) =>
      return {
        started: [],
        error: Some("docker network create failed: " + message),
      }
    None => ()
  }
  for service_id, service in services {
    let resolved = resolve_job_container_spec(
      service, state, workspace_root, resolved_plan_env, github_ctx, runner_ctx,
      needs_outputs, needs_results,
    )
    if resolved.image.trim(chars=" \t\r\n").length() == 0 {
      continue
    }
    let docker_bin = configured_exec_bin(
      "ACTRUN_DOCKER_BIN",
      merge_runner_env(resolved_plan_env, resolved.env),
      "docker",
    )
    match ensure_container_registry_login(docker_bin, workspace_abs, resolved) {
      Some(message) => {
        cleanup_job_services_native(started)
        cleanup_job_service_network_native(
          docker_bin, workspace_abs, network_name,
        )
        return { started: [], error: Some("docker login failed: " + message), }
      }
      None => ()
    }
    let container_name = service_container_name(job_id, service_id)
    let run_args : Array[String] = [
      "run", "-d", "--rm", "--name", container_name,
    ]
    match network_name {
      Some(name) => {
        run_args.push("--network")
        run_args.push(name)
        run_args.push("--network-alias")
        run_args.push(service_id)
      }
      None => ()
    }
    for port in resolved.ports {
      run_args.push("-p")
      run_args.push(port)
    }
    for volume in resolved.volumes {
      run_args.push("-v")
      run_args.push(volume)
    }
    match resolved.options {
      Some(options) =>
        for option in split_exec_words(options) {
          run_args.push(option)
        }
      None => ()
    }
    for key, value in resolved.env {
      run_args.push("-e")
      run_args.push(key + "=" + value)
    }
    run_args.push(resolved.image)
    let (code, _, stderr) = run_command(docker_bin, run_args, cwd=workspace_abs)
    if code != 0 {
      cleanup_job_services_native(started)
      cleanup_job_service_network_native(
        docker_bin, workspace_abs, network_name,
      )
      return {
        started: [],
        error: Some(
          "service '\{service_id}' failed to start: " + trim_exec_output(stderr),
        ),
      }
    }
    started.push({
      name: container_name,
      docker_bin,
      workspace_abs,
      network_name,
    })
    if service_has_health_check(resolved) {
      match
        wait_for_job_service_health_native(
          service_id, container_name, docker_bin, workspace_abs,
        ) {
        Some(message) => {
          cleanup_job_services_native(started)
          cleanup_job_service_network_native(
            docker_bin, workspace_abs, network_name,
          )
          return { started: [], error: Some(message), }
        }
        None => ()
      }
    }
  }
  { started, error: None, }
}

///|
fn unsupported_workflow_command(plan : TaskPlan, script : String) -> String? {
  if script.contains("GITHUB_STATE") && plan.action_scope is None {
    Some("GITHUB_STATE")
  } else {
    None
  }
}

///|
fn job_needs_outputs(
  plan : ExecutionPlan,
  job_id : String,
  outputs : Map[String, Map[String, String]],
) -> Map[String, Map[String, String]] {
  let values : Map[String, Map[String, String]] = Map([])
  for need in plan.job_needs.get(job_id).unwrap_or([]) {
    match outputs.get(need) {
      Some(direct) => values[need] = direct
      None => {
        let merged : Map[String, String] = Map([])
        let targets = plan.job_need_targets.get(job_id).unwrap_or({})
        for target in targets.get(need).unwrap_or([need]) {
          for key, value in outputs.get(target).unwrap_or({}) {
            if value.length() > 0 {
              merged[key] = value
            }
          }
        }
        values[need] = merged
      }
    }
  }
  values
}

///|
fn job_needs_results(
  plan : ExecutionPlan,
  job_id : String,
  results : Map[String, String],
) -> Map[String, String] {
  let values : Map[String, String] = Map([])
  for need in plan.job_needs.get(job_id).unwrap_or([]) {
    match results.get(need) {
      Some(value) => {
        values[need] = value
        continue
      }
      None => ()
    }
    let targets = plan.job_need_targets.get(job_id).unwrap_or({})
    let mut has_failure = false
    let mut has_cancelled = false
    let mut has_skipped = false
    let mut has_success = false
    for target in targets.get(need).unwrap_or([need]) {
      match results.get(target).unwrap_or("") {
        "failure" => has_failure = true
        "cancelled" => has_cancelled = true
        "skipped" => has_skipped = true
        "success" => has_success = true
        _ => ()
      }
    }
    values[need] = if has_failure {
      "failure"
    } else if has_cancelled {
      "cancelled"
    } else if has_skipped {
      "skipped"
    } else if has_success {
      "success"
    } else {
      ""
    }
  }
  values
}

///|
fn job_if_success_value(needs_results : Map[String, String]) -> Bool {
  for _, value in needs_results {
    if value != "success" {
      return false
    }
  }
  true
}

///|
fn job_if_failure_value(needs_results : Map[String, String]) -> Bool {
  for _, value in needs_results {
    if value == "failure" {
      return true
    }
  }
  false
}

///|
fn job_if_cancelled_value(needs_results : Map[String, String]) -> Bool {
  for _, value in needs_results {
    if value == "cancelled" {
      return true
    }
  }
  false
}

///|
fn step_if_success_value(state : JobRuntimeState) -> Bool {
  for _, value in state.step_conclusions {
    if value == "failure" || value == "cancelled" {
      return false
    }
  }
  true
}

///|
fn step_if_failure_value(state : JobRuntimeState) -> Bool {
  for _, value in state.step_conclusions {
    if value == "failure" {
      return true
    }
  }
  false
}

///|
fn step_if_cancelled_value(state : JobRuntimeState) -> Bool {
  for _, value in state.step_conclusions {
    if value == "cancelled" {
      return true
    }
  }
  false
}

///|
fn task_outcome(report : TaskRunReport) -> String {
  if report.status == "skipped" || report.status == "cancelled" {
    return report.status
  }
  if report.code == 0 {
    "success"
  } else {
    "failure"
  }
}

///|
fn task_conclusion(outcome : String, continue_on_error : Bool) -> String {
  if outcome == "failure" && continue_on_error {
    "success"
  } else {
    outcome
  }
}

///|
fn task_conclusion_allows_dependents(conclusion : String) -> Bool {
  conclusion == "success" || conclusion == "skipped"
}

///|
fn matrix_group_members(plan : ExecutionPlan) -> Map[String, Array[String]] {
  let groups : Map[String, Array[String]] = Map([])
  for job_id, group in plan.job_matrix_groups {
    let jobs = groups.get(group).unwrap_or([])
    jobs.push(job_id)
    groups[group] = jobs
  }
  groups
}

///|
fn evaluate_job_outputs(
  output_defs : Map[String, String],
  state : JobRuntimeState,
  workspace_root : String,
  needs_outputs~ : Map[String, Map[String, String]] = Map([]),
  needs_results~ : Map[String, String] = Map([]),
) -> Map[String, String] {
  let values : Map[String, String] = Map([])
  let empty_github : Map[String, String] = Map([])
  let empty_job : Map[String, String] = Map([])
  let empty_runner : Map[String, String] = Map([])
  for key, value in output_defs {
    values[key] = substitute_runtime_text(
      value,
      state,
      workspace_root,
      state.env_updates,
      empty_job,
      empty_github,
      empty_runner,
      needs_outputs,
      needs_results,
    )
  }
  values
}

///|
fn array_contains_string(values : Array[String], needle : String) -> Bool {
  for value in values {
    if value == needle {
      return true
    }
  }
  false
}

///|
fn evaluate_virtual_job_outputs(
  output_targets : Map[String, Array[String]],
  completed_job_outputs : Map[String, Map[String, String]],
  completed_job_results : Map[String, String],
  completed_job_order : Array[String],
) -> Map[String, String] {
  let values : Map[String, String] = Map([])
  for output_name, targets in output_targets {
    let mut selected = ""
    let mut idx = completed_job_order.length()
    while idx > 0 {
      idx -= 1
      let job_id = completed_job_order[idx]
      if !array_contains_string(targets, job_id) {
        continue
      }
      if completed_job_results.get(job_id).unwrap_or("") != "success" {
        continue
      }
      let value = completed_job_outputs
        .get(job_id)
        .unwrap_or({})
        .get(output_name)
        .unwrap_or("")
      if value.length() > 0 {
        selected = value
        break
      }
    }
    values[output_name] = selected
  }
  values
}

///|
fn materialize_virtual_jobs(
  plan : ExecutionPlan,
  completed_job_outputs : Map[String, Map[String, String]],
  completed_job_results : Map[String, String],
  completed_job_order : Array[String],
  workspace_root : String,
) -> Unit {
  let empty_state = empty_job_runtime_state()
  let mut progressed = true
  while progressed {
    progressed = false
    for job_id, _ in plan.job_virtual_targets {
      if completed_job_results.get(job_id) is Some(_) {
        continue
      }
      let needs_results = job_needs_results(plan, job_id, completed_job_results)
      let ready = needs_results.length() ==
        plan.job_virtual_targets.get(job_id).unwrap_or([]).length()
      if !ready {
        continue
      }
      let needs_outputs = job_needs_outputs(plan, job_id, completed_job_outputs)
      completed_job_results[job_id] = if job_if_failure_value(needs_results) {
        "failure"
      } else if job_if_cancelled_value(needs_results) {
        "cancelled"
      } else if job_if_success_value(needs_results) {
        "success"
      } else {
        "skipped"
      }
      completed_job_outputs[job_id] = match
        plan.job_virtual_output_targets.get(job_id) {
        Some(output_targets) =>
          evaluate_virtual_job_outputs(
            output_targets, completed_job_outputs, completed_job_results, completed_job_order,
          )
        None =>
          evaluate_job_outputs(
            plan.job_outputs.get(job_id).unwrap_or({}),
            empty_state,
            workspace_root,
            needs_outputs~,
            needs_results~,
          )
      }
      completed_job_order.push(job_id)
      progressed = true
    }
  }
}

///|
fn make_invalid_report(issues : Array[String]) -> WorkflowRunReport {
  {
    ok: false,
    state: "invalid",
    order: [],
    steps: [],
    issues,
    task_reports: [],
  }
}

///|
fn task_report_success(
  plan : TaskPlan,
  workspace_root : String,
) -> TaskRunReport {
  {
    id: plan.id,
    kind: plan.kind,
    status: "success",
    code: 0,
    duration_ms: 0UL,
    shell: plan.shell,
    script: plan.script,
    cwd: resolve_task_cwd(workspace_root, plan.working_directory),
    stdout: "",
    stderr: "",
    summary: "",
  }
}

///|
fn task_report_failure(
  plan : TaskPlan,
  workspace_root : String,
  message : String,
) -> TaskRunReport {
  {
    id: plan.id,
    kind: plan.kind,
    status: "failed",
    code: 1,
    duration_ms: 0UL,
    shell: plan.shell,
    script: plan.script,
    cwd: resolve_task_cwd(workspace_root, plan.working_directory),
    stdout: "",
    stderr: message,
    summary: "",
  }
}

///|
fn failure_execution_result(
  plan : TaskPlan,
  workspace_root : String,
  message : String,
) -> TaskExecutionResult {
  {
    report: task_report_failure(plan, workspace_root, message),
    env_updates: {},
    path_entries: [],
    output_values: {},
    state_updates: {},
  }
}

///|
fn task_report_skipped(
  plan : TaskPlan,
  workspace_root : String,
  message : String,
) -> TaskRunReport {
  {
    id: plan.id,
    kind: plan.kind,
    status: "skipped",
    code: 0,
    duration_ms: 0UL,
    shell: plan.shell,
    script: plan.script,
    cwd: resolve_task_cwd(workspace_root, plan.working_directory),
    stdout: "",
    stderr: message,
    summary: "",
  }
}

///|
fn task_report_cancelled(
  plan : TaskPlan,
  workspace_root : String,
  message : String,
) -> TaskRunReport {
  {
    id: plan.id,
    kind: plan.kind,
    status: "cancelled",
    code: 1,
    duration_ms: 0UL,
    shell: plan.shell,
    script: plan.script,
    cwd: resolve_task_cwd(workspace_root, plan.working_directory),
    stdout: "",
    stderr: message,
    summary: "",
  }
}

///|
fn ensure_exec_dir_recursive(path : String) -> Bool {
  if path == "." || path.length() == 0 || @xfs.path_exists(path) {
    return true
  }
  let parent = artifact_parent_dir(path)
  if parent != path && !ensure_exec_dir_recursive(parent) {
    return false
  }
  ensure_exec_dir(path)
}

///|
fn exec_is_dir(path : String) -> Bool {
  try @xfs.is_dir(path) catch {
    _ => false
  } noraise {
    value => value
  }
}

///|
fn exec_remove_tree(path : String) -> Bool {
  if !@xfs.path_exists(path) {
    return true
  }
  // Try remove_file first — this handles regular files AND symlinks.
  // Symlinks are unlinked without following, preventing recursive deletion
  // of symlink targets (e.g. a symlink to / would not cause rm -rf /).
  let removed_as_file = try @xfs.remove_file(path) catch {
    _ => false
  } noraise {
    _ => true
  }
  if removed_as_file {
    return true
  }
  // Only recurse into real directories (not symlinks, which were handled above)
  if exec_is_dir(path) {
    let entries = try read_dir_entries(path) catch {
      _ => []
    } noraise {
      value => value.to_owned()
    }
    for entry in entries {
      if !exec_remove_tree(path + "/" + entry) {
        return false
      }
    }
    try @xfs.remove_dir(path) catch {
      _ => false
    } noraise {
      _ => true
    }
  } else {
    false
  }
}

///|
fn exec_leaf_name(path : String) -> String {
  let parts : Array[String] = []
  for part in path.split("/") {
    let text = part.to_owned()
    if text.length() > 0 {
      parts.push(text)
    }
  }
  if parts.length() == 0 {
    ""
  } else {
    parts[parts.length() - 1]
  }
}

///|
/// Copies `src` to `dst`. A directory that cannot be listed fails the copy,
/// as a file that cannot be read does, rather than being copied empty.
/// `list_dir` lists a directory (tests stand in for it).
fn exec_copy_tree(
  src : String,
  dst : String,
  list_dir~ : (String) -> ArrayView[String] raise @xfs.IOError = read_dir_entries,
) -> Bool {
  if exec_is_dir(src) {
    if !ensure_exec_dir_recursive(dst) {
      return false
    }
    let entries = try list_dir(src) catch {
      _ => return false
    } noraise {
      value => value.to_owned()
    }
    for entry in entries {
      if !exec_copy_tree(src + "/" + entry, dst + "/" + entry, list_dir~) {
        return false
      }
    }
    true
  } else {
    if !ensure_exec_dir_recursive(artifact_parent_dir(dst)) {
      return false
    }
    try @xfs.write_bytes_to_file(dst, @xfs.read_file_to_bytes(src)) catch {
      _ => false
    } noraise {
      _ => true
    }
  }
}

///|
/// Removes everything in `path` but `.git`. A directory that cannot be listed
/// fails, rather than being left as it is.
fn exec_clear_dir_contents(
  path : String,
  list_dir~ : (String) -> ArrayView[String] raise @xfs.IOError = read_dir_entries,
) -> Bool {
  if !ensure_exec_dir_recursive(path) {
    return false
  }
  let entries = try list_dir(path) catch {
    _ => return false
  } noraise {
    value => value.to_owned()
  }
  for entry in entries {
    // Never delete .git — it must be replaced explicitly, not cleared
    if entry == ".git" {
      continue
    }
    if !exec_remove_tree(path + "/" + entry) {
      return false
    }
  }
  true
}

///|
/// Replaces what is in `dst` (but `.git`) with what is in `src`. A directory
/// of either that cannot be listed (a missing `src` included) fails.
fn exec_copy_dir_contents(
  src : String,
  dst : String,
  list_dir~ : (String) -> ArrayView[String] raise @xfs.IOError = read_dir_entries,
) -> Bool {
  if !exec_clear_dir_contents(dst, list_dir~) {
    return false
  }
  let entries = try list_dir(src) catch {
    _ => return false
  } noraise {
    value => value.to_owned()
  }
  for entry in entries {
    if !exec_copy_tree(src + "/" + entry, dst + "/" + entry, list_dir~) {
      return false
    }
  }
  true
}

///|
fn parse_bool_true_default(value : String) -> Bool {
  let normalized = value.trim(chars=" \t\r\n").to_lower()
  normalized != "false" && normalized != "0" && normalized != "no"
}

///|
fn parse_bool_false_default(value : String) -> Bool {
  let normalized = value.trim(chars=" \t\r\n").to_lower()
  normalized == "true" || normalized == "1" || normalized == "yes"
}

///|
/// Resolve `.` and `..` segments in an absolute path.
fn canonicalize_abs_path(path : String) -> String {
  let parts : Array[String] = []
  for part_view in path.split("/") {
    let part = part_view.to_owned()
    if part.length() == 0 || part == "." {
      continue
    }
    if part == ".." {
      if parts.length() > 0 {
        ignore(parts.pop())
      }
      continue
    }
    parts.push(part)
  }
  "/" + parts.join("/")
}

///|
/// Resolve a path to its real (symlink-resolved) path.
/// Uses Python for portable symlink resolution across macOS and Linux.
/// Returns the original path if resolution fails (e.g., path doesn't exist yet).
async fn resolve_real_path(path : String) -> String {
  // Try readlink -f first (works on Linux, may work on macOS with coreutils)
  let (code, stdout, _) = run_command("readlink", ["-f", path])
  if code == 0 {
    let resolved = trim_exec_output(stdout)
    if resolved.length() > 0 {
      return resolved
    }
  }
  // Fallback: realpath without flags (macOS built-in, requires path to exist)
  let (code2, stdout2, _) = run_command("realpath", [path])
  if code2 == 0 {
    let resolved = trim_exec_output(stdout2)
    if resolved.length() > 0 {
      return resolved
    }
  }
  path
}

///|
/// Validate that a user-provided path stays within the workspace.
/// Returns the resolved absolute path, or None if it escapes.
/// Note: This performs string-only validation without symlink resolution.
fn validate_workspace_path(
  workspace_root : String,
  user_path : String,
) -> String? {
  let resolved = resolve_task_cwd(workspace_root, user_path)
  let resolved_abs = canonicalize_abs_path(absolute_exec_path(resolved))
  let workspace_abs = canonicalize_abs_path(
    absolute_exec_path(resolve_task_cwd(workspace_root, "")),
  )
  if resolved_abs == workspace_abs ||
    resolved_abs.has_prefix(workspace_abs + "/") {
    Some(resolved_abs)
  } else {
    None
  }
}

///|
/// Validate that a user-provided path stays within the workspace,
/// resolving symlinks to prevent symlink-based traversal attacks.
/// Returns the resolved real path, or None if it escapes.
async fn validate_workspace_path_real(
  workspace_root : String,
  user_path : String,
) -> String? {
  // First do string-based validation
  guard validate_workspace_path(workspace_root, user_path) is Some(validated) else {
    return None
  }
  // Then resolve symlinks and re-validate
  let real_path = resolve_real_path(validated)
  let workspace_abs = resolve_real_path(
    canonicalize_abs_path(
      absolute_exec_path(resolve_task_cwd(workspace_root, "")),
    ),
  )
  if real_path == workspace_abs || real_path.has_prefix(workspace_abs + "/") {
    Some(real_path)
  } else {
    None
  }
}

///|
fn split_nonempty_lines(text : String) -> Array[String] {
  let lines : Array[String] = []
  for line_view in text.split("\n") {
    let line = line_view.trim(chars=" \t\r").to_owned()
    if line.length() > 0 {
      lines.push(line)
    }
  }
  lines
}

///|
fn builtin_task_result(report : TaskRunReport) -> TaskExecutionResult {
  {
    report,
    env_updates: {},
    path_entries: [],
    output_values: {},
    state_updates: {},
  }
}

///|
fn configured_exec_bin(
  env_name : String,
  resolved_plan_env : Map[String, String],
  fallback : String,
) -> String {
  // ACTRUN_CONTAINER_RUNTIME overrides ACTRUN_DOCKER_BIN
  let effective_fallback = if env_name == "ACTRUN_DOCKER_BIN" {
    @env.get_env_var("ACTRUN_CONTAINER_RUNTIME").unwrap_or(fallback)
  } else {
    fallback
  }
  let configured = resolved_plan_env
    .get(env_name)
    .unwrap_or(@env.get_env_var(env_name).unwrap_or(effective_fallback))
  if configured.contains("/") {
    absolute_exec_path(configured)
  } else {
    configured
  }
}

///|
fn configured_wasm_runner_kind_env_value(
  resolved_plan_env : Map[String, String],
) -> String {
  resolved_plan_env
  .get("ACTRUN_WASM_RUNNER")
  .unwrap_or(@env.get_env_var("ACTRUN_WASM_RUNNER").unwrap_or(""))
}

///|
fn configured_wasm_runner_kind_error(
  resolved_plan_env : Map[String, String],
) -> String? {
  let configured = configured_wasm_runner_kind_env_value(resolved_plan_env)
  if configured.length() == 0 {
    None
  } else {
    match normalize_wasm_runner_kind(configured) {
      Some(_) => None
      None =>
        Some(
          "unsupported ACTRUN_WASM_RUNNER: " +
          configured +
          " (expected: wasmtime, deno, v8)",
        )
    }
  }
}

///|
fn configured_wasm_runner_kind(
  resolved_plan_env : Map[String, String],
) -> String {
  let configured = configured_wasm_runner_kind_env_value(resolved_plan_env)
  if configured.length() > 0 {
    normalize_wasm_runner_kind(configured).unwrap_or("")
  } else {
    let wasm_bin = configured_exec_bin(
      "ACTRUN_WASM_BIN", resolved_plan_env, "wasmtime",
    )
    infer_wasm_runner_kind(wasm_bin)
  }
}

///|
fn configured_wasm_runner_bin(
  resolved_plan_env : Map[String, String],
) -> String {
  let fallback = match configured_wasm_runner_kind(resolved_plan_env) {
    "deno" => "deno"
    "v8" => configured_exec_bin("ACTRUN_NODE_BIN", resolved_plan_env, "node")
    _ => "wasmtime"
  }
  configured_exec_bin("ACTRUN_WASM_BIN", resolved_plan_env, fallback)
}

///|
async fn exec_bin_exists(bin : String) -> Bool {
  if bin.contains("/") {
    @xfs.path_exists(bin)
  } else {
    let (code, _, _) = run_command("which", [bin], cwd=".")
    code == 0
  }
}

///|
fn resolve_exec_bin_for_workspace(
  configured : String,
  workspace_root : String,
) -> String {
  if configured.contains("/") {
    if configured.has_prefix("/") {
      configured
    } else {
      resolve_task_cwd(workspace_root, configured)
    }
  } else {
    configured
  }
}

///|
fn configured_path_root(
  env_name : String,
  resolved_plan_env : Map[String, String],
  fallback : String,
  workspace_root : String,
) -> String {
  match resolved_plan_env.get(env_name) {
    Some(configured) =>
      if configured.has_prefix("/") {
        configured
      } else {
        resolve_task_cwd(workspace_root, configured)
      }
    None => {
      let configured = @env.get_env_var(env_name).unwrap_or(fallback)
      if configured.has_prefix("/") {
        configured
      } else {
        absolute_exec_path(configured)
      }
    }
  }
}

///|
fn wasm_module_candidate_paths(
  root : String,
  entrypoint : String,
) -> Array[String] {
  let candidates : Array[String] = [
    root + "/" + entrypoint + "/main.wasm",
    root + "/" + entrypoint + ".wasm",
  ]
  match entrypoint.find("@") {
    Some(idx) => {
      let name = exec_text_slice(entrypoint, 0, idx)
      let version = exec_text_slice(entrypoint, idx + 1, entrypoint.length())
      if name.length() > 0 && version.length() > 0 {
        candidates.push(root + "/" + name + "/" + version + "/main.wasm")
        candidates.push(root + "/" + name + "/" + version + ".wasm")
      }
    }
    None => ()
  }
  candidates
}

///|
fn node_action_sidecar_wasm_path(entrypoint : String) -> String {
  let mut last_slash = -1
  let mut idx = 0
  while idx < entrypoint.length() {
    if entrypoint.unsafe_get(idx) == '/' {
      last_slash = idx
    }
    idx += 1
  }
  let mut last_dot = -1
  idx = last_slash + 1
  while idx < entrypoint.length() {
    if entrypoint.unsafe_get(idx) == '.' {
      last_dot = idx
    }
    idx += 1
  }
  if last_dot >= 0 {
    exec_text_slice(entrypoint, 0, last_dot) + ".wasm"
  } else {
    entrypoint + ".wasm"
  }
}

///|
async fn resolve_node_action_sidecar_wasm_path(
  action : ResolvedAction,
  resolved_plan_env : Map[String, String],
) -> String? {
  guard action.entrypoint is Some(entrypoint) else { return None }
  let candidate = node_action_sidecar_wasm_path(entrypoint)
  guard @xfs.path_exists(candidate) else { return None }
  guard configured_wasm_runner_kind_error(resolved_plan_env) is None else {
    return None
  }
  let wasm_bin = configured_wasm_runner_bin(resolved_plan_env)
  guard exec_bin_exists(wasm_bin) else { return None }
  Some(candidate)
}

///|
fn resolve_wasm_module_path(
  resolved_plan_env : Map[String, String],
  workspace_root : String,
  entrypoint : String,
) -> String? {
  if entrypoint.has_prefix("/") {
    if @xfs.path_exists(entrypoint) {
      return Some(entrypoint)
    } else {
      return None
    }
  }
  let root = configured_path_root(
    "ACTRUN_WASM_ACTION_ROOT", resolved_plan_env, "_build/actrun/wasm_actions", workspace_root,
  )
  for candidate in wasm_module_candidate_paths(root, entrypoint) {
    if @xfs.path_exists(candidate) {
      return Some(candidate)
    }
  }
  None
}

///|

///|
async fn execute_wasm_action_native(
  workflow_name : String,
  plan : TaskPlan,
  action : ResolvedAction,
  workspace_root : String,
  resolved_plan_env : Map[String, String],
  github_ctx : Map[String, String],
  runner_ctx : Map[String, String],
) -> TaskExecutionResult {
  guard action.entrypoint is Some(entrypoint) else {
    return failure_execution_result(
      plan, workspace_root, "wasm action is missing an entrypoint",
    )
  }
  guard resolve_wasm_module_path(resolved_plan_env, workspace_root, entrypoint)
    is Some(module_path) else {
    return failure_execution_result(
      plan,
      workspace_root,
      "wasm module for '\{entrypoint}' was not found",
    )
  }
  let abs_module_path = absolute_exec_path(module_path)
  let skip_validate = resolved_plan_env
    .get("ACTRUN_WASM_SKIP_VALIDATE")
    .unwrap_or(@env.get_env_var("ACTRUN_WASM_SKIP_VALIDATE").unwrap_or("")) ==
    "true"
  if !skip_validate {
    let wasm_bytes_opt : Bytes? = try
      @xfs.read_file_to_bytes(abs_module_path)
    catch {
      _ => None
    } noraise {
      bytes => Some(bytes)
    }
    match wasm_bytes_opt {
      Some(wasm_bytes) => {
        let info = inspect_wasm_module(wasm_bytes)
        if !info.valid {
          return failure_execution_result(
            plan,
            workspace_root,
            "wasm module '\{entrypoint}' is invalid: " + info.error,
          )
        }
      }
      None => ()
    }
  }
  guard create_wasm_sandbox(plan.id) is Some(sandbox) else {
    return failure_execution_result(
      plan, workspace_root, "failed to create wasm sandbox",
    )
  }
  let file_commands = sandbox.to_file_commands()
  let env = default_runner_env(
    workflow_name, plan, workspace_root, github_ctx, resolved_plan_env, file_commands,
    runner_ctx,
  )
  guard configured_wasm_runner_kind_error(resolved_plan_env) is None else {
    return failure_execution_result(
      plan,
      workspace_root,
      configured_wasm_runner_kind_error(resolved_plan_env).unwrap_or(
        "invalid wasm runner",
      ),
    )
  }
  let wasm_runner_kind = configured_wasm_runner_kind(resolved_plan_env)
  let wasm_bin = configured_wasm_runner_bin(resolved_plan_env)
  let wasm_args = build_sandboxed_wasmtime_args(sandbox, env, abs_module_path)
  let (cmd, args) = resolve_wasm_runner_command_with_kind(
    wasm_runner_kind, wasm_bin, wasm_args, workspace_root,
  )
  let cwd = sandbox.tempdir
  let (code, stdout, stderr) = run_command(cmd, args, cwd~)
  let result = read_sandbox_results(sandbox)
  cleanup_wasm_sandbox(sandbox)
  {
    report: {
      id: plan.id,
      kind: plan.kind,
      status: if code == 0 {
        "success"
      } else {
        "failed"
      },
      code,
      duration_ms: 0UL,
      shell: wasm_bin,
      script: abs_module_path,
      cwd,
      stdout,
      stderr,
      summary: result.summary,
    },
    env_updates: result.env_updates,
    path_entries: result.path_entries,
    output_values: result.output_values,
    state_updates: result.state_updates,
  }
}

///|
async fn execute_node_action_native(
  workflow_name : String,
  plan : TaskPlan,
  action : ResolvedAction,
  workspace_root : String,
  resolved_plan_env : Map[String, String],
  github_ctx : Map[String, String],
  runner_ctx : Map[String, String],
) -> TaskExecutionResult {
  match resolve_node_action_sidecar_wasm_path(action, resolved_plan_env) {
    Some(sidecar_wasm) =>
      return execute_wasm_action_native(
        workflow_name,
        plan,
        {
          uses: action.uses,
          action_ref: action.action_ref,
          kind: "wasm-module",
          backend: "wasm",
          capabilities: backend_capabilities_for("wasm"),
          action_path: action.action_path,
          entrypoint: Some(sidecar_wasm),
          image: None,
          args: [],
        },
        workspace_root,
        resolved_plan_env,
        github_ctx,
        runner_ctx,
      )
    None => ()
  }
  guard action.entrypoint is Some(entrypoint) else {
    return failure_execution_result(
      plan, workspace_root, "node action is missing an entrypoint",
    )
  }
  guard prepare_step_file_commands(plan.id, workspace_root)
    is Some(file_commands) else {
    return failure_execution_result(
      plan, workspace_root, "failed to prepare step file commands",
    )
  }
  let env = default_runner_env(
    workflow_name, plan, workspace_root, github_ctx, resolved_plan_env, file_commands,
    runner_ctx,
  )
  let cmd = configured_exec_bin("ACTRUN_NODE_BIN", resolved_plan_env, "node")
  let cwd = action.action_path.unwrap_or(resolve_task_cwd(workspace_root, ""))
  let env_args = env_command_args(cmd, [entrypoint], env)
  let (code, stdout, stderr) = run_command("env", env_args, cwd~)
  {
    report: {
      id: plan.id,
      kind: plan.kind,
      status: if code == 0 {
        "success"
      } else {
        "failed"
      },
      code,
      duration_ms: 0UL,
      shell: plan.shell,
      script: plan.script,
      cwd,
      stdout,
      stderr,
      summary: parse_summary_text(file_commands.summary_path),
    },
    env_updates: parse_env_updates(file_commands.env_path),
    path_entries: parse_path_updates(file_commands.path_path),
    output_values: parse_output_values(file_commands.output_path),
    state_updates: parse_state_values(file_commands.state_path),
  }
}

///|
async fn execute_docker_action_native(
  workflow_name : String,
  plan : TaskPlan,
  action : ResolvedAction,
  workspace_root : String,
  resolved_plan_env : Map[String, String],
  github_ctx : Map[String, String],
  runner_ctx : Map[String, String],
  shared_volumes : Array[String],
  network_name : String?,
) -> TaskExecutionResult {
  guard action.image is Some(image_source) else {
    return failure_execution_result(
      plan, workspace_root, "docker action is missing an image",
    )
  }
  guard prepare_step_file_commands(plan.id, workspace_root)
    is Some(file_commands) else {
    return failure_execution_result(
      plan, workspace_root, "failed to prepare step file commands",
    )
  }
  let env = default_runner_env(
    workflow_name, plan, workspace_root, github_ctx, resolved_plan_env, file_commands,
    runner_ctx,
  )
  let docker_bin = configured_exec_bin(
    "ACTRUN_DOCKER_BIN", resolved_plan_env, "docker",
  )
  let workspace_abs = absolute_exec_path(resolve_task_cwd(workspace_root, ""))
  let container_cwd = absolute_exec_path(
    resolve_task_cwd(workspace_root, plan.working_directory),
  )
  let image_to_run = if @xfs.path_exists(image_source) {
    let action_root = action.action_path.unwrap_or(workspace_abs)
    let built_tag = "action-runner-" + sanitize_task_id(plan.id).to_lower()
    let build_args = ["build", "-f", image_source, "-t", built_tag, action_root]
    let (build_code, build_stdout, build_stderr) = run_command(
      docker_bin,
      build_args,
      cwd=action_root,
    )
    if build_code != 0 {
      return {
        report: {
          id: plan.id,
          kind: plan.kind,
          status: "failed",
          code: build_code,
          duration_ms: 0UL,
          shell: plan.shell,
          script: plan.script,
          cwd: action_root,
          stdout: build_stdout,
          stderr: build_stderr,
          summary: "",
        },
        env_updates: {},
        path_entries: [],
        output_values: {},
        state_updates: {},
      }
    }
    built_tag
  } else {
    image_source
  }
  let run_args : Array[String] = [
    "run",
    "--rm",
    "-v",
    workspace_abs + ":" + workspace_abs,
    "-v",
    absolute_exec_path("_build/actrun") +
    ":" +
    absolute_exec_path("_build/actrun"),
    "-w",
    container_cwd,
  ]
  match network_name {
    Some(name) => {
      run_args.push("--network")
      run_args.push(name)
    }
    None => ()
  }
  for volume in shared_volumes {
    run_args.push("-v")
    run_args.push(volume)
  }
  for key, value in env {
    run_args.push("-e")
    run_args.push(key + "=" + value)
  }
  match action.entrypoint {
    Some(entrypoint) if entrypoint.length() > 0 => {
      run_args.push("--entrypoint")
      run_args.push(entrypoint)
    }
    _ => ()
  }
  run_args.push(image_to_run)
  for arg in action.args {
    run_args.push(arg)
  }
  let (code, stdout, stderr) = run_command(
    docker_bin,
    run_args,
    cwd=workspace_abs,
  )
  {
    report: {
      id: plan.id,
      kind: plan.kind,
      status: if code == 0 {
        "success"
      } else {
        "failed"
      },
      code,
      duration_ms: 0UL,
      shell: plan.shell,
      script: plan.script,
      cwd: container_cwd,
      stdout,
      stderr,
      summary: parse_summary_text(file_commands.summary_path),
    },
    env_updates: parse_env_updates(file_commands.env_path),
    path_entries: parse_path_updates(file_commands.path_path),
    output_values: parse_output_values(file_commands.output_path),
    state_updates: parse_state_values(file_commands.state_path),
  }
}

///|
async fn execute_job_container_node_action_native(
  workflow_name : String,
  plan : TaskPlan,
  action : ResolvedAction,
  workspace_root : String,
  resolved_plan_env : Map[String, String],
  github_ctx : Map[String, String],
  runner_ctx : Map[String, String],
  container : JobContainerSpec,
  network_name : String?,
) -> TaskExecutionResult {
  guard action.entrypoint is Some(entrypoint) else {
    return failure_execution_result(
      plan, workspace_root, "node action is missing an entrypoint",
    )
  }
  guard prepare_step_file_commands(plan.id, workspace_root)
    is Some(file_commands) else {
    return failure_execution_result(
      plan, workspace_root, "failed to prepare step file commands",
    )
  }
  let merged_plan_env = merge_runner_env(container.env, resolved_plan_env)
  let env = default_runner_env(
    workflow_name, plan, workspace_root, github_ctx, merged_plan_env, file_commands,
    runner_ctx,
  )
  let docker_bin = configured_exec_bin(
    "ACTRUN_DOCKER_BIN", merged_plan_env, "docker",
  )
  let node_bin = resolve_exec_bin_for_workspace(
    configured_exec_bin("ACTRUN_NODE_BIN", merged_plan_env, "node"),
    workspace_root,
  )
  let workspace_abs = absolute_exec_path(resolve_task_cwd(workspace_root, ""))
  let build_root = absolute_exec_path("_build/actrun")
  let container_cwd = absolute_exec_path(
    action.action_path.unwrap_or(resolve_task_cwd(workspace_root, "")),
  )
  match ensure_container_registry_login(docker_bin, workspace_abs, container) {
    Some(message) =>
      return failure_execution_result(
        plan,
        container_cwd,
        "docker login failed: " + message,
      )
    None => ()
  }
  let run_args : Array[String] = [
    "run",
    "--rm",
    "-v",
    workspace_abs + ":" + workspace_abs,
    "-v",
    build_root + ":" + build_root,
    "-w",
    container_cwd,
  ]
  match network_name {
    Some(name) => {
      run_args.push("--network")
      run_args.push(name)
    }
    None => ()
  }
  for volume in container.volumes {
    run_args.push("-v")
    run_args.push(volume)
  }
  for port in container.ports {
    run_args.push("-p")
    run_args.push(port)
  }
  match container.options {
    Some(options) =>
      for option in split_exec_words(options) {
        run_args.push(option)
      }
    None => ()
  }
  for key, value in env {
    run_args.push("-e")
    run_args.push(key + "=" + value)
  }
  run_args.push(container.image)
  run_args.push(node_bin)
  run_args.push(entrypoint)
  let (code, stdout, stderr) = run_command(
    docker_bin,
    run_args,
    cwd=workspace_abs,
  )
  {
    report: {
      id: plan.id,
      kind: plan.kind,
      status: if code == 0 {
        "success"
      } else {
        "failed"
      },
      code,
      duration_ms: 0UL,
      shell: plan.shell,
      script: plan.script,
      cwd: container_cwd,
      stdout,
      stderr,
      summary: parse_summary_text(file_commands.summary_path),
    },
    env_updates: parse_env_updates(file_commands.env_path),
    path_entries: parse_path_updates(file_commands.path_path),
    output_values: parse_output_values(file_commands.output_path),
    state_updates: parse_state_values(file_commands.state_path),
  }
}

///|
async fn execute_job_container_run_native(
  workflow_name : String,
  plan : TaskPlan,
  workspace_root : String,
  file_commands : StepFileCommands,
  resolved_script : String,
  resolved_shell : String,
  resolved_working_directory : String,
  resolved_plan_env : Map[String, String],
  github_ctx : Map[String, String],
  runner_ctx : Map[String, String],
  container : JobContainerSpec,
  network_name : String?,
) -> TaskExecutionResult {
  let merged_plan_env = merge_runner_env(container.env, resolved_plan_env)
  let env = default_runner_env(
    workflow_name, plan, workspace_root, github_ctx, merged_plan_env, file_commands,
    runner_ctx,
  )
  let docker_bin = configured_exec_bin(
    "ACTRUN_DOCKER_BIN", merged_plan_env, "docker",
  )
  let workspace_abs = absolute_exec_path(resolve_task_cwd(workspace_root, ""))
  let build_root = absolute_exec_path("_build/actrun")
  let container_cwd = absolute_exec_path(
    resolve_task_cwd(workspace_root, resolved_working_directory),
  )
  match ensure_container_registry_login(docker_bin, workspace_abs, container) {
    Some(message) =>
      return failure_execution_result(
        plan,
        container_cwd,
        "docker login failed: " + message,
      )
    None => ()
  }
  let container_shell = if resolved_shell.trim(chars=" ").length() == 0 {
    "sh"
  } else {
    resolved_shell
  }
  let (cmd, args) = shell_command(container_shell, file_commands.script_path)
  let run_args : Array[String] = [
    "run",
    "--rm",
    "-v",
    workspace_abs + ":" + workspace_abs,
    "-v",
    build_root + ":" + build_root,
    "-w",
    container_cwd,
  ]
  match network_name {
    Some(name) => {
      run_args.push("--network")
      run_args.push(name)
    }
    None => ()
  }
  for volume in container.volumes {
    run_args.push("-v")
    run_args.push(volume)
  }
  for port in container.ports {
    run_args.push("-p")
    run_args.push(port)
  }
  match container.options {
    Some(options) =>
      for option in split_exec_words(options) {
        run_args.push(option)
      }
    None => ()
  }
  for key, value in env {
    run_args.push("-e")
    run_args.push(key + "=" + value)
  }
  run_args.push(container.image)
  run_args.push(cmd)
  for arg in args {
    run_args.push(arg)
  }
  let (code, stdout, stderr) = run_command(
    docker_bin,
    run_args,
    cwd=workspace_abs,
  )
  {
    report: {
      id: plan.id,
      kind: plan.kind,
      status: if code == 0 {
        "success"
      } else {
        "failed"
      },
      code,
      duration_ms: 0UL,
      shell: cmd,
      script: resolved_script,
      cwd: container_cwd,
      stdout,
      stderr,
      summary: parse_summary_text(file_commands.summary_path),
    },
    env_updates: parse_env_updates(file_commands.env_path),
    path_entries: parse_path_updates(file_commands.path_path),
    output_values: parse_output_values(file_commands.output_path),
    state_updates: parse_state_values(file_commands.state_path),
  }
}

///|
async fn execute_action_plan_native(
  workflow_name : String,
  plan : TaskPlan,
  workspace_root : String,
  state : JobRuntimeState,
  needs_outputs : Map[String, Map[String, String]],
  needs_results : Map[String, String],
  push_event : PushEvent?,
  job_containers : Map[String, JobContainerSpec],
  job_services : Map[String, Map[String, JobContainerSpec]],
  allow_destructive_checkout_clean : Bool,
  cache_scope~ : String = "",
) -> TaskExecutionResult {
  guard plan.action is Some(action) else {
    return failure_execution_result(
      plan, workspace_root, "missing action metadata",
    )
  }
  let github_ctx = github_context(
    workflow_name, plan, workspace_root, push_event,
  )
  let runner_ctx = runner_context(plan, workspace_root)
  let job_ctx = plan_job_context(job_services, plan.job_id)
  let job_network_name = plan_job_service_network_name(
    job_services,
    plan.job_id,
  )
  let resolved_plan_env = resolve_plan_env(
    plan, state, workspace_root, job_ctx, github_ctx, runner_ctx, needs_outputs,
    needs_results,
  )
  let resolved_job_container = match job_containers.get(plan.job_id) {
    Some(container) =>
      Some(
        resolve_job_container_spec(
          container, state, workspace_root, resolved_plan_env, github_ctx, runner_ctx,
          needs_outputs, needs_results,
        ),
      )
    None => None
  }
  let merged_plan_env = match resolved_job_container {
    Some(container) => merge_runner_env(container.env, resolved_plan_env)
    None => resolved_plan_env
  }
  if action.backend == "builtin" {
    if action.kind == "checkout" {
      return builtin_task_result(
        execute_builtin_checkout_native(
          action,
          plan,
          workspace_root,
          merged_plan_env,
          allow_destructive_clean=allow_destructive_checkout_clean,
        ),
      )
    }
    if action.kind == "setup-node" {
      return execute_setup_node_native(
        plan,
        workspace_root,
        merged_plan_env,
        cache_scope~,
      )
    }
    if action.kind == "setup-node-cache-post" {
      return builtin_task_result(
        execute_setup_node_cache_post_native(
          plan,
          workspace_root,
          merged_plan_env,
          state,
          cache_scope~,
        ),
      )
    }
    if action.kind == "upload-artifact" {
      return builtin_task_result(
        execute_upload_artifact_native(plan, workspace_root, merged_plan_env),
      )
    }
    if action.kind == "download-artifact" {
      return builtin_task_result(
        execute_download_artifact_native(plan, workspace_root, merged_plan_env),
      )
    }
    if action.kind == "cache" ||
      action.kind == "cache-save" ||
      action.kind == "cache-restore" ||
      action.kind == "cache-save-post" {
      return execute_cache_builtin_native(
        plan,
        workspace_root,
        merged_plan_env,
        state,
        action.kind,
        cache_scope~,
      )
    }
    return builtin_task_result(
      task_report_failure(
        plan,
        workspace_root,
        "builtin action kind '\{action.kind}' is not supported",
      ),
    )
  }
  if action.backend == "node" {
    match resolved_job_container {
      Some(container) =>
        return execute_job_container_node_action_native(
          workflow_name, plan, action, workspace_root, resolved_plan_env, github_ctx,
          runner_ctx, container, job_network_name,
        )
      None =>
        return execute_node_action_native(
          workflow_name, plan, action, workspace_root, merged_plan_env, github_ctx,
          runner_ctx,
        )
    }
  }
  if action.backend == "docker" {
    return execute_docker_action_native(
      workflow_name,
      plan,
      action,
      workspace_root,
      resolved_plan_env,
      github_ctx,
      runner_ctx,
      match resolved_job_container {
        Some(container) => container.volumes
        None => []
      },
      job_network_name,
    )
  }
  if action.backend == "wasm" {
    return execute_wasm_action_native(
      workflow_name, plan, action, workspace_root, merged_plan_env, github_ctx, runner_ctx,
    )
  }
  failure_execution_result(
    plan,
    workspace_root,
    "action backend '\{action.backend}' is not supported",
  )
}

///|
fn default_runner_env(
  workflow_name : String,
  plan : TaskPlan,
  workspace_root : String,
  github_context : Map[String, String],
  resolved_plan_env : Map[String, String],
  file_commands : StepFileCommands,
  runner_context : Map[String, String],
) -> Map[String, String] {
  let runner_env : Map[String, String] = {
    "CI": "true",
    "GITHUB_ACTION": github_context.get("action").unwrap_or(""),
    "GITHUB_ACTIONS": "true",
    "GITHUB_ACTOR": github_context.get("actor").unwrap_or(""),
    "GITHUB_ENV": file_commands.env_path,
    "GITHUB_EVENT_NAME": github_context.get("event_name").unwrap_or(""),
    "GITHUB_JOB": plan.job_id,
    "GITHUB_OUTPUT": file_commands.output_path,
    "GITHUB_PATH": file_commands.path_path,
    "GITHUB_REF": github_context.get("ref").unwrap_or(""),
    "GITHUB_REF_NAME": github_context.get("ref_name").unwrap_or(""),
    "GITHUB_REPOSITORY": github_context.get("repository").unwrap_or(""),
    "GITHUB_REPOSITORY_OWNER": github_context
    .get("repository_owner")
    .unwrap_or(""),
    "GITHUB_SHA": github_context.get("sha").unwrap_or(""),
    "GITHUB_STEP_SUMMARY": file_commands.summary_path,
    "GITHUB_WORKFLOW": workflow_name,
    "GITHUB_WORKSPACE": absolute_exec_path(resolve_task_cwd(workspace_root, "")),
    "RUNNER_ARCH": runner_context.get("arch").unwrap_or(""),
    "RUNNER_ENVIRONMENT": runner_context.get("environment").unwrap_or(""),
    "RUNNER_OS": runner_context.get("os").unwrap_or(""),
    "RUNNER_TEMP": runner_context.get("temp").unwrap_or(""),
    "GITHUB_TOKEN": github_context.get("token").unwrap_or(""),
    "GITHUB_SERVER_URL": github_context
    .get("server_url")
    .unwrap_or("https://github.com"),
    "GITHUB_API_URL": github_context
    .get("api_url")
    .unwrap_or("https://api.github.com"),
    "GITHUB_GRAPHQL_URL": github_context
    .get("graphql_url")
    .unwrap_or("https://api.github.com/graphql"),
    "ACTRUN_LOCAL": "true",
  }
  match github_context.get("action_path") {
    Some(value) if value.length() > 0 =>
      runner_env["GITHUB_ACTION_PATH"] = value
    _ => ()
  }
  match github_context.get("action_repository") {
    Some(value) if value.length() > 0 =>
      runner_env["GITHUB_ACTION_REPOSITORY"] = value
    _ => ()
  }
  match github_context.get("action_ref") {
    Some(value) if value.length() > 0 => runner_env["GITHUB_ACTION_REF"] = value
    _ => ()
  }
  match plan.action_scope {
    Some(_) => runner_env["GITHUB_STATE"] = file_commands.state_path
    None => ()
  }
  let merged = merge_runner_env(resolved_plan_env, runner_env)
  // Resolve INPUT_* values that contain unresolved ${{ ... }} defaults
  let github_token = github_context.get("token").unwrap_or("")
  let input_overrides : Map[String, String] = Map([])
  for key, value in merged {
    if key.has_prefix("INPUT_") && value.contains("${{") {
      if value.contains("github.token") && github_token.length() > 0 {
        input_overrides[key] = github_token
      } else if value.contains("== '1'") || value.contains("== 1") {
        input_overrides[key] = "false"
      } else {
        input_overrides[key] = ""
      }
    }
  }
  for key, value in input_overrides {
    merged[key] = value
  }
  merged
}

///|
fn push_event_json(push_event : PushEvent, event_name : String) -> Json {
  let fields : Map[String, Json] = {
    "event_name": Json::string(event_name),
    "ref_name": Json::string(push_event.ref_name),
    "before_sha": Json::string(push_event.before_sha),
    "after_sha": Json::string(push_event.after_sha),
    "repository": Json::string(push_event.repository),
    "actor": Json::string(push_event.actor),
    "changed_paths": Json::array(
      push_event.changed_paths.map(fn(path) { Json::string(path) }),
    ),
  }
  Json::object(fields)
}

///|
async fn dump_plan_step_context_json(
  workflow_name : String,
  plan : TaskPlan,
  execution_plan : ExecutionPlan,
  workspace_root : String,
  push_event : PushEvent,
  dispatch_inputs : Map[String, String],
  event_name : String,
  secret_values : Array[String],
) -> Json {
  let state = empty_job_runtime_state()
  let needs_outputs = job_needs_outputs(execution_plan, plan.job_id, {})
  let needs_results = job_needs_results(execution_plan, plan.job_id, {})
  let github_ctx = github_context(
    workflow_name,
    plan,
    workspace_root,
    Some(push_event),
    event_name~,
  )
  let runner_ctx = runner_context(plan, workspace_root)
  let job_ctx = plan_job_context(execution_plan.job_services, plan.job_id)
  let resolved_env = resolve_plan_env(
    plan, state, workspace_root, job_ctx, github_ctx, runner_ctx, needs_outputs,
    needs_results,
  )
  let resolved_script = substitute_runtime_text(
    plan.script,
    state,
    workspace_root,
    resolved_env,
    job_ctx,
    github_ctx,
    runner_ctx,
    needs_outputs,
    needs_results,
    dispatch_inputs~,
  )
  let resolved_working_directory = substitute_runtime_optional(
    Some(plan.working_directory),
    state,
    workspace_root,
    resolved_env,
    job_ctx,
    github_ctx,
    runner_ctx,
    needs_outputs,
    needs_results,
    dispatch_inputs~,
  ).unwrap_or(plan.working_directory)
  let file_commands = planned_step_file_commands(plan.id, workspace_root)
  let step_if_env = merge_runner_env(plan.env, state.env_updates)
  step_if_env["ACTRUN_LOCAL"] = "true"
  let if_result = evaluate_if_condition(
    plan.if_condition,
    new_if_condition_context(
      step_outputs=state.step_outputs,
      step_outcomes=state.step_outcomes,
      step_conclusions=state.step_conclusions,
      workspace_root~,
      env_context=step_if_env,
      job_context=job_ctx,
      vars_context=runner_vars_context(),
      github_context=github_ctx,
      runner_context=runner_ctx,
      needs_outputs~,
      needs_results~,
      success_value=step_if_success_value(state),
      failure_value=step_if_failure_value(state),
      cancelled_value=step_if_cancelled_value(state),
    ),
  )
  let runner_env = default_runner_env(
    workflow_name, plan, workspace_root, github_ctx, resolved_env, file_commands,
    runner_ctx,
  )
  let fields : Map[String, Json] = {
    "id": Json::string(plan.id),
    "step_id": Json::string(plan.step_id),
    "kind": Json::string(plan.kind),
    "name": Json::string(plan.name),
    "if": Json::string(plan.if_condition),
    "if_result": Json::boolean(if_result),
    "script": Json::string(mask_secrets(resolved_script, secret_values)),
    "working_directory": Json::string(
      mask_secrets(resolved_working_directory, secret_values),
    ),
    "github": json_string_map(mask_string_map(github_ctx, secret_values)),
    "runner": json_string_map(mask_string_map(runner_ctx, secret_values)),
    "env": json_string_map(mask_string_map(resolved_env, secret_values)),
    "runner_env": json_string_map(mask_string_map(runner_env, secret_values)),
  }
  Json::object(fields)
}

///|
pub async fn dump_workflow_context_json(
  workflow_name : String,
  plan : ExecutionPlan,
  workspace_root : String,
  push_event : PushEvent,
  dispatch_inputs~ : Map[String, String] = Map([]),
  event_name~ : String = "push",
) -> String {
  let vars_ctx = runner_vars_context()
  let secrets_ctx = runner_secrets_context()
  let secret_values = collect_secret_values()
  let jobs : Array[Json] = []
  let job_order : Array[String] = []
  let job_tasks : Map[String, Array[TaskPlan]] = Map([])
  for task in plan.tasks {
    if job_tasks.get(task.job_id) is None {
      job_tasks[task.job_id] = []
      job_order.push(task.job_id)
    }
    if task.kind != "barrier" {
      job_tasks.get(task.job_id).unwrap().push(task)
    }
  }
  for job_id in job_order {
    let tasks = job_tasks.get(job_id).unwrap_or([])
    let job_if = plan.job_if_conditions.get(job_id).unwrap_or("success()")
    let needs_outputs = job_needs_outputs(plan, job_id, {})
    let needs_results = job_needs_results(plan, job_id, {})
    let job_if_result = match tasks.get(0) {
      Some(first_task) => {
        let github_ctx = github_context(
          workflow_name,
          first_task,
          workspace_root,
          Some(push_event),
          event_name~,
        )
        let runner_ctx = runner_context(first_task, workspace_root)
        let job_env : Map[String, String] = { "ACTRUN_LOCAL": "true" }
        evaluate_if_condition(
          job_if,
          new_if_condition_context(
            step_outputs={},
            step_outcomes={},
            step_conclusions={},
            workspace_root~,
            env_context=job_env,
            job_context=plan_job_context(plan.job_services, job_id),
            vars_context=vars_ctx,
            github_context=github_ctx,
            runner_context=runner_ctx,
            needs_outputs~,
            needs_results~,
            success_value=job_if_success_value(needs_results),
            failure_value=job_if_failure_value(needs_results),
            cancelled_value=job_if_cancelled_value(needs_results),
          ),
        )
      }
      None => true
    }
    let step_items : Array[Json] = []
    for task in tasks {
      step_items.push(
        dump_plan_step_context_json(
          workflow_name, task, plan, workspace_root, push_event, dispatch_inputs,
          event_name, secret_values,
        ),
      )
    }
    let job_fields : Map[String, Json] = {
      "id": Json::string(job_id),
      "if": Json::string(job_if),
      "if_result": Json::boolean(job_if_result),
      "needs": Json::array(
        plan.job_needs
        .get(job_id)
        .unwrap_or([])
        .map(fn(need) { Json::string(need) }),
      ),
      "steps": Json::array(step_items),
    }
    jobs.push(Json::object(job_fields))
  }
  let root : Map[String, Json] = {
    "workflow": Json::string(workflow_name),
    "event": push_event_json(push_event, event_name),
    "inputs": json_string_map(mask_string_map(dispatch_inputs, secret_values)),
    "vars": json_string_map(mask_string_map(vars_ctx, secret_values)),
    "secrets": json_string_map(mask_string_map(secrets_ctx, secret_values)),
    "jobs": Json::array(jobs),
  }
  Json::object(root).stringify(indent=2)
}

///|
async fn execute_task_plan_native(
  workflow_name : String,
  plan : TaskPlan,
  workspace_root : String,
  state : JobRuntimeState,
  needs_outputs : Map[String, Map[String, String]],
  needs_results : Map[String, String],
  push_event : PushEvent?,
  job_containers : Map[String, JobContainerSpec],
  job_services : Map[String, Map[String, JobContainerSpec]],
  dispatch_inputs~ : Map[String, String],
  nix_config~ : NixMode = NixNone,
  sandbox_config~ : SandboxMode = SandboxNone,
  allow_destructive_checkout_clean~ : Bool = false,
  cache_scope~ : String = "",
) -> TaskExecutionResult {
  if plan.kind == "barrier" {
    return {
      report: task_report_success(plan, workspace_root),
      env_updates: {},
      path_entries: [],
      output_values: {},
      state_updates: {},
    }
  }
  if plan.kind == "action" {
    return execute_action_plan_native(
      workflow_name,
      plan,
      workspace_root,
      state,
      needs_outputs,
      needs_results,
      push_event,
      job_containers,
      job_services,
      allow_destructive_checkout_clean,
      cache_scope~,
    )
  }
  guard prepare_step_file_commands(plan.id, workspace_root)
    is Some(file_commands) else {
    return failure_execution_result(
      plan, workspace_root, "failed to prepare step file commands",
    )
  }
  let github_ctx = github_context(
    workflow_name, plan, workspace_root, push_event,
  )
  let runner_ctx = runner_context(plan, workspace_root)
  let job_ctx = plan_job_context(job_services, plan.job_id)
  let job_network_name = plan_job_service_network_name(
    job_services,
    plan.job_id,
  )
  let resolved_plan_env = resolve_plan_env(
    plan, state, workspace_root, job_ctx, github_ctx, runner_ctx, needs_outputs,
    needs_results,
  )
  let resolved_script = substitute_runtime_text(
    plan.script,
    state,
    workspace_root,
    resolved_plan_env,
    job_ctx,
    github_ctx,
    runner_ctx,
    needs_outputs,
    needs_results,
    dispatch_inputs~,
  )
  let resolved_shell = substitute_runtime_optional(
    Some(plan.shell),
    state,
    workspace_root,
    resolved_plan_env,
    job_ctx,
    github_ctx,
    runner_ctx,
    needs_outputs,
    needs_results,
    dispatch_inputs~,
  ).unwrap_or(plan.shell)
  let resolved_working_directory = substitute_runtime_optional(
    Some(plan.working_directory),
    state,
    workspace_root,
    resolved_plan_env,
    job_ctx,
    github_ctx,
    runner_ctx,
    needs_outputs,
    needs_results,
    dispatch_inputs~,
  ).unwrap_or(plan.working_directory)
  let unsupported_command = unsupported_workflow_command(plan, resolved_script)
  guard unsupported_command is None else {
    let command_name = unsupported_command.unwrap_or("")
    return failure_execution_result(
      plan,
      workspace_root,
      "workflow command '\{command_name}' is not supported in MVP",
    )
  }
  let cwd = resolve_task_cwd(workspace_root, resolved_working_directory)
  guard write_exec_text(file_commands.script_path, resolved_script) else {
    return failure_execution_result(
      plan, workspace_root, "failed to prepare step script file",
    )
  }
  match job_containers.get(plan.job_id) {
    Some(container) =>
      return execute_job_container_run_native(
        workflow_name,
        plan,
        workspace_root,
        file_commands,
        resolved_script,
        resolved_shell,
        resolved_working_directory,
        resolved_plan_env,
        github_ctx,
        runner_ctx,
        resolve_job_container_spec(
          container, state, workspace_root, resolved_plan_env, github_ctx, runner_ctx,
          needs_outputs, needs_results,
        ),
        job_network_name,
      )
    None => ()
  }
  let (raw_cmd, raw_args) = shell_command(
    resolved_shell,
    file_commands.script_path,
  )
  let (nix_cmd, nix_args) = nix_wrap_command(nix_config, raw_cmd, raw_args)
  let (cmd, args) = sandbox_wrap_command(sandbox_config, nix_cmd, nix_args)
  let env = default_runner_env(
    workflow_name, plan, workspace_root, github_ctx, resolved_plan_env, file_commands,
    runner_ctx,
  )
  let env_args = env_command_args(cmd, args, env)
  let (code, stdout, stderr) = run_command("env", env_args, cwd~)
  let result = {
    report: {
      id: plan.id,
      kind: plan.kind,
      status: if code == 0 {
        "success"
      } else {
        "failed"
      },
      code,
      duration_ms: 0UL,
      shell: cmd,
      script: resolved_script,
      cwd,
      stdout,
      stderr,
      summary: parse_summary_text(file_commands.summary_path),
    },
    env_updates: parse_env_updates(file_commands.env_path),
    path_entries: parse_path_updates(file_commands.path_path),
    output_values: parse_output_values(file_commands.output_path),
    state_updates: parse_state_values(file_commands.state_path),
  }
  // Clean up script file after execution to avoid leaving secrets on disk
  remove_file(file_commands.script_path)
  result
}

///|
pub async fn execute_lowered_native(
  lowered : LoweringResult,
  workspace_root~ : String = ".",
  push_event~ : PushEvent? = None,
  event_name~ : String = "push",
  dispatch_inputs~ : Map[String, String] = Map([]),
  nix_mode~ : String = "",
  nix_packages~ : Array[String] = [],
  sandbox_mode~ : String = "",
  sandbox_writable~ : Array[String] = [],
  allow_destructive_checkout_clean~ : Bool = false,
  cache_scope~ : String = "",
) -> WorkflowRunReport {
  let issues = lowered_issues(lowered)
  if issues.length() > 0 {
    return make_invalid_report(issues)
  }
  ignore(exec_remove_tree(artifact_store_root(workspace_root)))
  let nix_config = detect_nix_config(workspace_root, nix_mode, nix_packages)
  let sandbox_config : SandboxMode = if sandbox_mode == "ronly" {
    let extra_args : Array[String] = []
    for path in sandbox_writable {
      extra_args.push("--writable")
      extra_args.push(path)
    }
    Ronly(extra_args)
  } else {
    SandboxNone
  }

  let ir = lowered.ir
  let selected = selected_task_set(ir)
  let task_map = task_id_map(ir.tasks)
  let selected_tasks : Array[@wf.FlowTask] = []
  for task in ir.tasks {
    if selected.get(task.id) is Some(_) {
      selected_tasks.push(task)
    }
  }

  let remaining_deps : Map[String, Int32] = Map([])
  let dependents : Map[String, Array[String]] = Map([])
  for task in selected_tasks {
    remaining_deps[task.id] = 0
    dependents[task.id] = []
  }
  for task in selected_tasks {
    let mut dep_count = 0
    for dep in task.needs {
      if selected.get(dep) is Some(_) {
        dep_count += 1
        let next = dependents.get(dep).unwrap_or([])
        next.push(task.id)
        dependents[dep] = next
      }
    }
    remaining_deps[task.id] = dep_count
  }

  let ready_queue : Array[String] = []
  for task in selected_tasks {
    if remaining_deps.get(task.id).unwrap_or(0) == 0 {
      ready_queue.push(task.id)
    }
  }

  let mut ready_idx = 0
  let steps : Array[WorkflowStepReport] = []
  let order : Array[String] = []
  let success : Map[String, Bool] = Map([])
  let reports : Array[TaskRunReport] = []
  let job_states : Map[String, JobRuntimeState] = Map([])
  let completed_job_outputs : Map[String, Map[String, String]] = Map([])
  let completed_job_results : Map[String, String] = Map([])
  let completed_job_order : Array[String] = []
  let matrix_groups = matrix_group_members(lowered.plan)
  let cancelled_matrix_jobs : Map[String, Bool] = Map([])
  let evaluated_job_conditions : Map[String, Bool] = Map([])
  let started_job_tasks : Map[String, Bool] = Map([])
  let started_jobs : Map[String, Bool] = Map([])
  let started_job_services : Map[String, Array[StartedJobService]] = Map([])
  let remaining_job_tasks : Map[String, Int32] = Map([])
  let mut required_failed = false

  for task in selected_tasks {
    match find_task_plan(lowered.plan, task.id) {
      Some(plan) => {
        let next = remaining_job_tasks.get(plan.job_id).unwrap_or(0)
        remaining_job_tasks[plan.job_id] = next + 1
      }
      None => ()
    }
  }

  while ready_idx < ready_queue.length() {
    let batch_ids : Array[String] = []
    let mut slots = 0
    while ready_idx < ready_queue.length() && slots < ir.max_parallel {
      batch_ids.push(ready_queue[ready_idx])
      ready_idx += 1
      slots += 1
    }

    for id in batch_ids {
      order.push(id)
      guard task_map.get(id) is Some(task) else { continue }
      let plan_opt = find_task_plan(lowered.plan, task.id)
      match plan_opt {
        Some(plan) => started_jobs[plan.job_id] = true
        None => ()
      }
      let current_state = match plan_opt {
        Some(plan) => job_runtime_state(job_states, plan.job_id)
        None => empty_job_runtime_state()
      }
      let needs_outputs = match plan_opt {
        Some(plan) =>
          job_needs_outputs(lowered.plan, plan.job_id, completed_job_outputs)
        None => {}
      }
      let needs_results = match plan_opt {
        Some(plan) =>
          job_needs_results(lowered.plan, plan.job_id, completed_job_results)
        None => {}
      }
      let job_should_run = match plan_opt {
        Some(plan) =>
          match evaluated_job_conditions.get(plan.job_id) {
            Some(value) => value
            None => {
              let github_ctx = github_context(
                ir.name,
                plan,
                workspace_root,
                push_event,
                event_name~,
              )
              let vars_ctx = runner_vars_context()
              let runner_ctx = runner_context(plan, workspace_root)
              let job_env : Map[String, String] = { "ACTRUN_LOCAL": "true" }
              let value = evaluate_if_condition(
                lowered.plan.job_if_conditions
                .get(plan.job_id)
                .unwrap_or("success()"),
                new_if_condition_context(
                  step_outputs=current_state.step_outputs,
                  step_outcomes=current_state.step_outcomes,
                  step_conclusions=current_state.step_conclusions,
                  workspace_root~,
                  env_context=job_env,
                  vars_context=vars_ctx,
                  github_context=github_ctx,
                  runner_context=runner_ctx,
                  needs_outputs~,
                  needs_results~,
                  success_value=job_if_success_value(needs_results),
                  failure_value=job_if_failure_value(needs_results),
                  cancelled_value=job_if_cancelled_value(needs_results),
                ),
              )
              evaluated_job_conditions[plan.job_id] = value
              value
            }
          }
        None => true
      }
      let cancelled_by_matrix = match plan_opt {
        Some(plan) => cancelled_matrix_jobs.get(plan.job_id).unwrap_or(false)
        None => false
      }
      if cancelled_by_matrix {
        match plan_opt {
          Some(plan) => {
            let message = "cancelled by matrix fail-fast"
            reports.push(task_report_cancelled(plan, workspace_root, message))
            steps.push({
              id: task.id,
              status: "cancelled",
              required: task.required,
              duration_ms: 0UL,
              message,
            })
            if plan.kind == "barrier" {
              completed_job_results[plan.job_id] = "cancelled"
              completed_job_order.push(plan.job_id)
            }
          }
          None =>
            steps.push({
              id: task.id,
              status: "cancelled",
              required: task.required,
              duration_ms: 0UL,
              message: "cancelled by matrix fail-fast",
            })
        }
        success[task.id] = false
      } else if !job_should_run {
        match plan_opt {
          Some(plan) => {
            let message = "job if condition evaluated to false"
            reports.push(task_report_skipped(plan, workspace_root, message))
            steps.push({
              id: task.id,
              status: "skipped",
              required: task.required,
              duration_ms: 0UL,
              message,
            })
            if plan.kind == "barrier" {
              completed_job_results[plan.job_id] = "skipped"
              completed_job_order.push(plan.job_id)
            }
          }
          None =>
            steps.push({
              id: task.id,
              status: "skipped",
              required: task.required,
              duration_ms: 0UL,
              message: "job if condition evaluated to false",
            })
        }
        success[task.id] = true
      } else {
        let blocked_deps : Array[String] = []
        for dep in task.needs {
          if selected.get(dep) is None {
            continue
          }
          if !success.get(dep).unwrap_or(false) {
            blocked_deps.push(dep)
          }
        }
        let is_barrier = match plan_opt {
          Some(plan) => plan.kind == "barrier"
          None => false
        }
        let step_should_run = match plan_opt {
          Some(plan) if !is_barrier => {
            let github_ctx = github_context(
              ir.name,
              plan,
              workspace_root,
              push_event,
              event_name~,
            )
            let job_ctx = plan_job_context(
              lowered.plan.job_services,
              plan.job_id,
            )
            let vars_ctx = runner_vars_context()
            let runner_ctx = runner_context(plan, workspace_root)
            let step_env = merge_runner_env(plan.env, current_state.env_updates)
            step_env["ACTRUN_LOCAL"] = "true"
            evaluate_if_condition(
              plan.if_condition,
              new_if_condition_context(
                step_outputs=current_state.step_outputs,
                step_outcomes=current_state.step_outcomes,
                step_conclusions=current_state.step_conclusions,
                workspace_root~,
                env_context=step_env,
                job_context=job_ctx,
                vars_context=vars_ctx,
                github_context=github_ctx,
                runner_context=runner_ctx,
                needs_outputs~,
                needs_results~,
                success_value=step_if_success_value(current_state),
                failure_value=step_if_failure_value(current_state),
                cancelled_value=step_if_cancelled_value(current_state),
              ),
            )
          }
          _ => true
        }
        if !is_barrier && !step_should_run {
          match plan_opt {
            Some(plan) => {
              let message = "step if condition evaluated to false"
              reports.push(task_report_skipped(plan, workspace_root, message))
              job_states[plan.job_id] = apply_job_runtime_updates(
                current_state,
                plan.step_id,
                Some("skipped"),
                Some("skipped"),
                None,
                {},
                [],
                {},
                {},
              )
              steps.push({
                id: task.id,
                status: "skipped",
                required: task.required,
                duration_ms: 0UL,
                message,
              })
            }
            None =>
              steps.push({
                id: task.id,
                status: "skipped",
                required: task.required,
                duration_ms: 0UL,
                message: "step if condition evaluated to false",
              })
          }
          success[task.id] = true
        } else if blocked_deps.length() > 0 && is_barrier {
          steps.push({
            id: task.id,
            status: "blocked",
            required: task.required,
            duration_ms: 0UL,
            message: "blocked by dependency: " + blocked_deps.join(", "),
          })
          match plan_opt {
            Some(plan) if plan.kind == "barrier" => {
              completed_job_results[plan.job_id] = "failure"
              completed_job_order.push(plan.job_id)
            }
            _ => ()
          }
          success[task.id] = false
          if task.required {
            required_failed = true
          }
        } else {
          match plan_opt {
            Some(plan) => {
              if plan.requires_action_started &&
                !action_scope_started(current_state, plan.action_scope) {
                reports.push(
                  task_report_skipped(
                    plan, workspace_root, "action lifecycle was not started",
                  ),
                )
                job_states[plan.job_id] = apply_job_runtime_updates(
                  current_state,
                  plan.step_id,
                  Some("skipped"),
                  Some("skipped"),
                  None,
                  {},
                  [],
                  {},
                  {},
                )
                steps.push({
                  id: task.id,
                  status: "skipped",
                  required: task.required,
                  duration_ms: 0UL,
                  message: "action lifecycle was not started",
                })
                success[task.id] = true
                continue
              }
              if plan.kind != "barrier" {
                if started_job_services.get(plan.job_id) is None {
                  let github_ctx = github_context(
                    ir.name,
                    plan,
                    workspace_root,
                    push_event,
                    event_name~,
                  )
                  let job_ctx = plan_job_context(
                    lowered.plan.job_services,
                    plan.job_id,
                  )
                  let runner_ctx = runner_context(plan, workspace_root)
                  let resolved_plan_env = resolve_plan_env(
                    plan, current_state, workspace_root, job_ctx, github_ctx, runner_ctx,
                    needs_outputs, needs_results,
                  )
                  let service_start = start_job_services_native(
                    plan.job_id,
                    lowered.plan.job_services.get(plan.job_id).unwrap_or({}),
                    workspace_root,
                    current_state,
                    resolved_plan_env,
                    github_ctx,
                    runner_ctx,
                    needs_outputs,
                    needs_results,
                  )
                  match service_start.error {
                    Some(message) => {
                      let report = task_report_failure(
                        plan,
                        workspace_root,
                        "job services failed to start: " + message,
                      )
                      reports.push(report)
                      steps.push({
                        id: task.id,
                        status: "failed",
                        required: task.required,
                        duration_ms: 0UL,
                        message,
                      })
                      success[task.id] = false
                      if task.required {
                        required_failed = true
                      }
                      continue
                    }
                    None =>
                      if service_start.started.length() > 0 {
                        started_job_services[plan.job_id] = service_start.started
                      }
                  }
                }
                started_job_tasks[plan.job_id] = true
              }
              let task_started_at_ms = @env.now()
              let result = execute_task_plan_native(
                ir.name,
                plan,
                workspace_root,
                current_state,
                needs_outputs,
                needs_results,
                push_event,
                lowered.plan.job_containers,
                lowered.plan.job_services,
                dispatch_inputs~,
                nix_config~,
                sandbox_config~,
                allow_destructive_checkout_clean~,
                cache_scope~,
              )
              let task_finished_at_ms = @env.now()
              let report = {
                ..result.report,
                duration_ms: task_finished_at_ms - task_started_at_ms,
              }
              reports.push(report)
              let github_ctx = github_context(
                ir.name,
                plan,
                workspace_root,
                push_event,
                event_name~,
              )
              let vars_ctx = runner_vars_context()
              let runner_ctx = runner_context(plan, workspace_root)
              let job_ctx = plan_job_context(
                lowered.plan.job_services,
                plan.job_id,
              )
              let continue_on_error = if plan.kind == "barrier" {
                false
              } else {
                evaluate_boolean_condition(
                  plan.continue_on_error,
                  new_if_condition_context(
                    step_outputs=current_state.step_outputs,
                    step_outcomes=current_state.step_outcomes,
                    step_conclusions=current_state.step_conclusions,
                    workspace_root~,
                    env_context=merge_runner_env(
                      plan.env,
                      current_state.env_updates,
                    ),
                    job_context=job_ctx,
                    vars_context=vars_ctx,
                    github_context=github_ctx,
                    runner_context=runner_ctx,
                    needs_outputs~,
                    needs_results~,
                    success_value=step_if_success_value(current_state),
                    failure_value=step_if_failure_value(current_state),
                    cancelled_value=step_if_cancelled_value(current_state),
                  ),
                )
              }
              let outcome = task_outcome(report)
              let conclusion = task_conclusion(outcome, continue_on_error)
              let mut next_state = apply_job_runtime_updates(
                current_state,
                plan.step_id,
                Some(outcome),
                Some(conclusion),
                plan.action_scope,
                result.env_updates,
                result.path_entries,
                result.output_values,
                result.state_updates,
              )
              next_state = apply_composite_output_mappings(
                next_state,
                plan.step_id,
                lowered.plan.composite_output_mappings,
              )
              job_states[plan.job_id] = next_state
              if conclusion == "success" {
                if plan.kind == "barrier" {
                  completed_job_outputs[plan.job_id] = evaluate_job_outputs(
                    lowered.plan.job_outputs.get(plan.job_id).unwrap_or({}),
                    next_state,
                    workspace_root,
                    needs_outputs~,
                    needs_results~,
                  )
                  completed_job_results[plan.job_id] = "success"
                  completed_job_order.push(plan.job_id)
                }
                steps.push({
                  id: task.id,
                  status: "success",
                  required: task.required,
                  duration_ms: report.duration_ms,
                  message: report.stdout,
                })
                success[task.id] = true
              } else if conclusion == "skipped" {
                if plan.kind == "barrier" {
                  completed_job_results[plan.job_id] = "skipped"
                  completed_job_order.push(plan.job_id)
                }
                let message = if report.stderr.length() > 0 {
                  report.stderr
                } else if report.stdout.length() > 0 {
                  report.stdout
                } else {
                  "task skipped"
                }
                steps.push({
                  id: task.id,
                  status: "skipped",
                  required: task.required,
                  duration_ms: report.duration_ms,
                  message,
                })
                success[task.id] = true
              } else if conclusion == "cancelled" {
                if plan.kind == "barrier" {
                  completed_job_results[plan.job_id] = "cancelled"
                  completed_job_order.push(plan.job_id)
                }
                let message = if report.stderr.length() > 0 {
                  report.stderr
                } else if report.stdout.length() > 0 {
                  report.stdout
                } else {
                  "task cancelled"
                }
                steps.push({
                  id: task.id,
                  status: "cancelled",
                  required: task.required,
                  duration_ms: report.duration_ms,
                  message,
                })
                success[task.id] = false
                if task.required {
                  required_failed = true
                }
              } else {
                if plan.kind == "barrier" {
                  completed_job_results[plan.job_id] = "failure"
                  completed_job_order.push(plan.job_id)
                }
                let message = if report.stderr.length() > 0 {
                  report.stderr
                } else if report.stdout.length() > 0 {
                  report.stdout
                } else {
                  "task failed"
                }
                steps.push({
                  id: task.id,
                  status: "failed",
                  required: task.required,
                  duration_ms: report.duration_ms,
                  message,
                })
                success[task.id] = task_conclusion_allows_dependents(conclusion)
                if task.required {
                  required_failed = true
                  let group = lowered.plan.job_matrix_groups
                    .get(plan.job_id)
                    .unwrap_or("")
                  if group.length() > 0 &&
                    lowered.plan.job_matrix_fail_fast
                    .get(plan.job_id)
                    .unwrap_or(false) {
                    for job_member in matrix_groups.get(group).unwrap_or([]) {
                      if job_member != plan.job_id &&
                        !started_jobs.get(job_member).unwrap_or(false) {
                        cancelled_matrix_jobs[job_member] = true
                      }
                    }
                  }
                }
              }
            }
            None => {
              steps.push({
                id: task.id,
                status: "failed",
                required: task.required,
                duration_ms: 0UL,
                message: "missing task plan",
              })
              success[task.id] = false
              if task.required {
                required_failed = true
              }
            }
          }
        }
      }

      for dependent_id in dependents.get(id).unwrap_or([]) {
        let next = remaining_deps.get(dependent_id).unwrap_or(0) - 1
        remaining_deps[dependent_id] = next
        if next == 0 {
          ready_queue.push(dependent_id)
        }
      }
      match plan_opt {
        Some(plan) => {
          let next = remaining_job_tasks.get(plan.job_id).unwrap_or(0) - 1
          remaining_job_tasks[plan.job_id] = next
          if next == 0 {
            match started_job_services.get(plan.job_id) {
              Some(started) => cleanup_job_services_native(started)
              None => ()
            }
          }
        }
        None => ()
      }
      materialize_virtual_jobs(
        lowered.plan,
        completed_job_outputs,
        completed_job_results,
        completed_job_order,
        workspace_root,
      )
    }
  }

  {
    ok: !required_failed,
    state: if required_failed {
      "partial_failed"
    } else {
      "completed"
    },
    order,
    steps,
    issues: [],
    task_reports: reports,
  }
}

///|
pub fn cleanup_run_temp_files(workspace_root : String) -> Unit {
  let workspace_key = sanitize_task_id(
    absolute_exec_path(resolve_task_cwd(workspace_root, "")),
  )
  cleanup_dir_entries_by_prefix("_build/actrun/file_commands", workspace_key)
  cleanup_dir_entries_by_prefix("_build/actrun/runner_temp", workspace_key)
}

///|
fn cleanup_dir_entries_by_prefix(dir : String, prefix : String) -> Unit {
  let abs_dir = absolute_exec_path(dir)
  if !exec_is_dir(abs_dir) {
    return
  }
  let entries = try read_dir_entries(abs_dir) catch {
    _ => []
  } noraise {
    value => value.to_owned()
  }
  for entry in entries {
    if entry.has_prefix(prefix) {
      let path = abs_dir + "/" + entry
      ignore(exec_remove_tree(path))
    }
  }
}
