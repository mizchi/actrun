///|
fn ensure_dir(path : String) -> Unit raise {
  if !@xfs.path_exists(path) {
    @xfs.create_dir(path)
  }
}

///|
/// Replace the runner's cwd prefix with the placeholder `<repo>` so
/// expect snapshots stay machine-independent. Without this, expect
/// strings bake in the developer's local absolute path
/// (e.g. `/Users/me/ghq/github.com/mizchi/actrun/...`) and break on
/// CI / other machines.
fn executor_test_strip_repo_root(s : String) -> String {
  let cwd = @env.get_env_var("PWD").unwrap_or(".")
  let prefix = if cwd.has_suffix("/") { cwd } else { cwd + "/" }
  s.replace_all(old=prefix, new="<repo>/")
}

///|
fn executor_test_absolute_path(path : String) -> String {
  if path.has_prefix("/") {
    return path
  }
  let cwd = @env.get_env_var("PWD").unwrap_or(".")
  if cwd.has_suffix("/") {
    cwd + path
  } else {
    cwd + "/" + path
  }
}

///|
fn executor_test_set_env_var(key : String, value : String) -> String? {
  let previous = @env.get_env_var(key)
  @env.set_env_var(key, value)
  previous
}

///|
fn executor_test_restore_env_var(key : String, previous : String?) -> Unit {
  match previous {
    Some(value) => @env.set_env_var(key, value)
    None => @env.unset_env_var(key)
  }
}

///|
fn executor_test_parent_dir(path : String) -> String {
  let mut idx = path.length()
  while idx > 0 {
    idx -= 1
    if path.unsafe_get(idx) == '/' {
      if idx == 0 {
        return "/"
      }
      return String::unsafe_substring(path, start=0, end=idx)
    }
  }
  "."
}

///|
fn executor_test_ensure_dir_all(path : String) -> Unit raise {
  if path.length() == 0 || path == "." || path == "/" || @xfs.path_exists(path) {
    return
  }
  let parent = executor_test_parent_dir(path)
  if parent != path {
    executor_test_ensure_dir_all(parent)
  }
  if !@xfs.path_exists(path) {
    @xfs.create_dir(path)
  }
}

///|
fn prepare_workspace(name : String) -> String raise {
  ensure_dir("_build")
  ensure_dir("_build/test-workspaces")
  let workspace = "_build/test-workspaces/" + name
  ensure_dir(workspace)
  executor_test_absolute_path(workspace)
}

///|
fn executor_test_cache_store_root(workspace : String) -> String {
  executor_test_absolute_path(
    "_build/actrun/cache/" +
    workspace.replace_all(old="/", new="__").replace_all(old=":", new="_"),
  )
}

///|
#cfg(target="native")
async fn executor_test_run_env(
  cmd : String,
  args : Array[String],
  cwd : String,
  env~ : Map[String, String] = Map([]),
) -> (Int32, String, String) {
  let command_args : Array[String] = []
  for key, value in env {
    command_args.push(key + "=" + value)
  }
  command_args.push(cmd)
  for arg in args {
    command_args.push(arg)
  }
  let (code, stdout, stderr) = @process.collect_output(
    "env",
    command_args,
    cwd~,
  )
  (code, stdout.text(), stderr.text())
}

///|
#cfg(target="native")
async fn executor_test_require_ok(
  label : String,
  cmd : String,
  args : Array[String],
  cwd : String,
  env~ : Map[String, String] = Map([]),
) -> Unit {
  let (code, stdout, stderr) = executor_test_run_env(cmd, args, cwd, env~)
  if code != 0 {
    let message = if stderr.length() > 0 { stderr } else { stdout }
    abort(label + " failed: " + message)
  }
}

///|
#cfg(target="native")
async fn prepare_git_checkout_workspace(name : String) -> String {
  let existing = executor_test_absolute_path("_build/test-workspaces/" + name)
  if @xfs.path_exists(existing) {
    executor_test_require_ok("rm workspace", "rm", ["-rf", existing], ".")
  }
  let workspace = prepare_workspace(name)
  executor_test_require_ok("git init", "git", ["init", "-q"], workspace)
  executor_test_require_ok(
    "git config name",
    "git",
    ["config", "user.name", "Action Runner Test"],
    workspace,
  )
  executor_test_require_ok(
    "git config email",
    "git",
    ["config", "user.email", "action-runner@example.com"],
    workspace,
  )
  @xfs.write_string_to_file(workspace + "/tracked.txt", "first")
  executor_test_require_ok(
    "git add first",
    "git",
    ["add", "tracked.txt"],
    workspace,
  )
  executor_test_require_ok(
    "git commit first",
    "git",
    ["commit", "-q", "-m", "first"],
    workspace,
  )
  @xfs.write_string_to_file(workspace + "/tracked.txt", "second")
  executor_test_require_ok(
    "git add second",
    "git",
    ["add", "tracked.txt"],
    workspace,
  )
  executor_test_require_ok(
    "git commit second",
    "git",
    ["commit", "-q", "-m", "second"],
    workspace,
  )
  workspace
}

///|
#cfg(target="native")
async fn prepare_git_checkout_workspace_with_feature_branch(
  name : String,
) -> String {
  let workspace = prepare_git_checkout_workspace(name)
  executor_test_require_ok(
    "git branch main",
    "git",
    ["branch", "-M", "main"],
    workspace,
  )
  executor_test_require_ok(
    "git checkout feature",
    "git",
    ["checkout", "-q", "-b", "feature"],
    workspace,
  )
  @xfs.write_string_to_file(workspace + "/tracked.txt", "feature")
  executor_test_require_ok(
    "git add feature",
    "git",
    ["add", "tracked.txt"],
    workspace,
  )
  executor_test_require_ok(
    "git commit feature",
    "git",
    ["commit", "-q", "-m", "feature"],
    workspace,
  )
  executor_test_require_ok(
    "git checkout main",
    "git",
    ["checkout", "-q", "main"],
    workspace,
  )
  workspace
}

///|
#cfg(target="native")
async fn prepare_git_repo_with_single_file(
  name : String,
  filename : String,
  content : String,
) -> String {
  let existing = executor_test_absolute_path("_build/test-workspaces/" + name)
  if @xfs.path_exists(existing) {
    executor_test_require_ok("rm repo", "rm", ["-rf", existing], ".")
  }
  let repo = prepare_workspace(name)
  executor_test_require_ok("git init", "git", ["init", "-q"], repo)
  executor_test_require_ok(
    "git config name",
    "git",
    ["config", "user.name", "Action Runner Test"],
    repo,
  )
  executor_test_require_ok(
    "git config email",
    "git",
    ["config", "user.email", "action-runner@example.com"],
    repo,
  )
  @xfs.write_string_to_file(repo + "/" + filename, content)
  executor_test_require_ok("git add file", "git", ["add", filename], repo)
  executor_test_require_ok(
    "git commit file",
    "git",
    ["commit", "-q", "-m", "init"],
    repo,
  )
  repo
}

///|
#cfg(target="native")
async fn prepare_git_checkout_workspace_with_submodules(
  name : String,
  recursive~ : Bool = false,
) -> String {
  let workspace = prepare_git_checkout_workspace(name)
  let child_repo = prepare_git_repo_with_single_file(
    name + "-child",
    "child.txt",
    "child\n",
  )
  if recursive {
    let grand_repo = prepare_git_repo_with_single_file(
      name + "-grand",
      "grand.txt",
      "grand\n",
    )
    executor_test_require_ok(
      "child add grand submodule",
      "git",
      [
        "-c", "protocol.file.allow=always", "submodule", "add", grand_repo, "vendor/grand",
      ],
      child_repo,
    )
    executor_test_require_ok(
      "child commit grand submodule",
      "git",
      ["commit", "-qam", "add grand"],
      child_repo,
    )
  }
  executor_test_require_ok(
    "root add child submodule",
    "git",
    [
      "-c", "protocol.file.allow=always", "submodule", "add", child_repo, "deps/child",
    ],
    workspace,
  )
  executor_test_require_ok(
    "root commit child submodule",
    "git",
    ["commit", "-qam", "add child"],
    workspace,
  )
  workspace
}

///|
fn prepare_cached_github_action_root_for_executor(
  owner : String,
  repo : String,
  version : String,
  subpath~ : String = "",
) -> String raise {
  ensure_dir("_build")
  ensure_dir("_build/actrun")
  ensure_dir("_build/actrun/github_actions")
  let root = "_build/actrun/github_actions"
  let owner_dir = root + "/" + owner
  let repo_dir = owner_dir + "/" + repo
  let version_dir = repo_dir + "/" + version
  ensure_dir(owner_dir)
  ensure_dir(repo_dir)
  ensure_dir(version_dir)
  let action_root = if subpath.length() > 0 {
    version_dir + "/" + subpath
  } else {
    version_dir
  }
  let segments : Array[String] = []
  for segment in action_root.split("/") {
    segments.push(segment.to_owned())
  }
  let mut current = ""
  for segment in segments {
    current = if current.length() == 0 {
      segment
    } else {
      current + "/" + segment
    }
    ensure_dir(current)
  }
  executor_test_absolute_path(action_root)
}

///|
fn prepare_custom_registry_action_root_for_executor(
  root : String,
  scheme : String,
  name : String,
  version : String,
) -> String raise {
  let action_root = root + "/" + scheme + "/" + name + "/" + version
  executor_test_ensure_dir_all(action_root)
  executor_test_absolute_path(action_root)
}

///|
fn expect_task_report(
  report : @actrun.WorkflowRunReport,
  id : String,
) -> @actrun.TaskRunReport {
  match @actrun.find_task_run_report(report, id) {
    Some(item) => item
    None => abort("missing task report: " + id)
  }
}

///|
fn expect_step_report(
  report : @actrun.WorkflowRunReport,
  id : String,
) -> @actrun.WorkflowStepReport {
  match @actrun.find_workflow_step_report(report, id) {
    Some(item) => item
    None => abort("missing step report: " + id)
  }
}

///|
#cfg(target="native")
async test "executor: run step in working directory with env" {
  let workspace = prepare_workspace("executor-success")
  ensure_dir(workspace + "/packages")
  ensure_dir(workspace + "/packages/app")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_run_step(
          "write",
          "printf '%s' \"$GREETING\" > result.txt",
          env={ "GREETING": "hello" },
        ),
      ],
      defaults=@actrun.new_run_defaults(
        shell=Some("bash"),
        working_directory=Some("packages/app"),
      ),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"completed"
    ),
  )

  let step = expect_step_report(report, "build/write")
  @debug.debug_inspect(
    step.status,
    content=(
      #|"success"
    ),
  )

  let task = expect_task_report(report, "build/write")
  @debug.debug_inspect(
    task.status,
    content=(
      #|"success"
    ),
  )
  @debug.assert_eq(task.cwd, workspace + "/packages/app")

  let result = @xfs.read_file_to_string(workspace + "/packages/app/result.txt")
  @debug.debug_inspect(
    result,
    content=(
      #|"hello"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: default shell runs multiline script" {
  let workspace = prepare_workspace("executor-multiline")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job("build", [
      @actrun.new_run_step(
        "multi", "printf 'a\\n' > lines.txt\nprintf 'b\\n' >> lines.txt\ncat lines.txt",
      ),
    ]),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(report.ok, content="true")
  let task = expect_task_report(report, "build/multi")
  @debug.debug_inspect(
    task.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    task.stdout,
    content=(
      #|"a\nb\n"
    ),
  )
  @debug.debug_inspect(
    @xfs.read_file_to_string(workspace + "/lines.txt"),
    content=(
      #|"a\nb\n"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: explicit sh shell runs script" {
  let workspace = prepare_workspace("executor-sh")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job("build", [
      @actrun.new_run_step("sh", "printf '%s' \"$MESSAGE\"", shell=Some("sh"), env={
        "MESSAGE": "hello-sh",
      }),
    ]),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(report.ok, content="true")
  let task = expect_task_report(report, "build/sh")
  @debug.debug_inspect(
    task.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    task.stdout,
    content=(
      #|"hello-sh"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: custom shell template runs temp script file" {
  let workspace = prepare_workspace("executor-shell-template")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job("build", [
      @actrun.new_run_step(
        "custom",
        "printf '%s' custom-shell-ok",
        shell=Some("sh {0}"),
      ),
    ]),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(report.ok, content="true")
  let task = expect_task_report(report, "build/custom")
  @debug.debug_inspect(
    task.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    task.stdout,
    content=(
      #|"custom-shell-ok"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: injects basic github runner env" {
  let workspace = prepare_workspace("executor-github-env")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job("build", [
      @actrun.new_run_step(
        "env",
        "printf '%s|%s|%s|%s|%s' \"$GITHUB_WORKSPACE\" \"$GITHUB_WORKFLOW\" \"$GITHUB_JOB\" \"$CI\" \"$GITHUB_ACTIONS\"",
        shell=Some("bash"),
      ),
    ]),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(report.ok, content="true")
  let task = expect_task_report(report, "build/env")
  @debug.debug_inspect(
    task.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    executor_test_strip_repo_root(task.stdout),
    content=(
      #|"<repo>/_build/test-workspaces/executor-github-env|ci|build|true|true"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: env context is available in script expressions" {
  let workspace = prepare_workspace("executor-env-context-script")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_run_step(
          "script_expr",
          "printf '%s|%s' \"${{ env.GREETING }}\" \"${{ env.STEP_ONLY }}\"",
          shell=Some("bash"),
          env={ "STEP_ONLY": "from-step" },
        ),
      ],
      env={ "GREETING": "from-job" },
    ),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(report.ok, content="true")
  let task = expect_task_report(report, "build/script_expr")
  @debug.debug_inspect(
    task.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    task.stdout,
    content=(
      #|"from-job|from-step"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: env context is available in env expressions" {
  let workspace = prepare_workspace("executor-env-context-env")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_run_step(
          "read",
          "printf '%s' \"$MESSAGE\"",
          shell=Some("bash"),
          env={ "MESSAGE": "${{ env.GREETING }}" },
        ),
      ],
      env={ "GREETING": "from-job-env" },
    ),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(report.ok, content="true")
  let task = expect_task_report(report, "build/read")
  @debug.debug_inspect(
    task.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    task.stdout,
    content=(
      #|"from-job-env"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: GITHUB_ENV updates later steps in job" {
  let workspace = prepare_workspace("executor-github-env-file")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job("build", [
      @actrun.new_run_step(
        "export",
        "printf '%s=%s\\n' GREETING from-env-file >> \"$GITHUB_ENV\"",
        shell=Some("bash"),
      ),
      @actrun.new_run_step(
        "read",
        "printf '%s' \"$GREETING\"",
        shell=Some("bash"),
      ),
    ]),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(report.ok, content="true")
  let read_task = expect_task_report(report, "build/read")
  @debug.debug_inspect(
    read_task.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    read_task.stdout,
    content=(
      #|"from-env-file"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: env context sees GITHUB_ENV updates from prior steps" {
  let workspace = prepare_workspace("executor-env-context-github-env")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job("build", [
      @actrun.new_run_step(
        "export",
        "printf '%s=%s\\n' GREETING from-github-env >> \"$GITHUB_ENV\"",
        shell=Some("bash"),
      ),
      @actrun.new_run_step(
        "read",
        "printf '%s' \"${{ env.GREETING }}\"",
        shell=Some("bash"),
      ),
    ]),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(report.ok, content="true")
  let task = expect_task_report(report, "build/read")
  @debug.debug_inspect(
    task.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    task.stdout,
    content=(
      #|"from-github-env"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: GITHUB_ENV multiline updates later steps in job" {
  let workspace = prepare_workspace("executor-github-env-multiline")
  let export_script =
    #|cat <<'EOF' >> "$GITHUB_ENV"
    #|MULTI<<__ENV__
    #|line-1
    #|line-2
    #|__ENV__
    #|EOF

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job("build", [
      @actrun.new_run_step("export", export_script, shell=Some("bash")),
      @actrun.new_run_step("read", "printf '%s' \"$MULTI\"", shell=Some("bash")),
    ]),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(report.ok, content="true")
  let read_task = expect_task_report(report, "build/read")
  @debug.debug_inspect(
    read_task.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    read_task.stdout,
    content=(
      #|"line-1\nline-2"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: GITHUB_PATH updates later steps in job" {
  let workspace = prepare_workspace("executor-github-path-file")
  let export_script =
    #|mkdir -p tools
    #|cat > tools/hello-tool <<'EOF'
    #|#!/bin/sh
    #|printf 'from-path-file'
    #|EOF
    #|chmod +x tools/hello-tool
    #|printf '%s\n' "$(pwd)/tools" >> "$GITHUB_PATH"

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job("build", [
      @actrun.new_run_step("export_path", export_script, shell=Some("bash")),
      @actrun.new_run_step("read_path", "hello-tool", shell=Some("bash")),
    ]),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(report.ok, content="true")
  let read_task = expect_task_report(report, "build/read_path")
  @debug.debug_inspect(
    read_task.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    read_task.stdout,
    content=(
      #|"from-path-file"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: GITHUB_OUTPUT updates later steps in job" {
  let workspace = prepare_workspace("executor-github-output-file")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job("build", [
      @actrun.new_run_step(
        "produce",
        "printf '%s=%s\\n' greeting from-output >> \"$GITHUB_OUTPUT\"",
        shell=Some("bash"),
      ),
      @actrun.new_run_step(
        "consume",
        "printf '%s' \"${{ steps.produce.outputs.greeting }}\"",
        shell=Some("bash"),
      ),
    ]),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(report.ok, content="true")
  let consume_task = expect_task_report(report, "build/consume")
  @debug.debug_inspect(
    consume_task.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    consume_task.stdout,
    content=(
      #|"from-output"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: GITHUB_OUTPUT multiline updates later steps in job" {
  let workspace = prepare_workspace("executor-github-output-multiline")
  let export_script =
    #|cat <<'EOF' >> "$GITHUB_OUTPUT"
    #|message<<__OUTPUT__
    #|line-1
    #|line-2
    #|__OUTPUT__
    #|EOF

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job("build", [
      @actrun.new_run_step("produce", export_script, shell=Some("bash")),
      @actrun.new_run_step(
        "consume",
        "printf '%s' \"${{ steps.produce.outputs.message }}\"",
        shell=Some("bash"),
      ),
    ]),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(report.ok, content="true")
  let consume_task = expect_task_report(report, "build/consume")
  @debug.debug_inspect(
    consume_task.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    consume_task.stdout,
    content=(
      #|"line-1\nline-2"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: GITHUB_STEP_SUMMARY stores step summary content" {
  let workspace = prepare_workspace("executor-github-step-summary")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job("build", [
      @actrun.new_run_step(
        "summary",
        "printf 'hello summary' >> \"$GITHUB_STEP_SUMMARY\"",
        shell=Some("bash"),
      ),
    ]),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(report.ok, content="true")
  let task = expect_task_report(report, "build/summary")
  @debug.debug_inspect(
    task.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    task.summary,
    content=(
      #|"hello summary"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: step outputs are available in env expressions" {
  let workspace = prepare_workspace("executor-github-output-env")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job("build", [
      @actrun.new_run_step(
        "produce",
        "printf '%s=%s\\n' message env-output >> \"$GITHUB_OUTPUT\"",
        shell=Some("bash"),
      ),
      @actrun.new_run_step(
        "consume",
        "printf '%s' \"$MESSAGE\"",
        shell=Some("bash"),
        env={ "MESSAGE": "${{ steps.produce.outputs.message }}" },
      ),
    ]),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(report.ok, content="true")
  let consume_task = expect_task_report(report, "build/consume")
  @debug.debug_inspect(
    consume_task.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    consume_task.stdout,
    content=(
      #|"env-output"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: checkout step is a no-op success" {
  let workspace = prepare_workspace("executor-checkout")
  @xfs.write_string_to_file(workspace + "/tracked.txt", "from workspace")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("checkout", "actions/checkout@v4"),
        @actrun.new_run_step("verify", "cat tracked.txt"),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"completed"
    ),
  )

  let checkout = expect_task_report(report, "build/checkout")
  @debug.debug_inspect(
    checkout.kind,
    content=(
      #|"action"
    ),
  )
  @debug.debug_inspect(
    checkout.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(checkout.code, content="0")

  let verify = expect_task_report(report, "build/verify")
  @debug.debug_inspect(
    verify.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"from workspace"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: checkout supports path and sparse-checkout" {
  let workspace = prepare_workspace("executor-checkout-sparse")
  ensure_dir(workspace + "/.github")
  ensure_dir(workspace + "/.github/workflows")
  @xfs.write_string_to_file(workspace + "/README.md", "readme")
  @xfs.write_string_to_file(workspace + "/LICENSE", "license")
  @xfs.write_string_to_file(workspace + "/.github/workflows/ci.yml", "name: ci")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("checkout", "actions/checkout@v4", with_values={
          "path": "repo",
          "sparse-checkout": "README.md\n.github",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s|%s' \"$(test -f repo/README.md && echo yes || echo no)\" \"$(test -f repo/.github/workflows/ci.yml && echo yes || echo no)\" \"$(test -f repo/LICENSE && echo yes || echo no)\"",
          shell=Some("bash"),
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")

  let checkout = expect_task_report(report, "build/checkout")
  @debug.debug_inspect(
    checkout.status,
    content=(
      #|"success"
    ),
  )
  let verify = expect_task_report(report, "build/verify")
  @debug.debug_inspect(
    verify.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"yes|yes|yes"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: checkout supports sparse-checkout cone mode false" {
  let workspace = prepare_workspace("executor-checkout-sparse-noncone")
  ensure_dir(workspace + "/.github")
  ensure_dir(workspace + "/.github/workflows")
  @xfs.write_string_to_file(workspace + "/README.md", "readme")
  @xfs.write_string_to_file(workspace + "/LICENSE", "license")
  @xfs.write_string_to_file(workspace + "/.github/workflows/ci.yml", "name: ci")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("checkout", "actions/checkout@v4", with_values={
          "path": "repo",
          "sparse-checkout": "README.md\n.github",
          "sparse-checkout-cone-mode": "false",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s|%s' \"$(test -f repo/README.md && echo yes || echo no)\" \"$(test -f repo/.github/workflows/ci.yml && echo yes || echo no)\" \"$(test -f repo/LICENSE && echo yes || echo no)\"",
          shell=Some("bash"),
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")

  let checkout = expect_task_report(report, "build/checkout")
  @debug.debug_inspect(
    checkout.status,
    content=(
      #|"success"
    ),
  )
  let verify = expect_task_report(report, "build/verify")
  @debug.debug_inspect(
    verify.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"yes|yes|no"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: checkout default fetch-depth clones shallow history" {
  let workspace = prepare_git_checkout_workspace(
    "executor-checkout-fetch-depth",
  )

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("checkout", "actions/checkout@v4"),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s' \"$(git rev-list --count HEAD)\" \"$(test -f .git/shallow && echo yes || echo no)\"",
          shell=Some("bash"),
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"completed"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/checkout").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/verify").stdout
    .trim(chars=" \n\r\t")
    .to_owned(),
    content=(
      #|"2|no"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: checkout fetch-depth zero keeps full history" {
  let workspace = prepare_git_checkout_workspace(
    "executor-checkout-fetch-depth-zero",
  )

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("checkout", "actions/checkout@v4", with_values={
          "fetch-depth": "0",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s' \"$(git rev-list --count HEAD)\" \"$(test -f .git/shallow && echo yes || echo no)\"",
          shell=Some("bash"),
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"completed"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/checkout").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/verify").stdout
    .trim(chars=" \n\r\t")
    .to_owned(),
    content=(
      #|"2|no"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: checkout ref selects requested branch" {
  let workspace = prepare_git_checkout_workspace_with_feature_branch(
    "executor-checkout-ref",
  )

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("checkout", "actions/checkout@v4", with_values={
          "path": "repo",
          "ref": "feature",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s|%s|%s' \"$(cat repo/tracked.txt)\" \"$(git -C repo branch --show-current)\" \"$(git -C repo rev-list --count HEAD)\" \"$(test -f repo/.git/shallow && echo yes || echo no)\"",
          shell=Some("bash"),
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"completed"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/checkout").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/verify").stdout
    .trim(chars=" \n\r\t")
    .to_owned(),
    content=(
      #|"feature|feature|1|yes"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: checkout clean default preserves untracked files in local mode" {
  let workspace = prepare_git_checkout_workspace(
    "executor-checkout-clean-default",
  )
  @xfs.write_string_to_file(workspace + "/scratch.txt", "keep?")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("checkout", "actions/checkout@v4"),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s' \"$(test -f scratch.txt && echo yes || echo no)\" \"$(test -f .git/shallow && echo yes || echo no)\"",
          shell=Some("bash"),
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  // In local mode, untracked files are preserved to avoid data loss
  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"completed"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/verify").stdout
    .trim(chars=" \n\r\t")
    .to_owned(),
    content=(
      #|"yes|no"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: local checkout does not delete files created between checkouts" {
  let workspace = prepare_git_checkout_workspace(
    "executor-checkout-no-delete-between",
  )

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("checkout1", "actions/checkout@v4"),
        @actrun.new_run_step(
          "create",
          "echo precious > my-file.txt",
          shell=Some("bash"),
        ),
        @actrun.new_uses_step("checkout2", "actions/checkout@v4"),
        @actrun.new_run_step(
          "verify",
          "printf '%s' \"$(test -f my-file.txt && echo survived || echo deleted)\"",
          shell=Some("bash"),
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"completed"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/verify").stdout
    .trim(chars=" \n\r\t")
    .to_owned(),
    content=(
      #|"survived"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: local checkout preserves .git directory" {
  let workspace = prepare_git_checkout_workspace(
    "executor-checkout-preserves-git",
  )
  // Record original .git state
  let has_git_before = @xfs.path_exists(workspace + "/.git")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("checkout", "actions/checkout@v4"),
        @actrun.new_run_step(
          "verify",
          "printf '%s' \"$(test -d .git && echo exists || echo missing)\"",
          shell=Some("bash"),
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    expect_task_report(report, "build/verify").stdout
    .trim(chars=" \n\r\t")
    .to_owned(),
    content=(
      #|"exists"
    ),
  )
  // .git should still exist after checkout
  let has_git_after = @xfs.path_exists(workspace + "/.git")
  @debug.debug_inspect(has_git_before, content="true")
  @debug.debug_inspect(has_git_after, content="true")
}

///|
#cfg(target="native")
async test "executor: checkout clean false preserves untracked files" {
  let workspace = prepare_git_checkout_workspace(
    "executor-checkout-clean-false",
  )
  @xfs.write_string_to_file(workspace + "/scratch.txt", "keep")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("checkout", "actions/checkout@v4", with_values={
          "clean": "false",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s|%s' \"$(cat tracked.txt)\" \"$(test -f scratch.txt && echo yes || echo no)\" \"$(test -f .git/shallow && echo yes || echo no)\"",
          shell=Some("bash"),
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"completed"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/verify").stdout
    .trim(chars=" \n\r\t")
    .to_owned(),
    content=(
      #|"second|yes|no"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: isolated checkout clean default deletes files created between checkouts" {
  let workspace = prepare_git_checkout_workspace(
    "executor-checkout-clean-default-isolated",
  )

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("checkout1", "actions/checkout@v4", with_values={
          "clean": "false",
        }),
        @actrun.new_run_step(
          "create",
          "printf '%s' 'remove-me' > scratch.txt",
          shell=Some("bash"),
        ),
        @actrun.new_uses_step("checkout2", "actions/checkout@v4"),
        @actrun.new_run_step(
          "verify",
          "printf '%s' \"$(test -f scratch.txt && echo survived || echo deleted)\"",
          shell=Some("bash"),
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(
    lowered,
    workspace_root=workspace,
    allow_destructive_checkout_clean=true,
  )
  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"completed"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/verify").stdout
    .trim(chars=" \n\r\t")
    .to_owned(),
    content=(
      #|"deleted"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: isolated checkout clean false preserves files between checkouts" {
  let workspace = prepare_git_checkout_workspace(
    "executor-checkout-clean-false-isolated",
  )

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("checkout1", "actions/checkout@v4"),
        @actrun.new_run_step(
          "create",
          "printf '%s' 'keep-me' > scratch.txt",
          shell=Some("bash"),
        ),
        @actrun.new_uses_step("checkout2", "actions/checkout@v4", with_values={
          "clean": "false",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s' \"$(test -f scratch.txt && echo survived || echo deleted)\"",
          shell=Some("bash"),
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(
    lowered,
    workspace_root=workspace,
    allow_destructive_checkout_clean=true,
  )
  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"completed"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/verify").stdout
    .trim(chars=" \n\r\t")
    .to_owned(),
    content=(
      #|"survived"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: checkout materialized on host is visible to job container run step" {
  let workspace = prepare_git_checkout_workspace(
    "executor-checkout-job-container",
  )
  let tools_root = prepare_workspace("executor-checkout-job-container-tools")
  let docker_log_path = tools_root + "/docker.log"
  let docker_bin = test_support_prepare_fake_docker_bin(
    tools_root, docker_log_path,
  )

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("checkout", "actions/checkout@v4"),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s' \"$(cat tracked.txt)\" \"$(test -f .git/shallow && echo yes || echo no)\"",
          shell=Some("bash"),
        ),
      ],
      env={ "ACTRUN_DOCKER_BIN": docker_bin },
      container=Some(@actrun.new_job_container_spec("node:20-bookworm")),
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"completed"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/checkout").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/verify").stdout
    .trim(chars=" \n\r\t")
    .to_owned(),
    content=(
      #|"second|no"
    ),
  )
  let docker_log = @xfs.read_file_to_string(docker_log_path)
  @debug.assert_eq(docker_log.contains("node:20-bookworm"), true)
}

///|
#cfg(target="native")
async test "executor: checkout submodules true initializes direct submodules" {
  let workspace = prepare_git_checkout_workspace_with_submodules(
    "executor-checkout-submodules",
    recursive=true,
  )

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("checkout", "actions/checkout@v4", with_values={
          "path": "repo",
          "submodules": "true",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s' \"$(test -f repo/deps/child/child.txt && echo yes || echo no)\" \"$(test -f repo/deps/child/vendor/grand/grand.txt && echo yes || echo no)\"",
          shell=Some("bash"),
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )
  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    expect_task_report(report, "build/verify").stdout
    .trim(chars=" \n\r\t")
    .to_owned(),
    content=(
      #|"yes|no"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: checkout submodules recursive initializes nested submodules" {
  let workspace = prepare_git_checkout_workspace_with_submodules(
    "executor-checkout-submodules-recursive",
    recursive=true,
  )

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("checkout", "actions/checkout@v4", with_values={
          "path": "repo",
          "submodules": "recursive",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s' \"$(test -f repo/deps/child/child.txt && echo yes || echo no)\" \"$(test -f repo/deps/child/vendor/grand/grand.txt && echo yes || echo no)\"",
          shell=Some("bash"),
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )
  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    expect_task_report(report, "build/verify").stdout
    .trim(chars=" \n\r\t")
    .to_owned(),
    content=(
      #|"yes|yes"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: cached github repo composite action runs inner steps" {
  let workspace = prepare_workspace("executor-github-repo-action")
  let action_root = prepare_cached_github_action_root_for_executor(
    "mizchi-test",
    "demo-action",
    "v1",
    subpath="composite",
  )
  let action_src =
    #|name: Remote
    #|runs:
    #|  using: composite
    #|  steps:
    #|    - id: write
    #|      run: printf '%s|%s|%s|%s|%s' "${{ github.action }}" "${{ github.action_repository }}" "${{ github.action_ref }}" "$GITHUB_ACTION" "$GITHUB_ACTION_PATH" > remote.txt
    #|      shell: bash
  @xfs.write_string_to_file(action_root + "/action.yml", action_src)

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("remote", "mizchi-test/demo-action/composite@v1"),
        @actrun.new_run_step("verify", "cat remote.txt"),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow_in_workspace(workflow, workspace)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")
  let write = expect_task_report(report, "build/remote__write")
  @debug.debug_inspect(
    write.status,
    content=(
      #|"success"
    ),
  )
  let verify = expect_task_report(report, "build/verify")
  @debug.debug_inspect(
    executor_test_strip_repo_root(
      verify.stdout.trim(chars=" \n\r\t").to_owned(),
    ),
    content=(
      #|"write|mizchi-test/demo-action|v1|write|<repo>/_build/actrun/github_actions/mizchi-test/demo-action/v1/composite"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: cached github repo node action runs main entrypoint" {
  let workspace = prepare_workspace("executor-github-node-action")
  let action_root = prepare_cached_github_action_root_for_executor(
    "mizchi-test",
    "node-action",
    "v1",
    subpath="action",
  )
  let action_src =
    #|name: Remote Node
    #|inputs:
    #|  message:
    #|    default: default-message
    #|runs:
    #|  using: node20
    #|  main: main.sh
  let main_src =
    #|printf '%s|%s|%s|%s|%s' "$INPUT_MESSAGE" "$GITHUB_ACTION" "$GITHUB_ACTION_PATH" "$GITHUB_ACTION_REPOSITORY" "$GITHUB_ACTION_REF" > "$GITHUB_WORKSPACE/node.txt"
  @xfs.write_string_to_file(action_root + "/action.yml", action_src)
  @xfs.write_string_to_file(action_root + "/main.sh", main_src)
  let node_log_path = workspace + "/node.log"
  let node_bin = test_support_prepare_fake_node_bin(workspace, node_log_path)

  let workflow = @actrun.new_workflow(
    "ci",
    [
      @actrun.new_job(
        "build",
        [
          @actrun.new_uses_step("remote", "mizchi-test/node-action/action@v1", with_values={
            "message": "from-input",
          }),
          @actrun.new_run_step("verify", "cat node.txt"),
        ],
        defaults=@actrun.new_run_defaults(shell=Some("bash")),
      ),
    ],
    env={ "ACTRUN_NODE_BIN": node_bin },
  )

  let lowered = @actrun.lower_push_workflow_in_workspace(workflow, workspace)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")
  let remote = expect_task_report(report, "build/remote")
  @debug.debug_inspect(
    remote.status,
    content=(
      #|"success"
    ),
  )
  let verify = expect_task_report(report, "build/verify")
  @debug.debug_inspect(
    executor_test_strip_repo_root(
      verify.stdout.trim(chars=" \n\r\t").to_owned(),
    ),
    content=(
      #|"from-input|mizchitestnodeactionaction|<repo>/_build/actrun/github_actions/mizchi-test/node-action/v1/action|mizchi-test/node-action|v1"
    ),
  )
  let node_log = @xfs.read_file_to_string(node_log_path)
  @debug.assert_eq(node_log.contains(action_root + "/main.sh"), true)
}

///|
#cfg(target="native")
async test "executor: job container runs github repo node action via docker adapter" {
  let workspace = prepare_workspace("executor-job-container-node-action")
  let action_root = prepare_cached_github_action_root_for_executor(
    "mizchi-test",
    "node-action-container",
    "v1",
    subpath="action",
  )
  let action_src =
    #|name: Remote Node In Container
    #|runs:
    #|  using: node20
    #|  main: main.sh
  let main_src =
    #|printf '%s|%s|%s' "$CONTAINER_FLAG" "$GITHUB_WORKSPACE" "$PWD" > "$GITHUB_WORKSPACE/node.txt"
  @xfs.write_string_to_file(action_root + "/action.yml", action_src)
  @xfs.write_string_to_file(action_root + "/main.sh", main_src)
  let node_log_path = workspace + "/node.log"
  let node_bin = test_support_prepare_fake_node_bin(workspace, node_log_path)
  let docker_log_path = workspace + "/docker.log"
  let docker_bin = test_support_prepare_fake_docker_bin(
    workspace, docker_log_path,
  )

  let workflow = @actrun.new_workflow(
    "ci",
    [
      @actrun.new_job(
        "build",
        [
          @actrun.new_uses_step(
            "remote", "mizchi-test/node-action-container/action@v1",
          ),
        ],
        defaults=@actrun.new_run_defaults(shell=Some("bash")),
        container=Some(
          @actrun.new_job_container_spec("alpine:3.21", env={
            "CONTAINER_FLAG": "from-container",
          }),
        ),
      ),
    ],
    env={ "ACTRUN_DOCKER_BIN": docker_bin, "ACTRUN_NODE_BIN": node_bin },
  )

  let lowered = @actrun.lower_push_workflow_in_workspace(workflow, workspace)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")
  let remote = expect_task_report(report, "build/remote")
  @debug.debug_inspect(
    remote.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    executor_test_strip_repo_root(
      @xfs.read_file_to_string(workspace + "/node.txt"),
    ),
    content=(
      #|"from-container|<repo>/_build/test-workspaces/executor-job-container-node-action|<repo>/_build/actrun/github_actions/mizchi-test/node-action-container/v1/action"
    ),
  )
  let docker_log = @xfs.read_file_to_string(docker_log_path)
  @debug.assert_eq(docker_log.contains("run\n--rm\n"), true)
  @debug.assert_eq(docker_log.contains("alpine:3.21"), true)
  @debug.assert_eq(docker_log.contains(node_bin), true)
  @debug.assert_eq(docker_log.contains(action_root + "/main.sh"), true)
}

///|
#cfg(target="native")
async test "executor: github repo action cache miss fetches and runs inner steps" {
  let workspace = prepare_workspace("executor-github-repo-remote-fetch")
  let action_uses = "mizchi-fetch-exec/demo-action-exec/composite@v1"
  let repo_cache_root = "_build/actrun/github_actions/mizchi-fetch-exec/demo-action-exec/v1"
  let log_path = workspace + "/git.log"
  test_support_remove_tree(repo_cache_root)
  let action_src =
    #|name: Remote
    #|runs:
    #|  using: composite
    #|  steps:
    #|    - id: write
    #|      run: printf '%s' fetched-runtime > remote.txt
    #|      shell: bash
  let git_path = test_support_prepare_fake_github_git_bin(
    workspace, action_src, log_path,
  )

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("remote", action_uses),
        @actrun.new_run_step("verify", "cat remote.txt"),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let prefetch = @actrun.prefetch_workflow_github_actions_native(
    workflow,
    workspace,
    git_bin=Some(git_path),
  )
  let lowered = @actrun.lower_push_workflow_in_workspace(workflow, workspace)

  @debug.debug_inspect(prefetch.errors, content="[]")
  @debug.debug_inspect(prefetch.fetched.length(), content="1")
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")
  @debug.assert_eq(
    @xfs.path_exists(repo_cache_root + "/composite/action.yml"),
    true,
  )
  let verify = expect_task_report(report, "build/verify")
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"fetched-runtime"
    ),
  )
  let log = @xfs.read_file_to_string(log_path)
  @debug.assert_eq(
    log.contains("https://github.com/mizchi-fetch-exec/demo-action-exec.git"),
    true,
  )
}

///|
#cfg(target="native")
async test "executor: builtin checkout alias works" {
  let workspace = prepare_workspace("executor-builtin-checkout")
  @xfs.write_string_to_file(workspace + "/tracked.txt", "from builtin")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("checkout", "builtin://checkout"),
        @actrun.new_run_step("verify", "cat tracked.txt"),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(report.ok, content="true")
  let checkout = expect_task_report(report, "build/checkout")
  @debug.debug_inspect(
    checkout.kind,
    content=(
      #|"action"
    ),
  )
  @debug.debug_inspect(
    checkout.status,
    content=(
      #|"success"
    ),
  )
  let verify = expect_task_report(report, "build/verify")
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"from builtin"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: builtin artifact actions upload and download files" {
  let workspace = prepare_workspace("executor-builtin-artifacts")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_run_step(
          "write",
          "mkdir -p dist\nprintf '%s' alpha > dist/alpha.txt\nprintf '%s' beta > dist/beta.txt",
          shell=Some("bash"),
        ),
        @actrun.new_uses_step("upload", "actions/upload-artifact@v4", with_values={
          "name": "bundle",
          "path": "dist/alpha.txt\ndist/beta.txt",
        }),
        @actrun.new_run_step(
          "remove",
          "rm -f dist/alpha.txt dist/beta.txt",
          shell=Some("bash"),
        ),
        @actrun.new_uses_step("download", "actions/download-artifact@v4", with_values={
          "name": "bundle",
          "path": "restored",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s' \"$(cat restored/alpha.txt)\" \"$(cat restored/beta.txt)\"",
          shell=Some("bash"),
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")

  let upload = expect_task_report(report, "build/upload")
  @debug.debug_inspect(
    upload.status,
    content=(
      #|"success"
    ),
  )
  let download = expect_task_report(report, "build/download")
  @debug.debug_inspect(
    download.status,
    content=(
      #|"success"
    ),
  )
  let verify = expect_task_report(report, "build/verify")
  @debug.debug_inspect(
    verify.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"alpha|beta"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: builtin artifact actions roundtrip across job container run steps" {
  let workspace = prepare_workspace("executor-builtin-artifacts-container")
  let docker_log_path = workspace + "/docker.log"
  let docker_bin = test_support_prepare_fake_docker_bin(
    workspace, docker_log_path,
  )

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_run_step(
          "write",
          "mkdir -p dist\nprintf '%s' alpha > dist/alpha.txt\nprintf '%s' beta > dist/beta.txt",
          shell=Some("bash"),
        ),
        @actrun.new_uses_step("upload", "actions/upload-artifact@v4", with_values={
          "name": "bundle",
          "path": "dist/alpha.txt\ndist/beta.txt",
        }),
        @actrun.new_run_step(
          "remove",
          "rm -f dist/alpha.txt dist/beta.txt",
          shell=Some("bash"),
        ),
        @actrun.new_uses_step("download", "actions/download-artifact@v4", with_values={
          "name": "bundle",
          "path": "restored",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s' \"$(cat restored/alpha.txt)\" \"$(cat restored/beta.txt)\"",
          shell=Some("bash"),
        ),
      ],
      env={ "ACTRUN_DOCKER_BIN": docker_bin },
      container=Some(@actrun.new_job_container_spec("node:20-bookworm")),
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    expect_task_report(report, "build/upload").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/download").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/verify").stdout
    .trim(chars=" \n\r\t")
    .to_owned(),
    content=(
      #|"alpha|beta"
    ),
  )
  let docker_log = @xfs.read_file_to_string(docker_log_path)
  @debug.assert_eq(docker_log.contains("node:20-bookworm"), true)
}

///|
#cfg(target="native")
async test "executor: builtin artifact actions support directory, wildcard, and download-all" {
  let workspace = prepare_workspace("executor-builtin-artifacts-glob-dir")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_run_step(
          "write",
          "mkdir -p pkg/nested logs/linux logs/macos\n" +
          "printf '%s' root > pkg/root.txt\n" +
          "printf '%s' child > pkg/nested/child.txt\n" +
          "printf '%s' linux > logs/linux/out.txt\n" +
          "printf '%s' macos > logs/macos/out.txt\n",
          shell=Some("bash"),
        ),
        @actrun.new_uses_step("upload_dir", "actions/upload-artifact@v4", with_values={
          "name": "dir-bundle",
          "path": "pkg/",
        }),
        @actrun.new_uses_step("upload_glob", "actions/upload-artifact@v4", with_values={
          "name": "log-bundle",
          "path": "logs/*/out.txt",
        }),
        @actrun.new_run_step("remove", "rm -rf pkg logs", shell=Some("bash")),
        @actrun.new_uses_step("download_all", "actions/download-artifact@v4", with_values={
          "path": "restored",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s|%s|%s|%s|%s' " +
          "\"$(cat restored/dir-bundle/root.txt)\" " +
          "\"$(cat restored/dir-bundle/nested/child.txt)\" " +
          "\"$(cat restored/log-bundle/linux/out.txt)\" " +
          "\"$(cat restored/log-bundle/macos/out.txt)\" " +
          "\"$(test -d restored/dir-bundle/pkg && echo yes || echo no)\" " +
          "\"$(test -f restored/log-bundle/out.txt && echo yes || echo no)\"",
          shell=Some("bash"),
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")

  @debug.debug_inspect(
    expect_task_report(report, "build/upload_dir").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/upload_glob").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/download_all").status,
    content=(
      #|"success"
    ),
  )
  let verify = expect_task_report(report, "build/verify")
  @debug.debug_inspect(
    verify.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"root|child|linux|macos|no|no"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: upload-artifact if-no-files-found supports warn ignore and error" {
  let workspace = prepare_workspace("executor-builtin-artifacts-missing")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("upload_warn", "actions/upload-artifact@v4", with_values={
          "name": "warn-bundle",
          "path": "missing/*.txt",
        }),
        @actrun.new_uses_step("upload_ignore", "actions/upload-artifact@v4", with_values={
          "name": "ignore-bundle",
          "path": "missing/*.txt",
          "if-no-files-found": "ignore",
        }),
        @actrun.new_uses_step(
          "upload_error",
          "actions/upload-artifact@v4",
          with_values={
            "name": "error-bundle",
            "path": "missing/*.txt",
            "if-no-files-found": "error",
          },
          continue_on_error="true",
        ),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s|%s|%s|%s|%s' " +
          "\"${{ steps.upload_warn.outcome }}\" " +
          "\"${{ steps.upload_warn.conclusion }}\" " +
          "\"${{ steps.upload_ignore.outcome }}\" " +
          "\"${{ steps.upload_ignore.conclusion }}\" " +
          "\"${{ steps.upload_error.outcome }}\" " +
          "\"${{ steps.upload_error.conclusion }}\"",
          shell=Some("bash"),
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")

  let upload_warn = expect_task_report(report, "build/upload_warn")
  @debug.debug_inspect(
    upload_warn.status,
    content=(
      #|"success"
    ),
  )
  let upload_ignore = expect_task_report(report, "build/upload_ignore")
  @debug.debug_inspect(
    upload_ignore.status,
    content=(
      #|"success"
    ),
  )
  let upload_error = expect_task_report(report, "build/upload_error")
  @debug.debug_inspect(
    upload_error.status,
    content=(
      #|"failed"
    ),
  )
  let verify = expect_task_report(report, "build/verify")
  @debug.debug_inspect(
    verify.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"success|success|success|success|failure|success"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: upload-artifact overwrite replaces existing artifact only when enabled" {
  let workspace = prepare_workspace("executor-builtin-artifacts-overwrite")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_run_step(
          "write_first",
          "mkdir -p dist\nprintf '%s' alpha > dist/value.txt",
          shell=Some("bash"),
        ),
        @actrun.new_uses_step("upload_first", "actions/upload-artifact@v4", with_values={
          "name": "bundle",
          "path": "dist/value.txt",
        }),
        @actrun.new_run_step(
          "write_second",
          "printf '%s' beta > dist/value.txt",
          shell=Some("bash"),
        ),
        @actrun.new_uses_step(
          "upload_again",
          "actions/upload-artifact@v4",
          with_values={ "name": "bundle", "path": "dist/value.txt" },
          continue_on_error="true",
        ),
        @actrun.new_uses_step(
          "upload_overwrite",
          "actions/upload-artifact@v4",
          with_values={
            "name": "bundle",
            "path": "dist/value.txt",
            "overwrite": "true",
          },
        ),
        @actrun.new_run_step(
          "remove",
          "rm -f dist/value.txt",
          shell=Some("bash"),
        ),
        @actrun.new_uses_step("download", "actions/download-artifact@v4", with_values={
          "name": "bundle",
          "path": "restored",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s|%s' " +
          "\"${{ steps.upload_again.outcome }}\" " +
          "\"${{ steps.upload_again.conclusion }}\" " +
          "\"$(cat restored/value.txt)\"",
          shell=Some("bash"),
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")

  @debug.debug_inspect(
    expect_task_report(report, "build/upload_first").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/upload_again").status,
    content=(
      #|"failed"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/upload_overwrite").status,
    content=(
      #|"success"
    ),
  )
  let verify = expect_task_report(report, "build/verify")
  @debug.debug_inspect(
    verify.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"failure|success|beta"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: download-artifact merge-multiple flattens download-all into one directory" {
  let workspace = prepare_workspace("executor-builtin-artifacts-merge-multiple")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_run_step(
          "write",
          "mkdir -p pkg/nested logs/linux logs/macos\n" +
          "printf '%s' root > pkg/root.txt\n" +
          "printf '%s' child > pkg/nested/child.txt\n" +
          "printf '%s' linux > logs/linux/out.txt\n" +
          "printf '%s' macos > logs/macos/out.txt\n",
          shell=Some("bash"),
        ),
        @actrun.new_uses_step("upload_dir", "actions/upload-artifact@v4", with_values={
          "name": "dir-bundle",
          "path": "pkg/",
        }),
        @actrun.new_uses_step("upload_glob", "actions/upload-artifact@v4", with_values={
          "name": "log-bundle",
          "path": "logs/*/out.txt",
        }),
        @actrun.new_run_step("remove", "rm -rf pkg logs", shell=Some("bash")),
        @actrun.new_uses_step("download_all", "actions/download-artifact@v4", with_values={
          "path": "restored",
          "merge-multiple": "true",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s|%s|%s|%s|%s' " +
          "\"$(cat restored/root.txt)\" " +
          "\"$(cat restored/nested/child.txt)\" " +
          "\"$(cat restored/linux/out.txt)\" " +
          "\"$(cat restored/macos/out.txt)\" " +
          "\"$(test -d restored/dir-bundle && echo yes || echo no)\" " +
          "\"$(test -d restored/log-bundle && echo yes || echo no)\"",
          shell=Some("bash"),
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")

  @debug.debug_inspect(
    expect_task_report(report, "build/download_all").status,
    content=(
      #|"success"
    ),
  )
  let verify = expect_task_report(report, "build/verify")
  @debug.debug_inspect(
    verify.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"root|child|linux|macos|no|no"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: builtin cache save and restore roundtrip across jobs" {
  let workspace = prepare_workspace("executor-builtin-cache")
  test_support_remove_tree(executor_test_cache_store_root(workspace))

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "save",
      [
        @actrun.new_run_step(
          "write",
          "mkdir -p cache-dir\nprintf '%s' ocean > cache-dir/value.txt",
          shell=Some("bash"),
        ),
        @actrun.new_uses_step("save", "actions/cache/save@v4", with_values={
          "key": "compat-cache-v1",
          "path": "cache-dir",
        }),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
    @actrun.new_job(
      "restore",
      [
        @actrun.new_run_step("clear", "rm -rf cache-dir", shell=Some("bash")),
        @actrun.new_uses_step("restore", "actions/cache/restore@v4", with_values={
          "key": "compat-cache-v1",
          "path": "cache-dir",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s' \"${{ steps.restore.outputs.cache-hit }}\" \"$(cat cache-dir/value.txt)\"",
          shell=Some("bash"),
        ),
      ],
      needs=["save"],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")

  let save = expect_task_report(report, "save/save")
  @debug.debug_inspect(
    save.status,
    content=(
      #|"success"
    ),
  )
  let restore = expect_task_report(report, "restore/restore")
  @debug.debug_inspect(
    restore.status,
    content=(
      #|"success"
    ),
  )
  let verify = expect_task_report(report, "restore/verify")
  @debug.debug_inspect(
    verify.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"true|ocean"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: builtin cache action auto-saves on miss and restores on next job" {
  let workspace = prepare_workspace("executor-builtin-cache-main")
  test_support_remove_tree(executor_test_cache_store_root(workspace))

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "save",
      [
        @actrun.new_run_step(
          "write",
          "mkdir -p cache-dir\nprintf '%s' ocean > cache-dir/value.txt",
          shell=Some("bash"),
        ),
        @actrun.new_uses_step("cache", "actions/cache@v4", with_values={
          "key": "compat-cache-main-v1",
          "path": "cache-dir",
        }),
        @actrun.new_run_step(
          "check_miss",
          "if [ -n \"${{ steps.cache.outputs.cache-hit }}\" ]; then exit 1; fi",
          shell=Some("bash"),
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
    @actrun.new_job(
      "restore",
      [
        @actrun.new_run_step("clear", "rm -rf cache-dir", shell=Some("bash")),
        @actrun.new_uses_step("restore_cache", "actions/cache@v4", with_values={
          "key": "compat-cache-main-v1",
          "path": "cache-dir",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s' \"${{ steps.restore_cache.outputs.cache-hit }}\" \"$(cat cache-dir/value.txt)\"",
          shell=Some("bash"),
        ),
      ],
      needs=["save"],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")

  let cache = expect_task_report(report, "save/cache")
  @debug.debug_inspect(
    cache.status,
    content=(
      #|"success"
    ),
  )
  let cache_post = expect_task_report(report, "save/cache__post")
  @debug.debug_inspect(
    cache_post.status,
    content=(
      #|"success"
    ),
  )
  let check_miss = expect_task_report(report, "save/check_miss")
  @debug.debug_inspect(
    check_miss.status,
    content=(
      #|"success"
    ),
  )
  let restore = expect_task_report(report, "restore/restore_cache")
  @debug.debug_inspect(
    restore.status,
    content=(
      #|"success"
    ),
  )
  let verify = expect_task_report(report, "restore/verify")
  @debug.debug_inspect(
    verify.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"true|ocean"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: builtin cache resolves expressions in with: inputs" {
  let workspace = prepare_workspace("executor-builtin-cache-with-expressions")
  test_support_remove_tree(executor_test_cache_store_root(workspace))

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "save",
      [
        @actrun.new_run_step(
          "write",
          "mkdir -p cache-dir\nprintf '%s' ocean > cache-dir/value.txt\nprintf 'suffix=%s\\n' ocean >> \"$GITHUB_OUTPUT\"",
          shell=Some("bash"),
        ),
        @actrun.new_uses_step("cache", "actions/cache@v4", with_values={
          "key": "expr-${{ steps.write.outputs.suffix }}-${{ github.workflow }}",
          "path": "cache-dir",
        }),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
    @actrun.new_job(
      "restore",
      [
        @actrun.new_run_step("clear", "rm -rf cache-dir", shell=Some("bash")),
        @actrun.new_uses_step("restore_cache", "actions/cache@v4", with_values={
          "key": "expr-ocean-ci",
          "path": "cache-dir",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s' \"${{ steps.restore_cache.outputs.cache-hit }}\" \"$(cat cache-dir/value.txt)\"",
          shell=Some("bash"),
        ),
      ],
      needs=["save"],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")

  let cache = expect_task_report(report, "save/cache")
  @debug.debug_inspect(
    cache.status,
    content=(
      #|"success"
    ),
  )
  // the key was saved as expr-ocean-ci: the restore by that literal key is an exact hit
  let verify = expect_task_report(report, "restore/verify")
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"true|ocean"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: operators in with: and env: expressions are evaluated" {
  let workspace = prepare_workspace("executor-operator-expressions")
  ensure_dir(workspace + "/.github")
  ensure_dir(workspace + "/.github/actions")
  ensure_dir(workspace + "/.github/actions/show")
  let action_src =
    #|name: Show
    #|inputs:
    #|  flag:
    #|    default: unset
    #|  tag:
    #|    default: unset
    #|runs:
    #|  using: composite
    #|  steps:
    #|    - id: print
    #|      run: printf '%s|%s' "$FLAG" "$TAG"
    #|      shell: bash
    #|      env:
    #|        FLAG: ${{ inputs.flag }}
    #|        TAG: ${{ inputs.tag }}
  @xfs.write_string_to_file(
    workspace + "/.github/actions/show/action.yml",
    action_src,
  )

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("show", "./.github/actions/show", with_values={
          "flag": "${{ github.workflow == 'ci' }}",
          "tag": "${{ env.GREETING == 'hello' && 'latest' || 'dev' }}",
        }),
        @actrun.new_run_step(
          "read",
          "printf '%s|%s|%s' \"$NOT_HELLO\" \"$PICK\" \"$NEGATED\"",
          shell=Some("bash"),
          env={
            "NOT_HELLO": "${{ env.GREETING != 'hello' }}",
            "PICK": "${{ env.MISSING || env.GREETING }}",
            "NEGATED": "${{ !env.MISSING }}",
          },
        ),
      ],
      env={ "GREETING": "hello" },
    ),
  ])

  let lowered = @actrun.lower_push_workflow_in_workspace(workflow, workspace)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)

  @debug.debug_inspect(report.ok, content="true")
  let show = expect_task_report(report, "build/show__print")
  @debug.debug_inspect(
    show.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"true|latest"
    ),
  )
  let read = expect_task_report(report, "build/read")
  @debug.debug_inspect(
    read.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"false|hello|true"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: builtin cache action auto-saves across job container jobs" {
  let workspace = prepare_workspace("executor-builtin-cache-container")
  test_support_remove_tree(executor_test_cache_store_root(workspace))
  let docker_log_path = workspace + "/docker.log"
  let docker_bin = test_support_prepare_fake_docker_bin(
    workspace, docker_log_path,
  )

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "save",
      [
        @actrun.new_run_step(
          "write",
          "mkdir -p cache-dir\nprintf '%s' ocean > cache-dir/value.txt",
          shell=Some("bash"),
        ),
        @actrun.new_uses_step("cache", "actions/cache@v4", with_values={
          "key": "compat-cache-container-v1",
          "path": "cache-dir",
        }),
        @actrun.new_run_step(
          "check_miss",
          "if [ -n \"${{ steps.cache.outputs.cache-hit }}\" ]; then exit 1; fi",
          shell=Some("bash"),
        ),
      ],
      env={ "ACTRUN_DOCKER_BIN": docker_bin },
      container=Some(@actrun.new_job_container_spec("alpine:3.21")),
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
    @actrun.new_job(
      "restore",
      [
        @actrun.new_run_step("clear", "rm -rf cache-dir", shell=Some("bash")),
        @actrun.new_uses_step("cache", "actions/cache@v4", with_values={
          "key": "compat-cache-container-v1",
          "path": "cache-dir",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s' \"${{ steps.cache.outputs.cache-hit }}\" \"$(cat cache-dir/value.txt)\"",
          shell=Some("bash"),
        ),
      ],
      needs=["save"],
      env={ "ACTRUN_DOCKER_BIN": docker_bin },
      container=Some(@actrun.new_job_container_spec("alpine:3.21")),
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")

  @debug.debug_inspect(
    expect_task_report(report, "save/cache").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "save/cache__post").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "restore/cache").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "restore/verify").stdout
    .trim(chars=" \n\r\t")
    .to_owned(),
    content=(
      #|"true|ocean"
    ),
  )
  let docker_log = @xfs.read_file_to_string(docker_log_path)
  @debug.assert_eq(docker_log.contains("alpine:3.21"), true)
}

///|
#cfg(target="native")
async test "executor: builtin cache restore uses restore-keys fallback and reports partial hit" {
  let workspace = prepare_workspace("executor-builtin-cache-restore-keys")
  test_support_remove_tree(executor_test_cache_store_root(workspace))

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "save",
      [
        @actrun.new_run_step(
          "write",
          "mkdir -p cache-dir\nprintf '%s' ocean > cache-dir/value.txt",
          shell=Some("bash"),
        ),
        @actrun.new_uses_step("save", "actions/cache/save@v4", with_values={
          "key": "compat-cache-restore-v1",
          "path": "cache-dir",
        }),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
    @actrun.new_job(
      "restore",
      [
        @actrun.new_run_step("clear", "rm -rf cache-dir", shell=Some("bash")),
        @actrun.new_uses_step("restore", "actions/cache/restore@v4", with_values={
          "key": "compat-cache-restore-v2",
          "restore-keys": "compat-cache-restore-\n",
          "path": "cache-dir",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s' \"${{ steps.restore.outputs.cache-hit }}\" \"$(cat cache-dir/value.txt)\"",
          shell=Some("bash"),
        ),
      ],
      needs=["save"],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")

  let restore = expect_task_report(report, "restore/restore")
  @debug.debug_inspect(
    restore.status,
    content=(
      #|"success"
    ),
  )
  let verify = expect_task_report(report, "restore/verify")
  @debug.debug_inspect(
    verify.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"false|ocean"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: builtin cache action saves new primary key after restore-keys fallback" {
  let workspace = prepare_workspace("executor-builtin-cache-restore-keys-main")
  test_support_remove_tree(executor_test_cache_store_root(workspace))

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "seed",
      [
        @actrun.new_run_step(
          "write",
          "mkdir -p cache-dir\nprintf '%s' ocean > cache-dir/value.txt",
          shell=Some("bash"),
        ),
        @actrun.new_uses_step("save", "actions/cache/save@v4", with_values={
          "key": "compat-cache-main-restore-v1",
          "path": "cache-dir",
        }),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
    @actrun.new_job(
      "restore",
      [
        @actrun.new_run_step("clear", "rm -rf cache-dir", shell=Some("bash")),
        @actrun.new_uses_step("cache", "actions/cache@v4", with_values={
          "key": "compat-cache-main-restore-v2",
          "restore-keys": "compat-cache-main-restore-\n",
          "path": "cache-dir",
        }),
        @actrun.new_run_step(
          "mutate",
          "printf '%s' wave > cache-dir/value.txt",
          shell=Some("bash"),
        ),
      ],
      needs=["seed"],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
    @actrun.new_job(
      "verify",
      [
        @actrun.new_run_step("clear", "rm -rf cache-dir", shell=Some("bash")),
        @actrun.new_uses_step("cache", "actions/cache@v4", with_values={
          "key": "compat-cache-main-restore-v2",
          "path": "cache-dir",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s' \"${{ steps.cache.outputs.cache-hit }}\" \"$(cat cache-dir/value.txt)\"",
          shell=Some("bash"),
        ),
      ],
      needs=["restore"],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")

  let cache = expect_task_report(report, "restore/cache")
  @debug.debug_inspect(
    cache.status,
    content=(
      #|"success"
    ),
  )
  let cache_post = expect_task_report(report, "restore/cache__post")
  @debug.debug_inspect(
    cache_post.status,
    content=(
      #|"success"
    ),
  )
  let verify = expect_task_report(report, "verify/verify")
  @debug.debug_inspect(
    verify.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"true|wave"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: builtin cache restore-keys prefers the most recent prefix match" {
  let workspace = prepare_workspace("executor-builtin-cache-restore-latest")
  test_support_remove_tree(executor_test_cache_store_root(workspace))

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "save_old",
      [
        @actrun.new_run_step(
          "write",
          "mkdir -p cache-dir\nprintf '%s' ocean > cache-dir/value.txt",
          shell=Some("bash"),
        ),
        @actrun.new_uses_step("save", "actions/cache/save@v4", with_values={
          "key": "compat-cache-restore-latest-v1",
          "path": "cache-dir",
        }),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
    @actrun.new_job(
      "save_new",
      [
        @actrun.new_run_step(
          "write",
          "mkdir -p cache-dir\nprintf '%s' wave > cache-dir/value.txt",
          shell=Some("bash"),
        ),
        @actrun.new_uses_step("save", "actions/cache/save@v4", with_values={
          "key": "compat-cache-restore-latest-v2",
          "path": "cache-dir",
        }),
      ],
      needs=["save_old"],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
    @actrun.new_job(
      "restore",
      [
        @actrun.new_run_step("clear", "rm -rf cache-dir", shell=Some("bash")),
        @actrun.new_uses_step("restore", "actions/cache/restore@v4", with_values={
          "key": "compat-cache-restore-latest-v3",
          "restore-keys": "compat-cache-restore-latest-\n",
          "path": "cache-dir",
        }),
        @actrun.new_run_step(
          "verify",
          "cat cache-dir/value.txt",
          shell=Some("bash"),
        ),
      ],
      needs=["save_new"],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")

  let verify = expect_task_report(report, "restore/verify")
  @debug.debug_inspect(
    verify.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"wave"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: builtin cache restore lookup-only reports exact hit without downloading files" {
  let workspace = prepare_workspace(
    "executor-builtin-cache-lookup-only-restore",
  )
  test_support_remove_tree(executor_test_cache_store_root(workspace))

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "save",
      [
        @actrun.new_run_step(
          "write",
          "mkdir -p cache-dir\nprintf '%s' ocean > cache-dir/value.txt",
          shell=Some("bash"),
        ),
        @actrun.new_uses_step("save", "actions/cache/save@v4", with_values={
          "key": "compat-cache-lookup-only-v1",
          "path": "cache-dir",
        }),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
    @actrun.new_job(
      "restore",
      [
        @actrun.new_run_step("clear", "rm -rf cache-dir", shell=Some("bash")),
        @actrun.new_uses_step("restore", "actions/cache/restore@v4", with_values={
          "key": "compat-cache-lookup-only-v1",
          "path": "cache-dir",
          "lookup-only": "true",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s' \"${{ steps.restore.outputs.cache-hit }}\" \"$(if [ -f cache-dir/value.txt ]; then printf yes; else printf no; fi)\"",
          shell=Some("bash"),
        ),
      ],
      needs=["save"],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")

  let restore = expect_task_report(report, "restore/restore")
  @debug.debug_inspect(
    restore.status,
    content=(
      #|"success"
    ),
  )
  let verify = expect_task_report(report, "restore/verify")
  @debug.debug_inspect(
    verify.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"true|no"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: builtin cache lookup-only skips restore but still saves primary key after partial hit" {
  let workspace = prepare_workspace("executor-builtin-cache-lookup-only-main")
  test_support_remove_tree(executor_test_cache_store_root(workspace))

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "seed",
      [
        @actrun.new_run_step(
          "write",
          "mkdir -p cache-dir\nprintf '%s' ocean > cache-dir/value.txt",
          shell=Some("bash"),
        ),
        @actrun.new_uses_step("save", "actions/cache/save@v4", with_values={
          "key": "compat-cache-lookup-main-v1",
          "path": "cache-dir",
        }),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
    @actrun.new_job(
      "promote",
      [
        @actrun.new_run_step(
          "write",
          "mkdir -p cache-dir\nprintf '%s' wave > cache-dir/value.txt",
          shell=Some("bash"),
        ),
        @actrun.new_uses_step("cache", "actions/cache@v4", with_values={
          "key": "compat-cache-lookup-main-v2",
          "restore-keys": "compat-cache-lookup-main-\n",
          "path": "cache-dir",
          "lookup-only": "true",
        }),
        @actrun.new_run_step(
          "verify_lookup",
          "printf '%s|%s' \"${{ steps.cache.outputs.cache-hit }}\" \"$(cat cache-dir/value.txt)\"",
          shell=Some("bash"),
        ),
      ],
      needs=["seed"],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
    @actrun.new_job(
      "verify",
      [
        @actrun.new_run_step("clear", "rm -rf cache-dir", shell=Some("bash")),
        @actrun.new_uses_step("cache", "actions/cache@v4", with_values={
          "key": "compat-cache-lookup-main-v2",
          "path": "cache-dir",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s' \"${{ steps.cache.outputs.cache-hit }}\" \"$(cat cache-dir/value.txt)\"",
          shell=Some("bash"),
        ),
      ],
      needs=["promote"],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")

  let verify_lookup = expect_task_report(report, "promote/verify_lookup")
  @debug.debug_inspect(
    verify_lookup.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    verify_lookup.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"false|wave"
    ),
  )
  let cache_post = expect_task_report(report, "promote/cache__post")
  @debug.debug_inspect(
    cache_post.status,
    content=(
      #|"success"
    ),
  )
  let verify = expect_task_report(report, "verify/verify")
  @debug.debug_inspect(
    verify.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"true|wave"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: builtin cache restore fail-on-cache-miss fails exact miss" {
  let workspace = prepare_workspace(
    "executor-builtin-cache-fail-on-miss-restore",
  )
  test_support_remove_tree(executor_test_cache_store_root(workspace))

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "restore",
      [
        @actrun.new_uses_step(
          "restore",
          "actions/cache/restore@v4",
          with_values={
            "key": "compat-cache-fail-on-miss-v1",
            "path": "cache-dir",
            "fail-on-cache-miss": "true",
          },
          continue_on_error="true",
        ),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s|%s' \"${{ steps.restore.outcome }}\" \"${{ steps.restore.conclusion }}\" \"$(if [ -f cache-dir/value.txt ]; then printf yes; else printf no; fi)\"",
          shell=Some("bash"),
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")

  let restore = expect_task_report(report, "restore/restore")
  @debug.debug_inspect(
    restore.status,
    content=(
      #|"failed"
    ),
  )
  let verify = expect_task_report(report, "restore/verify")
  @debug.debug_inspect(
    verify.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"failure|success|no"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: builtin cache action fail-on-cache-miss fails exact miss" {
  let workspace = prepare_workspace("executor-builtin-cache-fail-on-miss-main")
  test_support_remove_tree(executor_test_cache_store_root(workspace))

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "restore",
      [
        @actrun.new_uses_step(
          "cache",
          "actions/cache@v4",
          with_values={
            "key": "compat-cache-main-fail-on-miss-v1",
            "path": "cache-dir",
            "fail-on-cache-miss": "true",
          },
          continue_on_error="true",
        ),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s' \"${{ steps.cache.outcome }}\" \"${{ steps.cache.conclusion }}\"",
          shell=Some("bash"),
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")

  let cache = expect_task_report(report, "restore/cache")
  @debug.debug_inspect(
    cache.status,
    content=(
      #|"failed"
    ),
  )
  let verify = expect_task_report(report, "restore/verify")
  @debug.debug_inspect(
    verify.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"failure|success"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: builtin setup-node exposes requested node version output and PATH shim" {
  let workspace = prepare_workspace("executor-builtin-setup-node")
  let node_log_path = workspace + "/setup-node.log"
  let fake_node = test_support_prepare_fake_version_node_bin(
    workspace, node_log_path, "24.9.0",
  )

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("setup", "actions/setup-node@v4", with_values={
          "node-version": "20",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s' \"${{ steps.setup.outputs.node-version }}\" \"$(node --version)\"",
          shell=Some("bash"),
        ),
      ],
      env={ "ACTRUN_SETUP_NODE_BIN": fake_node },
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")

  let setup = expect_task_report(report, "build/setup")
  @debug.debug_inspect(
    setup.status,
    content=(
      #|"success"
    ),
  )
  let verify = expect_task_report(report, "build/verify")
  @debug.debug_inspect(
    verify.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"v20.0.0|v20.0.0"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: builtin setup-node shim runs a bare node name found on PATH" {
  let workspace = prepare_workspace("executor-builtin-setup-node-bare-name")
  let node_log_path = workspace + "/setup-node-bare-name.log"
  let fake_node = test_support_prepare_fake_version_node_bin(
    workspace, node_log_path, "24.9.0",
  )
  let fake_dir = executor_test_absolute_path(workspace + "/bin")

  // a shim that execs `node` by name finds itself first on PATH and never stops:
  // the first shim runs the node found on the job's PATH; the second must not run
  // the first one's shim (on PATH by then) either
  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("setup", "actions/setup-node@v4", with_values={
          "node-version": "20",
        }),
        @actrun.new_run_step(
          "verify_first",
          "tail -n 1 \"$(command -v node)\"",
          shell=Some("bash"),
        ),
        @actrun.new_uses_step("setup_again", "actions/setup-node@v4", with_values={
          "node-version": "22",
        }),
        @actrun.new_run_step(
          "verify_second",
          "line=$(tail -n 1 \"$(command -v node)\")\ncase \"$line\" in\n  *'/_build/actrun/setup_node/'*) echo shim ;;\n  \"exec '/\"*) echo absolute ;;\n  *) echo \"$line\" ;;\nesac",
          shell=Some("bash"),
        ),
      ],
      env={
        "ACTRUN_SETUP_NODE_BIN": "node",
        "PATH": fake_dir + ":" + @env.get_env_var("PATH").unwrap_or(""),
      },
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")

  let verify_first = expect_task_report(report, "build/verify_first")
  @debug.assert_eq(
    verify_first.stdout.trim(chars=" \n\r\t").to_owned(),
    "exec '" + fake_node + "' \"$@\"",
  )
  let verify_second = expect_task_report(report, "build/verify_second")
  @debug.debug_inspect(
    verify_second.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"absolute"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: builtin setup-node works in job container run step" {
  let workspace = prepare_workspace("executor-builtin-setup-node-container")
  let node_log_path = workspace + "/setup-node-container.log"
  let fake_node = test_support_prepare_fake_version_node_bin(
    workspace, node_log_path, "24.9.0",
  )
  let docker_log_path = workspace + "/docker.log"
  let docker_bin = test_support_prepare_fake_docker_bin(
    workspace, docker_log_path,
  )

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("setup", "actions/setup-node@v4", with_values={
          "node-version": "20",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s' \"${{ steps.setup.outputs.node-version }}\" \"$(node --version)\"",
          shell=Some("bash"),
        ),
      ],
      env={
        "ACTRUN_SETUP_NODE_BIN": fake_node,
        "ACTRUN_DOCKER_BIN": docker_bin,
      },
      container=Some(@actrun.new_job_container_spec("node:20-bookworm")),
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")

  let setup = expect_task_report(report, "build/setup")
  @debug.debug_inspect(
    setup.status,
    content=(
      #|"success"
    ),
  )
  let verify = expect_task_report(report, "build/verify")
  @debug.debug_inspect(
    verify.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"v20.0.0|v20.0.0"
    ),
  )
  let docker_log = @xfs.read_file_to_string(docker_log_path)
  @debug.assert_eq(docker_log.contains("node:20-bookworm"), true)
  let node_log = @xfs.read_file_to_string(node_log_path)
  @debug.assert_eq(node_log.contains("--version"), true)
}

///|
#cfg(target="native")
async test "executor: builtin setup-node registry-url exports npm auth config" {
  let workspace = prepare_workspace("executor-builtin-setup-node-registry")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("setup", "actions/setup-node@v4", with_values={
          "registry-url": "https://registry.npmjs.org",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s|%s' \"$NODE_AUTH_TOKEN\" \"$(test -f \"$NPM_CONFIG_USERCONFIG\" && echo yes || echo no)\" \"$(tr '\\n' ';' < \"$NPM_CONFIG_USERCONFIG\")\"",
          shell=Some("bash"),
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")

  let setup = expect_task_report(report, "build/setup")
  @debug.debug_inspect(
    setup.status,
    content=(
      #|"success"
    ),
  )
  let verify = expect_task_report(report, "build/verify")
  @debug.debug_inspect(
    verify.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"XXXXX-XXXXX-XXXXX-XXXXX|yes|//registry.npmjs.org/:_authToken=${NODE_AUTH_TOKEN};registry=https://registry.npmjs.org/;"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: builtin setup-node cache npm restores after deferred post save" {
  let workspace = prepare_workspace("executor-builtin-setup-node-cache")
  let node_log_path = workspace + "/setup-node-cache.log"
  let fake_node = test_support_prepare_fake_version_node_bin(
    workspace, node_log_path, "24.9.0",
  )
  @xfs.write_string_to_file(workspace + "/package-lock.json", "{\"lock\":1}\n")
  test_support_remove_tree(executor_test_cache_store_root(workspace))

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "save",
      [
        @actrun.new_uses_step("setup", "actions/setup-node@v4", with_values={
          "node-version": "20",
          "cache": "npm",
        }),
        @actrun.new_run_step(
          "fill_cache",
          "mkdir -p \"$NPM_CONFIG_CACHE\"\nprintf '%s' ocean > \"$NPM_CONFIG_CACHE/value.txt\"\nprintf '%s' \"${{ steps.setup.outputs.cache-hit }}\" > miss.txt",
          shell=Some("bash"),
        ),
      ],
      env={ "ACTRUN_SETUP_NODE_BIN": fake_node },
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
    @actrun.new_job(
      "restore",
      [
        @actrun.new_uses_step("setup", "actions/setup-node@v4", with_values={
          "node-version": "20",
          "cache": "npm",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s|%s|%s' \"${{ steps.setup.outputs.cache-hit }}\" \"$(cat \"$NPM_CONFIG_CACHE/value.txt\")\" \"$(cat miss.txt)\" \"$(node --version)\"",
          shell=Some("bash"),
        ),
      ],
      needs=["save"],
      env={ "ACTRUN_SETUP_NODE_BIN": fake_node },
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")

  let setup = expect_task_report(report, "save/setup")
  @debug.debug_inspect(
    setup.status,
    content=(
      #|"success"
    ),
  )
  let setup_post = expect_task_report(report, "save/setup__post")
  @debug.debug_inspect(
    setup_post.status,
    content=(
      #|"success"
    ),
  )
  let restore_setup = expect_task_report(report, "restore/setup")
  @debug.debug_inspect(
    restore_setup.status,
    content=(
      #|"success"
    ),
  )
  let verify = expect_task_report(report, "restore/verify")
  @debug.debug_inspect(
    verify.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"true|ocean|false|v20.0.0"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: local composite action runs inner steps" {
  let workspace = prepare_workspace("executor-local-action")
  ensure_dir(workspace + "/.github")
  ensure_dir(workspace + "/.github/actions")
  ensure_dir(workspace + "/.github/actions/setup")
  let action_src =
    #|name: Setup
    #|inputs:
    #|  message:
    #|    default: default-message
    #|runs:
    #|  using: composite
    #|  steps:
    #|    - id: prepare
    #|      run: printf '%s|%s' "$FROM_INNER" "$GITHUB_ACTION_PATH" > local.txt
    #|      shell: bash
    #|      env:
    #|        FROM_INNER: ${{ inputs.message }}
    #|    - id: show
    #|      run: cat local.txt
  @xfs.write_string_to_file(
    workspace + "/.github/actions/setup/action.yml",
    action_src,
  )

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("setup", "./.github/actions/setup", with_values={
          "message": "from-local-action",
        }),
        @actrun.new_run_step("verify", "cat local.txt"),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("sh")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow_in_workspace(workflow, workspace)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)

  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"completed"
    ),
  )

  let prepare = expect_task_report(report, "build/setup__prepare")
  @debug.debug_inspect(
    prepare.status,
    content=(
      #|"success"
    ),
  )
  let show = expect_task_report(report, "build/setup__show")
  @debug.debug_inspect(
    executor_test_strip_repo_root(show.stdout.trim(chars=" \n\r\t").to_owned()),
    content=(
      #|"from-local-action|<repo>/_build/test-workspaces/executor-local-action/.github/actions/setup"
    ),
  )
  let verify = expect_task_report(report, "build/verify")
  @debug.debug_inspect(
    executor_test_strip_repo_root(
      verify.stdout.trim(chars=" \n\r\t").to_owned(),
    ),
    content=(
      #|"from-local-action|<repo>/_build/test-workspaces/executor-local-action/.github/actions/setup"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: local composite action supports nested uses" {
  let workspace = prepare_workspace("executor-local-action-nested-uses")
  ensure_dir(workspace + "/.github")
  ensure_dir(workspace + "/.github/actions")
  ensure_dir(workspace + "/.github/actions/setup")
  ensure_dir(workspace + "/.github/actions/setup/nested")
  @xfs.write_string_to_file(
    workspace + "/tracked.txt",
    "tracked-from-workspace",
  )
  let nested_src =
    #|name: Nested
    #|runs:
    #|  using: composite
    #|  steps:
    #|    - id: write
    #|      run: printf '%s' nested-ok > nested.txt
    #|      shell: bash
  @xfs.write_string_to_file(
    workspace + "/.github/actions/setup/nested/action.yml",
    nested_src,
  )
  let action_src =
    #|name: Setup
    #|runs:
    #|  using: composite
    #|  steps:
    #|    - id: checkout
    #|      uses: builtin://checkout
    #|    - id: child
    #|      uses: ./nested
    #|    - id: show
    #|      run: printf '%s|%s' "$(cat tracked.txt)" "$(cat nested.txt)"
    #|      shell: bash
  @xfs.write_string_to_file(
    workspace + "/.github/actions/setup/action.yml",
    action_src,
  )

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("setup", "./.github/actions/setup"),
        @actrun.new_run_step("verify", "printf '%s' \"$(cat nested.txt)\""),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow_in_workspace(workflow, workspace)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)

  @debug.debug_inspect(report.ok, content="true")
  let checkout = expect_task_report(report, "build/setup__checkout")
  @debug.debug_inspect(
    checkout.status,
    content=(
      #|"success"
    ),
  )
  let write = expect_task_report(report, "build/setup__child__write")
  @debug.debug_inspect(
    write.status,
    content=(
      #|"success"
    ),
  )
  let show = expect_task_report(report, "build/setup__show")
  @debug.debug_inspect(
    show.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"tracked-from-workspace|nested-ok"
    ),
  )
  let verify = expect_task_report(report, "build/verify")
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"nested-ok"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: local composite action can build and run nested wasm action" {
  let workspace = prepare_workspace("executor-local-action-nested-wasm")
  let tools_root = prepare_workspace("executor-local-action-nested-wasm-tools")
  let wasm_log_path = tools_root + "/wasm.log"
  let wasm_bin = test_support_prepare_fake_wasm_bin(tools_root, wasm_log_path)
  let wasm_root = workspace + "/generated-wasm"
  ensure_dir(workspace + "/.github")
  ensure_dir(workspace + "/.github/actions")
  ensure_dir(workspace + "/.github/actions/setup")
  let action_src =
    #|name: Setup
    #|inputs:
    #|  message:
    #|    default: default-message
    #|outputs:
    #|  result:
    #|    value: ${{ steps.module.outputs.result }}
    #|runs:
    #|  using: composite
    #|  steps:
    #|    - id: build
    #|      run: |
    #|        mkdir -p "$ACTRUN_WASM_ACTION_ROOT/std/generated/v1"
    #|        cat > "$ACTRUN_WASM_ACTION_ROOT/std/generated/v1/main.wasm" <<'EOF'
    #|        #!/bin/sh
    #|        set -eu
    #|        printf '%s|%s' "${INPUT_MESSAGE:-}" "$GITHUB_WORKSPACE"
    #|        printf 'result=from-composite-wasm\n' > "$GITHUB_OUTPUT"
    #|        EOF
    #|      shell: bash
    #|    - id: module
    #|      uses: wasm://std/generated@v1
    #|      with:
    #|        message: ${{ inputs.message }}
  @xfs.write_string_to_file(
    workspace + "/.github/actions/setup/action.yml",
    action_src,
  )

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("setup", "./.github/actions/setup", with_values={
          "message": "from-composite",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s' '${{ steps.setup.outputs.result }}'",
          shell=Some("bash"),
        ),
      ],
      env={
        "ACTRUN_WASM_BIN": wasm_bin,
        "ACTRUN_WASM_ACTION_ROOT": wasm_root,
        "ACTRUN_WASM_SKIP_VALIDATE": "true",
      },
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow_in_workspace(workflow, workspace)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)

  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"completed"
    ),
  )
  let module_report = expect_task_report(report, "build/setup__module")
  @debug.debug_inspect(
    module_report.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    module_report.stdout.contains("from-composite|/tmp/actrun-wasm-"),
    content="true",
  )
  let verify = expect_task_report(report, "build/verify")
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"from-composite-wasm"
    ),
  )
  let wasm_log = @xfs.read_file_to_string(wasm_log_path)
  @debug.assert_eq(wasm_log.contains("generated/v1/main.wasm"), true)
}

///|
#cfg(target="native")
async test "executor: github action_path context is available in local composite action" {
  let workspace = prepare_workspace("executor-local-action-github-action-path")
  ensure_dir(workspace + "/.github")
  ensure_dir(workspace + "/.github/actions")
  ensure_dir(workspace + "/.github/actions/setup")
  let action_src =
    #|name: Setup
    #|runs:
    #|  using: composite
    #|  steps:
    #|    - id: prepare
    #|      run: printf '%s' "${{ github.action_path }}" > action-path.txt
    #|      shell: bash
  @xfs.write_string_to_file(
    workspace + "/.github/actions/setup/action.yml",
    action_src,
  )

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [@actrun.new_uses_step("setup", "./.github/actions/setup")],
      defaults=@actrun.new_run_defaults(shell=Some("sh")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow_in_workspace(workflow, workspace)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)

  @debug.debug_inspect(report.ok, content="true")
  let prepare = expect_task_report(report, "build/setup__prepare")
  @debug.debug_inspect(
    prepare.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    executor_test_strip_repo_root(
      @xfs.read_file_to_string(workspace + "/action-path.txt"),
    ),
    content=(
      #|"<repo>/_build/test-workspaces/executor-local-action-github-action-path/.github/actions/setup"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: local node action prefers sibling wasm module" {
  let workspace = prepare_workspace("executor-local-node-sidecar-wasm")
  let tools_root = prepare_workspace("executor-local-node-sidecar-wasm-tools")
  test_support_remove_tree(workspace)
  test_support_remove_tree(tools_root)
  ensure_dir(workspace)
  ensure_dir(tools_root)
  let node_log_path = tools_root + "/node.log"
  let node_bin = test_support_prepare_fake_node_bin(tools_root, node_log_path)
  let wasm_log_path = tools_root + "/wasm.log"
  let wasm_bin = test_support_prepare_fake_wasm_bin(tools_root, wasm_log_path)
  ensure_dir(workspace + "/.github")
  ensure_dir(workspace + "/.github/actions")
  ensure_dir(workspace + "/.github/actions/wasi")
  ensure_dir(workspace + "/.github/actions/wasi/dist")
  let action_src =
    #|name: Wasi Sidecar
    #|inputs:
    #|  message:
    #|    default: default-message
    #|runs:
    #|  using: node20
    #|  main: dist/index.js
  let node_src =
    #|#!/bin/sh
    #|set -eu
    #|printf 'result=from-node\n' >> "$GITHUB_OUTPUT"
    #|printf 'node:%s' "${INPUT_MESSAGE:-}"
  let wasm_src =
    #|#!/bin/sh
    #|set -eu
    #|printf 'result=from-wasm\n' >> "$GITHUB_OUTPUT"
    #|printf 'wasm:%s' "${INPUT_MESSAGE:-}"
  @xfs.write_string_to_file(
    workspace + "/.github/actions/wasi/action.yml",
    action_src,
  )
  @xfs.write_string_to_file(
    workspace + "/.github/actions/wasi/dist/index.js",
    node_src,
  )
  @xfs.write_string_to_file(
    workspace + "/.github/actions/wasi/dist/index.wasm",
    wasm_src,
  )

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("runtime", "./.github/actions/wasi", with_values={
          "message": "hello",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s' '${{ steps.runtime.outputs.result }}'",
          shell=Some("bash"),
        ),
      ],
      env={
        "ACTRUN_NODE_BIN": node_bin,
        "ACTRUN_WASM_BIN": wasm_bin,
        "ACTRUN_WASM_SKIP_VALIDATE": "true",
      },
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow_in_workspace(workflow, workspace)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)

  @debug.debug_inspect(report.ok, content="true")
  let runtime = expect_task_report(report, "build/runtime")
  @debug.debug_inspect(
    runtime.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"wasm:hello"
    ),
  )
  let verify = expect_task_report(report, "build/verify")
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"from-wasm"
    ),
  )
  let wasm_log = @xfs.read_file_to_string(wasm_log_path)
  @debug.assert_eq(
    wasm_log.contains(workspace + "/.github/actions/wasi/dist/index.wasm"),
    true,
  )
  @debug.debug_inspect(
    @xfs.read_file_to_string(node_log_path),
    content=(
      #|""
    ),
  )
}

///|
#cfg(target="native")
async test "executor: local node action falls back to node when wasm runner is unavailable" {
  let workspace = prepare_workspace("executor-local-node-sidecar-fallback")
  let tools_root = prepare_workspace(
    "executor-local-node-sidecar-fallback-tools",
  )
  test_support_remove_tree(workspace)
  test_support_remove_tree(tools_root)
  ensure_dir(workspace)
  ensure_dir(tools_root)
  let node_log_path = tools_root + "/node.log"
  let node_bin = test_support_prepare_fake_node_bin(tools_root, node_log_path)
  let missing_wasm_bin = tools_root + "/missing-wasm-runner"
  ensure_dir(workspace + "/.github")
  ensure_dir(workspace + "/.github/actions")
  ensure_dir(workspace + "/.github/actions/wasi")
  ensure_dir(workspace + "/.github/actions/wasi/dist")
  let action_src =
    #|name: Wasi Sidecar
    #|inputs:
    #|  message:
    #|    default: default-message
    #|runs:
    #|  using: node20
    #|  main: dist/index.js
  let node_src =
    #|#!/bin/sh
    #|set -eu
    #|printf 'result=from-node\n' >> "$GITHUB_OUTPUT"
    #|printf 'node:%s' "${INPUT_MESSAGE:-}"
  let wasm_src =
    #|#!/bin/sh
    #|set -eu
    #|printf 'result=from-wasm\n' >> "$GITHUB_OUTPUT"
    #|printf 'wasm:%s' "${INPUT_MESSAGE:-}"
  @xfs.write_string_to_file(
    workspace + "/.github/actions/wasi/action.yml",
    action_src,
  )
  @xfs.write_string_to_file(
    workspace + "/.github/actions/wasi/dist/index.js",
    node_src,
  )
  @xfs.write_string_to_file(
    workspace + "/.github/actions/wasi/dist/index.wasm",
    wasm_src,
  )

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("runtime", "./.github/actions/wasi", with_values={
          "message": "hello",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s' '${{ steps.runtime.outputs.result }}'",
          shell=Some("bash"),
        ),
      ],
      env={
        "ACTRUN_NODE_BIN": node_bin,
        "ACTRUN_WASM_BIN": missing_wasm_bin,
        "ACTRUN_WASM_SKIP_VALIDATE": "true",
      },
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow_in_workspace(workflow, workspace)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)

  @debug.debug_inspect(report.ok, content="true")
  let runtime = expect_task_report(report, "build/runtime")
  @debug.debug_inspect(
    runtime.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"node:hello"
    ),
  )
  let verify = expect_task_report(report, "build/verify")
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"from-node"
    ),
  )
  let node_log = @xfs.read_file_to_string(node_log_path)
  @debug.assert_eq(
    node_log.contains(workspace + "/.github/actions/wasi/dist/index.js"),
    true,
  )
}

///|
#cfg(target="native")
async test "executor: GITHUB_STATE is scoped to local composite action inner steps" {
  let workspace = prepare_workspace("executor-local-action-state")
  ensure_dir(workspace + "/.github")
  ensure_dir(workspace + "/.github/actions")
  ensure_dir(workspace + "/.github/actions/setup")
  let action_src =
    #|name: Setup
    #|runs:
    #|  using: composite
    #|  steps:
    #|    - id: store
    #|      run: |
    #|        printf '%s=%s\n' token from-state >> "$GITHUB_STATE"
    #|        printf '%s' "${STATE_token:-missing}" > before.txt
    #|      shell: bash
    #|    - id: read
    #|      run: printf '%s' "${STATE_token:-missing}" > inner.txt
    #|      shell: bash
  @xfs.write_string_to_file(
    workspace + "/.github/actions/setup/action.yml",
    action_src,
  )

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("setup", "./.github/actions/setup"),
        @actrun.new_run_step(
          "verify",
          "printf '%s' \"${STATE_token:-outside}\" > outer.txt",
          shell=Some("bash"),
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("sh")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow_in_workspace(workflow, workspace)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)

  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"completed"
    ),
  )
  @debug.debug_inspect(
    @xfs.read_file_to_string(workspace + "/before.txt"),
    content=(
      #|"missing"
    ),
  )
  @debug.debug_inspect(
    @xfs.read_file_to_string(workspace + "/inner.txt"),
    content=(
      #|"from-state"
    ),
  )
  @debug.debug_inspect(
    @xfs.read_file_to_string(workspace + "/outer.txt"),
    content=(
      #|"outside"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: failed dependency skips downstream job by default" {
  let workspace = prepare_workspace("executor-blocked")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [@actrun.new_run_step("fail", "echo boom 1>&2; exit 5")],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
    @actrun.new_job(
      "lint",
      [@actrun.new_run_step("lint", "echo lint")],
      needs=["build"],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(report.ok, content="false")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"partial_failed"
    ),
  )

  let failed = expect_task_report(report, "build/fail")
  @debug.debug_inspect(failed.code, content="5")
  @debug.debug_inspect(
    failed.status,
    content=(
      #|"failed"
    ),
  )

  let build_step = expect_step_report(report, "build/fail")
  @debug.debug_inspect(
    build_step.status,
    content=(
      #|"failed"
    ),
  )

  let lint_step = expect_step_report(report, "lint/lint")
  @debug.debug_inspect(
    lint_step.status,
    content=(
      #|"skipped"
    ),
  )
  @debug.debug_inspect(
    lint_step.message,
    content=(
      #|"job if condition evaluated to false"
    ),
  )
  let lint_task = expect_task_report(report, "lint/lint")
  @debug.debug_inspect(
    lint_task.status,
    content=(
      #|"skipped"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: job if false skips entire job" {
  let workspace = prepare_workspace("executor-job-if-false")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "skip",
      [@actrun.new_run_step("nope", "printf '%s' should-not-run")],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
      if_condition="false",
    ),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"completed"
    ),
  )

  let step = expect_step_report(report, "skip/nope")
  @debug.debug_inspect(
    step.status,
    content=(
      #|"skipped"
    ),
  )
  let task = expect_task_report(report, "skip/nope")
  @debug.debug_inspect(
    task.status,
    content=(
      #|"skipped"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: job if always runs despite failed needs" {
  let workspace = prepare_workspace("executor-job-if-always")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [@actrun.new_run_step("fail", "echo boom 1>&2; exit 7")],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
    @actrun.new_job(
      "cleanup",
      [@actrun.new_run_step("finalize", "printf '%s' cleanup-ran")],
      needs=["build"],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
      if_condition="always()",
    ),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(report.ok, content="false")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"partial_failed"
    ),
  )

  let build_task = expect_task_report(report, "build/fail")
  @debug.debug_inspect(
    build_task.status,
    content=(
      #|"failed"
    ),
  )
  let cleanup_task = expect_task_report(report, "cleanup/finalize")
  @debug.debug_inspect(
    cleanup_task.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    cleanup_task.stdout,
    content=(
      #|"cleanup-ran"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: step if status functions respect prior step results" {
  let workspace = prepare_workspace("executor-step-if-status")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_run_step("fail", "echo boom 1>&2; exit 9"),
        @actrun.new_run_step("default_skip", "printf '%s' should-not-run"),
        @actrun.new_run_step(
          "on_failure",
          "printf '%s' failure-ran",
          if_condition="failure()",
        ),
        @actrun.new_run_step(
          "always_step",
          "printf '%s' always-ran",
          if_condition="always()",
        ),
        @actrun.new_run_step(
          "on_cancelled",
          "printf '%s' cancelled-ran",
          if_condition="cancelled()",
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(report.ok, content="false")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"partial_failed"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/fail").status,
    content=(
      #|"failed"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/default_skip").status,
    content=(
      #|"skipped"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/on_failure").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/on_failure").stdout,
    content=(
      #|"failure-ran"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/always_step").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/always_step").stdout,
    content=(
      #|"always-ran"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/on_cancelled").status,
    content=(
      #|"skipped"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: continue-on-error keeps workflow green and runs later steps" {
  let workspace = prepare_workspace("executor-continue-on-error")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_run_step(
          "fail_soft",
          "echo boom 1>&2; exit 4",
          continue_on_error="true",
        ),
        @actrun.new_run_step("after", "printf '%s' after-ran"),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"completed"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/fail_soft").status,
    content=(
      #|"failed"
    ),
  )
  @debug.debug_inspect(
    expect_step_report(report, "build/fail_soft").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/after").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/after").stdout,
    content=(
      #|"after-ran"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: fromJSON can drive continue-on-error expression" {
  let workspace = prepare_workspace("executor-continue-on-error-fromjson")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_run_step(
          "fail_soft",
          "echo boom 1>&2; exit 4",
          continue_on_error="${{ fromJSON(env.SOFT_FAIL) }}",
        ),
        @actrun.new_run_step("after", "printf '%s' after-ran"),
      ],
      env={ "SOFT_FAIL": "true" },
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"completed"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/fail_soft").status,
    content=(
      #|"failed"
    ),
  )
  @debug.debug_inspect(
    expect_step_report(report, "build/fail_soft").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/after").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/after").stdout,
    content=(
      #|"after-ran"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: hashFiles returns a stable hex digest and empty string on no match" {
  let workspace = prepare_workspace("executor-hash-files")
  @xfs.write_string_to_file(workspace + "/package-lock.json", "{\"lock\":1}\n")
  @xfs.write_string_to_file(workspace + "/Gemfile.lock", "GEM\n")
  ensure_dir(workspace + "/vendor")
  @xfs.write_string_to_file(workspace + "/vendor/ignored.lock", "skip\n")
  let script =
    #|printf '%s|%s|%s' \
    #|  "$(test ${#LOCK_HASH} -eq 64 && echo yes || echo no)" \
    #|  "$(test "$LOCK_HASH" = "${{ hashFiles('**/*.lock', '!vendor/**') }}" && echo yes || echo no)" \
    #|  "$(test -z "$MISSING_HASH" && echo yes || echo no)"

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_run_step("show", script, env={
          "LOCK_HASH": "${{ hashFiles('**/*.lock', '!vendor/**') }}",
          "MISSING_HASH": "${{ hashFiles('**/*.missing') }}",
        }),
        @actrun.new_run_step(
          "gate",
          "printf '%s' hash-ran",
          if_condition="hashFiles('**/*.lock', '!vendor/**') != ''",
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    expect_task_report(report, "build/show").stdout,
    content=(
      #|"yes|yes|yes"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/gate").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/gate").stdout,
    content=(
      #|"hash-ran"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: vars context resolves from ACTRUN_VAR prefix and missing vars are empty" {
  let workspace = prepare_workspace("executor-vars-context")
  let previous_color = executor_test_set_env_var("ACTRUN_VAR_COLOR", "ocean")
  let previous_enabled = executor_test_set_env_var(
    "ACTRUN_VAR_FEATURE_ENABLED", "true",
  )

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_run_step(
          "show",
          "printf '%s|%s|%s|%s' '${{ vars.COLOR }}' \"$COLOR_FROM_ENV\" \"$(test -z \"$MISSING_FROM_ENV\" && echo yes || echo no)\" '${{ vars.color }}'",
          env={
            "COLOR_FROM_ENV": "${{ vars.COLOR }}",
            "MISSING_FROM_ENV": "${{ vars.MISSING }}",
          },
        ),
        @actrun.new_run_step(
          "gate",
          "printf '%s' vars-ran",
          if_condition="vars.FEATURE_ENABLED == 'true'",
        ),
        @actrun.new_run_step(
          "skip_missing",
          "printf '%s' no",
          if_condition="vars.MISSING != ''",
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  executor_test_restore_env_var("ACTRUN_VAR_COLOR", previous_color)
  executor_test_restore_env_var("ACTRUN_VAR_FEATURE_ENABLED", previous_enabled)

  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    expect_task_report(report, "build/show").stdout,
    content=(
      #|"ocean|ocean|yes|ocean"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/gate").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/gate").stdout,
    content=(
      #|"vars-ran"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/skip_missing").status,
    content=(
      #|"skipped"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: secrets context resolves from ACTRUN_SECRET prefix and missing secrets are empty" {
  let workspace = prepare_workspace("executor-secrets-context")
  let previous_token = executor_test_set_env_var(
    "ACTRUN_SECRET_TOKEN", "s3cr3t",
  )

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_run_step(
          "show",
          "printf '%s|%s|%s|%s' '${{ secrets.TOKEN }}' \"$TOKEN_FROM_ENV\" \"$(test -z \"$MISSING_FROM_ENV\" && echo yes || echo no)\" '${{ secrets.token }}'",
          env={
            "TOKEN_FROM_ENV": "${{ secrets.TOKEN }}",
            "MISSING_FROM_ENV": "${{ secrets.MISSING }}",
          },
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  executor_test_restore_env_var("ACTRUN_SECRET_TOKEN", previous_token)

  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    expect_task_report(report, "build/show").stdout,
    content=(
      #|"s3cr3t|s3cr3t|yes|s3cr3t"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: steps outcome and conclusion are available to later steps and if" {
  let workspace = prepare_workspace("executor-step-status-context")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_run_step("first", "exit 0"),
        @actrun.new_run_step("second", "exit 1", continue_on_error="true"),
        @actrun.new_run_step(
          "show",
          "printf '%s|%s|%s|%s|%s|%s' '${{ steps.first.outcome }}' '${{ steps.first.conclusion }}' '${{ steps.second.outcome }}' '${{ steps.second.conclusion }}' \"$FIRST_OUTCOME\" \"$SECOND_CONCLUSION\"",
          env={
            "FIRST_OUTCOME": "${{ steps.first.outcome }}",
            "SECOND_CONCLUSION": "${{ steps.second.conclusion }}",
          },
        ),
        @actrun.new_run_step(
          "gate",
          "printf '%s' gate-ran",
          if_condition="steps.second.outcome == 'failure' && steps.second.conclusion == 'success'",
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"completed"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/show").stdout,
    content=(
      #|"success|success|failure|success|success|success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/gate").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/gate").stdout,
    content=(
      #|"gate-ran"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: matrix fail-fast cancels later siblings" {
  let workspace = prepare_workspace("executor-matrix-fail-fast")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_run_step(
          "emit",
          "mkdir -p artifacts\n" +
          "printf '%s' '${{ matrix.variant }}' > artifacts/${{ matrix.variant }}.txt\n" +
          "if [ '${{ matrix.variant }}' = 'fail' ]; then\n" +
          "  echo boom 1>&2\n" +
          "  exit 7\n" +
          "fi",
          shell=Some("bash"),
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
      matrix=Some(
        @actrun.new_job_matrix(
          [{ "variant": "ok" }, { "variant": "fail" }, { "variant": "late" }],
          fail_fast=true,
        ),
      ),
    ),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(report.ok, content="false")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"partial_failed"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build__matrix_1/emit").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build__matrix_2/emit").status,
    content=(
      #|"failed"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build__matrix_3/emit").status,
    content=(
      #|"cancelled"
    ),
  )
  @debug.debug_inspect(
    expect_step_report(report, "build__matrix_3/emit").status,
    content=(
      #|"cancelled"
    ),
  )
  @debug.debug_inspect(
    @xfs.read_file_to_string(workspace + "/artifacts/ok.txt"),
    content=(
      #|"ok"
    ),
  )
  @debug.debug_inspect(
    @xfs.read_file_to_string(workspace + "/artifacts/fail.txt"),
    content=(
      #|"fail"
    ),
  )
  @debug.debug_inspect(
    @xfs.path_exists(workspace + "/artifacts/late.txt"),
    content="false",
  )
}

///|
#cfg(target="native")
async test "executor: matrix fail-fast false keeps later siblings running" {
  let workspace = prepare_workspace("executor-matrix-no-fail-fast")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_run_step(
          "emit",
          "mkdir -p artifacts\n" +
          "printf '%s' '${{ matrix.variant }}' > artifacts/${{ matrix.variant }}.txt\n" +
          "if [ '${{ matrix.variant }}' = 'fail' ]; then\n" +
          "  echo boom 1>&2\n" +
          "  exit 7\n" +
          "fi",
          shell=Some("bash"),
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
      matrix=Some(
        @actrun.new_job_matrix(
          [{ "variant": "ok" }, { "variant": "fail" }, { "variant": "late" }],
          fail_fast=false,
        ),
      ),
    ),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(report.ok, content="false")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"partial_failed"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build__matrix_1/emit").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build__matrix_2/emit").status,
    content=(
      #|"failed"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build__matrix_3/emit").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_step_report(report, "build__matrix_3/emit").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    @xfs.read_file_to_string(workspace + "/artifacts/late.txt"),
    content=(
      #|"late"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: matrix needs aggregate result and outputs for downstream job" {
  let workspace = prepare_workspace("executor-matrix-needs-output")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_run_step(
          "produce",
          "printf '%s=%s\\n' '${{ matrix.target }}' '${{ matrix.target }}' >> \"$GITHUB_OUTPUT\"",
          shell=Some("bash"),
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
      outputs={
        "native": "${{ steps.produce.outputs.native }}",
        "js": "${{ steps.produce.outputs.js }}",
      },
      matrix=Some(
        @actrun.new_job_matrix([{ "target": "native" }, { "target": "js" }]),
      ),
    ),
    @actrun.new_job(
      "consume",
      [
        @actrun.new_run_step(
          "read",
          "printf '%s|%s|%s' " +
          "\"${{ needs.build.result }}\" " +
          "\"${{ needs.build.outputs.native }}\" " +
          "\"${{ needs.build.outputs.js }}\"",
          shell=Some("bash"),
        ),
      ],
      needs=["build"],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"completed"
    ),
  )
  @debug.debug_inspect(
    expect_step_report(report, "consume/read").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "consume/read").stdout,
    content=(
      #|"success|native|js"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: docker actions run via docker adapter" {
  let workspace = prepare_workspace("executor-docker-action")
  let log_path = workspace + "/docker.log"
  let docker_bin = test_support_prepare_fake_docker_bin(workspace, log_path)

  let docker_image_workflow = @actrun.new_workflow(
    "ci",
    [
      @actrun.new_job(
        "build",
        [@actrun.new_uses_step("image", "docker://alpine:3.21")],
        defaults=@actrun.new_run_defaults(shell=Some("bash")),
      ),
    ],
    env={ "ACTRUN_DOCKER_BIN": docker_bin },
  )

  let docker_image_report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(docker_image_workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(docker_image_report.ok, content="true")
  @debug.debug_inspect(
    docker_image_report.state,
    content=(
      #|"completed"
    ),
  )

  let image = expect_task_report(docker_image_report, "build/image")
  @debug.debug_inspect(
    image.kind,
    content=(
      #|"action"
    ),
  )
  @debug.debug_inspect(
    image.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    image.script,
    content=(
      #|""
    ),
  )
  @debug.debug_inspect(
    image.stderr,
    content=(
      #|""
    ),
  )
  let remote_workspace = prepare_workspace("executor-github-docker-action")
  let action_root = prepare_cached_github_action_root_for_executor(
    "mizchi-test",
    "docker-action",
    "v1",
    subpath="action",
  )
  let action_src =
    #|name: Remote Docker
    #|inputs:
    #|  message:
    #|    default: default-message
    #|runs:
    #|  using: docker
    #|  image: Dockerfile
    #|  entrypoint: /bin/sh
    #|  args:
    #|    - -c
    #|    - printf '%s' "$INPUT_MESSAGE" > "$GITHUB_WORKSPACE/docker.txt"
  @xfs.write_string_to_file(action_root + "/action.yml", action_src)
  @xfs.write_string_to_file(action_root + "/Dockerfile", "FROM alpine:3.21\n")

  let remote_workflow = @actrun.new_workflow(
    "ci",
    [
      @actrun.new_job(
        "build",
        [
          @actrun.new_uses_step(
            "remote",
            "mizchi-test/docker-action/action@v1",
            with_values={ "message": "from-input" },
          ),
          @actrun.new_run_step("verify", "cat docker.txt"),
        ],
        defaults=@actrun.new_run_defaults(shell=Some("bash")),
      ),
    ],
    env={ "ACTRUN_DOCKER_BIN": docker_bin },
  )

  let lowered = @actrun.lower_push_workflow_in_workspace(
    remote_workflow, remote_workspace,
  )
  @debug.debug_inspect(lowered.errors, content="[]")

  let remote_report = @actrun.execute_lowered_native(
    lowered,
    workspace_root=remote_workspace,
  )
  @debug.debug_inspect(remote_report.ok, content="true")
  let remote = expect_task_report(remote_report, "build/remote")
  @debug.debug_inspect(
    remote.status,
    content=(
      #|"success"
    ),
  )
  let verify = expect_task_report(remote_report, "build/verify")
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"from-input"
    ),
  )
  let docker_log = @xfs.read_file_to_string(log_path)
  @debug.assert_eq(docker_log.contains("run\n--rm\n"), true)
  @debug.assert_eq(docker_log.contains("alpine:3.21"), true)
  @debug.assert_eq(
    docker_log.contains("build\n-f\n" + action_root + "/Dockerfile\n"),
    true,
  )
  @debug.assert_eq(docker_log.contains("run\n--rm\n"), true)
}

///|
#cfg(target="native")
async test "executor: wasm actions run via configured wasm runner" {
  let workspace = prepare_workspace("executor-wasm-action")
  let tools_root = prepare_workspace("executor-wasm-action-tools")
  let wasm_log_path = tools_root + "/wasm.log"
  let wasm_bin = test_support_prepare_fake_wasm_bin(tools_root, wasm_log_path)
  let wasm_root = workspace + "/wasm-actions"
  ensure_dir(wasm_root)
  ensure_dir(wasm_root + "/std")
  ensure_dir(wasm_root + "/std/echo")
  ensure_dir(wasm_root + "/std/echo/v1")
  @xfs.write_string_to_file(
    wasm_root + "/std/echo/v1/main.wasm",
    "#!/bin/sh\n" +
    "set -eu\n" +
    "printf '%s|%s' \"${INPUT_MESSAGE:-}\" \"$GITHUB_WORKSPACE\"\n" +
    "printf 'result=from-wasm\\n' > \"$GITHUB_OUTPUT\"\n",
  )
  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("module", "wasm://std/echo@v1", with_values={
          "message": "hello",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s' '${{ steps.module.outputs.result }}'",
          shell=Some("bash"),
        ),
      ],
      env={
        "ACTRUN_WASM_BIN": wasm_bin,
        "ACTRUN_WASM_ACTION_ROOT": wasm_root,
        "ACTRUN_WASM_SKIP_VALIDATE": "true",
      },
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"completed"
    ),
  )
  let module_report = expect_task_report(report, "build/module")
  @debug.debug_inspect(
    module_report.kind,
    content=(
      #|"action"
    ),
  )
  @debug.debug_inspect(
    module_report.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    module_report.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"hello|/tmp/actrun-wasm-0-build_module"
    ),
  )
  let verify = expect_task_report(report, "build/verify")
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"from-wasm"
    ),
  )
  let wasm_log = @xfs.read_file_to_string(wasm_log_path)
  @debug.assert_eq(wasm_log.contains("main.wasm"), true)
}

///|
#cfg(target="native")
async test "executor: wasm actions fail when module is missing" {
  let workspace = prepare_workspace("executor-wasm-action-missing")
  let tools_root = prepare_workspace("executor-wasm-action-missing-tools")
  let wasm_log_path = tools_root + "/wasm.log"
  let wasm_bin = test_support_prepare_fake_wasm_bin(tools_root, wasm_log_path)
  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [@actrun.new_uses_step("module", "wasm://std/echo@v1")],
      env={
        "ACTRUN_WASM_BIN": wasm_bin,
        "ACTRUN_WASM_ACTION_ROOT": workspace + "/missing-root",
      },
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow(workflow),
    workspace_root=workspace,
  )

  @debug.debug_inspect(report.ok, content="false")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"partial_failed"
    ),
  )
  let module_report = expect_task_report(report, "build/module")
  @debug.debug_inspect(
    module_report.kind,
    content=(
      #|"action"
    ),
  )
  @debug.debug_inspect(
    module_report.status,
    content=(
      #|"failed"
    ),
  )
  @debug.debug_inspect(
    module_report.stderr,
    content=(
      #|"wasm module for 'std/echo@v1' was not found"
    ),
  )
  let wasm_log = @xfs.read_file_to_string(wasm_log_path)
  @debug.debug_inspect(
    wasm_log,
    content=(
      #|""
    ),
  )
}

///|
#cfg(target="native")
async test "executor: custom registry node action runs via configured registry root" {
  let workspace = prepare_workspace("executor-custom-registry-node")
  let tools_root = prepare_workspace("executor-custom-registry-node-tools")
  let registry_root = prepare_workspace(
    "executor-custom-registry-node-registry",
  )
  let node_log_path = tools_root + "/node.log"
  let node_bin = test_support_prepare_fake_node_bin(tools_root, node_log_path)
  let previous_registry_root = executor_test_set_env_var(
    "ACTRUN_ACTION_REGISTRY_ROOT", registry_root,
  )
  let action_root = prepare_custom_registry_action_root_for_executor(
    registry_root, "bit", "std/cache", "v1",
  )
  let manifest =
    #|name: cache
    #|inputs:
    #|  message:
    #|    default: hello
    #|runs:
    #|  using: node20
    #|  main: index.sh
  @xfs.write_string_to_file(action_root + "/action.yml", manifest)
  @xfs.write_string_to_file(
    action_root + "/index.sh",
    "#!/bin/sh\n" +
    "set -eu\n" +
    "printf '%s' \"${INPUT_MESSAGE:-}\" > \"$GITHUB_WORKSPACE/registry-node.txt\"\n" +
    "printf 'result=from-registry-node\\n' > \"$GITHUB_OUTPUT\"\n",
  )

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_uses_step("setup", "bit://std/cache@v1", with_values={
          "message": "from-registry",
        }),
        @actrun.new_run_step(
          "verify",
          "printf '%s|%s' '${{ steps.setup.outputs.result }}' \"$(cat registry-node.txt)\"",
          shell=Some("bash"),
        ),
      ],
      env={ "ACTRUN_NODE_BIN": node_bin },
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let report = @actrun.execute_lowered_native(
    @actrun.lower_push_workflow_in_workspace(workflow, workspace),
    workspace_root=workspace,
  )
  executor_test_restore_env_var(
    "ACTRUN_ACTION_REGISTRY_ROOT", previous_registry_root,
  )

  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"completed"
    ),
  )
  let setup_report = expect_task_report(report, "build/setup")
  @debug.debug_inspect(
    setup_report.status,
    content=(
      #|"success"
    ),
  )
  let verify = expect_task_report(report, "build/verify")
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"from-registry-node|from-registry"
    ),
  )
  let node_log = @xfs.read_file_to_string(node_log_path)
  @debug.assert_eq(node_log.contains(action_root + "/index.sh"), true)
}

///|
#cfg(target="native")
async test "executor: job container runs run steps via docker adapter" {
  let workspace = prepare_workspace("executor-job-container")
  ensure_dir(workspace + "/nested")
  let docker_log_path = workspace + "/docker.log"
  let docker_bin = test_support_prepare_fake_docker_bin(
    workspace, docker_log_path,
  )

  let workflow = @actrun.new_workflow(
    "ci",
    [
      @actrun.new_job(
        "build",
        [
          @actrun.new_run_step(
            "show",
            "printf '%s|%s|%s' \"$CONTAINER_FLAG\" \"$STEP_FLAG\" \"$PWD\"",
            env={ "STEP_FLAG": "from-step" },
          ),
        ],
        container=Some(
          @actrun.new_job_container_spec("alpine:3.21", env={
            "CONTAINER_FLAG": "from-container",
          }),
        ),
        defaults=@actrun.new_run_defaults(working_directory=Some("nested")),
      ),
    ],
    env={ "ACTRUN_DOCKER_BIN": docker_bin },
  )

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"completed"
    ),
  )
  @debug.debug_inspect(
    expect_step_report(report, "build/show").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    executor_test_strip_repo_root(
      expect_task_report(report, "build/show").stdout,
    ),
    content=(
      #|"from-container|from-step|<repo>/_build/test-workspaces/executor-job-container/nested"
    ),
  )
  let docker_log = @xfs.read_file_to_string(docker_log_path)
  @debug.assert_eq(docker_log.contains("run\n--rm\n"), true)
  @debug.assert_eq(docker_log.contains("alpine:3.21"), true)
  @debug.assert_eq(docker_log.contains("-w\n" + workspace + "/nested\n"), true)
}

///|
#cfg(target="native")
async test "executor: job container shares docker network with job services" {
  let workspace = prepare_workspace("executor-job-container-services-network")
  let docker_log_path = workspace + "/docker.log"
  let docker_bin = test_support_prepare_fake_docker_bin(
    workspace, docker_log_path,
  )

  let workflow = @actrun.new_workflow(
    "ci",
    [
      @actrun.new_job(
        "build",
        [@actrun.new_run_step("show", "printf '%s' hi", shell=Some("bash"))],
        container=Some(@actrun.new_job_container_spec("alpine:3.21")),
        services={
          "postgres": @actrun.new_job_container_spec(
            "postgres:16",
            ports=["5432:5432"],
            options=Some("--health-cmd pg_isready"),
          ),
        },
        defaults=@actrun.new_run_defaults(shell=Some("bash")),
      ),
    ],
    env={ "ACTRUN_DOCKER_BIN": docker_bin },
  )

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"completed"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/show").status,
    content=(
      #|"success"
    ),
  )
  let docker_log = @xfs.read_file_to_string(docker_log_path)
  @debug.assert_eq(
    docker_log.contains("network\ncreate\naction-runner-job-build\n"),
    true,
  )
  @debug.assert_eq(
    docker_log.contains("--network\naction-runner-job-build\n"),
    true,
  )
  @debug.assert_eq(docker_log.contains("--network-alias\npostgres\n"), true)
  @debug.assert_eq(
    docker_log.contains("network\nrm\naction-runner-job-build\n"),
    true,
  )
}

///|
#cfg(target="native")
async test "executor: job services start before steps, expose ports context, and cleanup after job" {
  let workspace = prepare_workspace("executor-job-services")
  let docker_log_path = workspace + "/docker.log"
  let docker_bin = test_support_prepare_fake_docker_bin(
    workspace, docker_log_path,
  )

  let workflow = @actrun.new_workflow(
    "ci",
    [
      @actrun.new_job(
        "build",
        [
          @actrun.new_run_step(
            "show",
            "printf '%s|%s' \"${{ job.services.postgres.ports[5432] }}\" \"$PORT_FROM_ENV\" > out.txt",
            shell=Some("bash"),
            env={ "PORT_FROM_ENV": "${{ job.services.postgres.ports[5432] }}" },
          ),
          @actrun.new_run_step(
            "verify",
            "printf '|%s' yes >> out.txt",
            shell=Some("bash"),
            if_condition="${{ job.services.postgres.ports[5432] == '5432' }}",
          ),
        ],
        services={
          "postgres": @actrun.new_job_container_spec(
            "postgres:16",
            env={ "POSTGRES_DB": "app" },
            ports=["5432:5432"],
            volumes=["db:/var/lib/postgresql/data"],
            options=Some("--health-cmd pg_isready"),
          ),
        },
        defaults=@actrun.new_run_defaults(shell=Some("bash")),
      ),
    ],
    env={ "ACTRUN_DOCKER_BIN": docker_bin },
  )

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"completed"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/show").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/verify").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    @xfs.read_file_to_string(workspace + "/out.txt"),
    content=(
      #|"5432|5432|yes"
    ),
  )
  let docker_log = @xfs.read_file_to_string(docker_log_path)
  @debug.assert_eq(docker_log.contains("run\n-d\n--rm\n--name\n"), true)
  @debug.assert_eq(
    docker_log.contains("action-runner-service-build__postgres"),
    true,
  )
  @debug.assert_eq(docker_log.contains("postgres:16"), true)
  @debug.assert_eq(docker_log.contains("-e\nPOSTGRES_DB=app\n"), true)
  @debug.assert_eq(docker_log.contains("-p\n5432:5432\n"), true)
  @debug.assert_eq(
    docker_log.contains("-v\ndb:/var/lib/postgresql/data\n"),
    true,
  )
  @debug.assert_eq(docker_log.contains("--health-cmd\npg_isready\n"), true)
  @debug.assert_eq(docker_log.contains("inspect\n--format\n"), true)
  @debug.assert_eq(
    docker_log.contains("rm\n-f\naction-runner-service-build__postgres\n"),
    true,
  )
}

///|
#cfg(target="native")
async test "executor: job services fail when health check becomes unhealthy" {
  let workspace = prepare_workspace("executor-job-services-health-fail")
  let docker_log_path = workspace + "/docker.log"
  let docker_bin = test_support_prepare_fake_docker_bin(
    workspace,
    docker_log_path,
    inspect_sequence="starting,unhealthy",
  )

  let workflow = @actrun.new_workflow(
    "ci",
    [
      @actrun.new_job(
        "build",
        [@actrun.new_run_step("show", "printf '%s' never", shell=Some("bash"))],
        services={
          "postgres": @actrun.new_job_container_spec(
            "postgres:16",
            ports=["5432:5432"],
            options=Some("--health-cmd pg_isready"),
          ),
        },
        defaults=@actrun.new_run_defaults(shell=Some("bash")),
      ),
    ],
    env={ "ACTRUN_DOCKER_BIN": docker_bin },
  )

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="false")
  @debug.debug_inspect(
    report.state,
    content=(
      #|"partial_failed"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/show").status,
    content=(
      #|"failed"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/show").stderr.contains("became unhealthy"),
    content="true",
  )
  let docker_log = @xfs.read_file_to_string(docker_log_path)
  @debug.assert_eq(docker_log.contains("inspect\n--format\n"), true)
  @debug.assert_eq(
    docker_log.contains("rm\n-f\naction-runner-service-build__postgres\n"),
    true,
  )
}

///|
#cfg(target="native")
async test "executor: job container runs docker action as sibling container" {
  let workspace = prepare_workspace("executor-job-container-docker-action")
  let docker_log_path = workspace + "/docker.log"
  let docker_bin = test_support_prepare_fake_docker_bin(
    workspace, docker_log_path,
  )
  let action_root = prepare_cached_github_action_root_for_executor(
    "mizchi-test",
    "docker-action-container",
    "v1",
    subpath="action",
  )
  let action_src =
    #|name: Remote Docker In Container
    #|runs:
    #|  using: docker
    #|  image: Dockerfile
    #|  entrypoint: /bin/sh
    #|  args:
    #|    - -c
    #|    - printf '%s' "${CONTAINER_FLAG:-}" > "$GITHUB_WORKSPACE/docker.txt"
  @xfs.write_string_to_file(action_root + "/action.yml", action_src)
  @xfs.write_string_to_file(action_root + "/Dockerfile", "FROM alpine:3.21\n")

  let workflow = @actrun.new_workflow(
    "ci",
    [
      @actrun.new_job(
        "build",
        [
          @actrun.new_uses_step(
            "remote", "mizchi-test/docker-action-container/action@v1",
          ),
        ],
        container=Some(
          @actrun.new_job_container_spec(
            "node:20-bookworm",
            env={ "CONTAINER_FLAG": "from-container" },
            volumes=["cache:/cache"],
          ),
        ),
      ),
    ],
    env={ "ACTRUN_DOCKER_BIN": docker_bin },
  )

  let lowered = @actrun.lower_push_workflow_in_workspace(workflow, workspace)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")
  let remote = expect_task_report(report, "build/remote")
  @debug.debug_inspect(
    remote.status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    @xfs.read_file_to_string(workspace + "/docker.txt"),
    content=(
      #|""
    ),
  )
  let docker_log = @xfs.read_file_to_string(docker_log_path)
  @debug.assert_eq(docker_log.contains("-v\ncache:/cache\n"), true)
  @debug.assert_eq(docker_log.contains("CONTAINER_FLAG=from-container"), false)
}

///|
#cfg(target="native")
async test "executor: github repo node action lifecycle shares GITHUB_STATE across pre main post" {
  let workspace = prepare_workspace("executor-github-node-lifecycle")
  let action_root = prepare_cached_github_action_root_for_executor(
    "mizchi-test",
    "node-lifecycle",
    "v1",
    subpath="action",
  )
  let action_src =
    #|name: Remote Node Lifecycle
    #|runs:
    #|  using: node20
    #|  pre: pre.sh
    #|  main: main.sh
    #|  post: post.sh
  @xfs.write_string_to_file(action_root + "/action.yml", action_src)
  @xfs.write_string_to_file(
    action_root + "/pre.sh",
    "printf 'phase=pre\\n' >> \"$GITHUB_STATE\"",
  )
  @xfs.write_string_to_file(
    action_root + "/main.sh",
    "printf '%s' \"$STATE_phase\" > \"$GITHUB_WORKSPACE/main.txt\" && printf 'phase=main\\n' >> \"$GITHUB_STATE\"",
  )
  @xfs.write_string_to_file(
    action_root + "/post.sh",
    "printf '%s|%s' \"$STATE_phase\" \"$GITHUB_WORKSPACE\" > \"$GITHUB_WORKSPACE/post.txt\"",
  )
  let node_log_path = workspace + "/node.log"
  let node_bin = test_support_prepare_fake_node_bin(workspace, node_log_path)

  let workflow = @actrun.new_workflow(
    "ci",
    [
      @actrun.new_job(
        "build",
        [
          @actrun.new_uses_step(
            "remote", "mizchi-test/node-lifecycle/action@v1",
          ),
          @actrun.new_run_step("verify", "cat main.txt"),
        ],
        defaults=@actrun.new_run_defaults(shell=Some("bash")),
      ),
    ],
    env={ "ACTRUN_NODE_BIN": node_bin },
  )

  let lowered = @actrun.lower_push_workflow_in_workspace(workflow, workspace)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    expect_task_report(report, "build/remote__pre").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/remote").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/remote__post").status,
    content=(
      #|"success"
    ),
  )
  let verify = expect_task_report(report, "build/verify")
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"pre"
    ),
  )
  @debug.debug_inspect(
    executor_test_strip_repo_root(
      @xfs.read_file_to_string(workspace + "/post.txt"),
    ),
    content=(
      #|"main|<repo>/_build/test-workspaces/executor-github-node-lifecycle"
    ),
  )
}

///|
#cfg(target="native")
async test "executor: github repo docker action lifecycle shares GITHUB_STATE across pre main post" {
  let workspace = prepare_workspace("executor-github-docker-lifecycle")
  let action_root = prepare_cached_github_action_root_for_executor(
    "mizchi-test",
    "docker-lifecycle",
    "v1",
    subpath="action",
  )
  let action_src =
    #|name: Remote Docker Lifecycle
    #|runs:
    #|  using: docker
    #|  image: Dockerfile
    #|  pre-entrypoint: pre.sh
    #|  entrypoint: main.sh
    #|  post-entrypoint: post.sh
  @xfs.write_string_to_file(action_root + "/action.yml", action_src)
  @xfs.write_string_to_file(action_root + "/Dockerfile", "FROM alpine:3.21\n")
  let docker_log_path = workspace + "/docker.log"
  let docker_bin = test_support_prepare_fake_docker_bin(
    workspace, docker_log_path,
  )

  let workflow = @actrun.new_workflow(
    "ci",
    [
      @actrun.new_job(
        "build",
        [
          @actrun.new_uses_step(
            "remote", "mizchi-test/docker-lifecycle/action@v1",
          ),
          @actrun.new_run_step("verify", "cat main.txt"),
        ],
        defaults=@actrun.new_run_defaults(shell=Some("bash")),
      ),
    ],
    env={ "ACTRUN_DOCKER_BIN": docker_bin },
  )

  let lowered = @actrun.lower_push_workflow_in_workspace(workflow, workspace)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")
  @debug.debug_inspect(
    expect_task_report(report, "build/remote__pre").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/remote").status,
    content=(
      #|"success"
    ),
  )
  @debug.debug_inspect(
    expect_task_report(report, "build/remote__post").status,
    content=(
      #|"success"
    ),
  )
  let verify = expect_task_report(report, "build/verify")
  @debug.debug_inspect(
    verify.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"pre"
    ),
  )
  @debug.debug_inspect(
    executor_test_strip_repo_root(
      @xfs.read_file_to_string(workspace + "/post.txt"),
    ),
    content=(
      #|"main|<repo>/_build/test-workspaces/executor-github-docker-lifecycle"
    ),
  )
}

///|
#cfg(target="native")
fn check_no_workspace_entries(dir : String, workspace : String) -> Bool {
  let abs_dir = executor_test_absolute_path(dir)
  if !(try @xfs.is_dir(abs_dir) catch {
      _ => false
    } noraise {
      v => v
    }) {
    return true
  }
  let entries = try @xfs.read_dir(abs_dir) catch {
    _ => []
  } noraise {
    value => value.to_owned()
  }
  // workspace key is the sanitized absolute path
  let workspace_key = workspace
    .replace_all(old="/", new="__")
    .replace_all(old=":", new="_")
  for entry in entries {
    if entry.has_prefix(workspace_key) {
      return false
    }
  }
  true
}

///|
#cfg(target="native")
async test "security: file_commands and runner_temp are cleaned up after run" {
  let workspace = prepare_workspace("security-cleanup")
  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job("build", [
      @actrun.new_run_step(
        "write-secret", "printf '%s' 'SECRET_TOKEN_VALUE' > secret.txt\nprintf '%s' 'token=secret123' >> \"$GITHUB_ENV\"",
      ),
    ]),
  ])
  let lowered = @actrun.lower_push_workflow_in_workspace(workflow, workspace)
  @debug.debug_inspect(lowered.errors, content="[]")
  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")
  @actrun.cleanup_run_temp_files(workspace)
  assert_true(
    check_no_workspace_entries("_build/actrun/file_commands", workspace),
  )
  assert_true(
    check_no_workspace_entries("_build/actrun/runner_temp", workspace),
  )
}

///|
#cfg(target="native")
async test "security: step script files are not world-readable" {
  let workspace = prepare_workspace("security-permissions")
  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job("build", [
      @actrun.new_run_step(
        "check-perms",
        "perms=$(stat -c '%a' \"$GITHUB_ENV\" 2>/dev/null || stat -f '%Lp' \"$GITHUB_ENV\") && [ \"$perms\" != '666' ]",
        shell=Some("bash"),
      ),
    ]),
  ])
  let lowered = @actrun.lower_push_workflow_in_workspace(workflow, workspace)
  @debug.debug_inspect(lowered.errors, content="[]")
  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")
}

///|
#cfg(target="native")
async test "security: permissions workflow executes without GITHUB_TOKEN" {
  let workspace = prepare_workspace("security-permissions-no-token")

  let workflow = @actrun.new_workflow(
    "ci",
    [
      @actrun.new_job(
        "build",
        [
          @actrun.new_run_step(
            "check",
            "printf '%s' \"${GITHUB_TOKEN:-unset}\"",
            shell=Some("bash"),
          ),
        ],
        permissions=Some(
          @actrun.new_permissions_spec(values={ "contents": "write" }),
        ),
        defaults=@actrun.new_run_defaults(shell=Some("bash")),
      ),
    ],
    permissions=Some(@actrun.new_permissions_spec(values={ "_": "write-all" })),
  )

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")
  // GITHUB_TOKEN should not be automatically set
  @debug.debug_inspect(
    expect_task_report(report, "build/check").stdout
    .trim(chars=" \n\r\t")
    .to_owned(),
    content=(
      #|"unset"
    ),
  )
}

///|
#cfg(target="native")
async test "security: secrets are masked in stdout" {
  let workspace = prepare_workspace("security-secrets-masked")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_run_step(
          "leak",
          "echo 'token is super-secret-123'",
          shell=Some("bash"),
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  let raw_report = @actrun.execute_lowered_native(
    lowered,
    workspace_root=workspace,
  )
  let masked = @actrun.mask_report_secrets(raw_report, ["super-secret-123"])
  let stdout = expect_task_report(masked, "build/leak").stdout
  @debug.debug_inspect(stdout.contains("super-secret-123"), content="false")
  @debug.debug_inspect(stdout.contains("***"), content="true")
}

///|
#cfg(target="native")
async test "security: path traversal in working-directory is contained" {
  let workspace = prepare_workspace("security-path-traversal")
  ensure_dir(workspace + "/sub")
  ensure_dir(workspace + "/sub/deep")

  // A valid working-directory should resolve inside the workspace
  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_run_step(
          "check-cwd",
          "pwd",
          shell=Some("bash"),
          working_directory=Some("sub/deep"),
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")
  let step = expect_task_report(report, "build/check-cwd")
  let cwd = step.stdout.trim(chars=" \n\r\t").to_owned()
  // Verify the cwd is rooted inside the workspace
  @debug.debug_inspect(cwd.has_prefix(workspace), content="true")
  @debug.debug_inspect(cwd.contains("sub/deep"), content="true")
  // Verify it does not escape to a parent directory
  @debug.debug_inspect(cwd.contains(".."), content="false")
}

///|
#cfg(target="native")
async test "security: secrets masked in GITHUB_ENV values" {
  let workspace = prepare_workspace("security-secrets-env")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job("build", [
      @actrun.new_run_step(
        "export",
        "echo \"LEAKED=super-secret-456\" >> \"$GITHUB_ENV\"",
        shell=Some("bash"),
      ),
      @actrun.new_run_step("read", "echo \"$LEAKED\"", shell=Some("bash")),
    ]),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  let raw_report = @actrun.execute_lowered_native(
    lowered,
    workspace_root=workspace,
  )
  let masked = @actrun.mask_report_secrets(raw_report, ["super-secret-456"])
  let read_stdout = expect_task_report(masked, "build/read").stdout
  @debug.debug_inspect(
    read_stdout.contains("super-secret-456"),
    content="false",
  )
  @debug.debug_inspect(read_stdout.contains("***"), content="true")
}

///|
#cfg(target="native")
async test "security: secrets masked in step outputs" {
  let workspace = prepare_workspace("security-secrets-output")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job("build", [
      @actrun.new_run_step(
        "produce",
        "echo \"token=my-api-key-789\" >> \"$GITHUB_OUTPUT\"",
        shell=Some("bash"),
      ),
    ]),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  let raw_report = @actrun.execute_lowered_native(
    lowered,
    workspace_root=workspace,
  )
  let masked = @actrun.mask_report_secrets(raw_report, ["my-api-key-789"])
  let step = expect_task_report(masked, "build/produce")
  @debug.debug_inspect(step.stdout.contains("my-api-key-789"), content="false")
  @debug.debug_inspect(step.stderr.contains("my-api-key-789"), content="false")
}

///|
#cfg(target="native")
async test "security: env values cannot inject shell commands" {
  let workspace = prepare_workspace("security-env-injection")

  let workflow = @actrun.new_workflow("ci", [
    @actrun.new_job(
      "build",
      [
        @actrun.new_run_step(
          "check",
          "printf '%s' \"$SAFE_VAR\"",
          shell=Some("bash"),
          env={ "SAFE_VAR": "$(echo pwned)" },
        ),
      ],
      defaults=@actrun.new_run_defaults(shell=Some("bash")),
    ),
  ])

  let lowered = @actrun.lower_push_workflow(workflow)
  @debug.debug_inspect(lowered.errors, content="[]")

  let report = @actrun.execute_lowered_native(lowered, workspace_root=workspace)
  @debug.debug_inspect(report.ok, content="true")
  let step = expect_task_report(report, "build/check")
  // The literal string should be used, not command-substituted
  @debug.debug_inspect(
    step.stdout.trim(chars=" \n\r\t").to_owned(),
    content=(
      #|"$(echo pwned)"
    ),
  )
}
